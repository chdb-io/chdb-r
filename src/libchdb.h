#ifndef CHDB_R_LIBCHDB_H
#define CHDB_R_LIBCHDB_H

#include <stddef.h>
#include <stdint.h>

/*
 * The parts of chDB's C ABI (chdb.h in chdb-core) this package calls. The
 * engine library is loaded at run time with dlopen, so the entry points are
 * function pointers filled by libchdb_load() rather than declarations.
 */

typedef enum chdb_state
{
    CHDBSuccess = 0,
    CHDBError = 1
} chdb_state;

typedef struct chdb_result_
{
    void * internal_data;
} chdb_result;

typedef struct chdb_connection_
{
    void * internal_data;
} * chdb_connection;

typedef struct libchdb
{
    chdb_connection * (*connect)(int argc, char ** argv);
    void (*close_conn)(chdb_connection * conn);
    chdb_result * (*query_n)(chdb_connection conn, const char * query, size_t query_len, const char * format, size_t format_len);
    char * (*result_buffer)(chdb_result * result);
    size_t (*result_length)(chdb_result * result);
    const char * (*result_error)(chdb_result * result);
    void (*destroy_query_result)(chdb_result * result);

    /* Missing from older engines; NULL then. */
    const char * (*version)(void);
    void (*set_signal_handlers_enabled)(int enabled);
    chdb_state (*shutdown)(void);
} libchdb;

extern libchdb chdb_api;

#endif
