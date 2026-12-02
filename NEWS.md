# chdb 0.1.0

* `chdb_query(format = "data.frame")` returns a data frame, converting each
  column to its R type through Arrow; `bigint = "integer64"` keeps Int64
  columns exact.

* First version: `chdb_query()` runs ClickHouse SQL and returns the result in
  any output format, `chdb_session()` keeps tables between queries, and
  `chdb_install()` downloads the chDB engine on first use.
