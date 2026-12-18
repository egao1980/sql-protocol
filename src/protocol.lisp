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
           :documentation "Driver keyword this connection was opened with.")
   (unusable-p :initform nil :accessor connection-unusable-p
               :documentation "True when the transaction state could not be cleared
   (failed ROLLBACK). Pools disconnect such a connection on release."))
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

(defun column-key (name)
  "Return the existing keyword for NAME, looked up in uppercase.
Otherwise keep the original string, including its case. Never intern a name."
  (or (find-symbol (string-upcase name) :keyword) name))

(defgeneric fetch (result &key)
  (:documentation "Fetch the next row, or NIL when exhausted. Plist keys follow COLUMN-KEY."))

(defgeneric fetch-all (result &key)
  (:documentation "Fetch remaining rows as a list of plists."))

(defgeneric close-result (result)
  (:documentation "Release RESULT's driver resources. Idempotent. Backends holding
   native memory free it here (and on exhaustion)."))

(defgeneric begin-transaction (connection)
  (:documentation "Start a transaction on CONNECTION."))

(defgeneric begin-transaction-in-mode (connection mode)
  (:documentation "Start a transaction on CONNECTION in MODE: :DEFERRED (plain
   BEGIN-TRANSACTION), :IMMEDIATE or :EXCLUSIVE (SQLite lock modes). A backend
   without MODE signals SQL-TRANSACTION-MODE-UNSUPPORTED."))

(defgeneric commit-transaction (connection)
  (:documentation "Commit the transaction open on CONNECTION."))

(defgeneric rollback-transaction (connection)
  (:documentation "Roll back the transaction open on CONNECTION."))

;;; ---------------------------------------------------------------------------
;;; Portable default methods (in terms of EXECUTE / FETCH)
;;; ---------------------------------------------------------------------------

(defmethod connection-driver ((connection sql-connection))
  (%connection-driver connection))

(defun %execute-and-close (connection sql)
  "Run SQL on CONNECTION and close its result."
  (close-result (execute connection sql))
  (values))

(defmethod ping ((connection sql-connection))
  (handler-case
      (let ((result (execute connection "SELECT 1")))
        (unwind-protect (and (fetch result) t)
          (close-result result)))
    (sql-error () nil)))

(defmethod close-result ((result sql-result))
  (values))

(defmethod begin-transaction ((connection sql-connection))
  (%execute-and-close connection "BEGIN"))

(defmethod begin-transaction-in-mode ((connection sql-connection) mode)
  "Default: :DEFERRED is BEGIN-TRANSACTION; other modes signal
   SQL-TRANSACTION-MODE-UNSUPPORTED (restart CONTINUE begins a deferred one)."
  (if (eq mode :deferred)
      (begin-transaction connection)
      (restart-case (error 'sql-transaction-mode-unsupported
                           :mode mode
                           :message (format nil "transaction mode ~s" mode))
        (continue ()
          :report "Begin a deferred transaction instead."
          (begin-transaction connection))))
  (values))

(defmethod commit-transaction ((connection sql-connection))
  (%execute-and-close connection "COMMIT"))

(defmethod rollback-transaction ((connection sql-connection))
  (%execute-and-close connection "ROLLBACK"))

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

(defun %rollback-or-mark-unusable (connection)
  "Roll back CONNECTION. A failing rollback is swallowed (the condition that
   unwound wins) and marks CONNECTION unusable."
  (handler-case (rollback-transaction connection)
    (error ()
      (setf (connection-unusable-p connection) t)))
  (values))

(defun call-with-transaction (connection thunk &key (mode :deferred))
  "Run THUNK inside a transaction on CONNECTION: BEGIN-TRANSACTION-IN-MODE, then
   COMMIT-TRANSACTION on normal return or ROLLBACK-TRANSACTION on non-local exit.
   A failing commit is followed by a rollback attempt and its condition
   propagates. A failing rollback does not replace the condition that unwound;
   it sets CONNECTION-UNUSABLE-P so a pool drops the connection."
  (let ((ok nil))
    (begin-transaction-in-mode connection mode)
    (unwind-protect
         (multiple-value-prog1
             (funcall thunk)
           (setf ok t))
      (if ok
          (let ((committed nil))
            (unwind-protect
                 (progn (commit-transaction connection)
                        (setf committed t))
              (unless committed
                (%rollback-or-mark-unusable connection))))
          (%rollback-or-mark-unusable connection)))))

(defmacro with-transaction ((connection &key (mode :deferred)) &body body)
  "BEGIN/COMMIT via the backend's transaction generics; ROLLBACK on non-local exit.
   MODE is :DEFERRED (default), :IMMEDIATE or :EXCLUSIVE (SQLite takes the
   write lock at BEGIN, so a read-then-write cannot lose it)."
  `(call-with-transaction ,connection (lambda () ,@body) :mode ,mode))
