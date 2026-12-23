/*
 * Data frames in and out of chDB through its Host Columns ABI (chdb.h). A query
 * result comes as column views whose values are copied into R vectors; a data
 * frame is registered by pointing chDB at its vectors as they are.
 */

#include <R.h>
#include <Rinternals.h>

#include <limits.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "glue.h"
#include "libchdb.h"

/* ---- ClickHouse type names -------------------------------------------------- */

typedef struct span
{
    const char * data;
    size_t size;
} span;

static int span_is(span s, const char * name)
{
    return s.size == strlen(name) && memcmp(s.data, name, s.size) == 0;
}

static int span_starts(span s, const char * prefix)
{
    size_t n = strlen(prefix);
    return s.size >= n && memcmp(s.data, prefix, n) == 0;
}

/* The type without the Nullable() and LowCardinality() around it. */
static span base_type(const char * type)
{
    span s = {type ? type : "", type ? strlen(type) : 0};
    for (;;)
    {
        if (span_starts(s, "Nullable(") && s.data[s.size - 1] == ')')
        {
            s.data += 9;
            s.size -= 10;
        }
        else if (span_starts(s, "LowCardinality(") && s.data[s.size - 1] == ')')
        {
            s.data += 15;
            s.size -= 16;
        }
        else
            return s;
    }
}

/* The first integer argument of a type: the precision of DateTime64(3, ...), the precision of Decimal(9, 2). */
static int type_argument(span s, int index)
{
    const char * p = memchr(s.data, '(', s.size);
    const char * end = s.data + s.size;
    for (int i = 0; p && i < index; i++)
        p = memchr(p + 1, ',', (size_t) (end - p - 1));
    if (!p)
        return 0;
    int value = 0;
    for (p++; p < end && (*p == ' '); p++)
        ;
    for (; p < end && *p >= '0' && *p <= '9'; p++)
        value = value * 10 + (*p - '0');
    return value;
}

/* The quoted time zone of DateTime('Asia/Shanghai') or DateTime64(3, 'UTC'), or "". */
static void time_zone(span s, char * out, size_t size)
{
    out[0] = '\0';
    const char * quote = memchr(s.data, '\'', s.size);
    if (!quote)
        return;
    size_t n = 0;
    for (const char * p = quote + 1; p < s.data + s.size && *p != '\'' && n + 1 < size; p++)
        out[n++] = *p == '\\' && p + 1 < s.data + s.size ? *++p : *p;
    out[n] = '\0';
}

/* ---- conversion plans --------------------------------------------------------- */

typedef enum kind
{
    KIND_INTEGER,
    KIND_DOUBLE,
    KIND_INTEGER64,
    KIND_LOGICAL,
    KIND_STRING,
    KIND_FACTOR,
    KIND_DATE,
    KIND_POSIXCT,
    KIND_UUID,
    KIND_FIXED_STRING,
    KIND_RAW,
    KIND_WIDE_DECIMAL,
    KIND_LIST,
    KIND_MAP,
    KIND_STRUCT,
    KIND_NA
} kind;

/* How the values of a column become an R vector. */
typedef struct plan
{
    kind kind;
    double scale;     /* values are multiplied by it: 10^-S for Decimal, 10^-P for DateTime64 and Time64 */
    char tz[128];     /* POSIXct */
    SEXP levels;      /* factor labels, protected by the caller */
    int * codes;      /* the Enum value of each label */
    int level_count;
} plan;

/* Enum8('a' = 1, 'b' = -2): labels in the order of the type. */
static void parse_enum(span s, plan * p)
{
    const char * end = s.data + s.size;
    int count = 0;
    for (const char * c = s.data; c < end; c++)
        if (*c == '=')
            count++;
    p->codes = (int *) R_alloc(count ? (size_t) count : 1, sizeof(int));
    p->levels = PROTECT(Rf_allocVector(STRSXP, count));
    char * label = R_alloc(s.size + 1, 1);
    int i = 0;
    const char * c = memchr(s.data, '(', s.size);
    while (c && c < end && i < count)
    {
        c = memchr(c, '\'', (size_t) (end - c));
        if (!c)
            break;
        size_t n = 0;
        for (c++; c < end && *c != '\''; c++)
            label[n++] = (*c == '\\' && c + 1 < end) ? *++c : *c;
        label[n] = '\0';
        const char * equals = memchr(c, '=', (size_t) (end - c));
        if (!equals)
            break;
        p->codes[i] = (int) strtol(equals + 1, NULL, 10);
        SET_STRING_ELT(p->levels, i, Rf_mkCharCE(label, CE_UTF8));
        i++;
        c = equals + 1;
    }
    p->level_count = i;
    UNPROTECT(1);
}

/* The plan for a column of `type`; layout is the view's, or 0 for a column without rows. The caller
 * protects plan.levels at once. */
static plan make_plan(const char * type, uint32_t layout, int bigint)
{
    plan p;
    memset(&p, 0, sizeof p);
    p.kind = KIND_DOUBLE;
    p.scale = 1.0;
    p.levels = R_NilValue;
    span s = base_type(type);

    if (layout == CHDB_LAYOUT_LIST || ((!layout) && (span_starts(s, "Array(") || span_starts(s, "Map("))))
        p.kind = span_starts(s, "Map(") ? KIND_MAP : KIND_LIST;
    else if (layout == CHDB_LAYOUT_STRUCT || (!layout && span_starts(s, "Tuple(")))
        p.kind = KIND_STRUCT;
    else if (span_is(s, "Bool"))
        p.kind = KIND_LOGICAL;
    else if (span_is(s, "Nothing"))
        p.kind = KIND_NA;
    else if (span_is(s, "Date") || span_is(s, "Date32"))
        p.kind = KIND_DATE;
    else if (span_starts(s, "DateTime64("))
    {
        p.kind = KIND_POSIXCT;
        p.scale = pow(10.0, -type_argument(s, 0));
        time_zone(s, p.tz, sizeof p.tz);
    }
    else if (span_is(s, "DateTime") || span_starts(s, "DateTime("))
    {
        p.kind = KIND_POSIXCT;
        time_zone(s, p.tz, sizeof p.tz);
    }
    else if (span_starts(s, "Decimal("))
    {
        p.kind = layout == CHDB_LAYOUT_FIXED_BYTES ? KIND_WIDE_DECIMAL : KIND_DOUBLE;
        p.scale = pow(10.0, -type_argument(s, 1));
    }
    else if (span_starts(s, "Time64("))
        p.scale = pow(10.0, -type_argument(s, 0));
    else if (span_starts(s, "Enum8(") || span_starts(s, "Enum16("))
    {
        p.kind = KIND_FACTOR;
        parse_enum(s, &p);
    }
    else if (span_is(s, "UUID"))
        p.kind = KIND_UUID;
    else if (span_starts(s, "FixedString("))
        p.kind = KIND_FIXED_STRING;
    else if (span_is(s, "IPv6") || span_is(s, "Int128") || span_is(s, "UInt128") || span_is(s, "Int256") || span_is(s, "UInt256"))
        p.kind = KIND_RAW;
    else if (span_is(s, "Int64"))
        p.kind = bigint ? KIND_INTEGER64 : KIND_DOUBLE;
    else if (layout == CHDB_LAYOUT_STRING_OFFSETS || (!layout && span_is(s, "String")))
        p.kind = KIND_STRING;
    else if (layout == CHDB_LAYOUT_INT8 || layout == CHDB_LAYOUT_INT16 || layout == CHDB_LAYOUT_INT32 || layout == CHDB_LAYOUT_UINT8
             || layout == CHDB_LAYOUT_UINT16)
        p.kind = KIND_INTEGER;
    else if (!layout
             && (span_is(s, "Int8") || span_is(s, "Int16") || span_is(s, "Int32") || span_is(s, "UInt8") || span_is(s, "UInt16")
                 || span_is(s, "Time")))
        p.kind = KIND_INTEGER;
    else if (!layout && (span_starts(s, "JSON") || span_starts(s, "Dynamic") || span_starts(s, "Variant") || span_starts(s, "Object")))
        p.kind = KIND_STRING;
    return p;
}

/* ---- reading views ------------------------------------------------------------ */

/* Rows [begin, end) of a column view. */
typedef struct segment
{
    chdb_column column;
    uint64_t begin;
    uint64_t end;
} segment;

static double value_double(const void * values, uint32_t layout, uint64_t i)
{
    switch (layout)
    {
        case CHDB_LAYOUT_INT8: return ((const int8_t *) values)[i];
        case CHDB_LAYOUT_INT16: return ((const int16_t *) values)[i];
        case CHDB_LAYOUT_INT32: return ((const int32_t *) values)[i];
        case CHDB_LAYOUT_INT64: return (double) ((const int64_t *) values)[i];
        case CHDB_LAYOUT_UINT8: return ((const uint8_t *) values)[i];
        case CHDB_LAYOUT_UINT16: return ((const uint16_t *) values)[i];
        case CHDB_LAYOUT_UINT32: return ((const uint32_t *) values)[i];
        case CHDB_LAYOUT_UINT64: return (double) ((const uint64_t *) values)[i];
        case CHDB_LAYOUT_FLOAT32: return ((const float *) values)[i];
        case CHDB_LAYOUT_FLOAT64: return ((const double *) values)[i];
        case CHDB_LAYOUT_BOOL8: return ((const uint8_t *) values)[i];
        default: return NA_REAL;
    }
}

/* A little-endian two's complement integer of 16 or 32 bytes, as a double. */
static double wide_integer(const uint8_t * bytes, uint32_t width)
{
    uint8_t magnitude[32];
    memcpy(magnitude, bytes, width);
    int negative = (bytes[width - 1] & 0x80) != 0;
    if (negative)
    {
        /* Negate, so that the sum below is of a magnitude and loses no small value. */
        unsigned carry = 1;
        for (uint32_t i = 0; i < width; i++)
        {
            unsigned b = (unsigned) (uint8_t) ~magnitude[i] + carry;
            magnitude[i] = (uint8_t) b;
            carry = b >> 8;
        }
    }
    double value = 0;
    for (uint32_t limb = width / 8; limb-- > 0;)
    {
        uint64_t part;
        memcpy(&part, magnitude + limb * 8, sizeof part);
        value = value * 18446744073709551616.0 + (double) part;
    }
    return negative ? -value : value;
}

static SEXP convert(const segment * segments, size_t count, const char * type, int bigint);

static R_xlen_t segment_rows(const segment * segments, size_t count)
{
    R_xlen_t rows = 0;
    for (size_t i = 0; i < count; i++)
        rows += (R_xlen_t) (segments[i].end - segments[i].begin);
    return rows;
}

static SEXP alloc_for(const plan * p, R_xlen_t rows)
{
    switch (p->kind)
    {
        case KIND_INTEGER:
        case KIND_FACTOR: return Rf_allocVector(INTSXP, rows);
        case KIND_LOGICAL:
        case KIND_NA: return Rf_allocVector(LGLSXP, rows);
        case KIND_STRING:
        case KIND_UUID:
        case KIND_FIXED_STRING: return Rf_allocVector(STRSXP, rows);
        case KIND_RAW:
        case KIND_LIST:
        case KIND_MAP:
        case KIND_STRUCT: return Rf_allocVector(VECSXP, rows);
        default: return Rf_allocVector(REALSXP, rows);
    }
}

static void set_class(SEXP x, const char * first, const char * second)
{
    SEXP cls = PROTECT(Rf_allocVector(STRSXP, second ? 2 : 1));
    SET_STRING_ELT(cls, 0, Rf_mkChar(first));
    if (second)
        SET_STRING_ELT(cls, 1, Rf_mkChar(second));
    Rf_setAttrib(x, R_ClassSymbol, cls);
    UNPROTECT(1);
}

static void set_data_frame(SEXP x, SEXP names, R_xlen_t rows)
{
    Rf_setAttrib(x, R_NamesSymbol, names);
    SEXP row_names = PROTECT(Rf_allocVector(INTSXP, 2));
    INTEGER(row_names)[0] = NA_INTEGER;
    INTEGER(row_names)[1] = -(int) rows;
    Rf_setAttrib(x, R_RowNamesSymbol, row_names);
    set_class(x, "data.frame", NULL);
    UNPROTECT(1);
}

/* A String value with a NUL is binary, which an R string cannot hold: the column stays raw. */
static int strings_are_text(const segment * segments, size_t count)
{
    for (size_t s = 0; s < count; s++)
    {
        const char * values = chdb_api.column_values(segments[s].column);
        const uint64_t * offsets = chdb_api.column_offsets(segments[s].column);
        uint64_t start = offsets[segments[s].begin];
        uint64_t end = offsets[segments[s].end];
        if (end > start && memchr(values + start, 0, end - start))
            return 0;
    }
    return 1;
}

/* FixedString pads with NULs; a value with a NUL before its end is binary, and keeps the column raw. */
static int fixed_strings_are_text(const segment * segments, size_t count)
{
    for (size_t s = 0; s < count; s++)
    {
        const uint8_t * values = chdb_api.column_values(segments[s].column);
        uint32_t width = chdb_api.column_value_width(segments[s].column);
        for (uint64_t i = segments[s].begin; i < segments[s].end; i++)
        {
            const uint8_t * v = values + i * width;
            uint32_t used = width;
            while (used > 0 && v[used - 1] == 0)
                used--;
            if (memchr(v, 0, used))
                return 0;
        }
    }
    return 1;
}

static SEXP uuid_string(const uint8_t * b)
{
    char text[37];
    snprintf(text, sizeof text, "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x", b[0], b[1], b[2], b[3], b[4], b[5],
        b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]);
    return Rf_mkCharLenCE(text, 36, CE_UTF8);
}

/* The data frame of a STRUCT column's fields over the segments. */
static SEXP convert_struct(const segment * segments, size_t count, int bigint, R_xlen_t rows)
{
    size_t fields = count ? chdb_api.column_child_count(segments[0].column) : 0;
    SEXP out = PROTECT(Rf_allocVector(VECSXP, (R_xlen_t) fields));
    SEXP names = PROTECT(Rf_allocVector(STRSXP, (R_xlen_t) fields));
    segment * children = (segment *) R_alloc(count ? count : 1, sizeof(segment));
    for (size_t f = 0; f < fields; f++)
    {
        const char * child_type = chdb_api.column_type(chdb_api.column_child(segments[0].column, f));
        for (size_t s = 0; s < count; s++)
        {
            children[s].column = chdb_api.column_child(segments[s].column, f);
            children[s].begin = segments[s].begin;
            children[s].end = segments[s].end;
        }
        SET_VECTOR_ELT(out, (R_xlen_t) f, convert(children, count, child_type, bigint));
        const char * name = chdb_api.column_child_name(segments[0].column, f);
        char position[32];
        snprintf(position, sizeof position, "%u", (unsigned) (f + 1));
        SET_STRING_ELT(names, (R_xlen_t) f, Rf_mkCharCE(name ? name : position, CE_UTF8));
    }
    set_data_frame(out, names, rows);
    UNPROTECT(2);
    return out;
}

/* Copies the rows of the segments into one R vector of the plan's kind. */
static SEXP convert(const segment * segments, size_t count, const char * type, int bigint)
{
    uint32_t layout = count ? chdb_api.column_layout(segments[0].column) : 0;
    plan p = make_plan(type, layout, bigint);
    PROTECT(p.levels);
    R_xlen_t rows = segment_rows(segments, count);

    if (p.kind == KIND_STRUCT)
    {
        UNPROTECT(1);
        return convert_struct(segments, count, bigint, rows);
    }

    if ((p.kind == KIND_FIXED_STRING && !fixed_strings_are_text(segments, count))
        || (p.kind == KIND_STRING && !strings_are_text(segments, count)))
        p.kind = KIND_RAW;
    SEXP out = PROTECT(alloc_for(&p, rows));

    R_xlen_t at = 0;
    for (size_t s = 0; s < count; s++)
    {
        chdb_column column = segments[s].column;
        const void * values = chdb_api.column_values(column);
        const uint64_t * offsets = chdb_api.column_offsets(column);
        const uint8_t * null_map = chdb_api.column_null_map(column);
        uint32_t width = chdb_api.column_value_width(column);
        const char * child_type = NULL;
        chdb_column child = NULL;
        if (p.kind == KIND_LIST || p.kind == KIND_MAP)
        {
            child = chdb_api.column_child(column, 0);
            child_type = chdb_api.column_type(child);
        }

        for (uint64_t i = segments[s].begin; i < segments[s].end; i++, at++)
        {
            int is_null = null_map && null_map[i];
            switch (p.kind)
            {
                case KIND_INTEGER:
                    INTEGER(out)[at] = is_null ? NA_INTEGER : (int) value_double(values, layout, i);
                    break;
                case KIND_DOUBLE:
                case KIND_DATE:
                case KIND_POSIXCT:
                    REAL(out)[at] = is_null ? NA_REAL : value_double(values, layout, i) * p.scale;
                    break;
                case KIND_INTEGER64:
                {
                    int64_t v = is_null ? INT64_MIN : ((const int64_t *) values)[i];
                    memcpy(&REAL(out)[at], &v, sizeof v);
                    break;
                }
                case KIND_WIDE_DECIMAL:
                    REAL(out)[at] = is_null ? NA_REAL : wide_integer((const uint8_t *) values + i * width, width) * p.scale;
                    break;
                case KIND_LOGICAL:
                    LOGICAL(out)[at] = is_null ? NA_LOGICAL : ((const uint8_t *) values)[i] != 0;
                    break;
                case KIND_NA:
                    LOGICAL(out)[at] = NA_LOGICAL;
                    break;
                case KIND_FACTOR:
                {
                    int code = NA_INTEGER;
                    if (!is_null)
                    {
                        int v = (int) value_double(values, layout, i);
                        for (int l = 0; l < p.level_count; l++)
                            if (p.codes[l] == v)
                                code = l + 1;
                    }
                    INTEGER(out)[at] = code;
                    break;
                }
                case KIND_STRING:
                {
                    if (is_null)
                    {
                        SET_STRING_ELT(out, at, NA_STRING);
                        break;
                    }
                    uint64_t length = offsets[i + 1] - offsets[i];
                    if (length > INT_MAX)
                        Rf_error("a string of %.0f bytes is too long for R", (double) length);
                    SET_STRING_ELT(out, at, Rf_mkCharLenCE((const char *) values + offsets[i], (int) length, CE_UTF8));
                    break;
                }
                case KIND_UUID:
                    SET_STRING_ELT(out, at, is_null ? NA_STRING : uuid_string((const uint8_t *) values + i * 16));
                    break;
                case KIND_FIXED_STRING:
                {
                    if (is_null)
                    {
                        SET_STRING_ELT(out, at, NA_STRING);
                        break;
                    }
                    const char * v = (const char *) values + i * width;
                    uint32_t used = width;
                    while (used > 0 && v[used - 1] == 0)
                        used--;
                    SET_STRING_ELT(out, at, Rf_mkCharLenCE(v, (int) used, CE_UTF8));
                    break;
                }
                case KIND_RAW:
                {
                    if (is_null)
                        break; /* NULL */
                    /* Fixed-width values, or the bytes of a string. */
                    uint64_t start = offsets ? offsets[i] : i * width;
                    uint64_t length = offsets ? offsets[i + 1] - offsets[i] : width;
                    SEXP bytes = Rf_allocVector(RAWSXP, (R_xlen_t) length);
                    SET_VECTOR_ELT(out, at, bytes);
                    if (length)
                        memcpy(RAW(bytes), (const uint8_t *) values + start, length);
                    break;
                }
                case KIND_LIST:
                case KIND_MAP:
                {
                    segment element = {child, offsets[i], offsets[i + 1]};
                    SEXP value = PROTECT(convert(&element, 1, child_type, bigint));
                    if (p.kind == KIND_MAP)
                    {
                        /* key and value columns, as for an R map. */
                        SEXP names = PROTECT(Rf_allocVector(STRSXP, 2));
                        SET_STRING_ELT(names, 0, Rf_mkChar("key"));
                        SET_STRING_ELT(names, 1, Rf_mkChar("value"));
                        Rf_setAttrib(value, R_NamesSymbol, names);
                        UNPROTECT(1);
                    }
                    SET_VECTOR_ELT(out, at, value);
                    UNPROTECT(1);
                    break;
                }
                case KIND_STRUCT:
                    break;
            }
        }
    }

    switch (p.kind)
    {
        case KIND_DATE:
            set_class(out, "Date", NULL);
            break;
        case KIND_POSIXCT:
            set_class(out, "POSIXct", "POSIXt");
            Rf_setAttrib(out, Rf_install("tzone"), Rf_mkString(p.tz));
            break;
        case KIND_INTEGER64:
            set_class(out, "integer64", NULL);
            break;
        case KIND_FACTOR:
            Rf_setAttrib(out, R_LevelsSymbol, p.levels);
            set_class(out, "factor", NULL);
            break;
        default:
            break;
    }
    UNPROTECT(2);
    return out;
}

/* ---- query results ------------------------------------------------------------ */

typedef struct columns_query
{
    chdb_result * result;
    int bigint;
} columns_query;

static SEXP build_data_frame(void * data)
{
    const columns_query * q = (const columns_query *) data;
    const char * error = chdb_api.result_error(q->result);
    if (error)
        return chdb_error_value(error);

    int columns = chdb_api.result_column_count(q->result);
    uint64_t chunks = chdb_api.result_chunk_count(q->result);
    SEXP out = PROTECT(Rf_allocVector(VECSXP, columns));
    SEXP names = PROTECT(Rf_allocVector(STRSXP, columns));
    segment * segments = (segment *) R_alloc(chunks ? chunks : 1, sizeof(segment));
    R_xlen_t rows = 0;
    for (int c = 0; c < columns; c++)
    {
        for (uint64_t k = 0; k < chunks; k++)
        {
            segments[k].column = chdb_api.result_column(q->result, k, c);
            segments[k].begin = 0;
            segments[k].end = chdb_api.column_row_count(segments[k].column);
        }
        rows = segment_rows(segments, chunks);
        SET_VECTOR_ELT(out, c, convert(segments, chunks, chdb_api.result_column_type(q->result, c), q->bigint));
        const char * name = chdb_api.result_column_name(q->result, c);
        SET_STRING_ELT(names, c, Rf_mkCharCE(name ? name : "", CE_UTF8));
    }
    set_data_frame(out, names, rows);
    UNPROTECT(2);
    return out;
}

SEXP chdb_r_query_columns(SEXP ptr, SEXP query, SEXP bigint)
{
    chdb_connection conn = session_connection(ptr);
    require_host_columns();
    const char * sql = Rf_translateCharUTF8(STRING_ELT(query, 0));
    SEXP cont = PROTECT(R_MakeUnwindCont());

    chdb_result * result = chdb_api.query_columns_n(conn, sql, strlen(sql));
    if (!result)
        Rf_error("chDB returned no result");
    columns_query q = {result, Rf_asLogical(bigint) == TRUE};
    SEXP value = PROTECT(R_UnwindProtect(build_data_frame, &q, destroy_on_jump, result, cont));
    chdb_api.destroy_query_result(result);
    UNPROTECT(2);
    return value;
}

/* ---- registering data frames -------------------------------------------------- */

/* Pointer and length arrays for a character vector, kept alive in keep[0] and keep[1]; strings
 * that are neither UTF-8 nor ASCII are translated into keep[2]. */
static void string_views(SEXP x, chdb_column_source * source, SEXP keep)
{
    R_xlen_t n = XLENGTH(x);
    SEXP pointers = PROTECT(Rf_allocVector(RAWSXP, n * (R_xlen_t) sizeof(const char *)));
    SEXP lengths = PROTECT(Rf_allocVector(RAWSXP, n * (R_xlen_t) sizeof(int64_t)));
    SET_VECTOR_ELT(keep, 0, pointers);
    SET_VECTOR_ELT(keep, 1, lengths);
    const char ** p = (const char **) RAW(pointers);
    int64_t * l = (int64_t *) RAW(lengths);
    SEXP translated = R_NilValue;
    for (R_xlen_t i = 0; i < n; i++)
    {
        SEXP s = STRING_ELT(x, i);
        if (s == NA_STRING)
        {
            p[i] = NULL;
            l[i] = 0;
            continue;
        }
        cetype_t encoding = Rf_getCharCE(s);
        const char * chars = CHAR(s);
        int length = LENGTH(s);
        int ascii = 1;
        for (int k = 0; k < length && ascii; k++)
            ascii = (unsigned char) chars[k] < 0x80;
        if (!ascii && encoding != CE_UTF8 && encoding != CE_BYTES)
        {
            if (translated == R_NilValue)
            {
                translated = Rf_allocVector(STRSXP, n);
                SET_VECTOR_ELT(keep, 2, translated);
            }
            SET_STRING_ELT(translated, i, Rf_mkCharCE(Rf_translateCharUTF8(s), CE_UTF8));
            s = STRING_ELT(translated, i);
            chars = CHAR(s);
            length = LENGTH(s);
        }
        p[i] = chars;
        l[i] = length;
    }
    source->layout = CHDB_LAYOUT_STRING_VIEWS;
    source->values = n ? (const void *) p : NULL;
    source->lengths = n ? l : NULL;
    UNPROTECT(2);
}

static const char * attribute_string(SEXP x, const char * name)
{
    SEXP value = Rf_getAttrib(x, Rf_install(name));
    if (TYPEOF(value) != STRSXP || XLENGTH(value) < 1 || STRING_ELT(value, 0) == NA_STRING)
        return "";
    return Rf_translateCharUTF8(STRING_ELT(value, 0));
}

/* data: the data frame's columns as a list; names: theirs. Returns what must stay alive while the
 * table is registered, or a "chdb_error" list. */
SEXP chdb_r_register(SEXP ptr, SEXP name, SEXP data, SEXP names)
{
    chdb_connection conn = session_connection(ptr);
    require_host_columns();
    R_xlen_t columns = XLENGTH(data);
    R_xlen_t rows = columns ? XLENGTH(VECTOR_ELT(data, 0)) : 0;

    /* Per column: the vector, and up to three buffers its descriptor points into. */
    SEXP keep = PROTECT(Rf_allocVector(VECSXP, columns));
    chdb_column_source * sources = (chdb_column_source *) R_alloc(columns ? (size_t) columns * 2 : 1, sizeof(chdb_column_source));
    const chdb_column_source ** pointers = (const chdb_column_source **) R_alloc(columns ? (size_t) columns : 1, sizeof(void *));
    memset(sources, 0, (size_t) (columns ? columns * 2 : 1) * sizeof(chdb_column_source));

    for (R_xlen_t c = 0; c < columns; c++)
    {
        SEXP x = VECTOR_ELT(data, c);
        SEXP held = PROTECT(Rf_allocVector(VECSXP, 4));
        SET_VECTOR_ELT(held, 3, x);
        SET_VECTOR_ELT(keep, c, held);
        UNPROTECT(1);

        chdb_column_source * source = &sources[c];
        source->struct_size = sizeof *source;
        source->name = Rf_translateCharUTF8(STRING_ELT(names, c));
        pointers[c] = source;
        const int empty = XLENGTH(x) == 0;

        switch (TYPEOF(x))
        {
            case INTSXP:
                source->layout = CHDB_LAYOUT_INT32;
                source->values = empty ? NULL : (const void *) INTEGER(x);
                source->null_encoding = CHDB_NULLS_SENTINEL;
                source->null_sentinel = NA_INTEGER;
                if (Rf_inherits(x, "factor"))
                {
                    /* Codes into the levels, from 1. */
                    SEXP levels = Rf_getAttrib(x, R_LevelsSymbol);
                    if (TYPEOF(levels) != STRSXP)
                        Rf_error("the factor `%s` has no levels", source->name);
                    SEXP level_keep = PROTECT(Rf_allocVector(VECSXP, 3));
                    SET_VECTOR_ELT(held, 0, level_keep);
                    UNPROTECT(1);
                    chdb_column_source * dictionary = &sources[columns + c];
                    dictionary->struct_size = sizeof *dictionary;
                    string_views(levels, dictionary, level_keep);
                    source->layout = CHDB_LAYOUT_DICTIONARY;
                    source->code_layout = CHDB_LAYOUT_INT32;
                    source->code_base = 1;
                    source->dictionary = dictionary;
                    source->dictionary_size = (uint64_t) XLENGTH(levels);
                }
                else if (Rf_inherits(x, "Date"))
                {
                    source->type = "Nullable(Date32)";
                    source->time_unit = CHDB_TIME_DAYS;
                }
                break;
            case LGLSXP:
                source->layout = CHDB_LAYOUT_INT32;
                source->values = empty ? NULL : (const void *) LOGICAL(x);
                source->type = "Nullable(Bool)";
                source->null_encoding = CHDB_NULLS_SENTINEL;
                source->null_sentinel = NA_LOGICAL;
                break;
            case REALSXP:
                source->layout = CHDB_LAYOUT_FLOAT64;
                source->values = empty ? NULL : (const void *) REAL(x);
                source->null_encoding = CHDB_NULLS_NAN;
                if (Rf_inherits(x, "integer64"))
                {
                    /* bit64 keeps int64 bits in a double vector. */
                    source->layout = CHDB_LAYOUT_INT64;
                    source->null_encoding = CHDB_NULLS_SENTINEL;
                    source->null_sentinel = INT64_MIN;
                    source->type = "Nullable(Int64)";
                }
                else if (Rf_inherits(x, "Date"))
                {
                    source->type = "Nullable(Date32)";
                    source->time_unit = CHDB_TIME_DAYS;
                }
                else if (Rf_inherits(x, "POSIXct"))
                {
                    const char * tz = attribute_string(x, "tzone");
                    size_t size = strlen(tz) * 2 + sizeof "Nullable(DateTime64(6, ''))";
                    char * type = R_alloc(size, 1);
                    if (*tz)
                    {
                        /* Escape quotes and backslashes for the type name. */
                        char * escaped = R_alloc(strlen(tz) * 2 + 1, 1);
                        size_t n = 0;
                        for (const char * t = tz; *t; t++)
                        {
                            if (*t == '\'' || *t == '\\')
                                escaped[n++] = '\\';
                            escaped[n++] = *t;
                        }
                        escaped[n] = '\0';
                        snprintf(type, size, "Nullable(DateTime64(6, '%s'))", escaped);
                    }
                    else
                        snprintf(type, size, "Nullable(DateTime64(6))");
                    source->type = type;
                    source->time_unit = CHDB_TIME_SECONDS;
                }
                break;
            case STRSXP:
            {
                SEXP string_keep = PROTECT(Rf_allocVector(VECSXP, 3));
                SET_VECTOR_ELT(held, 0, string_keep);
                UNPROTECT(1);
                string_views(x, source, string_keep);
                source->null_encoding = CHDB_NULLS_NULL_POINTER;
                break;
            }
            default:
                Rf_error("column `%s` is a %s, which chdb_register() cannot register; convert it to an atomic vector",
                    source->name, Rf_type2char(TYPEOF(x)));
        }
        if (XLENGTH(x) != rows)
            Rf_error("column `%s` has %.0f rows, not %.0f", source->name, (double) XLENGTH(x), (double) rows);
    }

    const char * table = Rf_translateCharUTF8(STRING_ELT(name, 0));
    /* Queries on a session run one at a time, so once the table is unregistered nothing reads the
     * vectors: the R side keeps them until then, and chDB needs no destroy callback. */
    chdb_result * result = chdb_api.register_table(conn, table, pointers, (size_t) columns, (uint64_t) rows, NULL, NULL);
    if (!result)
        Rf_error("chDB returned no result");
    const char * error = chdb_api.result_error(result);
    SEXP value = keep;
    if (error)
    {
        /* Copy the message before the result goes. */
        char * message = R_alloc(strlen(error) + 1, 1);
        strcpy(message, error);
        chdb_api.destroy_query_result(result);
        value = chdb_error_value(message);
    }
    else
        chdb_api.destroy_query_result(result);
    UNPROTECT(1);
    return value;
}

SEXP chdb_r_unregister(SEXP ptr, SEXP name)
{
    chdb_connection conn = session_connection(ptr);
    require_host_columns();
    chdb_result * result = chdb_api.unregister_table(conn, Rf_translateCharUTF8(STRING_ELT(name, 0)));
    if (!result)
        Rf_error("chDB returned no result");
    const char * error = chdb_api.result_error(result);
    SEXP value = R_NilValue;
    if (error)
    {
        char * message = R_alloc(strlen(error) + 1, 1);
        strcpy(message, error);
        chdb_api.destroy_query_result(result);
        return chdb_error_value(message);
    }
    chdb_api.destroy_query_result(result);
    return value;
}
