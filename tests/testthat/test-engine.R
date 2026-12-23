test_that("CHDB_LIB_PATH must name a library or a directory with one", {
  withr::local_envvar(CHDB_LIB_PATH = tempfile())
  expect_error(chdb_lib_path(), "CHDB_LIB_PATH")
})

test_that("the engine asset matches the platform", {
  skip_if(chdb:::on_windows() && R.version$arch != "x86_64", "chDB has no engine build for this platform")
  asset <- chdb:::engine_asset()
  expect_match(asset, "^(linux-(x86_64|aarch64)|macos-(x86_64|arm64)|windows-x86_64)-libchdb\\.tar\\.gz$")
})

test_that("platforms without an engine build are refused", {
  linux <- c(sysname = "Linux", machine = "x86_64")
  expect_identical(chdb:::engine_asset(linux, "linux-gnu"), "linux-x86_64-libchdb.tar.gz")
  expect_identical(chdb:::engine_asset(c(sysname = "Darwin", machine = "arm64"), "darwin23.0"), "macos-arm64-libchdb.tar.gz")
  expect_error(chdb:::engine_asset(linux, "linux-musl"), "no engine build for Linux (musl) on x86_64", fixed = TRUE)
  expect_error(chdb:::engine_asset(c(sysname = "FreeBSD", machine = "amd64"), "freebsd14.1"), "no engine build for FreeBSD on amd64", fixed = TRUE)
})

test_that("on Windows the engine asset follows the architecture of R", {
  windows <- c(sysname = "Windows", machine = "x86-64")
  expect_identical(chdb:::engine_asset(windows, "mingw32", "x86_64"), "windows-x86_64-libchdb.tar.gz")
  expect_error(chdb:::engine_asset(windows, "mingw32", "aarch64"), "no engine build for Windows on aarch64", fixed = TRUE)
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

test_that("certutil gives the same checksum", {
  skip_if_not(chdb:::on_windows(), "Windows only")
  file <- withr::local_tempfile()
  writeBin(charToRaw("chdb"), file)
  expect_identical(tolower(chdb:::certutil_sha256(file)), "ce95a4967bca9cf362b69cf20f5de32e943d2878e4469599c8d5fff0651b98b0")
})

test_that("an incomplete download does not unpack on Windows", {
  skip_if_not(chdb:::on_windows(), "Windows only")
  dir <- withr::local_tempdir()
  withr::with_dir(dir, {
    writeBin(as.raw(sample(0:255, 1e5, replace = TRUE)), "libchdb.dll")
    utils::tar("engine.tar.gz", "libchdb.dll", compression = "gzip", tar = "internal")
  })
  tarball <- file.path(dir, "engine.tar.gz")
  chdb:::unpack_engine(tarball, file.path(dir, "whole"))
  expect_identical(file.size(file.path(dir, "whole", "libchdb.dll")), 1e5)
  writeBin(readBin(tarball, "raw", 5e4), tarball)
  expect_error(chdb:::unpack_engine(tarball, file.path(dir, "half")), "Cannot unpack engine.tar.gz")
  unlink(file.path(dir, "half"), recursive = TRUE)
  expect_false(dir.exists(file.path(dir, "half")))
})

test_that("the engine this session has loaded is not installed again on Windows", {
  skip_if_not(chdb:::on_windows() && R.version$arch == "x86_64", "Windows x86_64 only")
  cache <- withr::local_tempdir()
  withr::local_envvar(R_USER_CACHE_DIR = cache)
  lib <- file.path(chdb:::engine_dir("26.11.1"), "libchdb.dll")
  dir.create(dirname(lib), recursive = TRUE)
  file.create(lib)
  loaded <- chdb:::.chdb$lib_path
  on.exit(assign("lib_path", loaded, envir = chdb:::.chdb), add = TRUE)
  assign("lib_path", normalizePath(lib), envir = chdb:::.chdb)
  expect_error(chdb_install("26.11.1", force = TRUE), "restart R")
})

test_that("installing an engine removes the other versions, but not a loaded one", {
  cache <- withr::local_tempdir()
  withr::local_envvar(R_USER_CACHE_DIR = cache)
  root <- tools::R_user_dir("chdb", "cache")
  for (version in c("26.11.1", "26.11.2", "26.11.2-rc.5")) {
    dir.create(file.path(root, version), recursive = TRUE)
    file.create(file.path(root, version, chdb:::engine_file()))
  }
  dir.create(file.path(root, "not-an-engine"))
  # The session loaded 26.11.1; 26.11.2 is being installed.
  loaded <- chdb:::.chdb$lib_path
  on.exit(assign("lib_path", loaded, envir = chdb:::.chdb), add = TRUE)
  assign("lib_path", file.path(root, "26.11.1", chdb:::engine_file()), envir = chdb:::.chdb)
  chdb:::remove_other_engines("26.11.2")
  expect_setequal(basename(list.dirs(root, recursive = FALSE)), c("26.11.1", "26.11.2", "not-an-engine"))
})
