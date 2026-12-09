(in-package #:sql-protocol)

(define-condition sql-error (error)
  ((message :initarg :message :reader sql-error-message :initform nil)
   (cause :initarg :cause :reader sql-error-cause :initform nil
          :documentation "The driver condition this error translates, or NIL."))
  (:report (lambda (c s)
             (format s "SQL error~@[: ~a~]" (sql-error-message c)))))

(define-condition sql-connection-error (sql-error) ())
(define-condition sql-programming-error (sql-error) ())
(define-condition sql-integrity-error (sql-error) ())
(define-condition sql-operational-error (sql-error) ())
(define-condition sql-pool-timeout (sql-error) ())

(define-condition sql-busy-error (sql-operational-error) ()
  (:documentation "The database is locked by another connection (SQLite BUSY /
   LOCKED, after any busy timeout)."))

(define-condition sql-transaction-mode-unsupported (sql-error)
  ((mode :initarg :mode :reader sql-transaction-mode))
  (:report (lambda (c s)
             (format s "transaction mode ~s is not supported by this backend"
                     (sql-transaction-mode c)))))
