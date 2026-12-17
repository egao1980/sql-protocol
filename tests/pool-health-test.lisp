(in-package #:sql-protocol/tests)

;;; sql-protocol #30: the pool checks a connection that sat idle before it
;;; hands it out again, and drops one whose backend marked it unusable.

(defclass dying-connection (tx-connection)
  ((dead :initform nil :accessor dying-dead-p))
  (:documentation "A tx-connection whose server can go away."))

(defclass dying-backend (tx-backend) ())

(defmethod sql-protocol:backend-connect ((b dying-backend) &key &allow-other-keys)
  (incf (tx-attempts b))
  (incf (tx-opened b))
  (make-instance 'dying-connection :driver :tx :backend b))

(defmethod sql-protocol:execute :before ((c dying-connection) sql &optional params)
  (declare (ignore sql params))
  (when (dying-dead-p c)
    ;; What a backend does on a transport failure.
    (setf (sql-protocol:connection-unusable-p c) t)
    (error 'sql-protocol:sql-connection-error :message "server closed the connection")))

(deftest pool-validates-idle-connection-on-checkout
  (let* ((b (make-instance 'dying-backend))
         (pool (sql-protocol:make-pool b :max 1 :timeout 0.5 :validate-after 0))
         (first nil))
    (ok (eql 0 (sql-protocol:pool-validate-after pool)))
    (sql-protocol:with-pool-connection (c pool)
      (setf first c))
    (setf (dying-dead-p first) t)       ; server restart while the connection is idle
    (sql-protocol:with-pool-connection (c pool)
      (ok (not (eq c first)) "a fresh connection replaces the dead one")
      (ok (sql-protocol:ping c)))
    (ok (= 1 (tx-closed b)) "the dead connection was disconnected")
    (ok (= 2 (tx-opened b)))
    (sql-protocol:shutdown-pool pool)))

(deftest pool-skips-check-for-recent-connection
  (let* ((b (make-instance 'dying-backend))
         (pool (sql-protocol:make-pool b :max 1 :timeout 0.5 :validate-after 3600))
         (first nil))
    (sql-protocol:with-pool-connection (c pool) (setf first c))
    (let ((pings (length (tx-results b))))
      (sql-protocol:with-pool-connection (c pool)
        (ok (eq c first) "recently used connection is reused"))
      (ok (= pings (length (tx-results b))) "no ping before the idle time"))
    (sql-protocol:shutdown-pool pool)))

(deftest pool-default-validate-after
  (let ((pool (sql-protocol:make-pool (make-instance 'dying-backend))))
    (ok (realp (sql-protocol:pool-validate-after pool)))
    (ok (plusp (sql-protocol:pool-validate-after pool)))
    (sql-protocol:shutdown-pool pool)))

(deftest pool-drops-connection-that-failed-in-use
  (let* ((b (make-instance 'dying-backend))
         (pool (sql-protocol:make-pool b :max 1 :timeout 0.5 :validate-after nil))
         (first nil))
    (ok (signals (sql-protocol:with-pool-connection (c pool)
                   (setf first c
                         (dying-dead-p c) t)
                   (sql-protocol:execute c "SELECT 1"))
                 'sql-protocol:sql-connection-error))
    (sql-protocol:with-pool-connection (c pool)
      (ok (not (eq c first)))
      (ok (sql-protocol:ping c)))
    (ok (<= (sql-protocol:pool-size pool) (sql-protocol:pool-max pool)))
    (sql-protocol:shutdown-pool pool)))

(deftest pool-keeps-size-within-max-after-many-dead
  (let* ((b (make-instance 'dying-backend))
         (pool (sql-protocol:make-pool b :max 2 :timeout 0.5 :validate-after 0))
         (held '()))
    (dotimes (i 2) (push (sql-protocol:pool-connect pool) held))
    (dolist (c held)
      (sql-protocol:pool-release pool c)
      (setf (dying-dead-p c) t))
    (dotimes (i 5)
      (sql-protocol:with-pool-connection (c pool)
        (ok (sql-protocol:ping c))))
    (ok (= 2 (tx-closed b)) "both dead connections closed")
    (ok (= 3 (tx-opened b)) "one replacement, then reused")
    (sql-protocol:shutdown-pool pool)))
