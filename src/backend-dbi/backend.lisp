(in-package #:sql-backend-dbi)

;;; cl-dbi glue for sql-protocol. Drivers that go through cl-dbi
;;; (sql-backend-sqlite3, sql-backend-postgres) subclass DBI-BACKEND and open
;;; connections with DBI-CONNECT.

(defclass dbi-backend (sql-backend) ()
  (:documentation "Base class for sql-protocol backends implemented over cl-dbi."))

(defclass dbi-sql-connection (sql-connection) ()
  (:documentation "sql-connection whose RAW-CONNECTION is a cl-dbi connection."))

(defclass dbi-sql-result (sql-result)
  ((closed-p :initform nil :accessor %closed-p)
   (connection :initarg :connection :initform nil :reader %result-connection))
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

(defgeneric dbi-connection-lost-p (connection condition)
  (:documentation "True when CONDITION, signalled by the driver while it worked
   on CONNECTION, means the connection itself is gone (socket closed, server
   shut down), so CONNECTION-UNUSABLE-P is set and a pool drops it. Default: a
   STREAM-ERROR, or a dbi database error whose SQLSTATE is class 08
   (connection exception) or 57P01-57P03 (server shutdown). Driver backends
   add methods for what their driver signals."))

(defun %sqlstate (condition)
  (let ((code (and (typep condition 'dbi:dbi-database-error)
                   (ignore-errors (dbi:database-error-code condition)))))
    (and (stringp code) code)))

(defmethod dbi-connection-lost-p ((connection dbi-sql-connection) condition)
  (let ((state (%sqlstate condition)))
    (and (or (typep condition 'stream-error)
             (and state
                  (or (and (>= (length state) 2) (string= "08" state :end2 2))
                      (member state '("57P01" "57P02" "57P03") :test #'string=))))
         t)))

(defmacro with-connection-health ((connection) &body body)
  "Run BODY; a driver condition that DBI-CONNECTION-LOST-P accepts marks
   CONNECTION unusable. The condition itself goes on."
  (let ((c (gensym "CONNECTION")))
    `(let ((,c ,connection))
       (handler-bind ((error (lambda (e)
                               (when (and ,c (dbi-connection-lost-p ,c e))
                                 (setf (connection-unusable-p ,c) t)))))
         ,@body))))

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

(defgeneric dbi-backend-open (backend driver dbi-args &key connection-class)
  (:documentation "Open the cl-dbi connection a DBI-BACKEND's BACKEND-CONNECT
   asks for: DRIVER and DBI-ARGS (a plist) as given to DBI:CONNECT, wrapped
   in CONNECTION-CLASS. The default calls DBI-CONNECT. Specialise it on a
   backend subclass to add arguments, log or stub the driver."))

(defmethod dbi-backend-open ((backend dbi-backend) driver dbi-args
                             &key (connection-class 'dbi-sql-connection))
  (apply #'dbi-connect driver :connection-class connection-class dbi-args))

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
    (with-connection-health (connection)
      (let* ((query (dbi:prepare (%raw connection) sql))
             (executed nil))
        ;; A failed execute frees its prepared query (dbd-postgres keeps a
        ;; named statement on the server until then).
        (unwind-protect
             (setf executed (dbi:execute query (or params nil)))
          (unless executed
            (ignore-errors (dbi:free-query-resources query))))
        (make-instance 'dbi-sql-result :raw-query executed
                                       :connection connection)))))

(defun %normalize-row (row)
  "Upcase plist keys so GETF with :id works (cl-dbi interns raw column names)."
  (when row
    (loop for (k v) on row by #'cddr
          collect (intern (string-upcase (string k)) :keyword)
          collect v)))

(defmethod fetch ((result dbi-sql-result) &key (format :plist))
  (with-dbi-errors
    (with-connection-health ((%result-connection result))
      (let ((row (dbi:fetch (raw-query result) :format format)))
        (if (eq format :plist)
            (%normalize-row row)
            row)))))

(defmethod fetch-all ((result dbi-sql-result) &key (format :plist))
  (with-dbi-errors
    (with-connection-health ((%result-connection result))
      (let ((rows (dbi:fetch-all (raw-query result) :format format)))
        (if (eq format :plist)
            (mapcar #'%normalize-row rows)
            rows)))))

(defmethod close-result ((result dbi-sql-result))
  (let ((query (raw-query result)))
    (when (and query (not (%closed-p result)))
      (setf (%closed-p result) t)
      (with-dbi-errors (dbi:free-query-resources query))))
  (values))

;;; dbi:begin-transaction + do-sql COMMIT/ROLLBACK, not dbi:with-transaction:
;;; dbi:commit's :around is a no-op outside that macro's dynamic state.

(defmethod begin-transaction ((connection dbi-sql-connection))
  (with-dbi-errors
    (with-connection-health (connection)
      (dbi:begin-transaction (%raw connection))))
  (values))

(defmethod commit-transaction ((connection dbi-sql-connection))
  (with-dbi-errors
    (with-connection-health (connection)
      (dbi:do-sql (%raw connection) "COMMIT")))
  (values))

(defmethod rollback-transaction ((connection dbi-sql-connection))
  (with-dbi-errors
    (with-connection-health (connection)
      (dbi:do-sql (%raw connection) "ROLLBACK")))
  (values))
