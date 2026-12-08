(defsystem "sql-backend-sqlite3"
  :version "0.2.1"
  :description "sql-protocol backend — SQLite3 via cl-dbi (dbd-sqlite3); default driver"
  :author "egao1980"
  :license "MIT"
  :depends-on ((:version "sql-protocol" "0.4.0") (:version "sql-backend-dbi" "0.1.1")
               "dbd-sqlite3" "sqlite")
  :serial t
  :pathname "src/backend-sqlite3"
  :components ((:file "package")
               (:file "backend")))
