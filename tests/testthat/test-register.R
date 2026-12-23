test_that("a registered data frame is read in place, as often as needed", {
  skip_if_no_engine()
  df <- data.frame(id = 1:5, name = c("a", "b", "c", "d", "e"), score = c(1.5, 2.5, NA, 4.5, 5.5))
  chdb_register("reg_people", df)
  on.exit(chdb_unregister("reg_people"))

  expect_identical(chdb_query("SELECT count(), sum(id) FROM reg_people"), "5,15\n")
  # Registrations can be read again, and twice in one query.
  expect_identical(chdb_query("SELECT count() FROM reg_people"), "5\n")
  expect_identical(chdb_query("SELECT count() FROM reg_people a JOIN reg_people b ON a.id = b.id"), "5\n")
  out <- chdb_query("SELECT * FROM reg_people ORDER BY id", "data.frame")
  expect_identical(out, df)
})

test_that("R column types map to ClickHouse types", {
  skip_if_no_engine()
  skip_if_not_installed("bit64")
  latin1 <- "caf\xe9"
  Encoding(latin1) <- "latin1"
  df <- data.frame(
    f = factor(c("low", "high", NA), levels = c("low", "high", "unused")),
    d = as.Date(c("2024-01-01", NA, "1900-01-01")),
    di = structure(c(19723L, NA, -25567L), class = "Date"),
    t = as.POSIXct(c("2024-01-02 03:04:05", NA, "2024-01-02 03:04:05.5"), tz = "Asia/Shanghai"),
    b = c(TRUE, NA, FALSE),
    i64 = bit64::as.integer64(c("9007199254740993", NA, "-1")),
    s = c("x", NA, "中文"),
    l1 = c(latin1, "a", NA),
    n = c(1.5, NaN, NA)
  )
  chdb_register("reg_types", df)
  on.exit(chdb_unregister("reg_types"))

  types <- chdb_query("DESCRIBE reg_types", "data.frame")
  expect_identical(types$type, c(
    "LowCardinality(Nullable(String))", "Nullable(Date32)", "Nullable(Date32)", "Nullable(DateTime64(6, 'Asia/Shanghai'))",
    "Nullable(Bool)", "Nullable(Int64)", "Nullable(String)", "Nullable(String)", "Nullable(Float64)"
  ))

  out <- chdb_query("SELECT * FROM reg_types", "data.frame", bigint = "integer64")
  expect_identical(out$f, c("low", "high", NA))
  expect_identical(out$d, df$d)
  expect_identical(out$di, as.Date(c("2024-01-01", NA, "1900-01-01")))
  expect_equal(as.double(out$t), as.double(df$t))
  expect_identical(attr(out$t, "tzone"), "Asia/Shanghai")
  expect_identical(out$b, df$b)
  expect_identical(as.character(out$i64), c("9007199254740993", NA, "-1"))
  expect_identical(out$s, df$s)
  # Not UTF-8 in R, UTF-8 in chDB.
  expect_identical(out$l1, c("café", "a", NA))
  expect_identical(chdb_query("SELECT countIf(n IS NULL) FROM reg_types"), "2\n")
})

test_that("compact sequences and POSIXct without a time zone are registered", {
  skip_if_no_engine()
  chdb_register("reg_compact", data.frame(x = 1:1000))
  on.exit(chdb_unregister("reg_compact"), add = TRUE)
  expect_identical(chdb_query("SELECT sum(x) FROM reg_compact"), "500500\n")
  chdb_register("reg_local", data.frame(t = .POSIXct(c(0, 1.25))))
  on.exit(chdb_unregister("reg_local"), add = TRUE)
  expect_identical(chdb_query("SELECT toTypeName(t) FROM reg_local LIMIT 1"), "\"Nullable(DateTime64(6))\"\n")
  expect_equal(as.double(chdb_query("SELECT t FROM reg_local ORDER BY t", "data.frame")$t), c(0, 1.25))
})

test_that("a large data frame is read on several threads", {
  skip_if_no_engine()
  n <- 2500000L
  df <- data.frame(x = seq_len(n), g = rep_len(c("a", "b", "c"), n))
  chdb_register("reg_big", df)
  on.exit(chdb_unregister("reg_big"))
  expect_identical(
    chdb_query("SELECT count(), sum(x), uniqExact(g) FROM reg_big SETTINGS max_threads = 4"),
    sprintf("%d,%s,3\n", n, format(sum(as.double(df$x)), scientific = FALSE))
  )
  out <- chdb_query("SELECT x, g FROM reg_big ORDER BY x", "data.frame")
  expect_identical(out$x, df$x)
  expect_identical(out$g, df$g)
})

test_that("an empty data frame keeps its columns", {
  skip_if_no_engine()
  chdb_register("reg_empty", data.frame(x = integer(), s = character(), d = as.Date(character())))
  on.exit(chdb_unregister("reg_empty"))
  out <- chdb_query("SELECT * FROM reg_empty", "data.frame")
  expect_identical(nrow(out), 0L)
  expect_identical(names(out), c("x", "s", "d"))
  expect_identical(out$x, integer())
  expect_identical(out$s, character())
  expect_s3_class(out$d, "Date")
})

test_that("names are unique until unregistered or overwritten", {
  skip_if_no_engine()
  chdb_register("reg_dup", data.frame(x = 1L))
  expect_error(chdb_register("reg_dup", data.frame(x = 2L)), "already exists", class = "chdb_error")
  chdb_register("reg_dup", data.frame(x = 3L), overwrite = TRUE)
  expect_identical(chdb_query("SELECT x FROM reg_dup"), "3\n")
  chdb_unregister("reg_dup")
  expect_error(chdb_query("SELECT x FROM reg_dup"), "reg_dup", class = "chdb_error")
  expect_silent(chdb_unregister("reg_dup"))
  expect_error(chdb_register("reg_bad", list(x = 1)), "data frame")
  expect_error(chdb_register("reg_bad", data.frame(x = I(list(1, 2)))), "cannot register")
})

test_that("a registered table belongs to its session", {
  skip_if_no_engine()
  chdb_close()
  dir <- tempfile("chdb-r-test-")
  on.exit(unlink(dir, recursive = TRUE), add = TRUE)
  a <- chdb_session(dir)
  b <- chdb_session(dir)
  chdb_register("reg_mine", data.frame(x = 1:3), session = a)
  expect_identical(chdb_query("SELECT sum(x) FROM reg_mine", session = a), "6\n")
  expect_error(chdb_query("SELECT sum(x) FROM reg_mine", session = b), "reg_mine", class = "chdb_error")
  # The same name in another session is another table.
  chdb_register("reg_mine", data.frame(x = 10L), session = b)
  expect_identical(chdb_query("SELECT sum(x) FROM reg_mine", session = b), "10\n")
  chdb_close(a)
  expect_identical(chdb_query("SELECT sum(x) FROM reg_mine", session = b), "10\n")
  chdb_close(b)
  unlink(dir, recursive = TRUE)
  expect_false(dir.exists(dir))
})

test_that("dropping a registered table in SQL is fine", {
  skip_if_no_engine()
  chdb_register("reg_dropped", data.frame(x = 1:3))
  chdb_query("DROP TABLE reg_dropped")
  expect_silent(chdb_unregister("reg_dropped"))
  chdb_register("reg_dropped", data.frame(x = 4L))
  expect_identical(chdb_query("SELECT x FROM reg_dropped"), "4\n")
  chdb_unregister("reg_dropped")
})

test_that("registered data outlives garbage collection of the data frame", {
  skip_if_no_engine()
  chdb_register("reg_gc", data.frame(x = seq_len(100000L), s = as.character(seq_len(100000L))))
  on.exit(chdb_unregister("reg_gc"))
  invisible(gc(full = TRUE))
  expect_identical(chdb_query("SELECT count(), max(x), max(length(s)) FROM reg_gc"), "100000,100000,6\n")
})
