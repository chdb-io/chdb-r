test_that("chdb_query returns the result in the requested format", {
  skip_if_no_engine()
  expect_identical(chdb_query("SELECT 1"), "1\n")
  expect_identical(chdb_query("SELECT 1 AS x", "CSVWithNames"), "\"x\"\n1\n")
  expect_identical(chdb_query("SELECT 'a' AS s, 2 AS n", "JSONEachRow"), "{\"s\":\"a\",\"n\":2}\n")
  expect_identical(chdb_query("SELECT number FROM numbers(3)", "TSV"), "0\n1\n2\n")
})

test_that("an empty result is an empty string", {
  skip_if_no_engine()
  expect_identical(chdb_query("SELECT 1 WHERE 0"), "")
})

test_that("text results are UTF-8", {
  skip_if_no_engine()
  result <- chdb_query("SELECT 'café 中文'", "TSV")
  expect_identical(result, "café 中文\n")
  expect_identical(Encoding(result), "UTF-8")
})

test_that("binary formats come back as raw vectors", {
  skip_if_no_engine()
  parquet <- chdb_query("SELECT number FROM numbers(10)", "Parquet")
  expect_type(parquet, "raw")
  expect_identical(rawToChar(parquet[1:4]), "PAR1")
  expect_type(chdb_query("SELECT 1", "parquet"), "raw")
})

test_that("a text result holding a NUL comes back as raw", {
  skip_if_no_engine()
  expect_type(chdb_query("SELECT 'a\\0b'", "TSVRaw"), "raw")
})

test_that("a failed query signals a chdb_error with the engine's message", {
  skip_if_no_engine()
  expect_error(chdb_query("SELEC 1"), "Syntax error", class = "chdb_error")
  expect_error(chdb_query("SELECT * FROM no_such_table_chdb_r"), "no_such_table_chdb_r", class = "chdb_error")
  expect_error(chdb_query("SELECT 1", "NoSuchFormat"), "NoSuchFormat", class = "chdb_error")
  # The session keeps working after an error.
  expect_identical(chdb_query("SELECT 2"), "2\n")
})

test_that("several statements return each one's output in turn", {
  skip_if_no_engine()
  expect_identical(chdb_query("SELECT 1; SELECT 2"), "1\n2\n")
})

test_that("arguments are checked", {
  expect_error(chdb_query(c("SELECT 1", "SELECT 2")), "single string")
  expect_error(chdb_query(NA_character_), "single string")
  expect_error(chdb_query("SELECT 1", format = 1), "single string")
  expect_error(chdb_query("SELECT 1", session = "not a session"), "chdb_session")
})

test_that("chdb_version reports the engine version", {
  skip_if_no_engine()
  expect_match(chdb_version(), "^[0-9]+\\.[0-9]+")
})
