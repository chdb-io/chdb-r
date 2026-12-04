# Query results as data frames: chDB exports the result through the Arrow C Data
# Interface, nanoarrow converts the columns, and the ClickHouse column types the
# engine reports correct what the Arrow types cannot express (DateTime and Enum).

query_data_frame <- function(session, query, bigint) {
  stream <- nanoarrow::nanoarrow_allocate_array_stream()
  types <- .Call(C_chdb_query_arrow, session$ptr, enc2utf8(query), stream)
  if (inherits(types, "chdb_error")) {
    stop(errorCondition(types[[1L]], class = "chdb_error", call = NULL))
  }

  schema <- nanoarrow::infer_nanoarrow_schema(stream)
  batches <- nanoarrow::collect_array_stream(stream, validate = FALSE)
  fields <- schema$children
  columns <- lapply(seq_along(fields), function(i) {
    arrays <- lapply(batches, function(batch) batch$children[[i]])
    type <- if (length(types) == length(fields)) types[[i]] else NA_character_
    convert_column(fields[[i]], arrays, type, bigint)
  })
  names(columns) <- names(fields)
  rows <- sum(vapply(batches, function(batch) as.double(batch$length), 0))
  structure(columns, class = "data.frame", row.names = .set_row_names(as.integer(rows)))
}

convert_column <- function(field, arrays, type, bigint) {
  type <- base_type(type)
  format <- field$format
  if (startsWith(format, "w:")) {
    # UUIDs carry the arrow.uuid extension even when the engine reports no types.
    if (is.na(type) && identical(field$metadata[["ARROW:extension:name"]], "arrow.uuid")) {
      type <- "UUID"
    }
    return(convert_fixed_binary(arrays, as.integer(substring(format, 3L)), type))
  }

  to <- NULL
  if (identical(format, "l") && identical(bigint, "integer64")) {
    to <- bit64::integer64()
  }
  stream <- nanoarrow::basic_array_stream(arrays, schema = field, validate = FALSE)
  x <- tryCatch(nanoarrow::convert_array_stream(stream, to = to), error = function(e) {
    stop("Cannot convert column `", field$name, "` (", if (is.na(type)) format else type, ") to R: ",
      conditionMessage(e), ". Cast it in the query, for example to String", call. = FALSE)
  })

  if (is.na(type)) {
    x
  } else if (identical(format, "I") && grepl("^DateTime(\\(|$)", type)) {
    # Seconds since the epoch, exported as uint32.
    .POSIXct(as.double(x), tz = datetime_time_zone(type))
  } else if (grepl("^Enum(8|16)\\(", type)) {
    enum <- enum_values(type)
    structure(match(x, enum$values), levels = enum$labels, class = "factor")
  } else {
    x
  }
}

# The type without the Nullable() and LowCardinality() that wrap it.
base_type <- function(type) {
  repeat {
    stripped <- sub("^(Nullable|LowCardinality)\\((.*)\\)$", "\\2", type)
    if (identical(stripped, type)) {
      return(type)
    }
    type <- stripped
  }
}

datetime_time_zone <- function(type) {
  if (grepl("^DateTime\\('", type)) sub("^DateTime\\('(.*)'\\)$", "\\1", type) else ""
}

# Enum8('a' = 1, 'b' = 2): labels in the order the type lists them, and their values.
enum_values <- function(type) {
  pairs <- regmatches(type, gregexpr("'((?:[^'\\\\]|\\\\.)*)' = -?[0-9]+", type, perl = TRUE))[[1L]]
  labels <- sub("^'((?:[^'\\\\]|\\\\.)*)' = -?[0-9]+$", "\\1", pairs, perl = TRUE)
  labels <- gsub("\\\\(.)", "\\1", labels, perl = TRUE)
  values <- as.integer(sub("^.* = (-?[0-9]+)$", "\\1", pairs))
  list(labels = enc2utf8(labels), values = values)
}

# nanoarrow converts no fixed-size binary column, so these are read from the
# buffers: UUID and FixedString as strings, the rest (IPv6, Int128 and wider) as
# raw vectors.
convert_fixed_binary <- function(arrays, width, type) {
  parts <- lapply(arrays, fixed_binary_bytes, width = width)
  bytes <- unlist(lapply(parts, `[[`, "bytes"), use.names = FALSE)
  if (is.null(bytes)) {
    bytes <- raw()
  }
  valid <- unlist(lapply(parts, `[[`, "valid"), use.names = FALSE)
  if (is.null(valid)) {
    valid <- logical()
  }

  if (identical(type, "UUID")) {
    uuid_strings(bytes, valid)
  } else if (!is.na(type) && startsWith(type, "FixedString")) {
    fixed_strings(bytes, valid, width)
  } else {
    raw_values(bytes, valid, width)
  }
}

fixed_binary_bytes <- function(array, width) {
  n <- as.integer(array$length)
  offset <- as.integer(array$offset)
  if (n == 0L) {
    return(list(bytes = raw(), valid = logical()))
  }
  data <- as.raw(array$buffers[[2L]])
  bytes <- data[offset * width + seq_len(n * width)]
  valid <- rep(TRUE, n)
  if (array$null_count != 0) {
    bits <- as.logical(rawToBits(as.raw(array$buffers[[1L]])))
    valid <- bits[offset + seq_len(n)]
  }
  list(bytes = bytes, valid = valid)
}

uuid_strings <- function(bytes, valid) {
  hex <- matrix(sprintf("%02x", as.integer(bytes)), nrow = 16L)
  part <- function(rows) do.call(paste0, lapply(rows, function(r) hex[r, ]))
  out <- if (length(valid)) paste(part(1:4), part(5:6), part(7:8), part(9:10), part(11:16), sep = "-") else character()
  out[!valid] <- NA_character_
  out
}

# FixedString pads with NULs; a value with a NUL before its end is binary, so
# such a column stays raw.
fixed_strings <- function(bytes, valid, width) {
  values <- raw_values(bytes, valid, width)
  out <- tryCatch(
    vapply(values, function(v) {
      if (is.null(v)) {
        return(NA_character_)
      }
      used <- which(v != as.raw(0L))
      if (length(used)) rawToChar(v[seq_len(max(used))]) else ""
    }, "", USE.NAMES = FALSE),
    error = function(e) NULL
  )
  if (is.null(out)) {
    return(values)
  }
  Encoding(out) <- "UTF-8"
  out
}

# A list column like the ones nanoarrow makes for arrays (it needs vctrs for them).
raw_values <- function(bytes, valid, width) {
  values <- split(bytes, rep(seq_along(valid), each = width))
  values <- unname(values[as.character(seq_along(valid))])
  values[!valid] <- list(NULL)
  vctrs::list_of(!!!values, .ptype = raw())
}
