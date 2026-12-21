/* SPDX-License-Identifier: BSD-2-Clause */
#include <ctype.h>
#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "num.h"

/* comparison without case, ASCII only */
static int text_equal_nocase(const char *a, const char *b)
{
    for (; ('\0' != *a) && ('\0' != *b); ++a, ++b)
    {
        if (tolower((unsigned char)*a) != tolower((unsigned char)*b))
        {
            return 0;
        }
    }
    return *a == *b;
}

/* the decimal prefix at *end, which is moved past it; 1 if there is none */
static double prefix_take(const char **end)
{
    switch (**end)
    {
        case 'k':
        case 'K':
            ++*end;
            return 1e3;
        case 'M':
            ++*end;
            return 1e6;
        case 'g':
        case 'G':
            ++*end;
            return 1e9;
        default:
            return 1.0;
    }
}

int num_parse_si(const char *text, const char *unit, double *value)
{
    const char *end = NULL;
    double v = 0.0;

    if ((NULL == text) || ('\0' == *text) || isspace((unsigned char)*text))
    {
        return -1;
    }
    errno = 0;
    v = strtod(text, (char **)&end);
    if ((end == text) || (0 != errno) || !isfinite(v))
    {
        return -1;
    }
    v *= prefix_take(&end);
    if (('\0' != *end) && ((NULL == unit) || !text_equal_nocase(end, unit)))
    {
        return -1;
    }
    *value = v;
    return 0;
}

int num_parse_pair(const char *text, const char *unit, double values[2])
{
    const char *comma = strchr(text, ',');
    char first[64];
    size_t len = 0;

    if (NULL == comma)
    {
        return 0 == num_parse_si(text, unit, &values[0]) ? 1 : -1;
    }
    len = (size_t)(comma - text);
    if (sizeof(first) <= len)
    {
        return -1;
    }
    memcpy(first, text, len);
    first[len] = '\0';
    if ((0 != num_parse_si(first, unit, &values[0])) ||
        (0 != num_parse_si(comma + 1, unit, &values[1])))
    {
        return -1;
    }
    return 2;
}

int num_parse_count(const char *text, uint64_t *value)
{
    const char *end = NULL;
    double v = 0.0;
    double scale = 1.0;
    unsigned long long whole = 0;

    if ((NULL == text) || !isdigit((unsigned char)*text))
    {
        return -1;
    }
    errno = 0;
    whole = strtoull(text, (char **)&end, 10);
    if (0 != errno)
    {
        return -1;
    }
    v = (double)whole;
    if (('.' == *end) || ('e' == *end) || ('E' == *end))
    {
        v = strtod(text, (char **)&end);
        if (!isfinite(v))
        {
            return -1;
        }
    }
    scale = prefix_take(&end);
    if ((1.0 != scale) && ('i' == *end))
    {
        scale = 1e3 == scale ? 1024.0 : 1e6 == scale ? 1048576.0 : 1073741824.0;
        ++end;
    }
    if ('B' == *end)
    {
        ++end;
    }
    if ('\0' != *end)
    {
        return -1;
    }
    if ((1.0 == scale) && (v == (double)whole))
    {
        *value = whole; /* exact also above 2^53 */
        return 0;
    }
    v *= scale;
    if ((0.0 > v) || (9.2e18 < v) || (floor(v) != v))
    {
        return -1;
    }
    *value = (uint64_t)v;
    return 0;
}

int num_parse_duration(const char *text, double *seconds)
{
    static const struct
    {
        const char *name;
        double seconds;
    } units[] = {{"", 1.0}, {"s", 1.0}, {"ms", 1e-3}, {"min", 60.0}, {"h", 3600.0}};
    const char *end = NULL;
    double v = 0.0;

    if ((NULL == text) || ('\0' == *text) || isspace((unsigned char)*text))
    {
        return -1;
    }
    errno = 0;
    v = strtod(text, (char **)&end);
    if ((end == text) || (0 != errno) || !isfinite(v) || (0.0 > v))
    {
        return -1;
    }
    for (size_t i = 0; i < sizeof(units) / sizeof(units[0]); ++i)
    {
        if (0 == strcmp(end, units[i].name))
        {
            *seconds = v * units[i].seconds;
            return 0;
        }
    }
    return -1;
}

int num_parse_uint(const char *text, uint32_t min, uint32_t max, uint32_t *value)
{
    char *end = NULL;
    unsigned long v = 0;

    if ((NULL == text) || !isdigit((unsigned char)*text))
    {
        return -1;
    }
    errno = 0;
    v = strtoul(text, &end, 10);
    if ((0 != errno) || ('\0' != *end) || (min > v) || (max < v))
    {
        return -1;
    }
    *value = (uint32_t)v;
    return 0;
}

void num_format(char *buffer, size_t size, double value, const char *unit)
{
    static const struct
    {
        double scale;
        const char *prefix;
    } prefixes[] = {{1e9, "G"}, {1e6, "M"}, {1e3, "k"}};
    const double magnitude = fabs(value);

    for (size_t i = 0; i < sizeof(prefixes) / sizeof(prefixes[0]); ++i)
    {
        if (prefixes[i].scale <= magnitude)
        {
            snprintf(buffer, size, "%.7g %s%s", value / prefixes[i].scale, prefixes[i].prefix,
                     unit);
            return;
        }
    }
    snprintf(buffer, size, "%.7g %s", value, unit);
}
