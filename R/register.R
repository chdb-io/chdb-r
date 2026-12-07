#' Query a data frame in SQL
#'
#' `chdb_register()` makes a data frame queryable as `arrowstream('name')`,
#' without copying it into a table: the engine reads it each time a query names
#' it, and a query may name it more than once, as in a self-join.
#' `chdb_unregister()` drops the name.
#'
#' The data frame is converted to Arrow once, when it is registered, so later
#' changes to it are not seen. Column types map as follows: integer to Int32,
#' double to Float64, logical to Bool, character to String, factor to
#' LowCardinality(String), Date to Date32, POSIXct to DateTime64(6) in its time
#' zone, and `bit64::integer64` to Int64; `NA` becomes `NULL`.
#'
#' Registered names are shared by every session in the process. Closing the
#' session a name was registered through unregisters it.
#'
#' @param name The name to query the data frame by.
#' @param data A data frame.
#' @param session A session from [chdb_session()], or `NULL` for the default
#'   session.
#' @param overwrite Replace a data frame already registered under `name`.
#' @return `name`, invisibly.
#' @export
#' @examples
#' \dontrun{
#' chdb_register("cars", mtcars)
#' chdb_query("SELECT cyl, avg(mpg) AS mpg FROM arrowstream('cars') GROUP BY cyl ORDER BY cyl", "data.frame")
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

  # One batch per million rows lets the engine read them in parallel.
  schema <- nanoarrow::infer_nanoarrow_schema(data)
  batches <- lapply(batch_rows(nrow(data)), function(rows) {
    arrow_batch(if (is.null(rows)) data else vctrs::vec_slice(data, rows), schema)
  })
  if (!.Call(C_chdb_register, session$ptr, enc2utf8(name), schema, batches)) {
    stop("Cannot register `", name, "`: the name is already registered; use overwrite = TRUE to replace it",
      call. = FALSE)
  }
  # chDB borrows the Arrow data: keep it alive until the name is unregistered.
  .chdb$registered[[name]] <- list(schema = schema, batches = batches, owner = session$ptr)
  invisible(name)
}

#' @rdname chdb_register
#' @export
chdb_unregister <- function(name, session = NULL) {
  check_string(name, "name")
  session <- session_or_default(session)
  .Call(C_chdb_unregister, session$ptr, enc2utf8(name))
  .chdb$registered[[name]] <- NULL
  invisible(NULL)
}

arrow_batch <- function(data, schema) {
  array <- nanoarrow::as_nanoarrow_array(data, schema = schema)
  # ClickHouse range-checks every date32 value, null slots included, and an NA
  # Date converts to a day number far outside that range: give those slots 0.
  dates <- which(vapply(data, function(column) inherits(column, "Date") && anyNA(column), logical(1)))
  if (length(dates) == 0L) {
    return(array)
  }
  children <- array$children
  for (i in dates) {
    children[[i]] <- date32_array(data[[i]])
  }
  nanoarrow::nanoarrow_array_modify(array, list(children = children))
}

date32_array <- function(x) {
  days <- unclass(x)
  valid <- !is.na(days)
  days[!valid] <- 0
  array <- nanoarrow::as_nanoarrow_array(structure(as.double(days), class = "Date"))
  validity <- nanoarrow::as_nanoarrow_array(valid)$buffers[[2L]]
  nanoarrow::nanoarrow_array_modify(array, list(null_count = sum(!valid), buffers = list(validity, array$buffers[[2L]])))
}

batch_rows <- function(n, size = 1e6) {
  if (n <= size) {
    return(list(NULL))
  }
  starts <- seq(1, n, by = size)
  lapply(starts, function(start) seq.int(start, min(start + size - 1, n)))
}

# Unregisters the names registered through the session, before it closes. A
# name unregistered and registered again through another session is not its own.
unregister_all <- function(session) {
  for (name in names(.chdb$registered)) {
    if (identical(.chdb$registered[[name]]$owner, session$ptr)) {
      .Call(C_chdb_unregister, session$ptr, enc2utf8(name))
      .chdb$registered[[name]] <- NULL
    }
  }
}
