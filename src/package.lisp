(defpackage #:sql-protocol
  (:use #:cl)
  (:nicknames #:stack-sql)
  (:export #:sql-error
           #:sql-connection-error
           #:sql-programming-error
           #:sql-integrity-error
           #:sql-operational-error
           #:sql-pool-timeout
           #:sql-busy-error
           #:sql-transaction-mode-unsupported
           #:sql-transaction-mode
           #:sql-error-message
           #:sql-error-cause

           #:sql-backend
           #:sql-connection
           #:raw-connection
           #:connection-unusable-p
           #:sql-pool
           #:sql-result
           #:raw-query
           #:column-key

           #:*sql-backend*
           #:*sql-connection*
           #:*sql-driver-backends*

           #:backend-connect
           #:disconnect
           #:ping
           #:execute
           #:fetch
           #:fetch-all
           #:close-result
           #:connection-driver

           #:begin-transaction
           #:begin-transaction-in-mode
           #:commit-transaction
           #:rollback-transaction
           #:call-with-transaction

           #:make-pool
           #:pool-connect
           #:pool-release
           #:shutdown-pool

           #:register-sql-backend
           #:connect
           #:with-connection
           #:with-transaction
           #:with-pool-connection
           #:pool-backend
           #:pool-min
           #:pool-max
           #:pool-timeout
           #:pool-validate-after
           #:pool-size))

(in-package #:sql-protocol)
