#ifndef CHDB_R_GLUE_H
#define CHDB_R_GLUE_H

#include <R.h>
#include <Rinternals.h>

#include "libchdb.h"

/* The connection behind a session's external pointer; an R error if the session is closed. */
chdb_connection session_connection(SEXP ptr);

/* An R error unless the engine has the Host Columns entry points. */
void require_host_columns(void);

/* A "chdb_error" list holding message, for the R code to signal. */
SEXP chdb_error_value(const char * message);

/* R_UnwindProtect cleanup: destroys the chDB result in data when R unwinds past it. */
void destroy_on_jump(void * data, Rboolean jump);

#endif
