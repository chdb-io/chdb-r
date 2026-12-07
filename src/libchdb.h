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

typedef struct chdb_arrow_stream_
{
    void * internal_data;
} * chdb_arrow_stream;

typedef struct chdb_arrow_schema_
{
    void * internal_data;
} * chdb_arrow_schema;

typedef struct chdb_arrow_array_
{
    void * internal_data;
} * chdb_arrow_array;

typedef struct chdb_arrow_options
{
    int unsupported_as_binary;
    int low_cardinality_as_dictionary;
    int string_as_string;
} chdb_arrow_options;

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
    chdb_result * (*query_arrow_n)(
        chdb_connection conn, const char * query, size_t query_len, chdb_arrow_stream out_stream, const chdb_arrow_options * options);
    chdb_state (*arrow_register_table)(
        chdb_connection conn, const char * table_name, chdb_arrow_schema arrow_schema, const chdb_arrow_array * batches,
        size_t n_batches, void * user_data, void (*destroy)(void * user_data));
    chdb_state (*arrow_unregister_table)(chdb_connection conn, const char * table_name);
    int (*result_column_count)(chdb_result * result);
    const char * (*result_column_type)(chdb_result * result, int col);
    const char * (*version)(void);
    void (*set_signal_handlers_enabled)(int enabled);
    chdb_state (*shutdown)(void);
} libchdb;

extern libchdb chdb_api;

#endif
