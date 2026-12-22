#ifndef CHDB_R_LIBCHDB_H
#define CHDB_R_LIBCHDB_H

#include <stddef.h>
#include <stdint.h>

/*
 * The parts of chDB's C ABI (chdb.h in chdb-core) this package calls. The
 * engine library is loaded at run time with dlopen, or LoadLibraryExW on
 * Windows, so the entry points are function pointers filled by libchdb_load()
 * rather than declarations.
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

/* Host Columns (chdb.h): tables from the caller's memory, results as views. */

#define CHDB_LAYOUT_INT8 1
#define CHDB_LAYOUT_INT16 2
#define CHDB_LAYOUT_INT32 3
#define CHDB_LAYOUT_INT64 4
#define CHDB_LAYOUT_UINT8 5
#define CHDB_LAYOUT_UINT16 6
#define CHDB_LAYOUT_UINT32 7
#define CHDB_LAYOUT_UINT64 8
#define CHDB_LAYOUT_FLOAT32 9
#define CHDB_LAYOUT_FLOAT64 10
#define CHDB_LAYOUT_BOOL8 11
#define CHDB_LAYOUT_BITS 12
#define CHDB_LAYOUT_FIXED_BYTES 13
#define CHDB_LAYOUT_STRING_OFFSETS 14
#define CHDB_LAYOUT_STRING_VIEWS 15
#define CHDB_LAYOUT_DICTIONARY 16
#define CHDB_LAYOUT_LIST 17
#define CHDB_LAYOUT_STRUCT 18

#define CHDB_NULLS_NONE 0
#define CHDB_NULLS_NULL_BYTES 1
#define CHDB_NULLS_VALIDITY_BITS 2
#define CHDB_NULLS_SENTINEL 3
#define CHDB_NULLS_NAN 4
#define CHDB_NULLS_NULL_POINTER 5

#define CHDB_TIME_DAYS 1
#define CHDB_TIME_SECONDS 2

typedef struct chdb_column_source
{
    size_t struct_size;
    const char * name;
    const char * type;
    const void * values;
    const int64_t * offsets;
    const int64_t * lengths;
    const uint8_t * nulls;
    const struct chdb_column_source * dictionary;
    int64_t null_bit_offset;
    int64_t null_sentinel;
    int64_t epoch_offset;
    int64_t code_base;
    uint64_t dictionary_size;
    uint32_t layout;
    uint32_t value_width;
    uint32_t null_encoding;
    uint32_t time_unit;
    uint32_t code_layout;
    uint32_t reserved;
} chdb_column_source;

typedef struct chdb_column_
{
    void * internal_data;
} * chdb_column;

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
    int (*result_column_count)(chdb_result * result);
    const char * (*result_column_name)(chdb_result * result, int col);
    const char * (*result_column_type)(chdb_result * result, int col);
    const char * (*version)(void);

    /* Host Columns, new in 26.11.2-rc.5: all of them or none. */
    chdb_result * (*register_table)(
        chdb_connection conn, const char * table_name, const chdb_column_source * const * columns, size_t column_count,
        uint64_t row_count, void * user_data, void (*destroy)(void * user_data));
    chdb_result * (*unregister_table)(chdb_connection conn, const char * table_name);
    chdb_result * (*query_columns_n)(chdb_connection conn, const char * query, size_t query_len);
    uint64_t (*result_chunk_count)(chdb_result * result);
    chdb_column (*result_column)(chdb_result * result, uint64_t chunk, int col);
    uint32_t (*column_layout)(chdb_column column);
    const char * (*column_type)(chdb_column column);
    uint64_t (*column_row_count)(chdb_column column);
    uint32_t (*column_value_width)(chdb_column column);
    const void * (*column_values)(chdb_column column);
    const uint64_t * (*column_offsets)(chdb_column column);
    const uint8_t * (*column_null_map)(chdb_column column);
    size_t (*column_child_count)(chdb_column column);
    chdb_column (*column_child)(chdb_column column, size_t index);
    const char * (*column_child_name)(chdb_column column, size_t index);
    void (*set_signal_handlers_enabled)(int enabled);
    chdb_state (*shutdown)(void);
} libchdb;

extern libchdb chdb_api;

#endif
