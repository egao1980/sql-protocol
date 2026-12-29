(in-package #:sql-protocol/tests)

;;; #13: errors raised while a SQLite statement steps reach the caller as
;;; sql-protocol conditions. #12: WITH-TRANSACTION :MODE.

(defun %temp-db ()
  (uiop:native-namestring
   (uiop:tmpize-pathname
    (merge-pathnames "sql-protocol-test.db" (uiop:temporary-directory)))))

(defmacro with-temp-db ((path) &body body)
  `(let ((,path (%temp-db)))
     (unwind-protect (progn ,@body)
       (dolist (suffix '("" "-journal" "-wal" "-shm"))
         (uiop:delete-file-if-exists (concatenate 'string ,path suffix))))))

(deftest sqlite-unique-violation-signals
  (sql-protocol:with-connection (c :driver :sqlite3 :database-name ":memory:")
    (sql-protocol:execute c "CREATE TABLE u (k TEXT UNIQUE)")
    (sql-protocol:execute c "INSERT INTO u (k) VALUES (?)" '("a"))
    (ok (signals (sql-protocol:execute c "INSERT INTO u (k) VALUES (?)" '("a"))
                 'sql-protocol:sql-integrity-error))
    (ok (signals (sql-protocol:execute c "INSERT INTO u (k) VALUES (NULL), (?)" '("a"))
                 'sql-protocol:sql-integrity-error))
    ;; The connection still works after the error.
    (sql-protocol:execute c "INSERT INTO u (k) VALUES (?)" '("b"))
    (ok (= 2 (length (sql-protocol:fetch-all
                      (sql-protocol:execute c "SELECT k FROM u")))))))

(deftest sqlite-commit-without-transaction-signals
  (sql-protocol:with-connection (c :driver :sqlite3 :database-name ":memory:")
    (ok (signals (sql-protocol:execute c "COMMIT") 'sql-protocol:sql-error))
    (ok (signals (sql-protocol:commit-transaction c) 'sql-protocol:sql-error))))

;;; #39. Capture the public FFI call's database argument without reaching
;;; into cl-sqlite's private slots. Only SBCL supports this TRACE syntax.
#+sbcl
(defvar *sqlite-test-db* nil)

#+sbcl
(defun sqlite-statement-count (db)
  (loop for stmt = (cffi:foreign-funcall "sqlite3_next_stmt"
                                         :pointer db :pointer (cffi:null-pointer) :pointer)
          then (cffi:foreign-funcall "sqlite3_next_stmt"
                                     :pointer db :pointer stmt :pointer)
        until (cffi:null-pointer-p stmt)
        count t))

#+sbcl
(deftest sqlite-transaction-statement-lifetime
  (sql-protocol:with-connection (c :driver :sqlite3 :database-name ":memory:")
    (let ((*sqlite-test-db* nil))
      (unwind-protect
           (progn
             (trace sqlite-ffi:sqlite3-prepare
                    :condition (progn (setf *sqlite-test-db* (sb-debug:arg 0)) nil))
             (sql-protocol:close-result
              (sql-protocol:execute c "CREATE TABLE t (v INTEGER)")))
        (untrace sqlite-ffi:sqlite3-prepare))
      (assert *sqlite-test-db*)
      (flet ((write-once (finish)
               (sql-protocol:begin-transaction-in-mode c :immediate)
               (sql-protocol:close-result
                (sql-protocol:execute c "INSERT INTO t VALUES (1)"))
               (funcall finish c)))
        (dolist (finish (list #'sql-protocol:commit-transaction
                              #'sql-protocol:rollback-transaction))
          ;; Warm the statement cache before comparing native counts.
          (write-once finish)
          (let ((before (sqlite-statement-count *sqlite-test-db*)))
            (dotimes (i 10) (write-once finish))
            (ok (= before (sqlite-statement-count *sqlite-test-db*)))))))))

(deftest sqlite-busy-signals
  (with-temp-db (path)
    (sql-protocol:with-connection (a :driver :sqlite3 :database-name path)
      (sql-protocol:with-connection (b :driver :sqlite3 :database-name path)
        (sql-protocol:execute a "CREATE TABLE t (x INTEGER)")
        (sql-protocol:with-transaction (a :mode :immediate)
          (sql-protocol:execute a "INSERT INTO t (x) VALUES (1)")
          (ok (signals (sql-protocol:execute b "BEGIN IMMEDIATE")
                       'sql-protocol:sql-busy-error))
          (ok (signals (sql-protocol:call-with-transaction b (lambda () :never)
                                                           :mode :immediate)
                       'sql-protocol:sql-busy-error))
          (ok (signals (sql-protocol:execute b "INSERT INTO t (x) VALUES (2)")
                       'sql-protocol:sql-busy-error)))
        (ok (= 1 (length (sql-protocol:fetch-all
                          (sql-protocol:execute b "SELECT x FROM t")))))))))

(deftest with-transaction-modes
  (sql-protocol:with-connection (c :driver :sqlite3 :database-name ":memory:")
    (sql-protocol:execute c "CREATE TABLE t (x INTEGER)")
    (dolist (mode '(:deferred :immediate :exclusive))
      (sql-protocol:with-transaction (c :mode mode)
        (sql-protocol:execute c "INSERT INTO t (x) VALUES (1)")))
    (ok (= 3 (length (sql-protocol:fetch-all
                      (sql-protocol:execute c "SELECT x FROM t")))))
    (ok (signals (sql-protocol:with-transaction (c :mode :bogus) nil)))))

(defclass %plain-connection (sql-protocol:sql-connection)
  ((log :initform '() :accessor %log)))

(defmethod sql-protocol:execute ((c %plain-connection) sql &optional params)
  (declare (ignore params))
  (push sql (%log c))
  (make-instance 'sql-protocol:sql-result))

(deftest default-transaction-mode-unsupported
  (let ((c (make-instance '%plain-connection)))
    (sql-protocol:with-transaction (c) nil)
    (ok (equal '("COMMIT" "BEGIN") (%log c)))
    (ok (signals (sql-protocol:with-transaction (c :mode :immediate) nil)
                 'sql-protocol:sql-transaction-mode-unsupported))
    (setf (%log c) '())
    (handler-bind ((sql-protocol:sql-transaction-mode-unsupported
                     (lambda (e) (declare (ignore e)) (continue))))
      (sql-protocol:with-transaction (c :mode :immediate) nil))
    (ok (equal '("COMMIT" "BEGIN") (%log c)))))

(deftest sqlite-error-keeps-driver-cause
  "sql-protocol#27: the mapped error carries the driver condition."
  (sql-protocol:with-connection (c :driver :sqlite3 :database-name ":memory:")
    (sql-protocol:execute c "CREATE TABLE u (k TEXT UNIQUE)")
    (sql-protocol:execute c "INSERT INTO u (k) VALUES ('a')")
    (let ((e (handler-case (sql-protocol:execute c "INSERT INTO u (k) VALUES ('a')")
               (sql-protocol:sql-integrity-error (e) e))))
      (ok (typep (sql-protocol:sql-error-cause e) 'condition))
      (ok (not (typep (sql-protocol:sql-error-cause e) 'sql-protocol:sql-error))))
    (ok (null (sql-protocol:sql-error-cause
               (make-condition 'sql-protocol:sql-error :message "x"))))))
