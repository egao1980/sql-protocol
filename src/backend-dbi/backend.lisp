(in-package #:sql-backend-dbi)

;;; cl-dbi glue for sql-protocol. Drivers that go through cl-dbi
;;; (sql-backend-sqlite3, sql-backend-postgres) subclass DBI-BACKEND and open
;;; connections with DBI-CONNECT.

(defclass dbi-backend (sql-backend) ()
  (:documentation "Base class for sql-protocol backends implemented over cl-dbi."))

(defclass dbi-sql-connection (sql-connection) ()
  (:documentation "sql-connection whose RAW-CONNECTION is a cl-dbi connection."))

(defclass dbi-sql-result (sql-result)
  ((closed-p :initform nil :accessor %closed-p))
  (:documentation "sql-result whose RAW-QUERY is an executed cl-dbi query."))

;;; ---------------------------------------------------------------------------
;;; Errors: dbi conditions → sql-protocol conditions
;;; ---------------------------------------------------------------------------

(defun %dbi-message (c)
  (if (typep c 'dbi:dbi-database-error)
      (or (dbi:database-error-message c) (princ-to-string c))
      (princ-to-string c)))

(defun signal-mapped-dbi-error (c)
  "Signal the sql-protocol condition matching dbi condition C."
  (let ((msg (%dbi-message c))
        (code (and (typep c 'dbi:dbi-database-error)
                   (ignore-errors (dbi:database-error-code c)))))
    (case code
      ((:busy :locked) (error 'sql-busy-error :message msg :cause c))
      (:constraint (error 'sql-integrity-error :message msg :cause c)))
    (typecase c
      (dbi:dbi-integrity-error (error 'sql-integrity-error :message msg :cause c))
      (dbi:dbi-programming-error (error 'sql-programming-error :message msg :cause c))
      (dbi:dbi-operational-error (error 'sql-operational-error :message msg :cause c))
      (dbi:dbi-database-error (error 'sql-operational-error :message msg :cause c))
      (t (error 'sql-error :message msg :cause c)))))

(defmacro with-dbi-errors (&body body)
  "Run BODY; resignal any cl-dbi error as its sql-protocol condition."
  `(handler-bind ((dbi:dbi-error #'signal-mapped-dbi-error))
     ,@body))

(defun %raw (connection)
  (or (raw-connection connection)
      (error 'sql-connection-error :message "connection has no raw dbi handle")))

(defun dbi-connect (driver &rest dbi-args
                    &key (connection-class 'dbi-sql-connection) &allow-other-keys)
  "Open a cl-dbi connection for DRIVER (:sqlite3, :postgres, …) with DBI-ARGS and
   wrap it in a CONNECTION-CLASS (a DBI-SQL-CONNECTION subclass). Non-dbi
   failures become SQL-CONNECTION-ERROR."
  (setf dbi-args (copy-list dbi-args))
  (remf dbi-args :connection-class)
  (handler-case
      (with-dbi-errors
        (make-instance connection-class
                       :raw (apply #'dbi:connect driver dbi-args)
                       :driver driver))
    (sql-error (e) (error e))
    (error (e)
      (error 'sql-connection-error
             :message (format nil "~(~a~) connect failed: ~a" driver e)))))

;;; ---------------------------------------------------------------------------
;;; Methods
;;; ---------------------------------------------------------------------------

(defmethod connection-driver ((connection dbi-sql-connection))
  (or (call-next-method)
      (let ((raw (raw-connection connection)))
        (and raw (dbi:connection-driver-type raw)))))

(defmethod disconnect ((connection dbi-sql-connection))
  (let ((raw (raw-connection connection)))
    (when raw
      (with-dbi-errors (dbi:disconnect raw))))
  (values))

(defmethod ping ((connection dbi-sql-connection))
  (let ((raw (raw-connection connection)))
    (and raw
         (handler-case (and (dbi:ping raw) t)
           ;; Driver without PING → portable SELECT 1.
           (dbi:dbi-notsupported-error () (call-next-method))
           (dbi:dbi-error () nil)))))

(defmethod execute ((connection dbi-sql-connection) sql &optional params)
  (check-type sql string)
  (with-dbi-errors
    (let* ((query (dbi:prepare (%raw connection) sql))
           (executed (dbi:execute query (or params nil))))
      (make-instance 'dbi-sql-result :raw-query executed))))

(defun %normalize-row (row)
  "Upcase plist keys so GETF with :id works (cl-dbi interns raw column names)."
  (when row
    (loop for (k v) on row by #'cddr
          collect (intern (string-upcase (string k)) :keyword)
          collect v)))

(defmethod fetch ((result dbi-sql-result) &key (format :plist))
  (with-dbi-errors
    (let ((row (dbi:fetch (raw-query result) :format format)))
      (if (eq format :plist)
          (%normalize-row row)
          row))))

(defmethod fetch-all ((result dbi-sql-result) &key (format :plist))
  (with-dbi-errors
    (let ((rows (dbi:fetch-all (raw-query result) :format format)))
      (if (eq format :plist)
          (mapcar #'%normalize-row rows)
          rows))))

(defmethod close-result ((result dbi-sql-result))
  (let ((query (raw-query result)))
    (when (and query (not (%closed-p result)))
      (setf (%closed-p result) t)
      (with-dbi-errors (dbi:free-query-resources query))))
  (values))

;;; dbi:begin-transaction + do-sql COMMIT/ROLLBACK, not dbi:with-transaction:
;;; dbi:commit's :around is a no-op outside that macro's dynamic state.

(defmethod begin-transaction ((connection dbi-sql-connection))
  (with-dbi-errors (dbi:begin-transaction (%raw connection)))
  (values))

(defmethod commit-transaction ((connection dbi-sql-connection))
  (with-dbi-errors (dbi:do-sql (%raw connection) "COMMIT"))
  (values))

(defmethod rollback-transaction ((connection dbi-sql-connection))
  (with-dbi-errors (dbi:do-sql (%raw connection) "ROLLBACK"))
  (values))
