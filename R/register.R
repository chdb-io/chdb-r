#' Query a data frame in SQL
#'
#' `chdb_register()` makes a data frame a table of the session, which SQL reads
#' by name: `SELECT ... FROM name`. Nothing is copied into chDB: a query reads
#' the columns where R keeps them, as often as needed, also twice in one query
#' as in a self-join. `chdb_unregister()` drops the table, and closing the
#' session drops all of them.
#'
#' Other sessions do not see the table. Like a temporary table, it hides a
#' table of the session's current database with the same name.
#'
#' Columns get ClickHouse types:
#'
#' | R | ClickHouse |
#' |---|---|
#' | integer | Nullable(Int32) |
#' | double | Nullable(Float64) |
#' | logical | Nullable(Bool) |
#' | character | Nullable(String) |
#' | factor | LowCardinality(Nullable(String)) |
#' | Date | Nullable(Date32) |
#' | POSIXct | Nullable(DateTime64(6)), in its time zone |
#' | `bit64::integer64` | Nullable(Int64) |
#'
#' `NA` and `NaN` become `NULL`. Strings that are not UTF-8 are converted to it.
#' Other column types, such as lists, cannot be registered.
#'
#' chDB reads the vectors in place. R copies a vector before changing it, so
#' later changes to the data frame are not seen, unless they are made in place,
#' as data.table's `:=` does.
#'
#' @param name The table's name.
#' @param data A data frame.
#' @param session A session from [chdb_session()], or `NULL` for the default
#'   session.
#' @param overwrite Replace a table registered under `name`.
#' @return `name`, invisibly.
#' @export
#' @examples
#' \dontrun{
#' chdb_register("cars", mtcars)
#' chdb_query("SELECT cyl, avg(mpg) AS mpg FROM cars GROUP BY cyl ORDER BY cyl", "data.frame")
#' chdb_unregister("cars")
#' }
chdb_register <- function(name, data, session = NULL, overwrite = FALSE) {
  check_string(name, "name")
  if (!is.data.frame(data)) {
    stop("`data` must be a data frame", call. = FALSE)
  }
  session <- session_or_default(session)
  if (isTRUE(overwrite)) {
    chdb_unregister(name, session)
  }
  keep <- .Call(C_chdb_register, session$ptr, enc2utf8(name), unclass(data), enc2utf8(names(data)))
  if (inherits(keep, "chdb_error")) {
    stop(errorCondition(keep[[1L]], class = "chdb_error", call = NULL))
  }
  # chDB reads the vectors in place: keep them until the table is dropped.
  session$tables[[name]] <- keep
  invisible(name)
}

#' @rdname chdb_register
#' @export
chdb_unregister <- function(name, session = NULL) {
  check_string(name, "name")
  session <- session_or_default(session)
  if (!is.null(session$tables[[name]])) {
    # An error means the table is gone already, e.g. dropped in SQL.
    .Call(C_chdb_unregister, session$ptr, enc2utf8(name))
    session$tables[[name]] <- NULL
  }
  invisible(NULL)
}
