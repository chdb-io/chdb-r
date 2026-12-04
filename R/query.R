#' Run a query
#'
#' Runs a ClickHouse SQL query and returns its result in an output format
#' ClickHouse supports, such as `"CSV"`, `"TabSeparated"`, `"JSONEachRow"`,
#' `"Pretty"` or `"Parquet"`. See the
#' [list of formats](https://clickhouse.com/docs/interfaces/formats).
#'
#' @param query The SQL text. It may hold several statements separated by
#'   semicolons; the result holds the output of each in turn.
#' @param format The output format.
#' @param session A session from [chdb_session()]. `NULL` uses the default
#'   session: an in-memory database that stays open until [chdb_close()] is
#'   called without arguments.
#' @return The result as a single string, or as a raw vector for a binary
#'   format (`"Parquet"`, `"Arrow"`, `"RowBinary"`, ...) or a result that a
#'   string cannot hold. A failed query signals an error of class
#'   `chdb_error`.
#' @export
#' @examples
#' \dontrun{
#' chdb_query("SELECT version()")
#' chdb_query("SELECT number, number * 2 AS double FROM numbers(3)", "CSVWithNames")
#' cat(chdb_query("SELECT * FROM system.numbers LIMIT 3", "Pretty"))
#' }
chdb_query <- function(query, format = "CSV", session = NULL) {
  check_string(query, "query")
  check_string(format, "format")
  if (is.null(session)) {
    session <- default_session()
  } else {
    check_session(session)
  }
  binary <- tolower(format) %in% tolower(binary_formats)
  result <- .Call(C_chdb_query, session$ptr, enc2utf8(query), format, binary)
  if (inherits(result, "chdb_error")) {
    stop(errorCondition(result[[1L]], class = "chdb_error", call = NULL))
  }
  result
}

# Output formats that are returned as raw vectors.
binary_formats <- c(
  "Arrow", "ArrowStream", "Avro", "BSONEachRow", "Buffers", "CapnProto", "MsgPack", "Native", "Npy",
  "ORC", "Parquet", "Protobuf", "ProtobufList", "ProtobufSingle", "RawBLOB", "RowBinary",
  "RowBinaryWithDefaults", "RowBinaryWithNames", "RowBinaryWithNamesAndTypes"
)

check_string <- function(x, name) {
  if (!is.character(x) || length(x) != 1L || is.na(x)) {
    stop("`", name, "` must be a single string", call. = FALSE)
  }
}
