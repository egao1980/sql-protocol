(in-package #:sql-protocol/tests)

;;; A backend with no cl-dbi underneath: proves the generics + portable
;;; defaults are enough for native drivers (duckdb, …).

(defclass log-backend (sql-protocol:sql-backend) ())

(defclass log-connection (sql-protocol:sql-connection)
  ((log :initform '() :accessor log-of)
   (fail-on :initarg :fail-on :initform nil :reader fail-on)))

(defclass log-result (sql-protocol:sql-result)
  ((rows :initarg :rows :accessor log-rows)))

(defmethod sql-protocol:backend-connect ((b log-backend) &key fail-on &allow-other-keys)
  (make-instance 'log-connection :driver :log :fail-on fail-on))

(defmethod sql-protocol:disconnect ((c log-connection))
  (values))

(defmethod sql-protocol:execute ((c log-connection) sql &optional params)
  (push sql (log-of c))
  (when (equal sql (fail-on c))
    (error 'sql-protocol:sql-operational-error :message sql))
  (make-instance 'log-result :rows (list (list :sql sql :params params))))

(defmethod sql-protocol:fetch ((r log-result) &key)
  (pop (log-rows r)))

(defmethod sql-protocol:fetch-all ((r log-result) &key)
  (prog1 (log-rows r) (setf (log-rows r) nil)))

(defmacro with-log-connection ((var &rest keys) &body body)
  `(progn
     (sql-protocol:register-sql-backend :log (make-instance 'log-backend))
     (unwind-protect
          (sql-protocol:with-connection (,var :driver :log ,@keys) ,@body)
       (remhash :log sql-protocol:*sql-driver-backends*))))

(deftest non-dbi-backend-defaults
  (with-log-connection (c)
    (ok (eq :log (sql-protocol:connection-driver c)))
    (ok (sql-protocol:ping c))
    (ok (equal '("SELECT 1") (log-of c)))
    (let ((r (sql-protocol:execute c "SELECT 2")))
      (ok (null (sql-protocol:close-result r)))
      (ok (null (sql-protocol:close-result r)) "close-result is idempotent"))))

(deftest non-dbi-transaction-commit-and-rollback
  (with-log-connection (c)
    (ok (eq :done (sql-protocol:with-transaction (c)
                    (sql-protocol:execute c "INSERT 1")
                    :done)))
    (ok (equal '("BEGIN" "INSERT 1" "COMMIT") (reverse (log-of c))))
    (setf (log-of c) '())
    (ok (signals (sql-protocol:with-transaction (c)
                   (sql-protocol:execute c "INSERT 2")
                   (error "boom"))
                 'simple-error))
    (ok (equal '("BEGIN" "INSERT 2" "ROLLBACK") (reverse (log-of c))))))

(deftest non-dbi-failing-rollback-keeps-original-condition
  (with-log-connection (c :fail-on "ROLLBACK")
    (ok (signals (sql-protocol:with-transaction (c) (error "original"))
                 'simple-error))))

(deftest non-dbi-ping-false-on-sql-error
  (with-log-connection (c :fail-on "SELECT 1")
    (ok (null (sql-protocol:ping c)))))

(deftest sqlite3-driver-and-close-result
  (sql-protocol:with-connection (c :driver :sqlite3 :database-name ":memory:")
    (ok (eq :sqlite3 (sql-protocol:connection-driver c)))
    (ok (typep c 'sql-backend-dbi:dbi-sql-connection))
    (let ((r (sql-protocol:execute c "SELECT 1 AS n")))
      (ok (= 1 (getf (sql-protocol:fetch r) :n)))
      (sql-protocol:close-result r)
      (ok (null (sql-protocol:close-result r)) "second close is a no-op"))
    (ok (signals (sql-protocol:execute c "SELECT * FROM no_such_table")
                 'sql-protocol:sql-error))))
