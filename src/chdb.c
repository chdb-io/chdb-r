#include <R.h>
#include <Rinternals.h>

#include <dlfcn.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "libchdb.h"

libchdb chdb_api;

static void * engine = NULL;
static int engine_stopped = 0;

/* An open chDB connection. Every open one is on a list, so that all of them
 * can be closed before the engine shuts down at exit. */
typedef struct connection
{
    chdb_connection * conn;
    struct connection * prev;
    struct connection * next;
} connection;

static connection * open_connections = NULL;

static int bind_symbol(void * handle, void * slot, const char * name)
{
    void * symbol = dlsym(handle, name);
    /* Function and object pointers share size and representation on every
       platform chDB ships for; copying the bits avoids an ISO C cast. */
    memcpy(slot, &symbol, sizeof symbol);
    return symbol != NULL;
}

SEXP chdb_r_load(SEXP path)
{
    if (engine)
        return R_NilValue;

    const char * file = R_ExpandFileName(Rf_translateChar(STRING_ELT(path, 0)));
    void * handle = dlopen(file, RTLD_NOW | RTLD_LOCAL);
    if (!handle)
        Rf_error("cannot load the chDB engine %s: %s", file, dlerror());

    libchdb api;
    memset(&api, 0, sizeof api);
    const char * missing = NULL;
#define REQUIRE(field, symbol) \
    if (!missing && !bind_symbol(handle, &api.field, symbol)) \
        missing = symbol;
    REQUIRE(connect, "chdb_connect")
    REQUIRE(close_conn, "chdb_close_conn")
    REQUIRE(query_n, "chdb_query_n")
    REQUIRE(result_buffer, "chdb_result_buffer")
    REQUIRE(result_length, "chdb_result_length")
    REQUIRE(result_error, "chdb_result_error")
    REQUIRE(destroy_query_result, "chdb_destroy_query_result")
#undef REQUIRE
    /* The library stays loaded either way: unloading the engine after its
       static initializers ran is not supported. */
    if (missing)
        Rf_error("the chDB engine %s has no %s; it is too old for this package", file, missing);
    bind_symbol(handle, &api.query_arrow_n, "chdb_query_arrow_n");
    bind_symbol(handle, &api.arrow_register_table, "chdb_arrow_register_table");
    bind_symbol(handle, &api.arrow_unregister_table, "chdb_arrow_unregister_table");
    bind_symbol(handle, &api.result_column_count, "chdb_result_column_count");
    bind_symbol(handle, &api.result_column_type, "chdb_result_column_type");
    bind_symbol(handle, &api.version, "chdb_version");
    bind_symbol(handle, &api.set_signal_handlers_enabled, "chdb_set_signal_handlers_enabled");
    bind_symbol(handle, &api.shutdown, "chdb_shutdown");

    chdb_api = api;
    engine = handle;
    /* R handles SIGSEGV (C stack overflow), SIGINT and others itself; keep
       chDB from installing its own handlers over them. */
    if (chdb_api.set_signal_handlers_enabled)
        chdb_api.set_signal_handlers_enabled(0);
    return R_NilValue;
}

SEXP chdb_r_version(void)
{
    if (!engine)
        Rf_error("the chDB engine is not loaded");
    const char * version = chdb_api.version ? chdb_api.version() : NULL;
    return version ? Rf_mkString(version) : Rf_ScalarString(NA_STRING);
}

static void close_connection(connection * c)
{
    if (!c->conn)
        return;
    if (c->prev)
        c->prev->next = c->next;
    else
        open_connections = c->next;
    if (c->next)
        c->next->prev = c->prev;
    c->prev = c->next = NULL;

    chdb_connection * conn = c->conn;
    c->conn = NULL;
    chdb_api.close_conn(conn);
}

static void finalize_connection(SEXP ptr)
{
    connection * c = (connection *) R_ExternalPtrAddr(ptr);
    if (!c)
        return;
    close_connection(c);
    free(c);
    R_ClearExternalPtr(ptr);
}

/* path: NULL for the in-memory database, else the data directory. */
SEXP chdb_r_connect(SEXP path)
{
    if (!engine)
        Rf_error("the chDB engine is not loaded");
    if (engine_stopped)
        Rf_error("the chDB engine has been shut down");

    static char program[] = "clickhouse";
    char * argv[2] = {program, NULL};
    int argc = 1;
    if (!Rf_isNull(path))
    {
        const char * dir = Rf_translateChar(STRING_ELT(path, 0));
        size_t size = strlen(dir) + sizeof "--path=";
        char * arg = R_alloc(size, 1);
        snprintf(arg, size, "--path=%s", dir);
        argv[argc++] = arg;
    }

    connection * c = (connection *) calloc(1, sizeof *c);
    if (!c)
        Rf_error("out of memory");
    c->conn = chdb_api.connect(argc, argv);
    if (!c->conn || !*c->conn)
    {
        free(c);
        Rf_error(
            "cannot open a chDB connection. chDB uses one data path per process: "
            "close every session on another path, including the default one, first");
    }
    c->next = open_connections;
    if (open_connections)
        open_connections->prev = c;
    open_connections = c;

    SEXP ptr = PROTECT(R_MakeExternalPtr(c, R_NilValue, R_NilValue));
    R_RegisterCFinalizerEx(ptr, finalize_connection, TRUE);
    UNPROTECT(1);
    return ptr;
}

SEXP chdb_r_close(SEXP ptr)
{
    connection * c = (connection *) R_ExternalPtrAddr(ptr);
    if (c)
        close_connection(c);
    return R_NilValue;
}

SEXP chdb_r_is_open(SEXP ptr)
{
    connection * c = (connection *) R_ExternalPtrAddr(ptr);
    return Rf_ScalarLogical(c && c->conn);
}

/* Closes every connection and stops the engine's threads, so that none is
 * left running while the process tears down. Once stopped, chDB cannot be
 * started again in this process. */
SEXP chdb_r_shutdown(void)
{
    while (open_connections)
        close_connection(open_connections);
    if (engine && chdb_api.shutdown && !engine_stopped)
    {
        chdb_api.shutdown();
        engine_stopped = 1;
    }
    return R_NilValue;
}

typedef struct output
{
    const char * data;
    size_t length;
    int raw;
    int error;
} output;

/* Builds the R value under R_UnwindProtect, so the chDB result is freed even
 * if an allocation fails. An error becomes a "chdb_error" list for the R code
 * to signal. */
static SEXP make_output(void * data)
{
    const output * out = (const output *) data;
    if (out->error)
    {
        SEXP value = PROTECT(Rf_allocVector(VECSXP, 1));
        SET_VECTOR_ELT(value, 0, Rf_ScalarString(Rf_mkCharCE(out->data, CE_UTF8)));
        Rf_setAttrib(value, R_ClassSymbol, Rf_mkString("chdb_error"));
        UNPROTECT(1);
        return value;
    }
    if (out->raw)
    {
        SEXP value = PROTECT(Rf_allocVector(RAWSXP, (R_xlen_t) out->length));
        if (out->length)
            memcpy(RAW(value), out->data, out->length);
        UNPROTECT(1);
        return value;
    }
    return Rf_ScalarString(Rf_mkCharLenCE(out->data, (int) out->length, CE_UTF8));
}

static void destroy_on_jump(void * data, Rboolean jump)
{
    if (jump)
        chdb_api.destroy_query_result((chdb_result *) data);
}

SEXP chdb_r_query(SEXP ptr, SEXP query, SEXP format, SEXP binary)
{
    connection * c = (connection *) R_ExternalPtrAddr(ptr);
    if (!c || !c->conn)
        Rf_error("the chDB session is closed");

    const char * sql = Rf_translateCharUTF8(STRING_ELT(query, 0));
    const char * fmt = Rf_translateCharUTF8(STRING_ELT(format, 0));
    SEXP cont = PROTECT(R_MakeUnwindCont());

    chdb_result * result = chdb_api.query_n(*c->conn, sql, strlen(sql), fmt, strlen(fmt));
    if (!result)
        Rf_error("chDB returned no result");

    output out;
    memset(&out, 0, sizeof out);
    const char * error = chdb_api.result_error(result);
    if (error)
    {
        out.data = error;
        out.error = 1;
    }
    else
    {
        out.data = chdb_api.result_buffer(result);
        out.length = out.data ? chdb_api.result_length(result) : 0;
        if (!out.data)
            out.data = "";
        /* An R string can hold neither a NUL nor more than INT_MAX bytes. */
        out.raw = Rf_asLogical(binary) == TRUE || out.length > INT_MAX || memchr(out.data, 0, out.length) != NULL;
    }

    SEXP value = PROTECT(R_UnwindProtect(make_output, &out, destroy_on_jump, result, cont));
    chdb_api.destroy_query_result(result);
    UNPROTECT(2);
    return value;
}

typedef struct arrow_output
{
    chdb_result * result;
    const char * error;
} arrow_output;

/* The ClickHouse types of the result's columns, or NULL when the engine does
 * not report them: the Arrow types alone cannot tell a DateTime from a UInt32
 * or an Enum8 from an Int8. An error becomes a "chdb_error" list. */
static SEXP make_arrow_output(void * data)
{
    const arrow_output * out = (const arrow_output *) data;
    if (out->error)
    {
        output error;
        memset(&error, 0, sizeof error);
        error.data = out->error;
        error.error = 1;
        return make_output(&error);
    }

    int count = chdb_api.result_column_count ? chdb_api.result_column_count(out->result) : 0;
    if (count <= 0 || !chdb_api.result_column_type)
        return R_NilValue;
    SEXP types = PROTECT(Rf_allocVector(STRSXP, count));
    for (int i = 0; i < count; i++)
    {
        const char * type = chdb_api.result_column_type(out->result, i);
        SET_STRING_ELT(types, i, type ? Rf_mkCharCE(type, CE_UTF8) : NA_STRING);
    }
    UNPROTECT(1);
    return types;
}

/* Runs the query into stream, a nanoarrow_array_stream the caller allocated,
 * through chDB's Arrow C Data export. */
SEXP chdb_r_query_arrow(SEXP ptr, SEXP query, SEXP stream)
{
    connection * c = (connection *) R_ExternalPtrAddr(ptr);
    if (!c || !c->conn)
        Rf_error("the chDB session is closed");
    if (!chdb_api.query_arrow_n)
        Rf_error("this chDB engine cannot return data frames; it is older than 26.5.0");
    void * out_stream = R_ExternalPtrAddr(stream);
    if (!out_stream)
        Rf_error("invalid Arrow stream");

    const char * sql = Rf_translateCharUTF8(STRING_ELT(query, 0));
    SEXP cont = PROTECT(R_MakeUnwindCont());

    chdb_result * result = chdb_api.query_arrow_n(*c->conn, sql, strlen(sql), (chdb_arrow_stream) out_stream, NULL);
    if (!result)
        Rf_error("chDB returned no result");

    arrow_output out = {result, chdb_api.result_error(result)};
    SEXP value = PROTECT(R_UnwindProtect(make_arrow_output, &out, destroy_on_jump, result, cont));
    chdb_api.destroy_query_result(result);
    UNPROTECT(2);
    return value;
}

/* Registers the batches, nanoarrow_arrays sharing the nanoarrow_schema, as
 * arrowstream(name). chDB borrows them: the R code keeps them alive until it
 * unregisters the name, and a query has finished reading them when it returns,
 * so no destroy callback is needed. */
SEXP chdb_r_register(SEXP ptr, SEXP name, SEXP schema, SEXP batches)
{
    connection * c = (connection *) R_ExternalPtrAddr(ptr);
    if (!c || !c->conn)
        Rf_error("the chDB session is closed");
    if (!chdb_api.arrow_register_table)
        Rf_error("this chDB engine cannot register data frames; it is older than 26.11.2-rc.4");

    R_xlen_t n = Rf_xlength(batches);
    chdb_arrow_array * arrays = (chdb_arrow_array *) R_alloc(n > 0 ? (size_t) n : 1, sizeof(chdb_arrow_array));
    for (R_xlen_t i = 0; i < n; i++)
        arrays[i] = (chdb_arrow_array) R_ExternalPtrAddr(VECTOR_ELT(batches, i));

    chdb_state state = chdb_api.arrow_register_table(
        *c->conn, Rf_translateCharUTF8(STRING_ELT(name, 0)), (chdb_arrow_schema) R_ExternalPtrAddr(schema), arrays,
        (size_t) n, NULL, NULL);
    return Rf_ScalarLogical(state == CHDBSuccess);
}

SEXP chdb_r_unregister(SEXP ptr, SEXP name)
{
    connection * c = (connection *) R_ExternalPtrAddr(ptr);
    if (!c || !c->conn)
        Rf_error("the chDB session is closed");
    if (!chdb_api.arrow_unregister_table)
        Rf_error("this chDB engine cannot register data frames; it is older than 26.11.2-rc.4");
    chdb_api.arrow_unregister_table(*c->conn, Rf_translateCharUTF8(STRING_ELT(name, 0)));
    return R_NilValue;
}
