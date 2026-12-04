#' chdb: In-Process ClickHouse SQL Engine
#'
#' Runs ClickHouse SQL inside the R process through
#' [chDB](https://github.com/chdb-io/chdb). Start with [chdb_query()]; use
#' [chdb_session()] for tables that persist between queries.
#'
#' The engine is a separate library that [chdb_install()] downloads on first
#' use.
#'
#' @keywords internal
#' @useDynLib chdb, .registration = TRUE
"_PACKAGE"
