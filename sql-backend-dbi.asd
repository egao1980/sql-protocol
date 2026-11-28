(defsystem "sql-backend-dbi"
  :version "0.1.0"
  :description "sql-protocol glue over cl-dbi (base for the sqlite3 / postgres backends)"
  :author "egao1980"
  :license "MIT"
  :depends-on ("sql-protocol" "dbi")
  :serial t
  :pathname "src/backend-dbi"
  :components ((:file "package")
               (:file "backend")))
