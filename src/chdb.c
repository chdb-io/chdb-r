#ifdef _WIN32
/* Before R's headers, which replace the TRUE and FALSE macros of windows.h. */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <dlfcn.h>
#endif

#include <R.h>
#include <Rinternals.h>

#include <ctype.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "glue.h"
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

#ifdef _WIN32

/* chDB takes paths in UTF-8 on Windows, which R's native encoding need not be. */
#define translate_path Rf_translateCharUTF8

static void * open_library(SEXP path)
{
    const char * file = Rf_translateCharUTF8(path);
    int size = MultiByteToWideChar(CP_UTF8, 0, file, -1, NULL, 0);
    wchar_t * wide = (wchar_t *) R_alloc((size_t) size, sizeof(wchar_t));
    MultiByteToWideChar(CP_UTF8, 0, file, -1, wide, size);

    HMODULE handle = LoadLibraryExW(wide, NULL, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
    if (!handle)
    {
        DWORD code = GetLastError();
        char message[512];
        DWORD length = FormatMessageA(
            FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, NULL, code, 0, message, sizeof message, NULL);
        /* System messages end with a line break. */
        while (length > 0 && isspace((unsigned char) message[length - 1]))
            length--;
        message[length] = '\0';
        Rf_error("cannot load the chDB engine %s: %s (error %lu)", Rf_translateChar(path), message, (unsigned long) code);
    }
    return handle;
}

#else

#define translate_path Rf_translateChar

static void * open_library(SEXP path)
{
    const char * file = R_ExpandFileName(Rf_translateChar(path));
    void * handle = dlopen(file, RTLD_NOW | RTLD_LOCAL);
    if (!handle)
        Rf_error("cannot load the chDB engine %s: %s", file, dlerror());
    return handle;
}

#endif

static int bind_symbol(void * handle, void * slot, const char * name)
{
#ifdef _WIN32
    FARPROC symbol = GetProcAddress((HMODULE) handle, name);
#else
    void * symbol = dlsym(handle, name);
#endif
    /* Function and object pointers share size and representation on every
       platform chDB ships for; copying the bits avoids an ISO C cast. */
    memcpy(slot, &symbol, sizeof symbol);
    return symbol != NULL;
}

SEXP chdb_r_load(SEXP path)
{
    if (engine)
        return R_NilValue;

    void * handle = open_library(STRING_ELT(path, 0));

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
        Rf_error("the chDB engine %s has no %s; it is too old for this package", Rf_translateChar(STRING_ELT(path, 0)), missing);
    bind_symbol(handle, &api.result_column_count, "chdb_result_column_count");
    bind_symbol(handle, &api.result_column_name, "chdb_result_column_name");
    bind_symbol(handle, &api.result_column_type, "chdb_result_column_type");
    bind_symbol(handle, &api.register_table, "chdb_register_table");
    bind_symbol(handle, &api.unregister_table, "chdb_unregister_table");
    bind_symbol(handle, &api.query_columns_n, "chdb_query_columns_n");
    bind_symbol(handle, &api.result_chunk_count, "chdb_result_chunk_count");
    bind_symbol(handle, &api.result_column, "chdb_result_column");
    bind_symbol(handle, &api.column_layout, "chdb_column_layout");
    bind_symbol(handle, &api.column_type, "chdb_column_type");
    bind_symbol(handle, &api.column_row_count, "chdb_column_row_count");
    bind_symbol(handle, &api.column_value_width, "chdb_column_value_width");
    bind_symbol(handle, &api.column_values, "chdb_column_values");
    bind_symbol(handle, &api.column_offsets, "chdb_column_offsets");
    bind_symbol(handle, &api.column_null_map, "chdb_column_null_map");
    bind_symbol(handle, &api.column_child_count, "chdb_column_child_count");
    bind_symbol(handle, &api.column_child, "chdb_column_child");
    bind_symbol(handle, &api.column_child_name, "chdb_column_child_name");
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
    const char * dir = NULL;
    if (!Rf_isNull(path))
    {
        dir = translate_path(STRING_ELT(path, 0));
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
        if (dir)
            Rf_error("cannot open a chDB connection on %s: another process may be using it", Rf_translateChar(STRING_ELT(path, 0)));
        Rf_error("cannot open a chDB connection");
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

chdb_connection session_connection(SEXP ptr)
{
    connection * c = (connection *) R_ExternalPtrAddr(ptr);
    if (!c || !c->conn)
        Rf_error("the chDB session is closed");
    return *c->conn;
}

void require_host_columns(void)
{
    if (!engine)
        Rf_error("the chDB engine is not loaded");
    if (!chdb_api.register_table || !chdb_api.unregister_table || !chdb_api.query_columns_n || !chdb_api.result_chunk_count
        || !chdb_api.result_column || !chdb_api.column_layout || !chdb_api.column_type || !chdb_api.column_row_count
        || !chdb_api.column_value_width || !chdb_api.column_values || !chdb_api.column_offsets || !chdb_api.column_null_map
        || !chdb_api.column_child_count || !chdb_api.column_child || !chdb_api.column_child_name || !chdb_api.result_column_count
        || !chdb_api.result_column_name || !chdb_api.result_column_type)
        Rf_error("this chDB engine cannot exchange data frames; it is older than 26.11.2-rc.5");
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
SEXP chdb_error_value(const char * message)
{
    SEXP value = PROTECT(Rf_allocVector(VECSXP, 1));
    SET_VECTOR_ELT(value, 0, Rf_ScalarString(Rf_mkCharCE(message, CE_UTF8)));
    Rf_setAttrib(value, R_ClassSymbol, Rf_mkString("chdb_error"));
    UNPROTECT(1);
    return value;
}

static SEXP make_output(void * data)
{
    const output * out = (const output *) data;
    if (out->error)
        return chdb_error_value(out->data);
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

void destroy_on_jump(void * data, Rboolean jump)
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
