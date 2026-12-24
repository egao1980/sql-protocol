(defsystem "sql-protocol"
  :version "0.7.0"
  :description "CLOS SQL connectivity protocol for cl-stack (Engine/Pool/DB-API; no query DSL)"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ("uiop" "bordeaux-threads")
  :properties
  (:cl-repo
   (:ci (:with ("sql-backend-dbi" "sql-backend-sqlite3" "cl-postgres")
         :load-before-test ("sql-backend-sqlite3"))))
  :serial t
  :pathname "src"
  :components ((:file "package")
               (:file "conditions")
               (:file "protocol")
               (:file "pool"))
  :in-order-to ((test-op (test-op "sql-protocol/tests"))))

(defsystem "sql-protocol/tests"
  :depends-on ("sql-protocol" "sql-backend-sqlite3" "sql-backend-postgres"
               (:version "rove" "0.15.1") (:version "rove-fixtures" "0.1.2"))
  :pathname "tests"
  :serial t
  :components ((:file "package")
               (:file "sql-test")
               (:file "protocol-test")
               (:file "lifecycle-test")
               (:file "sqlite-errors-test")
               (:file "pool-health-test")
               (:file "dbi-backend-test"))
  :perform (test-op (o c)
             (unless (symbol-call :rove :run c)
               (error "tests failed for ~A" (component-name c)))))
