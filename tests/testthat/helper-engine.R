# The tests need the engine; CI installs it before running them.
skip_if_no_engine <- function() {
  if (is.null(chdb_lib_path())) {
    skip("the chDB engine is not installed (run chdb_install() or set CHDB_LIB_PATH)")
  }
}
