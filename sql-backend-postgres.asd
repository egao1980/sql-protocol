(defsystem "sql-backend-postgres"
  :version "0.3.0"
  :description "sql-protocol backend — PostgreSQL via cl-dbi (dbd-postgres)"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ((:version "sql-backend-dbi" "0.2.0") "dbd-postgres"
               ;; TLS: cl-postgres opens it through cl+ssl, found at run time.
               "cl-stack-ssl")
  :serial t
  :pathname "src/backend-postgres"
  :components ((:file "package")
               (:file "backend")))
