(in-package #:sql-backend-mysql)

;;; sql-protocol backend over mysql-protocol (pure-Lisp MySQL / MariaDB
;;; wire client): no native client library on any OS.

(defclass mysql-backend (sql-backend) ()
  (:documentation "MySQL / MariaDB backend via mysql-protocol (:driver :mysql)."))

(defclass mysql-sql-connection (sql-connection) ()
  (:documentation "sql-connection whose RAW-CONNECTION is a STACK-MYSQL:MYSQL-CONNECTION."))

(defclass mysql-sql-result (sql-result)
  ((columns :initarg :columns :initform nil :reader result-columns
            :documentation "Column keywords (upcased names, as the dbi backends).")
   (rows :initarg :rows :initform nil :accessor %rows)
   (affected-rows :initarg :affected-rows :initform nil :reader result-affected-rows)
   (last-insert-id :initarg :last-insert-id :initform nil :reader result-last-insert-id))
  (:documentation "Buffered result. RAW-QUERY is the STACK-MYSQL:MYSQL-RESULT."))

(defun make-mysql-backend ()
  (make-instance 'mysql-backend))

;;; ---------------------------------------------------------------------------
;;; Errors: mysql-protocol conditions → sql-protocol conditions
;;; ---------------------------------------------------------------------------

(defun %server-error-class (e)
  "sql-protocol condition class for MYSQL-SERVER-ERROR E (SQLSTATE class,
then lock-wait codes)."
  (let ((state (or (stack-mysql:mysql-server-error-sqlstate e) ""))
        (code (stack-mysql:mysql-server-error-code e)))
    (cond ((member code '(1205 1213)) 'sql-busy-error) ; lock wait timeout, deadlock
          ((and (>= (length state) 2) (string= "23" state :end2 2)) 'sql-integrity-error)
          ((and (>= (length state) 2) (string= "42" state :end2 2)) 'sql-programming-error)
          ((and (>= (length state) 2) (string= "08" state :end2 2)) 'sql-connection-error)
          (t 'sql-operational-error))))

(defun %signal-mapped (connection e)
  (let ((msg (princ-to-string e)))
    (typecase e
      (stack-mysql:mysql-server-error (error (%server-error-class e) :message msg :cause e))
      ((or stack-mysql:mysql-connection-error stack-mysql:mysql-auth-error)
       (when connection (setf (connection-unusable-p connection) t))
       (error 'sql-connection-error :message msg :cause e))
      (stack-mysql:mysql-protocol-error
       (when connection (setf (connection-unusable-p connection) t))
       (error 'sql-operational-error :message msg :cause e))
      (t (error 'sql-programming-error :message msg :cause e)))))

(defmacro with-mysql-errors ((connection) &body body)
  "Run BODY; resignal mysql-protocol errors as sql-protocol conditions. A
transport or protocol failure marks CONNECTION unusable (a pool drops it)."
  `(handler-bind ((stack-mysql:mysql-error
                    (lambda (e) (%signal-mapped ,connection e))))
     ,@body))

(defun %raw (connection)
  (or (raw-connection connection)
      (error 'sql-connection-error :message "connection has no raw mysql handle")))

;;; ---------------------------------------------------------------------------
;;; Methods
;;; ---------------------------------------------------------------------------

(defmethod backend-connect ((backend mysql-backend)
                            &key database-name host port username password options
                            &allow-other-keys)
  "OPTIONS is a plist for STACK-MYSQL:CONNECT: :tls (:preferred default, NIL, T),
:tls-verify, :connect-timeout, :read-timeout, :time-zone (default \"+00:00\")."
  (with-mysql-errors (nil)
    (let ((raw (apply #'stack-mysql:connect
                      (append (when host (list :host host))
                              (when port (list :port port))
                              (when username (list :user username))
                              (when password (list :password password))
                              (when database-name (list :database database-name))
                              options))))
      ;; :mariadb picks the MariaDB SQL dialect (no row alias, RETURNING).
      (make-instance 'mysql-sql-connection
                     :driver (if (stack-mysql:connection-mariadb-p raw) :mariadb :mysql)
                     :raw raw))))

(defmethod disconnect ((connection mysql-sql-connection))
  (let ((raw (raw-connection connection)))
    (when raw (stack-mysql:disconnect raw)))
  (values))

(defmethod ping ((connection mysql-sql-connection))
  (let ((raw (raw-connection connection)))
    (and raw
         (stack-mysql:connection-open-p raw)
         (handler-case (stack-mysql:ping raw)
           (stack-mysql:mysql-error () nil)))))

(defun %column-key (name)
  (intern (string-upcase name) :keyword))

(defmethod execute ((connection mysql-sql-connection) sql &optional params)
  (check-type sql string)
  (with-mysql-errors (connection)
    (let ((r (stack-mysql:execute (%raw connection) sql params)))
      (make-instance 'mysql-sql-result
                     :raw-query r
                     :columns (mapcar #'%column-key (stack-mysql:result-column-names r))
                     :rows (stack-mysql:result-rows r)
                     :affected-rows (stack-mysql:result-affected-rows r)
                     :last-insert-id (stack-mysql:result-last-insert-id r)))))

(defun %format-row (row columns format)
  (ecase format
    (:plist (loop for k in columns for v across row collect k collect v))
    (:alist (loop for k in columns for v across row collect (cons k v)))
    (:values (coerce row 'list))))

(defmethod fetch ((result mysql-sql-result) &key (format :plist))
  (let ((row (pop (%rows result))))
    (and row (%format-row row (result-columns result) format))))

(defmethod fetch-all ((result mysql-sql-result) &key (format :plist))
  (let ((rows (%rows result)))
    (setf (%rows result) nil)
    (mapcar (lambda (r) (%format-row r (result-columns result) format)) rows)))

(defmethod close-result ((result mysql-sql-result))
  (setf (%rows result) nil)
  (values))

(defmethod begin-transaction ((connection mysql-sql-connection))
  (close-result (execute connection "START TRANSACTION"))
  (values))

(defun last-insert-id (connection)
  "LAST_INSERT_ID() of CONNECTION's session (the id of the first row of the
last multi-row INSERT, as MySQL defines it)."
  (let ((r (execute connection "SELECT LAST_INSERT_ID() AS id")))
    (getf (fetch r) :id)))

(defun use-mysql-backend ()
  "Register :mysql (and :mariadb). Does NOT replace *SQL-BACKEND*."
  (let ((backend (make-mysql-backend)))
    (register-sql-backend :mysql backend)
    (register-sql-backend :mariadb backend)
    backend))

(use-mysql-backend)
