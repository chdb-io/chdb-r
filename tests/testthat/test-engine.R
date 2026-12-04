test_that("CHDB_LIB_PATH must name a library or a directory with one", {
  withr::local_envvar(CHDB_LIB_PATH = tempfile())
  expect_error(chdb_lib_path(), "CHDB_LIB_PATH")
})

test_that("the engine asset matches the platform", {
  asset <- chdb:::engine_asset()
  expect_match(asset, "^(linux-(x86_64|aarch64)|macos-(x86_64|arm64))-libchdb\\.tar\\.gz$")
})

test_that("release checksums are read by file name", {
  sums <- withr::local_tempfile()
  writeLines(c("aaa  linux-x86_64-libchdb.tar.gz", "bbb *macos-arm64-libchdb.tar.gz"), sums)
  expect_identical(chdb:::expected_sha256(sums, "linux-x86_64-libchdb.tar.gz"), "aaa")
  expect_identical(chdb:::expected_sha256(sums, "macos-arm64-libchdb.tar.gz"), "bbb")
  expect_error(chdb:::expected_sha256(sums, "other.tar.gz"), "no checksum")
})

test_that("file checksums are SHA-256", {
  file <- withr::local_tempfile()
  writeBin(charToRaw("chdb"), file)
  expect_identical(chdb:::sha256_file(file), "ce95a4967bca9cf362b69cf20f5de32e943d2878e4469599c8d5fff0651b98b0")
})
