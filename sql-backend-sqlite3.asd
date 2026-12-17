(defsystem "sql-backend-sqlite3"
  :version "0.2.4"
  :description "sql-protocol backend — SQLite3 via cl-dbi (dbd-sqlite3); default driver"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ((:version "sql-protocol" "0.6.0") (:version "sql-backend-dbi" "0.2.0")
               "dbd-sqlite3" (:version "sqlite" "0.2.1.1"))
  :serial t
  :pathname "src/backend-sqlite3"
  :components ((:file "package")
               (:file "backend")))
