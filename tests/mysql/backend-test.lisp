(in-package #:sql-backend-mysql/tests)

(deftest registered
  (ok (typep (gethash :mysql *sql-driver-backends*) 'mysql-backend))
  (ok (typep (gethash :mariadb *sql-driver-backends*) 'mysql-backend)))

(deftest-parametrize error-mapping
    ((code state expected)
     (1062 "23000" 'sql-integrity-error)
     (1146 "42S02" 'sql-programming-error)
     (1064 "42000" 'sql-programming-error)
     (1205 "HY000" 'sql-busy-error)
     (1213 "40001" 'sql-busy-error)
     (1040 "08004" 'sql-connection-error)
     (1690 "22003" 'sql-operational-error))
  (ok (eq expected
          (sql-backend-mysql::%server-error-class
           (make-condition 'stack-mysql:mysql-server-error :code code :sqlstate state
                                                           :message "x")))))

(deftest connect-refused-maps
  (ok (signals (connect :driver :mysql :host "127.0.0.1" :port 1
                        :options '(:connect-timeout 1))
               'sql-connection-error)))

(deftest live-roundtrip
  (with-live (c)
    ;; driver follows the server, so the SQL dialect matches it
    (ok (eq (if (stack-mysql:connection-mariadb-p (raw-connection c)) :mariadb :mysql)
            (connection-driver c)))
    (ok (ping c))
    (let ((result (execute c "SELECT 42 AS Mixed_Case_SQL_32, 1 AS id")))
      (ok (equal '("Mixed_Case_SQL_32" :id) (result-columns result)))
      (ok (equal '("Mixed_Case_SQL_32" 42 :id 1) (fetch result)))
      (ng (find-symbol "MIXED_CASE_SQL_32" :keyword)))
    (execute c "DROP TABLE IF EXISTS sbm")
    (execute c "CREATE TABLE sbm (id INT AUTO_INCREMENT PRIMARY KEY, name VARCHAR(20) UNIQUE,
                 amount DECIMAL(10,2), at DATETIME)")
    (let ((r (execute c "INSERT INTO sbm (name, amount) VALUES (?, ?)" '("ada" 12/5))))
      (ok (= 1 (result-affected-rows r)))
      (ok (= 1 (result-last-insert-id r))))
    (execute c "INSERT INTO sbm (name, amount) VALUES (?, ?)" '("grace" 1))
    (ok (= 2 (last-insert-id c)))
    (let ((rows (fetch-all (execute c "SELECT id, name, amount FROM sbm ORDER BY id"))))
      (ok (equal '((:id 1 :name "ada" :amount 12/5) (:id 2 :name "grace" :amount 1)) rows)))
    (ok (equal '(1 "ada")
               (fetch (execute c "SELECT id, name FROM sbm WHERE name = ?" '("ada"))
                      :format :values)))
    (ok (signals (execute c "INSERT INTO sbm (name) VALUES ('ada')") 'sql-integrity-error))
    (ok (signals (execute c "SELEKT 1") 'sql-programming-error))
    (ok (ping c) "server errors keep the connection")
    (execute c "DROP TABLE sbm")))

(deftest live-transactions
  (with-live (c)
    (execute c "DROP TABLE IF EXISTS sbt")
    (execute c "CREATE TABLE sbt (v INT) ENGINE=InnoDB")
    (ignore-errors
     (with-transaction (c)
       (execute c "INSERT INTO sbt VALUES (1)")
       (error "boom")))
    (ok (= 0 (getf (fetch (execute c "SELECT COUNT(*) AS n FROM sbt")) :n)))
    (with-transaction (c)
      (execute c "INSERT INTO sbt VALUES (2)"))
    (ok (= 1 (getf (fetch (execute c "SELECT COUNT(*) AS n FROM sbt")) :n)))
    (ok (signals (with-transaction (c :mode :immediate) nil)
                 'sql-transaction-mode-unsupported))
    (execute c "DROP TABLE sbt")))

(deftest live-pool
  (let ((probe (handler-case (apply #'connect :driver :mysql (connect-args))
                 (sql-connection-error () nil))))
    (if (null probe)
        (%no-server)
        (progn
          (disconnect probe)
          (let ((pool (apply #'make-pool (gethash :mysql *sql-driver-backends*)
                             :max 2 :timeout 2 (connect-args))))
            (unwind-protect
                 (let ((threads
                         (loop repeat 4
                               collect (bt2:make-thread
                                        (lambda ()
                                          (with-pool-connection (c pool)
                                            (getf (fetch (execute c "SELECT 1 AS one")) :one)))))))
                   (ok (equal '(1 1 1 1) (mapcar #'bt2:join-thread threads))))
              (shutdown-pool pool)))))))

(deftest mapped-error-keeps-cause
  (let* ((raw (make-condition 'stack-mysql:mysql-server-error :code 1062 :sqlstate "23000"
                                                              :message "dup"))
         (e (handler-case (sql-backend-mysql::%signal-mapped nil raw)
              (sql-integrity-error (e) e))))
    (ok (eq raw (sql-error-cause e)))))
