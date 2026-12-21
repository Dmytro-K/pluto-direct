/* SPDX-License-Identifier: BSD-2-Clause */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "platform.h"
#include "sigmf.h"

#define DATA_EXTENSION ".sigmf-data"
#define META_BYTES_MAX (1u << 20) /* more is not metadata of a capture */

int sigmf_is_data(const char *path)
{
    const size_t len = strlen(path);
    const size_t n = strlen(DATA_EXTENSION);

    return (len > n) && (0 == strcmp(path + len - n, DATA_EXTENSION));
}

void sigmf_meta_path(const char *data_path, char *buffer, size_t size)
{
    if (sigmf_is_data(data_path))
    {
        snprintf(buffer, size, "%.*s.sigmf-meta",
                 (int)(strlen(data_path) - strlen(DATA_EXTENSION)), data_path);
        return;
    }
    snprintf(buffer, size, "%s.sigmf-meta", data_path);
}

/* the name without its directory */
static const char *path_base(const char *path)
{
    const char *base = strrchr(path, '/');

#if defined(_WIN32)
    const char *back = strrchr(path, '\\');

    base = ((NULL == base) || ((NULL != back) && (back > base))) ? back : base;
#endif
    return NULL == base ? path : base + 1;
}

static void json_string(FILE *out, const char *text)
{
    fputc('"', out);
    for (const unsigned char *p = (const unsigned char *)text; '\0' != *p; ++p)
    {
        if (('"' == *p) || ('\\' == *p))
        {
            fprintf(out, "\\%c", *p);
        }
        else if (0x20 > *p)
        {
            fprintf(out, "\\u%04x", *p);
        }
        else
        {
            fputc(*p, out);
        }
    }
    fputc('"', out);
}

int sigmf_write(const char *data_path, const sigmf_meta_t *m)
{
    char path[1024];
    char datetime[64] = "";
    const struct tm *utc = gmtime(&m->start.tv_sec);
    FILE *out = NULL;
    int failed = 0;

    sigmf_meta_path(data_path, path, sizeof(path));
    out = plat_fopen(path, "wb");
    if (NULL == out)
    {
        fprintf(stderr, "iqnet: cannot write %s: %s\n", path, strerror(errno));
        return -1;
    }
    if (NULL != utc)
    {
        char seconds[32];

        strftime(seconds, sizeof(seconds), "%Y-%m-%dT%H:%M:%S", utc);
        snprintf(datetime, sizeof(datetime), "%s.%06ldZ", seconds, m->start.tv_nsec / 1000L);
    }
    fprintf(out, "{\n  \"global\": {\n");
    fprintf(out, "    \"core:datatype\": ");
    json_string(out, m->datatype);
    fprintf(out, ",\n    \"core:version\": \"1.2.0\",\n");
    if (0.0 < m->rate)
    {
        fprintf(out, "    \"core:sample_rate\": %.10g,\n", m->rate);
    }
    fprintf(out, "    \"core:num_channels\": %u,\n", m->channels_n);
    if (!sigmf_is_data(data_path))
    {
        fprintf(out, "    \"core:dataset\": ");
        json_string(out, path_base(data_path));
        fprintf(out, ",\n");
    }
    if (NULL != m->description)
    {
        fprintf(out, "    \"core:description\": ");
        json_string(out, m->description);
        fprintf(out, ",\n");
    }
    fprintf(out, "    \"core:hw\": \"PlutoSky Rev.2 (AD9361) with pluto-direct\",\n");
    fprintf(out, "    \"core:recorder\": \"iqnet\"\n  },\n");
    fprintf(out, "  \"captures\": [\n    {\n      \"core:sample_start\": 0");
    if (0.0 < m->freq)
    {
        fprintf(out, ",\n      \"core:frequency\": %.10g", m->freq);
    }
    if ('\0' != datetime[0])
    {
        fprintf(out, ",\n      \"core:datetime\": \"%s\"", datetime);
    }
    fprintf(out, "\n    }\n  ],\n  \"annotations\": [");
    if (0 != m->gaps)
    {
        fprintf(out,
                "\n    {\n      \"core:sample_start\": 0,\n      \"core:sample_count\": %llu,\n"
                "      \"core:comment\": \"%llu samples per channel were lost in %llu gaps\"\n"
                "    }\n  ",
                (unsigned long long)m->samples, (unsigned long long)m->lost,
                (unsigned long long)m->gaps);
    }
    fprintf(out, "]\n}\n");
    failed = ferror(out);
    if ((0 != fclose(out)) || (0 != failed))
    {
        fprintf(stderr, "iqnet: cannot write %s\n", path);
        return -1;
    }
    return 0;
}

/* the text after "key": in a JSON object; NULL if there is none */
static const char *json_value(const char *text, const char *key)
{
    const size_t n = strlen(key);

    for (const char *p = strstr(text, key); NULL != p; p = strstr(p + 1, key))
    {
        const char *v = p + n;

        if ((p == text) || ('"' != p[-1]) || ('"' != *v))
        {
            continue;
        }
        for (++v; (' ' == *v) || ('\t' == *v) || ('\r' == *v) || ('\n' == *v); ++v)
        {
            ;
        }
        if (':' != *v)
        {
            continue;
        }
        for (++v; (' ' == *v) || ('\t' == *v) || ('\r' == *v) || ('\n' == *v); ++v)
        {
            ;
        }
        return v;
    }
    return NULL;
}

static void info_parse(const char *text, sigmf_info_t *info)
{
    const char *v = json_value(text, "core:datatype");

    if ((NULL != v) && ('"' == *v))
    {
        const size_t n = strcspn(v + 1, "\"");

        if (n < sizeof(info->datatype))
        {
            memcpy(info->datatype, v + 1, n);
            info->datatype[n] = '\0';
        }
    }
    v = json_value(text, "core:num_channels");
    if ((NULL != v) && ('0' <= *v) && ('9' >= *v))
    {
        const unsigned long n = strtoul(v, NULL, 10);

        info->channels_n = 65535ul < n ? 65535u : (uint32_t)n;
    }
}

int sigmf_read(const char *data_path, sigmf_info_t *info, char *meta_path, size_t size)
{
    char *text = NULL;
    FILE *f = NULL;
    size_t n = 0;

    *info = (sigmf_info_t){{0}, 0};
    sigmf_meta_path(data_path, meta_path, size);
    f = plat_fopen(meta_path, "rb");
    if ((NULL == f) && sigmf_is_data(data_path))
    {
        char other[1024]; /* as rx names it for a data file of another name */

        snprintf(other, sizeof(other), "%s.sigmf-meta", data_path);
        f = plat_fopen(other, "rb");
        if (NULL != f)
        {
            snprintf(meta_path, size, "%s", other);
        }
    }
    if (NULL == f)
    {
        return -1;
    }
    text = malloc(META_BYTES_MAX + 1u);
    if (NULL == text)
    {
        fclose(f);
        return -1;
    }
    n = fread(text, 1, META_BYTES_MAX, f);
    text[n] = '\0';
    fclose(f);
    info_parse(text, info);
    free(text);
    return 0;
}
