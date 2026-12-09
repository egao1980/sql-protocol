(defsystem "sql-backend-postgres"
  :version "0.2.0"
  :description "sql-protocol backend — PostgreSQL via cl-dbi (dbd-postgres)"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ("sql-backend-dbi" "dbd-postgres")
  :serial t
  :pathname "src/backend-postgres"
  :components ((:file "package")
               (:file "backend")))
