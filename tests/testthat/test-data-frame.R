test_that("results come back as data frames with R column types", {
  skip_if_no_engine()
  df <- chdb_query(
    "SELECT toInt32(-3) AS i, 2.5 AS f, true AS b, 'café' AS s, toLowCardinality('lc') AS lc,
            toDate('2024-03-01') AS d, toDate32('1900-01-01') AS d32,
            toDateTime64('2024-01-02 03:04:05.250', 3, 'UTC') AS dt64, toDecimal64(12.345, 3) AS dec,
            CAST(NULL AS Nullable(Int32)) AS n",
    "data.frame"
  )
  expect_s3_class(df, "data.frame")
  expect_identical(nrow(df), 1L)
  expect_identical(names(df), c("i", "f", "b", "s", "lc", "d", "d32", "dt64", "dec", "n"))
  expect_identical(df$i, -3L)
  expect_identical(df$f, 2.5)
  expect_identical(df$b, TRUE)
  expect_identical(df$s, "café")
  expect_identical(Encoding(df$s), "UTF-8")
  expect_identical(df$lc, "lc")
  expect_identical(df$d, as.Date("2024-03-01"))
  expect_identical(df$d32, as.Date("1900-01-01"))
  expect_s3_class(df$dt64, "POSIXct")
  expect_equal(as.double(df$dt64), as.double(as.POSIXct("2024-01-02 03:04:05.25", tz = "UTC")))
  expect_equal(df$dec, 12.345)
  expect_identical(df$n, NA_integer_)
})

test_that("Int64 columns are doubles or, on request, integer64", {
  skip_if_no_engine()
  expect_identical(chdb_query("SELECT toInt64(-5) AS x", "data.frame")$x, -5)
  skip_if_not_installed("bit64")
  x <- chdb_query("SELECT toInt64(9007199254740993) AS x", "data.frame", bigint = "integer64")$x
  expect_s3_class(x, "integer64")
  expect_identical(as.character(x), "9007199254740993")
})

test_that("DateTime columns become POSIXct in their time zone", {
  skip_if_no_engine()
  df <- chdb_query(
    "SELECT toDateTime('2024-01-02 03:04:05', 'Asia/Shanghai') AS shanghai,
            CAST(NULL AS Nullable(DateTime('UTC'))) AS missing",
    "data.frame"
  )
  expect_s3_class(df$shanghai, "POSIXct")
  expect_identical(attr(df$shanghai, "tzone"), "Asia/Shanghai")
  expect_identical(format(df$shanghai), "2024-01-02 03:04:05")
  expect_true(is.na(df$missing))
  expect_s3_class(df$missing, "POSIXct")
})

test_that("Enum columns become factors with the enum's labels", {
  skip_if_no_engine()
  df <- chdb_query(
    "SELECT CAST(x AS Enum8('low' = -1, 'it''s' = 2, 'high' = 5)) AS e
     FROM (SELECT arrayJoin(['high', 'low', 'it''s']) AS x)",
    "data.frame"
  )
  expect_s3_class(df$e, "factor")
  expect_identical(levels(df$e), c("low", "it's", "high"))
  expect_identical(as.character(df$e), c("high", "low", "it's"))
})

test_that("UUID and FixedString columns become strings", {
  skip_if_no_engine()
  df <- chdb_query(
    "SELECT toUUID('6d38d288-5b13-4714-b6e4-faa59ffd49d8') AS u, CAST(NULL AS Nullable(UUID)) AS nu",
    "data.frame"
  )
  expect_identical(df$u, "6d38d288-5b13-4714-b6e4-faa59ffd49d8")
  expect_identical(df$nu, NA_character_)

  df <- chdb_query("SELECT 'ab'::FixedString(4) AS fs, CAST(NULL AS Nullable(FixedString(2))) AS nfs", "data.frame")
  expect_identical(df$fs, "ab")
  expect_identical(df$nfs, NA_character_)
})

test_that("IPv6 and wide integers stay raw vectors", {
  skip_if_no_engine()
  df <- chdb_query("SELECT toIPv6('::1') AS ip, CAST(NULL AS Nullable(IPv6)) AS missing, toInt128(5) AS i", "data.frame")
  expect_identical(df$ip[[1]], as.raw(c(rep(0, 15), 1)))
  expect_null(df$missing[[1]])
  expect_identical(df$i[[1]], as.raw(c(5, rep(0, 15))))
})

test_that("nested types become list and data frame columns", {
  skip_if_no_engine()
  df <- chdb_query("SELECT [1, 2, 3] AS a, tuple(1, 'x') AS t, map('k', 7) AS m", "data.frame")
  expect_identical(as.vector(df$a[[1]]), c(1L, 2L, 3L))
  expect_s3_class(df$t, "data.frame")
  expect_identical(df$t[[2]], "x")
  expect_identical(df$m[[1]]$key, "k")
  expect_identical(df$m[[1]]$value, 7L)
})

test_that("results span several chunks", {
  skip_if_no_engine()
  df <- chdb_query(
    "SELECT number, toString(number) AS s, toUUID('6d38d288-5b13-4714-b6e4-faa59ffd49d8') AS u
     FROM numbers(25000) SETTINGS max_block_size = 1000",
    "data.frame"
  )
  expect_identical(nrow(df), 25000L)
  expect_identical(df$number, as.double(0:24999))
  expect_identical(df$s[[25000]], "24999")
  expect_identical(unique(df$u), "6d38d288-5b13-4714-b6e4-faa59ffd49d8")
})

test_that("an empty result keeps its columns", {
  skip_if_no_engine()
  df <- chdb_query("SELECT number, toString(number) AS s, toUUID('6d38d288-5b13-4714-b6e4-faa59ffd49d8') AS u FROM numbers(3) WHERE 0", "data.frame")
  expect_identical(nrow(df), 0L)
  expect_identical(names(df), c("number", "s", "u"))
  expect_identical(df$s, character())
  expect_identical(df$u, character())
})

test_that("data frames come from the given session", {
  skip_if_no_engine()
  chdb_query("CREATE TABLE IF NOT EXISTS df_t (x UInt8, y String) ENGINE = Memory")
  chdb_query("INSERT INTO df_t VALUES (1, 'a'), (2, 'b')")
  df <- chdb_query("SELECT * FROM df_t ORDER BY x", "DataFrame")
  expect_identical(df, data.frame(x = c(1L, 2L), y = c("a", "b")))
  chdb_query("DROP TABLE df_t")
})

test_that("a failed data frame query signals a chdb_error", {
  skip_if_no_engine()
  expect_error(chdb_query("SELEC 1", "data.frame"), "Syntax error", class = "chdb_error")
  expect_error(chdb_query("SELECT 1", "data.frame", bigint = "nope"), "should be one of")
})

test_that("other column types come as they read", {
  skip_if_no_engine()
  df <- chdb_query(
    "SELECT toUInt64(18446744073709551615) AS u64, toDecimal128(-1.5, 3) AS d128, toIPv4('1.2.3.4') AS ip4,
            CAST(NULL AS Nullable(Int64)) AS ni64, NULL AS nothing, [NULL, 'x'] AS an,
            map('k', [1, 2], 'l', []) AS m, CAST((1, 'v'), 'Tuple(k UInt8, w String)') AS t,
            '{\"a\":1}'::JSON AS j, uniqState(1) AS state, 'x\\0y'::FixedString(3) AS binary, 'a\\0b' AS nul",
    "data.frame"
  )
  expect_identical(df$u64, 18446744073709551615)
  expect_identical(df$d128, -1.5)
  expect_identical(df$ip4, 16909060)
  expect_identical(df$ni64, NA_real_)
  expect_identical(df$nothing, NA)
  expect_identical(df$an[[1]], c(NA, "x"))
  expect_identical(df$m[[1]]$key, c("k", "l"))
  expect_identical(df$m[[1]]$value, list(c(1L, 2L), integer()))
  expect_identical(names(df$t), c("k", "w"))
  expect_identical(df$t$w, "v")
  # A type without a layout of its own comes as its text, and binary text as raw.
  expect_identical(df$j, "{\"a\":1}")
  expect_type(df$state, "list")
  expect_identical(df$binary[[1]], as.raw(c(0x78, 0, 0x79)))
  expect_identical(df$nul[[1]], as.raw(c(0x61, 0, 0x62)))
})

test_that("statements without a result set give an empty data frame", {
  skip_if_no_engine()
  df <- chdb_query("CREATE TABLE IF NOT EXISTS df_ddl (x UInt8) ENGINE = Memory", "data.frame")
  expect_identical(dim(df), c(0L, 0L))
  chdb_query("DROP TABLE df_ddl")
})
