# chdb 0.1.0.9000

# chdb 0.1.0

* Sessions on different paths can be open at the same time, each with its own
  tables.

* On Linux without glibc, such as Alpine, `chdb_install()` and the first query
  stop with "chDB has no engine build for Linux (musl)" rather than download an
  engine that cannot load there.

* `chdb_install()` keeps one engine in the cache: installing a version removes
  the others, except one the session has loaded.

* `chdb_register()` makes a data frame a table of the session, which SQL reads
  by name without copying it, and `chdb_unregister()` drops it.

* Data frames go to and from the engine as plain column memory, through its
  Host Columns interface, rather than as Arrow data: the package no longer needs
  nanoarrow or vctrs, and types such as JSON come as their text.

* `chdb_query(format = "data.frame")` returns a data frame, converting each
  column to its R type through Arrow; `bigint = "integer64"` keeps Int64
  columns exact.

* First version: `chdb_query()` runs ClickHouse SQL and returns the result in
  any output format, `chdb_session()` keeps tables between queries, and
  `chdb_install()` downloads the chDB engine on first use.
