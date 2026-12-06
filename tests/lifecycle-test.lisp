(in-package #:sql-protocol/tests)

;;; Transaction / pool / result lifecycle regressions (sql-protocol #19-#22).
;;; Fixture backend: models a driver whose transaction state survives a failed
;;; COMMIT (deferred constraint) and whose results own resources.

(defclass tx-backend (sql-protocol:sql-backend)
  ((attempts :initform 0 :accessor tx-attempts)
   (opened :initform 0 :accessor tx-opened)
   (closed :initform 0 :accessor tx-closed)
   (fail-connect :initarg :fail-connect :initform nil :accessor tx-fail-connect
                 :documentation "Function of the attempt number; true → signal.")
   (results :initform '() :accessor tx-results)))

(defclass tx-connection (sql-protocol:sql-connection)
  ((backend :initarg :backend :reader tx-conn-backend)
   (in-tx :initform nil :accessor tx-in-tx)
   (fail :initform '() :accessor tx-fail
         :documentation "SQL strings that signal (and keep the transaction state).")
   (fail-fetch :initform nil :accessor tx-fail-fetch)))

(defclass tx-result (sql-protocol:sql-result)
  ((connection :initarg :connection :reader tx-result-connection)
   (rows :initarg :rows :accessor tx-result-rows)
   (closed-p :initform nil :accessor tx-result-closed-p)))

(defmethod sql-protocol:backend-connect ((b tx-backend) &key &allow-other-keys)
  (let ((n (incf (tx-attempts b))))
    (when (and (tx-fail-connect b) (funcall (tx-fail-connect b) n))
      (error 'sql-protocol:sql-connection-error :message (format nil "connect ~a" n)))
    (incf (tx-opened b))
    (make-instance 'tx-connection :driver :tx :backend b)))

(defmethod sql-protocol:disconnect ((c tx-connection))
  (incf (tx-closed (tx-conn-backend c)))
  (values))

(defmethod sql-protocol:execute ((c tx-connection) sql &optional params)
  (declare (ignore params))
  (when (member sql (tx-fail c) :test #'equal)
    (error 'sql-protocol:sql-integrity-error :message sql))
  (cond ((equal sql "BEGIN")
         (when (tx-in-tx c)
           (error 'sql-protocol:sql-operational-error :message "already in a transaction"))
         (setf (tx-in-tx c) t))
        ((member sql '("COMMIT" "ROLLBACK") :test #'equal)
         (unless (tx-in-tx c)
           (error 'sql-protocol:sql-operational-error :message "no transaction"))
         (setf (tx-in-tx c) nil)))
  (let ((r (make-instance 'tx-result :connection c :rows (list (list :n 1)))))
    (push r (tx-results (tx-conn-backend c)))
    r))

(defmethod sql-protocol:fetch ((r tx-result) &key)
  (when (tx-fail-fetch (tx-result-connection r))
    (error 'sql-protocol:sql-operational-error :message "fetch failed"))
  (pop (tx-result-rows r)))

(defmethod sql-protocol:fetch-all ((r tx-result) &key)
  (prog1 (tx-result-rows r) (setf (tx-result-rows r) nil)))

(defmethod sql-protocol:close-result ((r tx-result))
  (setf (tx-result-closed-p r) t)
  (values))

(defun open-results (backend)
  (count-if-not #'tx-result-closed-p (tx-results backend)))

;;; #19 — failed commit must not hand an active transaction to the next borrower

(deftest failed-commit-is-rolled-back-before-release
  (let* ((b (make-instance 'tx-backend))
         (pool (sql-protocol:make-pool b :max 1 :timeout 0.5)))
    (ok (signals (sql-protocol:with-pool-connection (c pool)
                   (push "COMMIT" (tx-fail c))
                   (sql-protocol:with-transaction (c) :work))
                 'sql-protocol:sql-integrity-error)
        "the commit condition reaches the caller")
    (sql-protocol:with-pool-connection (c pool)
      (ok (not (tx-in-tx c)) "next borrower sees no open transaction")
      (setf (tx-fail c) '())
      (ok (eq :ok (sql-protocol:with-transaction (c) :ok))))
    (sql-protocol:shutdown-pool pool)))

(deftest uncleared-connection-is-discarded-by-pool
  (let* ((b (make-instance 'tx-backend))
         (pool (sql-protocol:make-pool b :max 1 :timeout 0.5))
         (first nil))
    (ok (signals (sql-protocol:with-pool-connection (c pool)
                   (setf first c)
                   (setf (tx-fail c) (list "COMMIT" "ROLLBACK"))
                   (sql-protocol:with-transaction (c) :work))
                 'sql-protocol:sql-integrity-error)
        "commit condition wins over the failed rollback")
    (ok (sql-protocol:connection-unusable-p first))
    (ok (= 1 (tx-closed b)) "pool disconnected the stuck connection")
    (sql-protocol:with-pool-connection (c pool)
      (ok (not (eq c first)) "a fresh connection is handed out")
      (ok (not (tx-in-tx c))))
    (sql-protocol:shutdown-pool pool)))

(deftest failed-rollback-after-body-error-marks-unusable
  (let ((b (make-instance 'tx-backend)))
    (let ((c (sql-protocol:backend-connect b)))
      (setf (tx-fail c) (list "ROLLBACK"))
      (ok (signals (sql-protocol:with-transaction (c) (error "original"))
                   'simple-error))
      (ok (sql-protocol:connection-unusable-p c)))))

(deftest sqlite-deferred-fk-commit-failure-clears-transaction
  (let ((pool (sql-protocol:make-pool sql-protocol:*sql-backend*
                                      :database-name ":memory:" :max 1 :timeout 0.5)))
    (sql-protocol:with-pool-connection (c pool)
      (sql-protocol:execute c "PRAGMA foreign_keys = ON")
      (sql-protocol:execute c "CREATE TABLE p (id INTEGER PRIMARY KEY)")
      (sql-protocol:execute
       c "CREATE TABLE ch (pid INTEGER REFERENCES p(id) DEFERRABLE INITIALLY DEFERRED)"))
    (ok (signals (sql-protocol:with-pool-connection (c pool)
                   (sql-protocol:with-transaction (c)
                     (sql-protocol:execute c "INSERT INTO ch (pid) VALUES (42)")))
                 'sql-protocol:sql-error))
    (sql-protocol:with-pool-connection (c pool)
      (ok (eq :ok (sql-protocol:with-transaction (c) :ok))
          "BEGIN works: no transaction left open")
      (ok (null (sql-protocol:fetch-all (sql-protocol:execute c "SELECT * FROM ch")))
          "failed work was rolled back"))
    (sql-protocol:shutdown-pool pool)))

;;; #20 — make-pool closes warmed-up connections when a later one fails

(deftest make-pool-warmup-failure-closes-opened
  (let ((b (make-instance 'tx-backend :fail-connect (lambda (n) (= n 2)))))
    (ok (signals (sql-protocol:make-pool b :min 2 :max 4)
                 'sql-protocol:sql-connection-error)
        "original error propagates")
    (ok (= 1 (tx-opened b)))
    (ok (= 1 (tx-closed b)) "the connection opened before the failure is closed")))

(deftest make-pool-warmup-keeps-connections
  (let* ((b (make-instance 'tx-backend))
         (pool (sql-protocol:make-pool b :min 2 :max 4)))
    (ok (= 2 (tx-opened b)))
    (ok (= 0 (tx-closed b)))
    (sql-protocol:shutdown-pool pool)
    (ok (= 2 (tx-closed b)))))

;;; #21 — portable ping / transaction defaults close their results

(deftest default-methods-close-results
  (let* ((b (make-instance 'tx-backend))
         (c (sql-protocol:backend-connect b)))
    (ok (sql-protocol:ping c))
    (sql-protocol:with-transaction (c) nil)
    (ignore-errors (sql-protocol:with-transaction (c) (error "x")))
    (ok (= 5 (length (tx-results b))))
    (ok (= 0 (open-results b)) "ping / BEGIN / COMMIT / ROLLBACK results closed")
    (setf (tx-fail-fetch c) t)
    (ok (null (sql-protocol:ping c)) "failed fetch → ping is false")
    (ok (= 0 (open-results b)) "result closed after a failed fetch")))

;;; #22 — a failed connect frees its reservation and wakes a waiter

(deftest failed-create-wakes-waiting-checkout
  (let* ((gate (bt2:make-semaphore))
         (b (make-instance 'tx-backend
                           :fail-connect (lambda (n)
                                           (when (= n 1)
                                             (bt2:wait-on-semaphore gate)
                                             t))))
         (pool (sql-protocol:make-pool b :max 1 :timeout 3))
         (first-result nil)
         (second-result nil))
    (let ((t1 (bt2:make-thread
               (lambda ()
                 (setf first-result
                       (handler-case (sql-protocol:pool-connect pool)
                         (sql-protocol:sql-error (e) (type-of e))))))))
      (sleep 0.2)                       ; t1 holds the only slot, blocked in connect
      (let ((t2 (bt2:make-thread
                 (lambda ()
                   (let ((start (get-internal-real-time)))
                     (setf second-result
                           (list (handler-case (sql-protocol:pool-connect pool)
                                   (sql-protocol:sql-error (e) (type-of e)))
                                 (/ (- (get-internal-real-time) start)
                                    internal-time-units-per-second))))))))
        (sleep 0.3)                     ; t2 is waiting on the pool
        (bt2:signal-semaphore gate)     ; t1's connect fails
        (bt2:join-thread t1)
        (bt2:join-thread t2)))
    (ok (eq 'sql-protocol:sql-connection-error first-result))
    (ok (typep (first second-result) 'sql-protocol:sql-connection)
        "waiter gets the freed slot")
    (ok (< (second second-result) 2) "waiter did not sleep until its timeout")
    (sql-protocol:shutdown-pool pool)))
