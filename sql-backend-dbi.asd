(defsystem "sql-backend-dbi"
  :version "0.3.0"
  :description "sql-protocol glue over cl-dbi (base for the sqlite3 / postgres backends)"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ((:version "sql-protocol" "0.7.0") "dbi")
  :serial t
  :pathname "src/backend-dbi"
  :components ((:file "package")
               (:file "backend")))
