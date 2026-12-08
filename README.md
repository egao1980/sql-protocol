# sql-protocol

CLOS SQL **connectivity** layer for [cl-stack](https://github.com/egao1980/cl-stack) — Engine / Connection / Pool / DB-API shaped.

Does **not** include SxQL or Mito (those are `sql-query` / `sql-orm`).

| System | Role |
|--------|------|
| `sql-protocol` (`stack-sql`) | connect / execute / fetch / txn / pool — driver-neutral, no cl-dbi |
| `sql-backend-dbi` | cl-dbi glue (`dbi-backend`, `dbi-connect`, error mapping) |
| `sql-backend-sqlite3` | default driver (auto `use-sqlite3-backend`) |
| `sql-backend-postgres` | second driver (`use-postgres-backend`; not auto-default) |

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

## Writing a backend

Subclass `sql-backend` / `sql-connection` / `sql-result` and implement `backend-connect`, `disconnect`, `execute`, `fetch`, `fetch-all`. Portable defaults (in terms of `execute`) cover `ping`, `begin-transaction` / `commit-transaction` / `rollback-transaction`, `close-result` (no-op) and `connection-driver` (the `:driver` initarg). Native backends override `close-result` to free foreign memory. cl-dbi drivers subclass `sql-backend-dbi:dbi-backend` and open with `dbi-connect`. The portable `ping` / transaction defaults close every result they create.

## Transactions and pools

- `(with-transaction (c :mode :immediate) …)`: `:deferred` (default), `:immediate`, `:exclusive`. SQLite takes the write lock at `BEGIN` for the last two. Backends specialize `begin-transaction-in-mode`; the default takes `:deferred` only and signals `sql-transaction-mode-unsupported` (restart `continue` = deferred).
- SQLite errors while a statement runs (UNIQUE, `BUSY` / `LOCKED`, `COMMIT` with no transaction) signal `sql-integrity-error`, `sql-busy-error` or another `sql-error` from `execute` and the transaction generics.
- `with-transaction`: a failed `COMMIT` is followed by a `ROLLBACK` attempt; the commit condition still reaches the caller.
- A failed `ROLLBACK` sets `connection-unusable-p`. `pool-release` then disconnects the connection instead of handing it to the next borrower.
- `make-pool :min n` closes the connections it already opened when a later one fails.
- A failed connect inside `pool-connect` frees its slot and wakes a waiting checkout. `shutdown-pool` wakes all waiters.

## Changes

- 0.4.0 — `with-transaction :mode`, `begin-transaction-in-mode`, `sql-busy-error` (#12). sql-backend-sqlite3 0.2.1: SQLite step / BEGIN / COMMIT errors mapped to sql-protocol conditions (#13). sql-backend-dbi 0.1.1: `dbi-connect :connection-class`.
- 0.3.0 — `connection-unusable-p`; failed commit rollback; pool warm-up cleanup; waiter wake-up on failed connect; portable defaults close results (#19–#22).

Postgres (optional):

```lisp
(asdf:load-system "sql-backend-postgres")
(stack-sql:connect :driver :postgres
                   :database-name "app"
                   :username "app"
                   :password "secret")
```

## Tests

```bash
# from this repo, with CL_SOURCE_REGISTRY including this tree + Quicklisp
ros -e '(asdf:test-system "sql-protocol")' -q

# optional live Postgres
SQL_POSTGRES=1 ros -e '(asdf:test-system "sql-protocol")' -q
```

## License

MIT — see [LICENSE](LICENSE).
