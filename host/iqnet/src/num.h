/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * Numbers on the command line: SI suffixes (433.92M, 2.4G, 250k), durations and sizes. A small m
 * would be milli, so it is refused rather than taken for M.
 */
#ifndef IQNET_NUM_H
#define IQNET_NUM_H

#include <stddef.h>
#include <stdint.h>

/**
 * A real number with an optional suffix k, M or G (10^3, 10^6, 10^9) and an optional unit
 * after it, which is compared without case ("433.92MHz", "30.72M", "1e6").
 * @param unit accepted unit, e.g. "Hz"; NULL = none
 * @return 0, or -1 if the text is not such a number
 */
int num_parse_si(const char *text, const char *unit, double *value);

/**
 * One or two numbers separated by a comma, each as num_parse_si() takes it.
 * @return how many (1 or 2), or -1
 */
int num_parse_pair(const char *text, const char *unit, double values[2]);

/**
 * A whole count with an optional suffix k, M, G (decimal) or Ki, Mi, Gi (binary): "1M",
 * "1.5k", "64Mi". The result must be a whole number.
 * @return 0, or -1
 */
int num_parse_count(const char *text, uint64_t *value);

/**
 * A duration: seconds, or a number with the unit ms, s, min or h ("10", "2.5s", "500ms").
 * @return 0, or -1
 */
int num_parse_duration(const char *text, double *seconds);

/**
 * A whole number in [min, max], decimal.
 * @return 0, or -1
 */
int num_parse_uint(const char *text, uint32_t min, uint32_t max, uint32_t *value);

/** Writes the value with an SI prefix and the unit: "433.92 MHz", "30.72 MSPS". */
void num_format(char *buffer, size_t size, double value, const char *unit);

#endif /* IQNET_NUM_H */
