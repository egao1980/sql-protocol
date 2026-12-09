(defpackage #:sql-backend-mysql/tests
  (:use #:cl #:rove #:sql-protocol #:sql-backend-mysql))

(in-package #:sql-backend-mysql/tests)

(defun %env (name default)
  (let ((v (uiop:getenv name)))
    (if (and v (plusp (length v))) v default)))

(defun connect-args ()
  "MYSQL_TEST_HOST / _PORT / _USER / _PASSWORD / _DATABASE (default
127.0.0.1:3306, root, no password, cltest)."
  (list :host (%env "MYSQL_TEST_HOST" "127.0.0.1")
        :port (parse-integer (%env "MYSQL_TEST_PORT" "3306"))
        :username (%env "MYSQL_TEST_USER" "root")
        :password (%env "MYSQL_TEST_PASSWORD" "")
        :database-name (%env "MYSQL_TEST_DATABASE" "cltest")
        :options '(:connect-timeout 3)))

(defun %no-server ()
  (let ((text "no MySQL server (MYSQL_TEST_HOST / MYSQL_TEST_PORT)"))
    (if (uiop:getenv "MYSQL_TEST_REQUIRED") (fail text) (skip text))))

(defmacro with-live ((var) &body body)
  `(let ((,var (handler-case (apply #'connect :driver :mysql (connect-args))
                 (sql-connection-error () nil))))
     (if (null ,var)
         (%no-server)
         (unwind-protect (progn ,@body)
           (disconnect ,var)))))
