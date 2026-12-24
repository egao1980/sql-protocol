(defsystem "sql-backend-mysql"
  :version "0.3.0"
  :description "sql-protocol backend — MySQL / MariaDB via mysql-protocol (pure Lisp, no libmysqlclient)"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ((:version "sql-protocol" "0.7.0") (:version "mysql-protocol" "0.1.0"))
  :serial t
  :pathname "src/backend-mysql"
  :components ((:file "package")
               (:file "backend"))
  :in-order-to ((test-op (test-op "sql-backend-mysql/tests"))))

(defsystem "sql-backend-mysql/tests"
  :depends-on ("sql-backend-mysql" (:version "rove" "0.15.1")
               (:version "rove-fixtures" "0.1.2"))
  :pathname "tests/mysql"
  :serial t
  :components ((:file "package")
               (:file "backend-test"))
  :perform (test-op (o c)
             (unless (symbol-call :rove :run c)
               (error "tests failed for ~A" (component-name c)))))
