# Query results as data frames: chDB keeps the result as ClickHouse columns, and
# the C glue (src/columns.c) copies them into R vectors of the matching types.

query_data_frame <- function(session, query, bigint) {
  result <- .Call(C_chdb_query_columns, session$ptr, enc2utf8(query), identical(bigint, "integer64"))
  if (inherits(result, "chdb_error")) {
    stop(errorCondition(result[[1L]], class = "chdb_error", call = NULL))
  }
  result
}
