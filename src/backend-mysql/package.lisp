(defpackage #:sql-backend-mysql
  (:use #:cl #:sql-protocol)
  (:export #:mysql-backend
           #:mysql-sql-connection
           #:mysql-sql-result
           #:make-mysql-backend
           #:use-mysql-backend
           #:result-affected-rows
           #:result-last-insert-id
           #:result-columns
           #:last-insert-id))

(in-package #:sql-backend-mysql)
