(in-package #:sql-backend-postgres)

(defclass postgres-backend (dbi-backend) ()
  (:documentation "PostgreSQL backend via cl-dbi dbd-postgres."))

(defclass postgres-sql-connection (dbi-sql-connection) ()
  (:documentation "A dbd-postgres connection."))

(defun make-postgres-backend ()
  (make-instance 'postgres-backend))

(defparameter *postgres-options*
  '(:use-ssl :application-name :microsecond-precision :service :use-binary)
  "Driver options BACKEND-CONNECT passes to dbd-postgres, as keywords or in OPTIONS.")

(defparameter *connect-keys*
  '(:database-name :host :port :username :password :options))

(defun %loopback-host-p (host)
  "HOST names this machine: NIL, localhost, 127.x.x.x, ::1 or a Unix socket directory."
  (or (null host)
      (and (stringp host)
           (or (string-equal host "localhost")
               (string= host "::1")
               (and (> (length host) 4) (string= "127." host :end2 4))
               (and (plusp (length host)) (char= #\/ (char host 0)))))))

(defun %refuse-unknown-keys (plist allowed where)
  (loop for (key nil) on plist by #'cddr
        unless (member key allowed)
          do (error 'sql-connection-error
                    :message (format nil "postgres: unknown ~a ~s (known: ~{~s~^ ~})"
                                     where key allowed))))

(defmethod backend-connect ((backend postgres-backend) &rest keys
                            &key database-name host port username password options
                            &allow-other-keys)
  "Open a PostgreSQL connection through dbd-postgres. Driver options are
   :USE-SSL, :APPLICATION-NAME, :MICROSECOND-PRECISION, :SERVICE and
   :USE-BINARY, given as keywords or in the OPTIONS plist (a keyword wins).
   :USE-SSL is :NO, :TRY, :REQUIRE, :YES or :FULL (cl-postgres); the default
   is :TRY for a host other than this machine (TLS when the server offers it)
   and :NO for localhost or a socket directory. :FULL verifies the certificate
   and the host name. Any other keyword signals SQL-CONNECTION-ERROR."
  (%refuse-unknown-keys keys (append *connect-keys* *postgres-options*) "connect keyword")
  (%refuse-unknown-keys options *postgres-options* "option")
  (let ((driver-options '()))
    (dolist (key *postgres-options*)
      (let ((value (getf keys key (getf options key '%none))))
        (unless (eq value '%none)
          (setf driver-options (list* key value driver-options)))))
    (unless (getf driver-options :use-ssl)
      (setf driver-options
            (list* :use-ssl (if (%loopback-host-p host) :no :try) driver-options)))
    (dbi-backend-open backend :postgres
                      (append
                       (when database-name (list :database-name database-name))
                       (when host (list :host host))
                       (when port (list :port port))
                       (when username (list :username username))
                       (when password (list :password password))
                       driver-options)
                      :connection-class 'postgres-sql-connection)))

(defmethod dbi-connection-lost-p ((connection postgres-sql-connection) condition)
  ;; cl-postgres wraps socket errors in DATABASE-SOCKET-ERROR, which has no
  ;; SQLSTATE; every error the server sends has one.
  (or (call-next-method)
      (and (typep condition 'dbi:dbi-database-error)
           (null (ignore-errors (dbi:database-error-code condition))))))

(defmethod ping ((connection postgres-sql-connection))
  "A SELECT 1 round trip: only a reply shows that the server is still there."
  (handler-case
      (let ((result (execute connection "SELECT 1")))
        (unwind-protect (and (fetch result) t)
          (close-result result)))
    (error () nil)))

(defun use-postgres-backend ()
  "Register :postgres backend. Does NOT replace *SQL-BACKEND* (sqlite3 stays default)."
  (let ((backend (make-postgres-backend)))
    (register-sql-backend :postgres backend)
    backend))

;; Register on load so CONNECT :driver :postgres works without an extra call,
;; but leave *SQL-BACKEND* alone (do not auto-bind as default).
(register-sql-backend :postgres (make-postgres-backend))
