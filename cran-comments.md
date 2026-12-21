## Submission

This is a new package. It runs 'ClickHouse' SQL inside the R process through chDB, an embedded
build of the ClickHouse database engine.

### The engine is downloaded on first use

The engine is a C++ library of 300 to 480 MB depending on the platform (a 100 to 170 MB
download). Building it from source takes hours with a recent clang toolchain, so it can be neither
built during installation nor shipped in the package. The package contains R code and a small C
interface to the engine, and downloads the prebuilt engine the first time a function needs it, as
torch does for LibTorch. The policy allows downloading pre-compiled software only with the CRAN
team's agreement, which we ask for here.

- Nothing is downloaded at installation or when the package loads. In an interactive session, the
  first function that needs the engine asks before downloading it. Otherwise it downloads only when
  the environment variable `CHDB_INSTALL` is `1`, and else stops with a message that says how to
  install the engine.
- The engine is the fixed release recorded in `Config/chdb/engine` in DESCRIPTION (chdb-core
  26.12.0). It is downloaded over https from <https://github.com/chdb-io/chdb-core/releases> and
  checked against the release's SHA-256 checksums.
- It is stored in `tools::R_user_dir("chdb", "cache")`, which keeps one engine: installing a
  version removes the others.
- `CHDB_LIB_PATH` points the package at an engine the user built or downloaded instead.

chDB builds the engine for Linux with glibc (x86_64, aarch64) and macOS (x86_64, arm64) only, hence
`OS_type: unix`. On other systems, the package stops with an error that names the platform instead
of downloading anything.

Examples that need the engine are in `\dontrun{}`, and tests that need it are skipped when it is not
installed, so checking the package downloads nothing.

## Test environments

- Ubuntu 24.04, R 4.3.3 (local), with and without the engine
- GitHub Actions, with the engine: Ubuntu (R release, devel and oldrel-1 on x86_64; R release on
  arm64) and macOS 15 (R release on arm64 and x86_64)
- R-universe, without the engine: Linux (x86_64, arm64) and macOS (arm64, x86_64)

## R CMD check results

0 errors | 0 warnings | 1 note

- New submission.

Locally, a second NOTE lists the compilation flag `-mno-omit-leaf-frame-pointer`. It comes from the
CFLAGS of Ubuntu's R build, not from the package.
