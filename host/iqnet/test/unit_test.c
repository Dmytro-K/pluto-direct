/* SPDX-License-Identifier: BSD-2-Clause */
/* Parts of iqnet that need no board: numbers, file formats, generators. */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "iqnet.h"

#include "format.h"
#include "gen.h"
#include "num.h"

static int failures;

#define CHECK(cond)                                                                               \
    do                                                                                            \
    {                                                                                             \
        if (!(cond))                                                                              \
        {                                                                                         \
            ++failures;                                                                           \
            fprintf(stderr, "FAIL %s:%d %s\n", __FILE__, __LINE__, #cond);                        \
        }                                                                                         \
    } while (0)

static int si_is(const char *text, const char *unit, double expected)
{
    double v = 0.0;

    return (0 == num_parse_si(text, unit, &v)) && (fabs(v - expected) <= 1e-9 * fabs(expected));
}

static int count_is(const char *text, uint64_t expected)
{
    uint64_t v = 0;

    return (0 == num_parse_count(text, &v)) && (v == expected);
}

static int duration_is(const char *text, double expected)
{
    double v = 0.0;

    return (0 == num_parse_duration(text, &v)) && (fabs(v - expected) < 1e-12);
}

static void numbers_test(void)
{
    double v = 0.0;
    double pair[2] = {0.0, 0.0};
    uint32_t u = 0;
    uint64_t c = 0;
    char text[48];

    CHECK(si_is("433.92M", "Hz", 433.92e6));
    CHECK(si_is("433.92MHz", "Hz", 433.92e6));
    CHECK(si_is("2.4G", "Hz", 2.4e9));
    CHECK(si_is("2.4ghz", "Hz", 2.4e9));
    CHECK(si_is("250k", "Hz", 250e3));
    CHECK(si_is("250K", NULL, 250e3));
    CHECK(si_is("1e6", NULL, 1e6));
    CHECK(si_is("-100k", "Hz", -100e3));
    CHECK(si_is("30.72Msps", "sps", 30.72e6));
    CHECK(0 != num_parse_si("433.92m", "Hz", &v)); /* milli is no frequency */
    CHECK(0 != num_parse_si("", NULL, &v));
    CHECK(0 != num_parse_si("1x", NULL, &v));
    CHECK(0 != num_parse_si("nan", NULL, &v));
    CHECK(0 != num_parse_si(" 1", NULL, &v));
    CHECK(0 != num_parse_si("1M ", NULL, &v));

    CHECK(1 == num_parse_pair("30", "dB", pair) && 30.0 == pair[0]);
    CHECK(2 == num_parse_pair("30,40.5", "dB", pair) && 30.0 == pair[0] && 40.5 == pair[1]);
    CHECK(2 == num_parse_pair("-250k,1M", "Hz", pair) && -250e3 == pair[0] && 1e6 == pair[1]);
    CHECK(-1 == num_parse_pair("30,", "dB", pair));

    CHECK(count_is("1000", 1000));
    CHECK(count_is("2.5M", 2500000));
    CHECK(count_is("1k", 1000));
    CHECK(count_is("64Mi", 64u << 20));
    CHECK(count_is("64MiB", 64u << 20));
    CHECK(count_is("1Gi", 1u << 30));
    CHECK(count_is("18446744073709551615", 18446744073709551615ull));
    CHECK(0 != num_parse_count("1.5", &c));
    CHECK(0 != num_parse_count("-1", &c));
    CHECK(0 != num_parse_count("1x", &c));

    CHECK(duration_is("10", 10.0));
    CHECK(duration_is("2.5s", 2.5));
    CHECK(duration_is("500ms", 0.5));
    CHECK(duration_is("2min", 120.0));
    CHECK(duration_is("1h", 3600.0));
    CHECK(0 != num_parse_duration("-1", &v));
    CHECK(0 != num_parse_duration("1d", &v));

    CHECK(0 == num_parse_uint("1440", 24, 8952, &u) && 1440 == u);
    CHECK(0 != num_parse_uint("9000", 24, 8952, &u));
    CHECK(0 != num_parse_uint("12a", 0, 100, &u));

    num_format(text, sizeof(text), 433.92e6, "Hz");
    CHECK(0 == strcmp(text, "433.92 MHz"));
    num_format(text, sizeof(text), 30.72e6, "SPS");
    CHECK(0 == strcmp(text, "30.72 MSPS"));
    num_format(text, sizeof(text), 30, "dB");
    CHECK(0 == strcmp(text, "30 dB"));
}

static void formats_test(void)
{
    int16_t a[4] = {1, 2, 3, 4};
    int16_t b[4] = {5, 6, 7, 8};
    void *planes[2] = {a, b};
    uint8_t scratch[16];
    int16_t back_a[4];
    int16_t back_b[4];
    void *back[2] = {back_a, back_b};
    const int16_t expected[8] = {1, 2, 5, 6, 3, 4, 7, 8};
    const uint8_t *out = NULL;
    int8_t s8[4] = {-128, -1, 0, 127};
    void *planes8[1] = {s8};

    CHECK(NULL != format_find("cs16") && NULL == format_find("cs32"));
    CHECK(format_guess("x.cf32") == format_find("cf32"));
    CHECK(format_guess("x.cfile") == format_find("cf32"));
    CHECK(format_guess("dir.cs8/x") == NULL);
    CHECK(format_guess("x.cu8") == format_find("cu8"));
    CHECK(IQNET_FORMAT_CS8 == format_find("cu8")->library);
    CHECK(3 == format_find("cs12")->sample_bytes && NULL == format_find("cs12")->sigmf);
    CHECK(format_find_sigmf("ci16_le") == format_find("cs16"));
    CHECK(format_find_sigmf("ci8") == format_find("cs8"));
    CHECK(format_find_sigmf("cu8") == format_find("cu8"));
    CHECK(format_find_sigmf("cf32_le") == format_find("cf32"));
    CHECK(format_find_sigmf("ci16_be") == NULL && format_find_sigmf("") == NULL);

    CHECK(0 == strcmp(format_wire_name(IQNET_WIRE_CS8), "cs8") &&
          0 == strcmp(format_wire_name(IQNET_WIRE_AD8), "ad8-b32") &&
          0 == strcmp(format_wire_name(IQNET_WIRE_AD6), "ad6-b32"));
    CHECK(360 == format_wire_samples(IQNET_WIRE_CS16, 1, 1440) &&
          240 == format_wire_samples(IQNET_WIRE_CS12, 2, 1440) &&
          640 == format_wire_samples(IQNET_WIRE_AD8, 1, 1320) &&
          384 == format_wire_samples(IQNET_WIRE_AD6, 2, 1200));
    CHECK(1440 == format_wire_payload(IQNET_WIRE_CS16, 1, 0) &&
          8928 == format_wire_payload(IQNET_WIRE_CS12, 2, 8952) &&
          1320 == format_wire_payload(IQNET_WIRE_AD8, 2, 0) &&
          8400 == format_wire_payload(IQNET_WIRE_AD6, 1, 8952) &&
          264 == format_wire_payload(IQNET_WIRE_AD8, 1, 24));

    /* two channels alternate, A first, one I/Q pair each */
    out = format_to_file(format_find("cs16"), planes, 2, 2, scratch);
    CHECK(out == scratch && 0 == memcmp(scratch, expected, sizeof(expected)));
    memcpy(scratch, expected, sizeof(expected));
    format_from_file(format_find("cs16"), scratch, 2, 2, back);
    CHECK(0 == memcmp(back_a, a, sizeof(a)) && 0 == memcmp(back_b, b, sizeof(b)));

    /* one channel: the plane itself; cu8 is the sign bit flipped */
    out = format_to_file(format_find("cu8"), planes8, 1, 2, scratch);
    CHECK(out == (const uint8_t *)s8 && 0 == out[0] && 127 == out[1] && 128 == out[2] &&
          255 == out[3]);
    format_from_file(format_find("cu8"), (uint8_t *)s8, 1, 2, planes8);
    CHECK(-128 == s8[0] && -1 == s8[1] && 0 == s8[2] && 127 == s8[3]);
}

/* the pattern of iqcmp.py: pattern_iq() and pattern_number() */
static void pattern_test(void)
{
    const double cycles[2] = {1.0 / 64, -1.0 / 64};
    int16_t a[2 * 64];
    int16_t b[2 * 64];
    int16_t *planes[2] = {a, b};
    gen_t g;

    for (uint64_t n = 0; n < 70000; n += 7)
    {
        int16_t iq[2];
        const long i = (long)(n & 0xfff);
        const long q = (long)((2731 * n + (n >> 12) + 0x5a5) & 0xfff);

        gen_pattern_sample(n, 0, 2047, iq);
        CHECK(iq[0] == (int16_t)((i ^ 0x800) - 0x800) && iq[1] == (int16_t)((q ^ 0x800) - 0x800));
        gen_pattern_sample(n, 1, 2047, iq);
        CHECK(iq[0] == (int16_t)~((i ^ 0x800) - 0x800));
        gen_pattern_sample(n, 0, 127, iq);
        CHECK(iq[0] == (int8_t)(uint8_t)n &&
              iq[1] == (int8_t)(uint8_t)(171 * n + (n >> 8) + 0x5a));
    }

    /* CS16 for the library: the wire value shifted to the top, both channels */
    CHECK(0 == gen_init(&g, GEN_PATTERN, IQNET_WIRE_CS8, 2, cycles, 0.5));
    gen_fill(&g, planes, 64);
    for (int k = 0; k < 64; ++k)
    {
        int16_t iq[2];

        gen_pattern_sample((uint64_t)k, 0, 127, iq);
        CHECK(a[2 * k] == iq[0] * 256 && a[2 * k + 1] == iq[1] * 256);
        gen_pattern_sample((uint64_t)k, 1, 127, iq);
        CHECK(b[2 * k] == iq[0] * 256);
    }
    gen_free(&g);

    /* the tone of iqnet_tx: a quarter period at 1/64 cycles per sample is 16 samples */
    CHECK(0 == gen_init(&g, GEN_TONE, IQNET_WIRE_CS16, 1, cycles, 0.5));
    gen_fill(&g, planes, 64);
    CHECK(16384 == a[0] && 0 == a[1] && 0 == a[32] && 16384 == a[33]);
    gen_free(&g);
    CHECK(0 == gen_init(&g, GEN_TONE, IQNET_WIRE_CS12, 1, cycles, 1.0));
    gen_fill(&g, planes, 64);
    CHECK(2047 * 16 == a[0] && 0 == a[1]);
    gen_free(&g);
}

int main(void)
{
    numbers_test();
    formats_test();
    pattern_test();
    if (0 != failures)
    {
        fprintf(stderr, "%d failures\n", failures);
        return EXIT_FAILURE;
    }
    printf("all passed\n");
    return EXIT_SUCCESS;
}
