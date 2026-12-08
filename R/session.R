#' Open a chDB session
#'
#' A session is a connection to the chDB engine with its own databases, tables
#' and settings. Tables created in a session with a `path` are stored there and
#' are there again the next time a session opens the same path.
#'
#' chDB keeps one data path per process. Several sessions may share it, but a
#' session on another path can only open once every session on the current
#' one, including the default session [chdb_query()] uses, is closed. Closing
#' the last session stops the engine; it starts again with the next session,
#' but keep one session open while you work rather than opening and closing
#' them repeatedly.
#'
#' @param path Directory for the session's data. `NULL` uses a new temporary
#'   directory, which [chdb_close()] deletes.
#' @return A `chdb_session` object.
#' @seealso [chdb_query()], [chdb_close()]
#' @export
#' @examples
#' \dontrun{
#' session <- chdb_session()
#' chdb_query("CREATE TABLE t (x UInt32) ENGINE = MergeTree ORDER BY x", session = session)
#' chdb_query("INSERT INTO t VALUES (1), (2)", session = session)
#' chdb_query("SELECT sum(x) FROM t", session = session)
#' chdb_close(session)
#' }
chdb_session <- function(path = NULL) {
  engine_load()
  temporary <- is.null(path)
  if (temporary) {
    path <- tempfile("chdb-r-")
  } else {
    stopifnot(is.character(path), length(path) == 1L, !is.na(path), nzchar(path))
  }
  dir.create(path, recursive = TRUE, showWarnings = FALSE)
  path <- normalizePath(path)
  ptr <- tryCatch(.Call(C_chdb_connect, path), error = function(e) {
    if (temporary) unlink(path, recursive = TRUE)
    stop(conditionMessage(e), call. = FALSE)
  })
  new_session(ptr, path, temporary)
}

#' Close a chDB session
#'
#' Closes the session's connection and, for a session on a temporary
#' directory, deletes the directory. Closing a closed session does nothing.
#'
#' @param session A session from [chdb_session()]. `NULL` closes the default
#'   session [chdb_query()] uses when it is given no session.
#' @return `NULL`, invisibly.
#' @export
chdb_close <- function(session = NULL) {
  if (is.null(session)) {
    session <- .chdb$default
    .chdb$default <- NULL
    if (is.null(session)) {
      return(invisible(NULL))
    }
  }
  check_session(session)
  .Call(C_chdb_close, session$ptr)
  # Closing the connection dropped its registered tables.
  session$tables <- list()
  if (isTRUE(session$temporary)) {
    unlink(session$path, recursive = TRUE)
  }
  invisible(NULL)
}

#' @export
print.chdb_session <- function(x, ...) {
  where <- if (is.na(x$path)) "in memory" else x$path
  state <- if (session_is_open(x)) "" else " (closed)"
  cat("<chdb_session> ", where, if (isTRUE(x$temporary)) " (temporary)", state, "\n", sep = "")
  invisible(x)
}

new_session <- function(ptr, path, temporary) {
  session <- new.env(parent = emptyenv())
  session$ptr <- ptr
  session$path <- path
  session$temporary <- temporary
  session$tables <- list()
  class(session) <- "chdb_session"
  reg.finalizer(session, function(s) chdb_close(s), onexit = TRUE)
  session
}

session_is_open <- function(session) {
  .Call(C_chdb_is_open, session$ptr)
}

session_or_default <- function(session) {
  if (is.null(session)) {
    return(default_session())
  }
  check_session(session)
  session
}

check_session <- function(session) {
  if (!inherits(session, "chdb_session")) {
    stop("`session` must be a session from chdb_session()", call. = FALSE)
  }
}

# The in-memory session chdb_query() uses when it is given none.
default_session <- function() {
  session <- .chdb$default
  if (is.null(session) || !session_is_open(session)) {
    engine_load()
    session <- new_session(.Call(C_chdb_connect, NULL), NA_character_, FALSE)
    .chdb$default <- session
  }
  session
}
