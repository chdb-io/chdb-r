#include <R.h>
#include <Rinternals.h>
#include <R_ext/Rdynload.h>

extern SEXP chdb_r_load(SEXP path);
extern SEXP chdb_r_version(void);
extern SEXP chdb_r_connect(SEXP path);
extern SEXP chdb_r_close(SEXP ptr);
extern SEXP chdb_r_is_open(SEXP ptr);
extern SEXP chdb_r_shutdown(void);
extern SEXP chdb_r_query(SEXP ptr, SEXP query, SEXP format, SEXP binary);
extern SEXP chdb_r_query_columns(SEXP ptr, SEXP query, SEXP bigint);
extern SEXP chdb_r_register(SEXP ptr, SEXP name, SEXP data, SEXP names);
extern SEXP chdb_r_unregister(SEXP ptr, SEXP name);

static const R_CallMethodDef call_methods[] = {
    {"C_chdb_load", (DL_FUNC) &chdb_r_load, 1},
    {"C_chdb_version", (DL_FUNC) &chdb_r_version, 0},
    {"C_chdb_connect", (DL_FUNC) &chdb_r_connect, 1},
    {"C_chdb_close", (DL_FUNC) &chdb_r_close, 1},
    {"C_chdb_is_open", (DL_FUNC) &chdb_r_is_open, 1},
    {"C_chdb_shutdown", (DL_FUNC) &chdb_r_shutdown, 0},
    {"C_chdb_query", (DL_FUNC) &chdb_r_query, 4},
    {"C_chdb_query_columns", (DL_FUNC) &chdb_r_query_columns, 3},
    {"C_chdb_register", (DL_FUNC) &chdb_r_register, 4},
    {"C_chdb_unregister", (DL_FUNC) &chdb_r_unregister, 2},
    {NULL, NULL, 0}
};

void R_init_chdb(DllInfo * dll)
{
    R_registerRoutines(dll, NULL, call_methods, NULL, NULL);
    R_useDynamicSymbols(dll, FALSE);
    R_forceSymbols(dll, TRUE);
}
