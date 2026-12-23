# chdb 0.1.0.9000

* The package works on Windows (x86_64): Windows 10 1607, Windows Server 2016
  or later, on a CPU with AVX2.

* The engine is now chdb-core 26.12.1-rc.1.

# chdb 0.1.0

First release, on the chDB engine of chdb-core 26.12.0.

* `chdb_query()` runs ClickHouse SQL inside the R process and returns the
  result in any ClickHouse output format. With `format = "data.frame"`, each
  column becomes an R vector of the matching type: Int64 as double, or exact
  with `bigint = "integer64"`; DateTime as `POSIXct` in its time zone; Enum as
  a factor; arrays as list columns; types without an R counterpart, such as
  JSON, as their text.

* `chdb_session()` opens a session whose tables and settings persist between
  queries, in a temporary directory or on a path. Sessions on different paths
  can be open at the same time, each with its own tables.

* `chdb_register()` makes a data frame a table of the session, which SQL reads
  by name without copying it, and `chdb_unregister()` drops it.

* `chdb_install()` downloads the engine on first use, checks it against the
  release's SHA-256 checksums, and keeps one version in the user cache
  directory. `CHDB_LIB_PATH` points the package at an engine of your own.

* The engine is built for Linux with glibc (x86_64, aarch64) and macOS (x86_64,
  arm64). Elsewhere, such as on Alpine, `chdb_install()` stops with an error
  that names the platform.
