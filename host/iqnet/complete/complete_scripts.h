/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * The wrapper scripts of the shells, embedded at build time: CMake generates complete_scripts.c
 * from the templates in shells/ (see COMPLETE_SHELLS in CMakeLists.txt).
 */
#ifndef COMPLETE_SCRIPTS_H
#define COMPLETE_SCRIPTS_H

typedef struct
{
    const char *shell; /* name given to "<program> completion <shell>" */
    const char *text;  /* the template, with @CPL_PROGRAM@ and @CPL_IDENT@ placeholders */
} cpl_script_t;

/** All wrappers; ends with {NULL, NULL}. */
extern const cpl_script_t cpl_scripts[];

/** The names of cpl_scripts, NULL terminated. */
extern const char *const cpl_script_names[];

#endif /* COMPLETE_SCRIPTS_H */
