test_that("a registered data frame is queried in place, as often as needed", {
  skip_if_no_engine()
  df <- data.frame(id = 1:5, name = c("a", "b", "c", "d", "e"), score = c(1.5, 2.5, NA, 4.5, 5.5))
  chdb_register("reg_people", df)
  on.exit(chdb_unregister("reg_people"))

  expect_identical(chdb_query("SELECT count(), sum(id) FROM arrowstream('reg_people')"), "5,15\n")
  # Registrations can be read again, and twice in one query.
  expect_identical(chdb_query("SELECT count() FROM arrowstream('reg_people')"), "5\n")
  expect_identical(
    chdb_query("SELECT count() FROM arrowstream('reg_people') a JOIN arrowstream('reg_people') b ON a.id = b.id"),
    "5\n"
  )
  out <- chdb_query("SELECT * FROM arrowstream('reg_people') ORDER BY id", "data.frame")
  expect_identical(out$id, df$id)
  expect_identical(out$name, df$name)
  expect_identical(out$score, df$score)
})

test_that("R column types map to ClickHouse types", {
  skip_if_no_engine()
  skip_if_not_installed("bit64")
  df <- data.frame(
    f = factor(c("low", "high", NA), levels = c("low", "high")),
    d = as.Date(c("2024-01-01", NA, "1900-01-01")),
    t = as.POSIXct(c("2024-01-02 03:04:05", NA, "2024-01-02 03:04:05.5"), tz = "Asia/Shanghai"),
    b = c(TRUE, NA, FALSE),
    i64 = bit64::as.integer64(c("9007199254740993", NA, "-1")),
    s = c("x", NA, "中文")
  )
  chdb_register("reg_types", df)
  on.exit(chdb_unregister("reg_types"))

  types <- chdb_query("DESCRIBE arrowstream('reg_types')", "data.frame")
  expect_identical(types$type, c(
    "LowCardinality(Nullable(String))", "Nullable(Date32)", "Nullable(DateTime64(6, 'Asia/Shanghai'))",
    "Nullable(Bool)", "Nullable(Int64)", "Nullable(String)"
  ))

  out <- chdb_query("SELECT * FROM arrowstream('reg_types')", "data.frame", bigint = "integer64")
  expect_identical(out$f, c("low", "high", NA))
  expect_identical(out$d, df$d)
  expect_equal(as.double(out$t), as.double(df$t))
  expect_identical(attr(out$t, "tzone"), "Asia/Shanghai")
  expect_identical(out$b, df$b)
  expect_identical(as.character(out$i64), c("9007199254740993", NA, "-1"))
  expect_identical(out$s, df$s)
})

test_that("a large data frame is registered in several batches", {
  skip_if_no_engine()
  n <- 2500000L
  df <- data.frame(x = seq_len(n), g = rep_len(c("a", "b", "c"), n))
  chdb_register("reg_big", df)
  on.exit(chdb_unregister("reg_big"))
  expect_identical(
    chdb_query("SELECT count(), sum(x), uniqExact(g) FROM arrowstream('reg_big') SETTINGS max_threads = 4"),
    sprintf("%d,%s,3\n", n, format(sum(as.double(df$x)), scientific = FALSE))
  )
})

test_that("an empty data frame keeps its columns", {
  skip_if_no_engine()
  chdb_register("reg_empty", data.frame(x = integer(), s = character()))
  on.exit(chdb_unregister("reg_empty"))
  out <- chdb_query("SELECT * FROM arrowstream('reg_empty')", "data.frame")
  expect_identical(nrow(out), 0L)
  expect_identical(names(out), c("x", "s"))
})

test_that("names are unique until unregistered or overwritten", {
  skip_if_no_engine()
  chdb_register("reg_dup", data.frame(x = 1L))
  expect_error(chdb_register("reg_dup", data.frame(x = 2L)), "already registered")
  chdb_register("reg_dup", data.frame(x = 3L), overwrite = TRUE)
  expect_identical(chdb_query("SELECT x FROM arrowstream('reg_dup')"), "3\n")
  chdb_unregister("reg_dup")
  expect_error(chdb_query("SELECT x FROM arrowstream('reg_dup')"), "not found", class = "chdb_error")
  expect_silent(chdb_unregister("reg_dup"))
  expect_error(chdb_register("reg_bad", list(x = 1)), "data frame")
})

test_that("closing a session unregisters what was registered through it", {
  skip_if_no_engine()
  chdb_close()
  session <- chdb_session()
  chdb_register("reg_closed", data.frame(x = 1:3), session = session)
  expect_identical(chdb_query("SELECT sum(x) FROM arrowstream('reg_closed')", session = session), "6\n")
  chdb_close(session)
  # The name is free again.
  chdb_register("reg_closed", data.frame(x = 4L))
  expect_identical(chdb_query("SELECT x FROM arrowstream('reg_closed')"), "4\n")
  chdb_unregister("reg_closed")
})

test_that("closing a session leaves names registered again through another one", {
  skip_if_no_engine()
  chdb_close()
  dir <- tempfile("chdb-r-test-")
  on.exit(unlink(dir, recursive = TRUE), add = TRUE)
  a <- chdb_session(dir)
  b <- chdb_session(dir)
  chdb_register("reg_owner", data.frame(x = 1L), session = a)
  chdb_unregister("reg_owner", session = b)
  chdb_register("reg_owner", data.frame(x = 2L), session = b)
  chdb_close(a)
  expect_identical(chdb_query("SELECT x FROM arrowstream('reg_owner')", session = b), "2\n")
  chdb_close(b)
  b <- chdb_session(dir)
  expect_error(chdb_query("SELECT x FROM arrowstream('reg_owner')", session = b), "not found")
  chdb_close(b)
})

test_that("registered data outlives garbage collection of the data frame", {
  skip_if_no_engine()
  chdb_register("reg_gc", data.frame(x = seq_len(100000L), s = as.character(seq_len(100000L))))
  on.exit(chdb_unregister("reg_gc"))
  invisible(gc(full = TRUE))
  expect_identical(chdb_query("SELECT count(), max(x), max(length(s)) FROM arrowstream('reg_gc')"), "100000,100000,6\n")
})
