# The tests need the engine; CI installs it before running them.
skip_if_no_engine <- function() {
  if (is.null(chdb_lib_path())) {
    skip("the chDB engine is not installed (run chdb_install() or set CHDB_LIB_PATH)")
  }
}

# DateTime, Enum and FixedString columns need the ClickHouse types that newer
# engines report with Arrow results.
skip_if_no_arrow_types <- function() {
  skip_if_no_engine()
  df <- chdb_query("SELECT toDateTime(0, 'UTC') AS t", "data.frame")
  if (!inherits(df$t, "POSIXct")) {
    skip("this chDB engine does not report column types with Arrow results")
  }
}
