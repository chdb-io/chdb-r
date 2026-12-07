# chdb-r

R bindings for [chDB](https://github.com/chdb-io/chdb), an in-process SQL OLAP engine powered by ClickHouse.
ClickHouse SQL runs inside the R process, so there is no server to start. Queries can read files,
object storage and other databases in place.

## Install

```r
# install.packages("remotes")
remotes::install_github("chdb-io/chdb-r")
```

The package works on Linux (x86_64, aarch64) and macOS (x86_64, arm64).

The chDB engine is a separate library of about 560 MB (a 185 MB download). On first use, `chdb`
offers to download it into the user cache directory (`tools::R_user_dir("chdb", "cache")`). To
download it up front:

```r
chdb::chdb_install()
```

To use an engine you built or downloaded yourself, set `CHDB_LIB_PATH` to `libchdb.so`, or to the
directory that contains it, before the first query. Set `CHDB_INSTALL=1` to download without
asking, for example in scripts and CI.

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

chDB keeps one data path per process. Several sessions may share it, but a session on another
path opens only after every session on the current one is closed, including the default session
(`chdb_close()` with no arguments closes it). Closing the last session stops the engine. It
starts again with the next session, but opening and closing sessions repeatedly is slow, and on
macOS it can crash the process, so keep one open while you work.

A failed query signals an error of class `chdb_error`.

## Data frames

With `format = "data.frame"`, the engine hands the result to R as Arrow data, without serializing
it to text, and each column becomes an R vector. Integers up to 32 bits become integers. Int64,
UInt32, UInt64, floats and decimals become doubles. Int64 columns can be `bit64::integer64` instead,
with `bigint = "integer64"`. Strings, FixedString and UUID become character. Date becomes `Date`,
DateTime becomes `POSIXct` in the column's time zone, and Enum becomes a factor. Arrays become list
columns, tuples become data frame columns, and `NULL` becomes `NA`. `?chdb_query` lists every type.

DateTime, Enum and FixedString columns need the column types that the engine reports with Arrow
results. An engine too old to report them returns DateTime as seconds since 1970, Enum as its codes
and FixedString as raw vectors.

## Query data frames

`chdb_register()` makes a data frame queryable as `arrowstream('name')`, without copying it into a
table, and `chdb_unregister()` drops the name:

```r
chdb_register("cars", mtcars)
chdb_query("SELECT cyl, avg(mpg) AS mpg FROM arrowstream('cars') GROUP BY cyl ORDER BY cyl", "data.frame")
chdb_unregister("cars")
```

The data frame is converted to Arrow once, when it is registered, in batches of a million rows that
queries read in parallel. A query may read it any number of times. Factors become
`LowCardinality(String)`, Date `Date32`, POSIXct `DateTime64(6)` in its time zone and `NA` `NULL`.
Registered names are shared by every session in the process, and closing the session a name was
registered through unregisters it. This needs chDB 26.11.2-rc.4 or later.

## Development

```sh
R CMD INSTALL .
CHDB_LIB_PATH=/path/to/libchdb.so Rscript -e 'testthat::test_local()'
```

Without an engine, the tests that need one are skipped.

## License

Apache License 2.0
