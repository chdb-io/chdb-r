test_that("a session keeps its tables and settings between queries", {
  skip_if_no_engine()
  session <- chdb_session()
  on.exit(chdb_close(session))

  chdb_query("CREATE TABLE t (id UInt32, s String) ENGINE = MergeTree ORDER BY id", session = session)
  chdb_query("INSERT INTO t VALUES (1, 'a'), (2, 'b')", session = session)
  expect_identical(chdb_query("SELECT count(), max(s) FROM t", session = session), "2,\"b\"\n")

  chdb_query("SET max_threads = 3", session = session)
  expect_identical(chdb_query("SELECT getSetting('max_threads')", session = session), "3\n")
  expect_output(print(session), "temporary")
})

test_that("closing deletes a temporary session's directory", {
  skip_if_no_engine()
  session <- chdb_session()
  path <- session$path
  expect_true(dir.exists(path))
  chdb_close(session)
  expect_false(dir.exists(path))
  expect_output(print(session), "closed")
  # Closing twice is fine; querying a closed session is not.
  expect_silent(chdb_close(session))
  expect_error(chdb_query("SELECT 1", session = session), "closed")
})

test_that("tables in a session path persist after it closes", {
  skip_if_no_engine()
  path <- withr::local_tempdir("chdb-r-persist-")

  session <- chdb_session(path)
  chdb_query("CREATE TABLE kept (x UInt64) ENGINE = MergeTree ORDER BY x", session = session)
  chdb_query("INSERT INTO kept SELECT number FROM numbers(100)", session = session)
  chdb_close(session)
  expect_true(dir.exists(path))

  session <- chdb_session(path)
  # Before withr deletes the directory: Windows does not delete open files.
  on.exit(chdb_close(session), add = TRUE, after = FALSE)
  expect_identical(chdb_query("SELECT sum(x) FROM kept", session = session), "4950\n")
  chdb_close(session)
  unlink(path, recursive = TRUE)
  expect_false(dir.exists(path))
})

test_that("a session path can have non-ASCII characters", {
  skip_if_no_engine()
  skip_if_not(l10n_info()[["UTF-8"]], "not a UTF-8 locale")
  path <- file.path(withr::local_tempdir("chdb-r-utf8-"), "donn\u00e9es \u6570\u636e")

  session <- chdb_session(path)
  on.exit(chdb_close(session), add = TRUE, after = FALSE)
  chdb_query("CREATE TABLE named (x UInt8) ENGINE = MergeTree ORDER BY x", session = session)
  chdb_query("INSERT INTO named VALUES (7)", session = session)
  expect_identical(chdb_query("SELECT x FROM named", session = session), "7\n")
  # The engine wrote there, not to a directory with a misread name.
  expect_true(file.exists(file.path(path, "metadata")))
})

test_that("two sessions on one path share its tables", {
  skip_if_no_engine()
  path <- withr::local_tempdir("chdb-r-shared-")
  first <- chdb_session(path)
  second <- chdb_session(path)
  on.exit({
    chdb_close(second)
    chdb_close(first)
  }, add = TRUE, after = FALSE)
  chdb_query("CREATE TABLE shared (x UInt8) ENGINE = Memory", session = first)
  chdb_query("INSERT INTO shared VALUES (7)", session = first)
  expect_identical(chdb_query("SELECT x FROM shared", session = second), "7\n")
})

test_that("sessions on other paths, and the default one, each have their own tables", {
  skip_if_no_engine()
  first <- chdb_session()
  second <- chdb_session()
  on.exit({
    chdb_close(second)
    chdb_close(first)
  })
  chdb_query("CREATE TABLE own (x UInt8) ENGINE = Memory", session = first)
  chdb_query("INSERT INTO own VALUES (1)", session = first)
  expect_identical(chdb_query("SELECT x FROM own", session = first), "1\n")
  expect_error(chdb_query("SELECT x FROM own", session = second), class = "chdb_error")
  expect_error(chdb_query("SELECT x FROM own"), class = "chdb_error")

  # Closing one deletes its files while the engine runs on for the others.
  chdb_query("CREATE TABLE stored (x UInt8) ENGINE = MergeTree ORDER BY x", session = first)
  chdb_query("INSERT INTO stored VALUES (1)", session = first)
  chdb_close(first)
  expect_false(dir.exists(first$path))
  expect_identical(chdb_query("SELECT 1", session = second), "1\n")
})

test_that("the default session is in memory and reopens after closing", {
  skip_if_no_engine()
  chdb_close()
  chdb_query("CREATE TABLE IF NOT EXISTS default_t (x UInt8) ENGINE = Memory")
  chdb_query("INSERT INTO default_t VALUES (1)")
  expect_identical(chdb_query("SELECT count() FROM default_t"), "1\n")
  chdb_close()
  expect_error(chdb_query("SELECT count() FROM default_t"), class = "chdb_error")
})
