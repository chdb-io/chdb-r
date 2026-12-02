#' Run a query
#'
#' Runs a ClickHouse SQL query and returns its result as a data frame
#' (`format = "data.frame"`) or in an output format ClickHouse supports, such
#' as `"CSV"`, `"TabSeparated"`, `"JSONEachRow"`, `"Pretty"` or `"Parquet"`.
#' See the [list of formats](https://clickhouse.com/docs/interfaces/formats).
#'
#' @section Data frames:
#' With `format = "data.frame"` (or `"DataFrame"`), the engine hands the
#' result over as Arrow data and each column becomes an R vector:
#'
#' | ClickHouse | R |
#' |---|---|
#' | Int8, Int16, Int32, UInt8, UInt16 | integer |
#' | Int64 | double, or `bit64::integer64` with `bigint = "integer64"` |
#' | UInt32, UInt64, Float32, Float64, Decimal | double |
#' | Bool | logical |
#' | String, FixedString, LowCardinality(String), UUID | character |
#' | Date, Date32 | Date |
#' | DateTime, DateTime64 | POSIXct, in the column's time zone |
#' | Enum8, Enum16 | factor, with the enum's labels as levels |
#' | Array | list |
#' | Tuple | data frame column |
#' | Map | list of data frames with `key` and `value` columns |
#' | IPv6, Int128 and wider | list of raw vectors |
#'
#' `Nullable` values that are `NULL` become `NA`. Doubles hold integers exactly
#' only up to 2^53. DateTime, Enum and FixedString need the column types the
#' engine reports with Arrow results; an engine too old to report them returns
#' DateTime columns as seconds since 1970, Enum columns as their codes and
#' FixedString columns as raw vectors. Types Arrow
#' cannot represent, such as JSON and Dynamic, fail the query; cast them in
#' SQL, for example with `toString()`.
#'
#' @param query The SQL text. It may hold several statements separated by
#'   semicolons; the result holds the output of each in turn.
#' @param format The output format.
#' @param session A session from [chdb_session()]. `NULL` uses the default
#'   session: an in-memory database that stays open until [chdb_close()] is
#'   called without arguments.
#' @param bigint For data frames, how Int64 columns are returned: `"numeric"`
#'   (double) or `"integer64"` (`bit64::integer64`, exact for every value).
#' @return A data frame for `format = "data.frame"`. For other formats, the
#'   result as a single string, or as a raw vector for a binary format
#'   (`"Parquet"`, `"Arrow"`, `"RowBinary"`, ...) or a result that a string
#'   cannot hold. A failed query signals an error of class `chdb_error`.
#' @export
#' @examples
#' \dontrun{
#' chdb_query("SELECT version()")
#' chdb_query("SELECT number, number * 2 AS double FROM numbers(3)", "CSVWithNames")
#' chdb_query("SELECT number, toString(number) AS s FROM numbers(3)", "data.frame")
#' cat(chdb_query("SELECT * FROM system.numbers LIMIT 3", "Pretty"))
#' }
chdb_query <- function(query, format = "CSV", session = NULL, bigint = c("numeric", "integer64")) {
  check_string(query, "query")
  check_string(format, "format")
  bigint <- match.arg(bigint)
  if (identical(bigint, "integer64") && !requireNamespace("bit64", quietly = TRUE)) {
    stop("bigint = \"integer64\" needs the bit64 package", call. = FALSE)
  }
  if (is.null(session)) {
    session <- default_session()
  } else {
    check_session(session)
  }
  if (tolower(format) %in% c("data.frame", "dataframe")) {
    return(query_data_frame(session, query, bigint))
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
