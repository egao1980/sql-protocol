(in-package #:sql-protocol/tests)

;;; sql-protocol #30: the dbi backends mark a connection unusable when the
;;; driver says the connection is gone. sql-query #27: a failed execute frees
;;; its statement, so SQLite can close the handle.

(defclass lost-dbi-connection (dbi:dbi-connection) ()
  (:documentation "A cl-dbi connection whose socket is closed."))

(defmethod dbi:prepare ((conn lost-dbi-connection) (sql string) &key)
  (error 'end-of-file :stream (make-string-input-stream "")))

(defun %lost-connection ()
  (make-instance 'sql-backend-dbi:dbi-sql-connection
                 :raw (make-instance 'lost-dbi-connection :database-name "x")
                 :driver :lost))

(deftest dbi-transport-error-marks-connection-unusable
  (let ((c (%lost-connection)))
    (ok (not (sql-protocol:connection-unusable-p c)))
    (ok (signals (sql-protocol:execute c "SELECT 1") 'end-of-file))
    (ok (sql-protocol:connection-unusable-p c) "a pool will drop it")))

(deftest dbi-connection-lost-p-cases
  (let ((c (%lost-connection)))
    (flet ((lost (condition) (sql-backend-dbi:dbi-connection-lost-p c condition)))
      (ok (lost (make-condition 'end-of-file :stream (make-string-input-stream ""))))
      (ok (lost (make-condition 'dbi:dbi-database-error :message "gone" :error-code "08006")))
      (ok (lost (make-condition 'dbi:dbi-database-error :message "bye" :error-code "57P01")))
      (ng (lost (make-condition 'dbi:dbi-programming-error :message "syntax" :error-code "42601")))
      (ng (lost (make-condition 'dbi:dbi-database-error :message "busy" :error-code :busy)))
      (ng (lost (make-condition 'simple-error :format-control "x"))))))

(deftest sqlite-query-error-keeps-connection-usable
  (sql-protocol:with-connection (c :driver :sqlite3 :database-name ":memory:")
    (ok (signals (sql-protocol:execute c "SELEC 1") 'sql-protocol:sql-programming-error))
    (ok (not (sql-protocol:connection-unusable-p c)))))

(deftest sqlite-failed-execute-then-disconnect-closes
  (let ((c (sql-protocol:connect :driver :sqlite3 :database-name ":memory:")))
    (sql-protocol:execute c "CREATE TABLE t (id INTEGER UNIQUE)")
    (sql-protocol:execute c "INSERT INTO t (id) VALUES (1)")
    (ok (signals (sql-protocol:execute c "INSERT INTO t (id) VALUES (?)" '(1))
                 'sql-protocol:sql-integrity-error))
    (ok (signals (sql-protocol:execute c "INSERT INTO t (id) VALUES (?, ?)" '(1 2))
                 'sql-protocol:sql-error))
    (ok (null (sql-protocol:disconnect c)) "disconnect closes the handle")))

(deftest sqlite-disconnect-error-is-mapped
  ;; cl-sqlite leaks the statement of a string with two statements, so the
  ;; handle cannot close: the error must still be a sql-protocol condition.
  (let ((c (sql-protocol:connect :driver :sqlite3 :database-name ":memory:")))
    (sql-protocol:execute c "CREATE TABLE t (id INTEGER)")
    (ok (signals (sql-protocol:execute c "SELECT 1; SELECT 2") 'sql-protocol:sql-error))
    (ok (signals (sql-protocol:disconnect c) 'sql-protocol:sql-busy-error))))

;;; sql-protocol #29: postgres connect options reach dbd-postgres.

(defclass capture-postgres-backend (sql-backend-postgres:postgres-backend)
  ((args :initform :none :accessor captured-args)))

(defmethod sql-backend-dbi:dbi-backend-open ((b capture-postgres-backend) driver dbi-args
                                             &key connection-class)
  (declare (ignore driver connection-class))
  (setf (captured-args b) dbi-args)
  :connected)

(defun %pg-args (&rest keys)
  (let ((b (make-instance 'capture-postgres-backend)))
    (apply #'sql-protocol:backend-connect b keys)
    (captured-args b)))

(deftest postgres-use-ssl-reaches-driver
  (ok (eq :yes (getf (%pg-args :host "db.example" :use-ssl :yes) :use-ssl)) "keyword")
  (ok (eq :full (getf (%pg-args :host "db.example" :options '(:use-ssl :full)) :use-ssl))
      "OPTIONS plist")
  (ok (eq :yes (getf (%pg-args :host "db.example" :use-ssl :yes :options '(:use-ssl :no))
                     :use-ssl))
      "keyword wins over OPTIONS")
  (let ((args (%pg-args :host "db.example" :database-name "d" :username "u" :password "p"
                        :port 5433 :application-name "app" :microsecond-precision t)))
    (ok (equal "app" (getf args :application-name)))
    (ok (eq t (getf args :microsecond-precision)))
    (ok (equal '("d" "db.example" 5433 "u" "p")
               (mapcar (lambda (k) (getf args k))
                       '(:database-name :host :port :username :password))))))

(deftest postgres-use-ssl-default
  (ok (eq :try (getf (%pg-args :host "db.example") :use-ssl)) "remote host: TLS when offered")
  (ok (eq :try (getf (%pg-args :host "10.0.0.5") :use-ssl)))
  (ok (eq :no (getf (%pg-args :host "localhost") :use-ssl)))
  (ok (eq :no (getf (%pg-args :host "127.0.0.1") :use-ssl)))
  (ok (eq :no (getf (%pg-args :host "/var/run/postgresql") :use-ssl)))
  (ok (eq :no (getf (%pg-args) :use-ssl)) "no host: localhost"))

(deftest postgres-unknown-keyword-signals
  (ok (signals (%pg-args :host "db.example" :use-tls :yes) 'sql-protocol:sql-connection-error))
  (ok (signals (%pg-args :host "db.example" :options '(:sslmode "require"))
               'sql-protocol:sql-connection-error))
  (let ((message (handler-case (%pg-args :password "S3cret" :bogus 1)
                   (sql-protocol:sql-error (e) (princ-to-string e)))))
    (ok (search "BOGUS" message))
    (ng (search "S3cret" message) "no password in the message")))

(deftest postgres-connect-through-connect
  ;; The registered backend refuses an unknown keyword before any network use.
  (ok (signals (sql-protocol:connect :driver :postgres :host "db.example" :bogus 1)
               'sql-protocol:sql-connection-error)))
