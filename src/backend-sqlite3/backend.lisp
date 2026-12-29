(in-package #:sql-backend-sqlite3)

(defclass sqlite3-backend (dbi-backend) ()
  (:documentation "SQLite3 backend via cl-dbi dbd-sqlite3."))

(defclass sqlite3-sql-connection (dbi-sql-connection) ()
  (:documentation "A dbd-sqlite3 connection. SQLite errors raised while a
   statement steps become sql-protocol conditions."))

(defun make-sqlite3-backend ()
  (make-instance 'sqlite3-backend))

(defun %database-name (database-name)
  (etypecase database-name
    (null ":memory:")
    (string database-name)
    (pathname (uiop:native-namestring database-name))))

(defmethod backend-connect ((backend sqlite3-backend)
                            &key database-name host port username password options
                            &allow-other-keys)
  (declare (ignore host port username password options))
  (dbi-connect :sqlite3 :database-name (%database-name database-name)
                       :connection-class 'sqlite3-sql-connection))

;;; dbd-sqlite3 0.11.1 steps statements through cl-sqlite and lets its
;;; SQLITE-ERROR through unmapped (step errors via the finalizing reset,
;;; BEGIN / COMMIT via execute-non-query). Map them here.

(defun signal-mapped-sqlite-error (c)
  (let ((msg (or (sqlite:sqlite-error-message c) (princ-to-string c))))
    (case (sqlite:sqlite-error-code c)
      ((:busy :locked) (error 'sql-busy-error :message msg :cause c))
      (:constraint (error 'sql-integrity-error :message msg :cause c))
      (:error (error 'sql-programming-error :message msg :cause c))
      (t (error 'sql-operational-error :message msg :cause c)))))

(defmacro with-sqlite-errors (&body body)
  `(handler-bind ((sqlite:sqlite-error #'signal-mapped-sqlite-error))
     ,@body))

(defmethod execute :around ((connection sqlite3-sql-connection) sql &optional params)
  (declare (ignore sql params))
  (with-sqlite-errors (call-next-method)))

(defmethod begin-transaction :around ((connection sqlite3-sql-connection))
  (with-sqlite-errors (call-next-method)))

;;; dbd-sqlite3's DO-SQL calls ROW-COUNT, which prepares SELECT changes()
;;; without freeing it. Finish transactions like BEGIN IMMEDIATE below.

(defmethod commit-transaction ((connection sqlite3-sql-connection))
  (close-result (execute connection "COMMIT")))

(defmethod rollback-transaction ((connection sqlite3-sql-connection))
  (close-result (execute connection "ROLLBACK")))

(defmethod disconnect :around ((connection sqlite3-sql-connection))
  (with-sqlite-errors (call-next-method)))

(defmethod begin-transaction-in-mode ((connection sqlite3-sql-connection) mode)
  (ecase mode
    (:deferred (begin-transaction connection))
    (:immediate (close-result (execute connection "BEGIN IMMEDIATE")))
    (:exclusive (close-result (execute connection "BEGIN EXCLUSIVE"))))
  (values))

(defun use-sqlite3-backend ()
  "Bind *SQL-BACKEND* to a SQLite3 backend and register :sqlite3. Returns the backend."
  (let ((backend (make-sqlite3-backend)))
    (setf *sql-backend* backend)
    (register-sql-backend :sqlite3 backend)
    backend))

(use-sqlite3-backend)
