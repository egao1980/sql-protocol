(in-package #:sql-protocol)

;;; Driver-neutral protocol. No cl-dbi here: cl-dbi glue is the
;;; sql-backend-dbi system (sqlite3 / postgres build on it); native backends
;;; (duckdb, …) specialize these generics directly.

;;; ---------------------------------------------------------------------------
;;; Classes / specials
;;; ---------------------------------------------------------------------------

(defclass sql-backend () ()
  (:documentation "Base class for sql-protocol driver backends."))

(defclass sql-connection ()
  ((raw :initarg :raw :initform nil :reader raw-connection
        :documentation "Underlying driver handle (cl-dbi connection, foreign pointer, …).")
   (driver :initarg :driver :initform nil :reader %connection-driver
           :documentation "Driver keyword this connection was opened with."))
  (:documentation "Stack SQL connection. Backends subclass it."))

(defclass sql-result ()
  ((raw-query :initarg :raw-query :initform nil :reader raw-query
              :documentation "Underlying driver result / cursor."))
  (:documentation "Result cursor. Backends subclass it."))

(defvar *sql-backend* nil
  "Default sql-backend instance (set by backends via use-*-backend).")

(defvar *sql-connection* nil
  "Dynamically bound current sql-connection.")

(defvar *sql-driver-backends* (make-hash-table :test #'eq)
  "Map of driver keyword (:sqlite3, :postgres, …) → sql-backend instance.")

(defun register-sql-backend (driver backend)
  "Register BACKEND for DRIVER keyword used by CONNECT. Returns BACKEND."
  (check-type driver keyword)
  (check-type backend sql-backend)
  (setf (gethash driver *sql-driver-backends*) backend))

;;; ---------------------------------------------------------------------------
;;; Generics
;;; ---------------------------------------------------------------------------

(defgeneric backend-connect (backend &key database-name host port username password options
                                     &allow-other-keys)
  (:documentation "Open a sql-connection via BACKEND."))

(defgeneric disconnect (connection)
  (:documentation "Close CONNECTION."))

(defgeneric ping (connection)
  (:documentation "Return true when CONNECTION is alive."))

(defgeneric connection-driver (connection)
  (:documentation "Driver keyword of CONNECTION (:sqlite3, :postgres, :duckdb, …) or NIL.
   Dialect selection (sql-query) dispatches on it."))

(defgeneric execute (connection sql &optional params)
  (:documentation "Execute SQL string with optional PARAMS list. Returns sql-result.
   Query AST objects belong to sql-query, not this layer."))

(defgeneric fetch (result &key)
  (:documentation "Fetch next row as plist, or NIL when exhausted."))

(defgeneric fetch-all (result &key)
  (:documentation "Fetch remaining rows as a list of plists."))

(defgeneric close-result (result)
  (:documentation "Release RESULT's driver resources. Idempotent. Backends holding
   native memory free it here (and on exhaustion)."))

(defgeneric begin-transaction (connection)
  (:documentation "Start a transaction on CONNECTION."))

(defgeneric commit-transaction (connection)
  (:documentation "Commit the transaction open on CONNECTION."))

(defgeneric rollback-transaction (connection)
  (:documentation "Roll back the transaction open on CONNECTION."))

;;; ---------------------------------------------------------------------------
;;; Portable default methods (in terms of EXECUTE / FETCH)
;;; ---------------------------------------------------------------------------

(defmethod connection-driver ((connection sql-connection))
  (%connection-driver connection))

(defmethod ping ((connection sql-connection))
  (handler-case (and (fetch (execute connection "SELECT 1")) t)
    (sql-error () nil)))

(defmethod close-result ((result sql-result))
  (values))

(defmethod begin-transaction ((connection sql-connection))
  (execute connection "BEGIN")
  (values))

(defmethod commit-transaction ((connection sql-connection))
  (execute connection "COMMIT")
  (values))

(defmethod rollback-transaction ((connection sql-connection))
  (execute connection "ROLLBACK")
  (values))

;;; ---------------------------------------------------------------------------
;;; DX: connect / with-connection / with-transaction
;;; ---------------------------------------------------------------------------

(defun connect (&rest keys &key (driver :sqlite3) &allow-other-keys)
  "Connect using DRIVER (:sqlite3, :postgres, …) and backend kwargs.
   Requires the matching sql-backend-* system to be loaded (and registered)."
  (let* ((keys (copy-list keys))
         (backend (or (gethash driver *sql-driver-backends*)
                      (and *sql-backend*
                           (eq driver :sqlite3)
                           *sql-backend*)
                      (error 'sql-connection-error
                             :message
                             (format nil
                                     "no backend registered for driver ~s — load sql-backend-~(~a~)"
                                     driver driver)))))
    (remf keys :driver)
    (apply #'backend-connect backend keys)))

(defmacro with-connection ((var &rest keys) &body body)
  "Connect, bind VAR (and *SQL-CONNECTION*), disconnect on unwind."
  (let ((conn (gensym "CONN")))
    `(let* ((,conn (connect ,@keys))
            (,var ,conn)
            (*sql-connection* ,conn))
       (unwind-protect
            (progn ,@body)
         (ignore-errors (disconnect ,conn))))))

(defun call-with-transaction (connection thunk)
  "Run THUNK inside a transaction on CONNECTION: BEGIN-TRANSACTION, then
   COMMIT-TRANSACTION on normal return or ROLLBACK-TRANSACTION on non-local exit.
   A failing rollback (SQL-ERROR) does not replace the condition that unwound."
  (let ((ok nil))
    (begin-transaction connection)
    (unwind-protect
         (multiple-value-prog1
             (funcall thunk)
           (setf ok t))
      (if ok
          (commit-transaction connection)
          (handler-case (rollback-transaction connection)
            (sql-error () nil))))))

(defmacro with-transaction ((connection) &body body)
  "BEGIN/COMMIT via the backend's transaction generics; ROLLBACK on non-local exit."
  `(call-with-transaction ,connection (lambda () ,@body)))
