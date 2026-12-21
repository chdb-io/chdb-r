# The chdb-core release whose engine this version of the package is tested
# against (Config/chdb/engine in DESCRIPTION). chdb_install() downloads it by
# default.
engine_version <- function() {
  utils::packageDescription("chdb", fields = "Config/chdb/engine")
}

engine_release_url <- "https://github.com/chdb-io/chdb-core/releases/download"

# Package state: the loaded engine and the default session.
.chdb <- new.env(parent = emptyenv())

#' Install the chDB engine
#'
#' Downloads the chDB engine library (`libchdb`) for this platform from the
#' [chdb-core releases](https://github.com/chdb-io/chdb-core/releases),
#' checks it against the release's SHA-256 checksums, and unpacks it into the
#' package's user cache directory ([tools::R_user_dir()]). The download is about
#' 100 to 170 MB depending on the platform, and the unpacked library 300 to 480 MB.
#'
#' The engine is installed once per version. Functions that need it offer to run
#' `chdb_install()` in an interactive session, and run it without asking when
#' the environment variable `CHDB_INSTALL` is `1`. To use an engine you built or
#' downloaded yourself instead, set `CHDB_LIB_PATH` to the library file or to
#' the directory that contains it.
#'
#' The cache keeps one engine: installing a version removes the others, except
#' an engine this R session has loaded, which goes the next time.
#'
#' @param version The chdb-core release to install. The default is the one this
#'   version of the package is tested with.
#' @param force Download again even if the engine is already installed.
#' @param quiet Do not show download progress.
#' @return The path to the installed library, invisibly.
#' @seealso [chdb_lib_path()]
#' @export
#' @examples
#' \dontrun{
#' chdb_install()
#' }
chdb_install <- function(version = engine_version(), force = FALSE, quiet = FALSE) {
  stopifnot(is.character(version), length(version) == 1L)
  dir <- engine_dir(version)
  lib <- file.path(dir, "libchdb.so")
  if (file.exists(lib) && !force) {
    remove_other_engines(version)
    return(invisible(lib))
  }

  asset <- engine_asset()
  base <- sprintf("%s/v%s", engine_release_url, version)
  old <- options(timeout = max(1800, getOption("timeout")))
  on.exit(options(old), add = TRUE)
  staging <- tempfile("chdb-engine-")
  dir.create(staging)
  on.exit(unlink(staging, recursive = TRUE), add = TRUE)

  sums <- file.path(staging, "SHA256SUMS")
  tarball <- file.path(staging, asset)
  if (!quiet) {
    message("Downloading the chDB ", version, " engine (", asset, ")")
  }
  utils::download.file(paste0(base, "/SHA256SUMS"), sums, mode = "wb", quiet = TRUE)
  utils::download.file(paste0(base, "/", asset), tarball, mode = "wb", quiet = quiet)

  expected <- expected_sha256(sums, asset)
  actual <- sha256_file(tarball)
  if (!identical(tolower(actual), tolower(expected))) {
    stop("The downloaded ", asset, " does not match the release checksum ", expected, call. = FALSE)
  }

  unpacked <- file.path(staging, "engine")
  utils::untar(tarball, exdir = unpacked)
  if (!file.exists(file.path(unpacked, "libchdb.so"))) {
    stop(asset, " has no libchdb.so", call. = FALSE)
  }
  unlink(dir, recursive = TRUE)
  dir.create(dir, recursive = TRUE, showWarnings = FALSE)
  copied <- file.copy(list.files(unpacked, full.names = TRUE), dir, overwrite = TRUE)
  if (!all(copied)) {
    unlink(dir, recursive = TRUE)
    stop("Could not install the chDB engine into ", dir, call. = FALSE)
  }
  remove_other_engines(version)
  invisible(lib)
}

# Removes the engines of other versions from the cache, which CRAN asks a package
# to keep small, except the one this session loaded: it stays mapped until R exits.
remove_other_engines <- function(keep) {
  loaded <- .chdb$lib_path
  loaded_dir <- if (is.null(loaded)) "" else normalizePath(dirname(loaded), mustWork = FALSE)
  for (dir in list.dirs(tools::R_user_dir("chdb", "cache"), recursive = FALSE)) {
    if (basename(dir) == keep || normalizePath(dir, mustWork = FALSE) == loaded_dir) {
      next
    }
    if (file.exists(file.path(dir, "libchdb.so"))) {
      unlink(dir, recursive = TRUE)
    }
  }
  invisible(NULL)
}

#' Find the chDB engine library
#'
#' Returns the engine library the package loads: the one `CHDB_LIB_PATH` names
#' (a file, or a directory that contains `libchdb.so`), else the one
#' [chdb_install()] put in the user cache.
#'
#' @return The path, or `NULL` if no engine is installed.
#' @export
#' @examples
#' chdb_lib_path()
chdb_lib_path <- function() {
  env <- Sys.getenv("CHDB_LIB_PATH")
  if (nzchar(env)) {
    path <- if (dir.exists(env)) file.path(env, "libchdb.so") else env
    if (!file.exists(path)) {
      stop("CHDB_LIB_PATH is set to ", env, ", which is not a libchdb.so or a directory with one", call. = FALSE)
    }
    return(normalizePath(path))
  }
  path <- file.path(engine_dir(engine_version()), "libchdb.so")
  if (file.exists(path)) normalizePath(path) else NULL
}

#' chDB engine version
#'
#' @return The version of the loaded chDB engine, loading it first if needed.
#' @export
#' @examples
#' \dontrun{
#' chdb_version()
#' }
chdb_version <- function() {
  engine_load()
  .Call(C_chdb_version)
}

engine_dir <- function(version) {
  file.path(tools::R_user_dir("chdb", "cache"), version)
}

# The release asset with this platform's engine. The Linux builds need glibc:
# `r_os` names the C library R was built for, "linux-gnu" for glibc and
# "linux-musl" on Alpine.
engine_asset <- function(info = Sys.info(), r_os = R.version$os) {
  sysname <- info[["sysname"]]
  os <- switch(sysname, Linux = "linux", Darwin = "macos", NA_character_)
  arch <- switch(info[["machine"]],
    x86_64 = ,
    amd64 = "x86_64",
    aarch64 = ,
    arm64 = if (identical(os, "linux")) "aarch64" else "arm64",
    NA_character_
  )
  if (identical(os, "linux") && !startsWith(r_os, "linux-gnu")) {
    sysname <- paste0("Linux (", sub("^linux-", "", r_os), ")")
    os <- NA_character_
  }
  if (is.na(os) || is.na(arch)) {
    stop("chDB has no engine build for ", sysname, " on ", info[["machine"]], call. = FALSE)
  }
  paste0(os, "-", arch, "-libchdb.tar.gz")
}

expected_sha256 <- function(sums, asset) {
  lines <- readLines(sums, warn = FALSE)
  fields <- strsplit(trimws(lines), "[[:space:]]+\\*?")
  for (f in fields) {
    if (length(f) == 2L && identical(f[[2L]], asset)) {
      return(f[[1L]])
    }
  }
  stop("The release has no checksum for ", asset, call. = FALSE)
}

sha256_file <- function(path) {
  # tools::sha256sum() exists from R 4.5.0 on.
  sha256sum <- get0("sha256sum", envir = asNamespace("tools"), inherits = FALSE)
  if (is.function(sha256sum)) {
    return(unname(sha256sum(path)))
  }
  tool <- Sys.which(c("sha256sum", "shasum"))
  tool <- tool[nzchar(tool)]
  if (length(tool) == 0L) {
    stop("Cannot verify the download: neither sha256sum nor shasum is installed", call. = FALSE)
  }
  args <- if (names(tool)[[1L]] == "shasum") c("-a", "256", shQuote(path)) else shQuote(path)
  out <- system2(tool[[1L]], args, stdout = TRUE)
  strsplit(out[[1L]], " ", fixed = TRUE)[[1L]][[1L]]
}

engine_load <- function() {
  if (isTRUE(.chdb$loaded)) {
    return(invisible(TRUE))
  }
  path <- chdb_lib_path()
  if (is.null(path)) {
    path <- install_on_demand()
  }
  .Call(C_chdb_load, path)
  .chdb$loaded <- TRUE
  .chdb$lib_path <- path
  # Close every connection and stop the engine's threads before R exits, so
  # that none of them runs while the process tears down.
  reg.finalizer(.chdb, function(e) .Call(C_chdb_shutdown), onexit = TRUE)
  invisible(TRUE)
}

install_on_demand <- function() {
  # On a platform without an engine build, say so rather than offer to download one.
  engine_asset()
  if (identical(Sys.getenv("CHDB_INSTALL"), "1")) {
    return(chdb_install())
  }
  if (interactive()) {
    answer <- utils::askYesNo(paste0(
      "The chDB engine is not installed. Download chDB ", engine_version(), " now (100 to 170 MB)?"
    ))
    if (isTRUE(answer)) {
      return(chdb_install())
    }
  }
  stop(
    "The chDB engine is not installed. Run chdb_install() to download it, ",
    "or set CHDB_LIB_PATH to a libchdb.so",
    call. = FALSE
  )
}
