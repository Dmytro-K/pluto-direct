# complete: shell completion for getopt-plus programs

A generic module: it knows nothing of the program that uses it. The program describes its
commands with its getopt-plus `arg_t` tables plus a hint table per command (`complete.h`), so no
option is described twice. Each shell has a short wrapper in `shells/` that holds no knowledge of
commands or options: it asks the program, like cobra does.

## Protocol

The wrapper runs

```
<program> __complete <shell> -- <word0> ... <wordN>
```

where `word0` is the program and `wordN` the word under the cursor, cut at the cursor and
possibly empty. The program passes the words to `cpl_complete()`, which prints one candidate per
line, `value` or `value<TAB>description`, already narrowed to `wordN`, and last a line
`:<directive>`, a decimal mask:

| Bit | Meaning                                                                      |
| --- | ---------------------------------------------------------------------------- |
| 1   | no space after the value                                                     |
| 2   | file names, completed by the shell; the candidate lines are glob patterns that narrow them (`*.cs16`), directories are always offered |
| 4   | directory names, completed by the shell                                      |
| 8   | host names, completed by the shell                                           |
| 16  | no file names as a fallback when there is no candidate                       |

With bit 2, 4 or 8 and a word `-...=value`, the shell completes the part after the first `=`.

The command line is read the way `getopt_long` reads it: combined short options (`-vH`), a
required value attached or in the next word, an optional value only attached (`-l9`,
`--level=9`), unambiguous abbreviations of long options, `--` ends the options, `-h`/`--help` in
every table (getopt-plus adds them). Global options come before the command. An option is not
offered again unless its hint says `repeatable`. A hint names an option by its long name, or by
its letter for an option without one; `pattern` may list several globs separated by blanks.

## Wrappers

`<program> completion <shell>` prints the wrapper with the program name filled in (`cpl_script()`;
`@CPL_PROGRAM@` is the name, `@CPL_IDENT@` the name as an identifier).

- bash 4 or later, with or without the bash-completion package: `source <(prog completion bash)`
- zsh: install as `_prog` in a directory of `$fpath`, or `source <(prog completion zsh)` after
  `compinit`
- PowerShell 5.1 and 7: `prog completion powershell | Out-String | Invoke-Expression`

The words the program gets are those of the command line without quoting. Redirections are the
shell's: the bash wrapper completes file names after `>`, `<`, `2>`, `>>`, `<<<`, ... itself and
leaves the operators and their targets out of the words (zsh does both on its own). bash splits
a word at an unquoted `:` or `=` (`COMP_WORDBREAKS`); the wrapper joins the parts again and
returns only the part readline replaces. PowerShell splits some words without a blank in them
(`--host=192.168.1.20` is `--host=192` and `.168.1.20`); its wrapper joins elements that touch.

`complete_install(<program>)` (CMake) installs the wrappers into
`share/bash-completion/completions/<program>`, `share/zsh/site-functions/_<program>` and (PowerShell
has no place for completions) `share/<program>/<program>.ps1`. `complete_generate(<program>
<directory> <variable>)` only writes them. The files are made at configure time, so cross builds
need not run the program.

Adding a shell: a template in `shells/` and one line in `COMPLETE_SHELLS` of `CMakeLists.txt`.
The tests take the list of shells from `COMPLETE_SHELLS` too. The build strips carriage returns
from the templates, and `../.gitattributes` keeps them LF in a Windows checkout.

## Tests

```
cmake -G Ninja -S host/iqnet/complete -B build/complete && cmake --build build/complete
ctest --test-dir build/complete --output-on-failure
```

`complete.protocol` checks the output for a made-up program (`test/cpltest_desc.c`);
`complete.crlf` that templates with CRLF line ends are embedded as with LF;
`complete.bash` loads the bash wrapper without and with bash-completion and checks `COMPREPLY`;
`complete.zsh` types into an interactive `zsh -f` under zpty, with the wrapper autoloaded and
sourced. A program that uses the module may test its own completion in real shells, as
`iqnet` does (`../test/test_completion.py`). The PowerShell wrapper has no automatic test and has
not been run: it was checked by reading only, against the documentation and sources of
PowerShell (this includes the joining of elements that touch).
