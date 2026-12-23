# chdb-r

R bindings for [chDB](https://github.com/chdb-io/chdb), an in-process SQL OLAP engine powered by ClickHouse.
ClickHouse SQL runs inside the R process, so there is no server to start. Queries can read files,
object storage and other databases in place.

## Install

```r
install.packages("chdb", repos = c("https://chdb-io.r-universe.dev", "https://cloud.r-project.org"))
```

[R-universe](https://chdb-io.r-universe.dev) builds the package from this repository. On macOS and
Windows this installs a binary; on Linux it compiles the package's small C library, which needs a C
compiler. Or build it from GitHub, which needs
[Rtools](https://cran.r-project.org/bin/windows/Rtools/) on Windows:

```r
# install.packages("remotes")
remotes::install_github("chdb-io/chdb-r")
```

The package works on Linux with glibc (x86_64, aarch64), macOS (x86_64, arm64) and Windows (x86_64:
Windows 10 1607, Windows Server 2016 or later, on a CPU with AVX2).

The chDB engine is a separate library of 300 to 480 MB depending on the platform (a 100 to 170 MB
download). On first use, `chdb` offers to download it into the user cache directory
(`tools::R_user_dir("chdb", "cache")`). To download it up front:

```r
chdb::chdb_install()
```

To use an engine you built or downloaded yourself, set `CHDB_LIB_PATH` to `libchdb.so`
(`libchdb.dll` on Windows), or to the directory that contains it, before the first query. Set
`CHDB_INSTALL=1` to download without asking, for example in scripts and CI.

## Use

```r
library(chdb)

chdb_query("SELECT version()", "TSV")
#> [1] "26.11.1.1\n"

cat(chdb_query("SELECT number, number * 2 AS doubled FROM numbers(3)", "PrettyCompact"))

# Data frames, with R column types.
df <- chdb_query("SELECT number, toString(number) AS s, now() AS t FROM numbers(3)", "data.frame")

# Any ClickHouse output format: binary ones come back as raw vectors.
parquet <- chdb_query("SELECT * FROM numbers(10)", "Parquet")

# Query files in place.
chdb_query("SELECT count() FROM file('data.parquet')")
```

In SQL a backslash starts an escape sequence, so write Windows paths with slashes:
`file('C:/data/data.parquet')`.

`chdb_query()` without a session uses a default in-memory database. A session keeps its tables
between queries. With a path, they are stored there and are there again the next time a
session opens the same path:

```r
session <- chdb_session("my_db")
chdb_query("CREATE TABLE IF NOT EXISTS t (id UInt32, name String) ENGINE = MergeTree ORDER BY id",
           session = session)
chdb_query("INSERT INTO t VALUES (1, 'a'), (2, 'b')", session = session)
chdb_query("SELECT * FROM t", "CSVWithNames", session = session)
chdb_close(session)
```

`chdb_session()` without a path uses a temporary directory that `chdb_close()` deletes.

Sessions on different paths can be open at the same time, each with its own tables, and sessions
on the same path share them. A path can be used by one process at a time. Closing the last session
(`chdb_close()` with no arguments closes the default one) stops the engine. It starts again with
the next session, but opening and closing sessions repeatedly is slow, and on macOS it can crash
the process, so keep one open while you work.

A failed query signals an error of class `chdb_error`.

## Data frames

With `format = "data.frame"`, the engine keeps the result as ClickHouse columns, without
serializing it, and each column is copied into an R vector. Integers up to 32 bits become integers.
Int64, UInt32, UInt64, floats and decimals become doubles. Int64 columns can be `bit64::integer64`
instead, with `bigint = "integer64"`. Strings, FixedString and UUID become character. Date becomes
`Date`, DateTime becomes `POSIXct` in the column's time zone, and Enum becomes a factor. Arrays
become list columns, tuples become data frame columns, and `NULL` becomes `NA`. Types such as JSON
come as their text. `?chdb_query` lists every type.

## Query data frames

`chdb_register()` makes a data frame a table of the session, which SQL reads by name, and
`chdb_unregister()` drops it:

```r
chdb_register("cars", mtcars)
chdb_query("SELECT cyl, avg(mpg) AS mpg FROM cars GROUP BY cyl ORDER BY cyl", "data.frame")
chdb_unregister("cars")
```

Nothing is copied into chDB: queries read the columns where R keeps them, on several threads, as
often as needed. Factors become `LowCardinality(String)`, Date `Date32`, POSIXct `DateTime64(6)` in
its time zone, and `NA` `NULL`. The table belongs to its session: other sessions do not see it, and
closing the session drops it.

Both need chDB 26.11.2-rc.5 or later, the first engine with its Host Columns interface.

## Development

```sh
R CMD INSTALL .
CHDB_LIB_PATH=/path/to/libchdb.so Rscript -e 'testthat::test_local()'
```

Without an engine, the tests that need one are skipped.

## License

Apache License 2.0
