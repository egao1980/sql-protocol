# sql-protocol

CLOS SQL **connectivity** layer for [cl-stack](https://github.com/egao1980/cl-stack) — Engine / Connection / Pool / DB-API shaped.

Does **not** include SxQL or Mito (those are `sql-query` / `sql-orm`).

| System | Role |
|--------|------|
| `sql-protocol` (`stack-sql`) | connect / execute / fetch / txn / pool — driver-neutral, no cl-dbi |
| `sql-backend-dbi` | cl-dbi glue (`dbi-backend`, `dbi-connect`, error mapping) |
| `sql-backend-sqlite3` | default driver (auto `use-sqlite3-backend`) |
| `sql-backend-postgres` | second driver (`use-postgres-backend`; not auto-default) |
| `sql-backend-mysql` | MySQL / MariaDB over [mysql-protocol](https://github.com/egao1980/mysql-protocol) (pure Lisp; `:driver :mysql`) |

## Quick use

```lisp
(asdf:load-system "sql-backend-sqlite3")

(stack-sql:with-connection (c :driver :sqlite3 :database-name ":memory:")
  (stack-sql:execute c "CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT)")
  (stack-sql:execute c "INSERT INTO t (name) VALUES (?)" '("ada"))
  (stack-sql:fetch-all (stack-sql:execute c "SELECT * FROM t")))

(stack-sql:with-transaction (c)
  (stack-sql:execute c "INSERT INTO t (name) VALUES (?)" '("grace")))

(let ((pool (stack-sql:make-pool stack-sql:*sql-backend*
                                 :database-name ":memory:"
                                 :max 4)))
  (stack-sql:with-pool-connection (c pool)
    (stack-sql:ping c)))
```

## Column keys

DBI and MySQL plist rows reuse an existing keyword for the uppercase name. Otherwise the key is the original string. This keeps generated aliases out of the keyword package. MySQL also uses these keys in alists and `result-columns`.

For example, `SELECT 7 AS id, 25 AS Qty_batch_42` can return `(:id 7 "Qty_batch_42" 25)`. Use `(getf row :id)` for known keywords. For a dynamic name, resolve it with `column-key` and compare with `equal`, since `getf` compares keys by identity.

## Writing a backend

Subclass `sql-backend` / `sql-connection` / `sql-result` and implement `backend-connect`, `disconnect`, `execute`, `fetch`, `fetch-all`. Portable defaults (in terms of `execute`) cover `ping`, `begin-transaction` / `commit-transaction` / `rollback-transaction`, `close-result` (no-op) and `connection-driver` (the `:driver` initarg). Native backends override `close-result` to free foreign memory. cl-dbi drivers subclass `sql-backend-dbi:dbi-backend` and open with `dbi-connect`. The portable `ping` / transaction defaults close every result they create.

## Transactions and pools

- `(with-transaction (c :mode :immediate) …)`: `:deferred` (default), `:immediate`, `:exclusive`. SQLite takes the write lock at `BEGIN` for the last two. Backends specialize `begin-transaction-in-mode`; the default takes `:deferred` only and signals `sql-transaction-mode-unsupported` (restart `continue` = deferred).
- SQLite errors while a statement runs (UNIQUE, `BUSY` / `LOCKED`, `COMMIT` with no transaction) signal `sql-integrity-error`, `sql-busy-error` or another `sql-error` from `execute` and the transaction generics.
- `with-transaction`: a failed `COMMIT` is followed by a `ROLLBACK` attempt; the commit condition still reaches the caller.
- A failed `ROLLBACK` sets `connection-unusable-p`. `pool-release` then disconnects the connection instead of handing it to the next borrower.
- `make-pool :min n` closes the connections it already opened when a later one fails.
- A failed connect inside `pool-connect` frees its slot and wakes a waiting checkout. `shutdown-pool` wakes all waiters.
- `make-pool :validate-after s` (default 5): a free connection idle for `s` seconds or more is pinged on checkout and replaced when the ping fails (after a server restart, an idle timeout). `nil` never pings, `0` pings every checkout. Readers: `pool-min`, `pool-max`, `pool-timeout`, `pool-validate-after`, `pool-size`.
- The dbi backends mark a connection unusable when the driver reports it gone (`stream-error`, SQLSTATE class 08, 57P01–57P03; for PostgreSQL also a socket error), so `pool-release` drops it. Drivers extend `sql-backend-dbi:dbi-connection-lost-p`.

## Changes

- sql-backend-sqlite3 0.2.4 — depends on `sqlite` 0.2.1.1 (egao1980/cl-sqlite fork): SQL with two statements no longer leaves a statement open, so `disconnect` succeeds after it (#34).

- 0.6.0 — pool checks idle connections on checkout (`:validate-after`) and drops connections the driver reports gone; pool readers exported (#30). sql-backend-dbi 0.2.0: `dbi-connection-lost-p`, `with-connection-health`, `dbi-backend-open`; a failed execute frees its prepared query. sql-backend-postgres 0.3.0: `:use-ssl` and the other dbd-postgres options pass through, `:try` by default off this machine, unknown keywords signal; depends on cl-stack-ssl (#29). sql-backend-sqlite3 0.2.3: `disconnect` errors map to sql-protocol conditions.

- sql-backend-mysql 0.1.0 — MySQL / MariaDB backend over mysql-protocol (cl-stack#284).

- 0.4.0 — `with-transaction :mode`, `begin-transaction-in-mode`, `sql-busy-error` (#12). sql-backend-sqlite3 0.2.1: SQLite step / BEGIN / COMMIT errors mapped to sql-protocol conditions (#13). sql-backend-dbi 0.1.1: `dbi-connect :connection-class`.
- 0.3.0 — `connection-unusable-p`; failed commit rollback; pool warm-up cleanup; waiter wake-up on failed connect; portable defaults close results (#19–#22).

Postgres (optional):

```lisp
(asdf:load-system "sql-backend-postgres")
(stack-sql:connect :driver :postgres
                   :database-name "app"
                   :username "app"
                   :password "secret"
                   :host "db.example"
                   :use-ssl :full)   ; or :options '(:use-ssl :full)
```

- `:use-ssl` is `:no`, `:try`, `:require`, `:yes` or `:full` (cl-postgres). Default: `:try` (TLS when the server offers it, certificate not checked) for a remote host, `:no` for localhost, 127.x, `::1` or a socket directory. `:full` checks the certificate and the host name: use it for anything off the machine.
- Other driver options, as keywords or in `:options`: `:application-name`, `:microsecond-precision`, `:service`, `:use-binary`. Any other keyword signals `sql-connection-error`.

MySQL / MariaDB (optional; no native client library):

```lisp
(asdf:load-system "sql-backend-mysql")
(stack-sql:with-connection (c :driver :mysql :host "127.0.0.1" :database-name "app"
                              :username "app" :password "secret"
                              :options '(:tls :preferred :time-zone "+00:00"))
  (stack-sql:execute c "INSERT INTO t (name) VALUES (?)" '("ada"))
  (sql-backend-mysql:last-insert-id c))
```

- Values: DECIMAL → rational, DATETIME → `stack-datetime` moment, TIMESTAMP → UTC zoned-moment, BLOB → octets, JSON → string, BIT / unsigned BIGINT → integer (table in the mysql-protocol README).
- No `RETURNING` on MySQL: read `last-insert-id` or `result-last-insert-id` of the INSERT's result.
- Errors: SQLSTATE 23 → `sql-integrity-error`, 42 → `sql-programming-error`, lock wait / deadlock → `sql-busy-error`. A dropped socket marks the connection unusable, so a pool discards it.
- `with-transaction :mode` takes `:deferred` only.

## Tests

```bash
# from this repo, with CL_SOURCE_REGISTRY including this tree + Quicklisp
ros -e '(asdf:test-system "sql-protocol")' -q

# optional live Postgres
SQL_POSTGRES=1 ros -e '(asdf:test-system "sql-protocol")' -q

# MySQL / MariaDB backend (live tests skip without a server)
MYSQL_TEST_PORT=3306 MYSQL_TEST_PASSWORD=… cl-repo test sql-backend-mysql
```

## License

MIT — see [LICENSE](LICENSE).
