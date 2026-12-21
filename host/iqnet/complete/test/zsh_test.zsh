#!/usr/bin/env zsh
# SPDX-License-Identifier: BSD-2-Clause
# The zsh wrapper against cpltest in a real interactive zsh under zpty, the way the zsh test
# suite does it (Test/comptest of the zsh sources): the line is typed with TAB, the listing and
# the line after completion are captured. Once with the wrapper autoloaded from $fpath, once
# sourced after compinit.
#   zsh -f zsh_test.zsh <directory of cpltest> <generated _cpltest> <work dir> \
#       <shells of the build, separated by blanks>
emulate -R zsh
setopt extendedglob

bin=$1
generated=$2
work=$3
shells=(${(o)=4})
integer failed=0 cases_n=0

zmodload zsh/zpty || { print "zsh/zpty is not available"; exit 1 }

mkdir -p $work/files/data "$work/files/sub dir" $work/fpath || exit 1
cd $work/files || exit 1
: >a.txt
: >b.csv
: >c.bin
: >"my file.txt"
: >data/x.txt
cp $generated $work/fpath/_cpltest || exit 1
mkdir -p $work/bin
# A program that prints what FAKE_OUTPUT says, for directives cpltest does not use.
print -r -- '#!/bin/sh
printf "%b" "$FAKE_OUTPUT"' >$work/bin/fakeprog
chmod +x $work/bin/fakeprog
export PATH=$bin:$work/bin:$PATH HOME=$work CPLTEST_LOG=$work/log

fail()
{
    print -r -- "FAIL: $*"
    (( failed++ ))
}

if ! diff <(cpltest completion zsh) $generated; then
    fail "cpltest completion zsh differs from the file of complete_install()"
fi

# Start an interactive zsh -f; $1: fpath (autoload) or source.
shell_start()
{
    local mode=$1 log
    zpty -d cpl 2>/dev/null
    export PS1="<PROMPT>"
    zpty cpl "${(q)${commands[zsh]:-zsh}} -f +Z"
    zpty -r -m cpl log "*<PROMPT>*" || { print "no first prompt"; return 1 }

    local setup=$work/setup.zsh
    print -lr - \
        'export LC_ALL=C' \
        'emulate -R zsh' \
        "[[ $mode == fpath ]] && fpath=(${(q)work}/fpath \$fpath)" \
        'bindkey -e' \
        'LISTMAX=10000000' \
        'stty 38400 columns 200 rows 24 tabs -icanon -iexten susp undef' \
        'TERM=vt100' \
        'KEYTIMEOUT=1' \
        'setopt zle' \
        'autoload -U compinit' \
        "compinit -u -d ${(q)work}/zcompdump.$mode" \
        'zstyle ":completion:*:default" list-colors "no=<NO>" "fi=<FI>" "di=<DI>" "ln=<LN>" "ex=<EX>" "tc=<TC>" "sp=<SP>" "lc=<LC>" "ec=<EC>\n" "rc=<RC>"' \
        'zstyle ":completion:*" group-name ""' \
        'zstyle ":completion:*:messages" format "<MESSAGE>%d</MESSAGE>
"' \
        'zstyle ":completion:*:descriptions" format "<DESCRIPTION>%d</DESCRIPTION>
"' \
        'zstyle ":completion:*:hosts" hosts cpltesthost1 cpltesthost2' \
        'setopt noalwayslastprompt listrowsfirst completeinword' \
        'zmodload zsh/complist' \
        'complete-word-with-report() {
  print -lr "<WIDGET><complete-word>"
  zle complete-word
  print -lr - "<LBUFFER>$LBUFFER</LBUFFER>" "<RBUFFER>$RBUFFER</RBUFFER>"
  zle clear-screen
  zle -R
}
comp-finish() {
  print "<WIDGET><finish>"
  zle kill-whole-line
  zle clear-screen
  zle -R
}
zle -N complete-word-with-report
zle -N comp-finish
bindkey "^I" complete-word-with-report
bindkey "^Zc" comp-finish' \
        'compdef _cpltest fakeprog' >$setup
    if [[ $mode == source ]]; then
        print -r -- "source ${(q)generated}" >>$setup
    fi
    zpty -w cpl ". ${(q)setup}"
    zpty -r -m cpl log "*<PROMPT>*" || { print "no prompt after the setup"; return 1 }
    # Drain what is left.
    while zpty -r -t cpl log '*'; do :; done
}

# Type $1 (TAB included), return the normalised result in reply: "line: {left}{right}",
# "DESCRIPTION:{...}", "<COLOR>:{listed item}".
shell_type()
{
    local input=$1 log entry
    reply=()
    zpty -n -w cpl "$input"$'\C-Zc'
    zpty -r -m cpl log "*<WIDGET><finish>*<PROMPT>*" || { reply=("no finish"); return 1 }
    local -a logs=("${(@s:<WIDGET>:)log}")
    shift logs
    for entry in "$logs[@]"; do
        if [[ $entry == (#b)*'<LBUFFER>'(*)'</LBUFFER>'$'\r\n''<RBUFFER>'(*)'</RBUFFER>'* ]]; then
            reply+=("line: {$match[1]}{$match[2]}")
        fi
        while (( ${(N)entry#*(#b)(<LC><(??)><RC>(*)<EC>|<DESCRIPTION>(*)</DESCRIPTION>|<MESSAGE>(*)</MESSAGE>)} )); do
            entry=${entry[$mend[1]+1,-1]}
            if (( 0 <= $mbegin[2] )); then
                if [[ $match[2] != TC && $match[3] != \ # ]]; then
                    reply+=("$match[2]:{${match[3]%%[[:space:]]#}}")
                fi
            elif (( 0 <= $mbegin[4] )); then
                reply+=("DESCRIPTION:{$match[4]}")
            elif (( 0 <= $mbegin[5] )); then
                reply+=("MESSAGE:{$match[5]}")
            fi
        done
    done
}

# Set what fakeprog prints in the shell under test.
fake_set()
{
    local log
    zpty -w cpl "export FAKE_OUTPUT=${(q)1}"
    zpty -r -m cpl log "*<PROMPT>*"
    while zpty -r -t cpl log '*'; do :; done
}

# check <typed input> <expected lines...>
check()
{
    local input=$1
    shift
    (( cases_n++ ))
    shell_type $input
    if [[ "${(pj:\n:)reply}" != "${(pj:\n:)@}" ]]; then
        fail "[$mode] ${(qqqq)input}"
        print -lr -- "--- expected" "$@" "--- got" "$reply[@]" "---"
    fi
}

log_check()
{
    local got=${${(f)"$(<$CPLTEST_LOG)"}[-1]}
    [[ $got == $1 ]] || fail "[$mode] words given: '$got', expected '$1'"
}

cases()
{
    # commands, with descriptions
    check $'cpltest \t' \
        'line: {cpltest }{}' \
        'DESCRIPTION:{value}' \
        'NO:{completion  -- Print the completion script of a shell}' \
        'NO:{get         -- Fetch a value}' \
        'NO:{put         -- Store a file}'
    check $'cpltest g\t' 'line: {cpltest get }{}'
    check $'cpltest nope \t' 'line: {cpltest nope }{}'
    check "${(q)bin}/cpltest g"$'\t' "line: {${(q)bin}/cpltest get }{}"

    # options: one line per description, short and long together
    check $'cpltest get --o\t' 'line: {cpltest get --output }{}'
    check $'cpltest -\t' \
        'line: {cpltest -}{}' \
        'DESCRIPTION:{value}' \
        'NO:{--color}' 'NO:{-c}' 'NO:{-- Colored output}' \
        'NO:{--help}' 'NO:{-h}' 'NO:{-- Print this help}' \
        'NO:{--host}' 'NO:{-H}' 'NO:{-- Address of the server}' \
        'NO:{--verbose}' 'NO:{-v}' 'NO:{-- More output}'
    check $'cpltest -vH\t' 'line: {cpltest -vH }{}'
    check $'cpltest --color=a\t' \
        'line: {cpltest --color=a}{}' \
        'DESCRIPTION:{value}' \
        'NO:{--color=always  -- Always colored}' \
        'NO:{--color=auto    -- When the output is a terminal}'
    check $'cpltest --color=n\t' 'line: {cpltest --color=never }{}'
    check $'cpltest get gam\t' 'line: {cpltest get gamma:1 }{}'
    check $'cpltest get --format=json --f\t' 'line: {cpltest get --format=json --f}{}'
    check $'cpltest completion \t' \
        'line: {cpltest completion }{}' \
        'DESCRIPTION:{value}' \
        ${shells/(#m)*/NO:{$MATCH}}

    # files with patterns, directories, hosts
    check $'cpltest get --output \t' \
        'line: {cpltest get --output }{}' \
        'DESCRIPTION:{file}' \
        'FI:{a.txt}' \
        'FI:{b.csv}' \
        'FI:{my\ file.txt}' \
        'DESCRIPTION:{file}' \
        'DI:{data}' \
        'DI:{sub\ dir}'
    check $'cpltest get --output=d\t' 'line: {cpltest get --output=data/}{}'
    check $'cpltest get --output=data/\t' 'line: {cpltest get --output=data/x.txt }{}'
    check $'cpltest get -o my\t' 'line: {cpltest get -o my\ file.txt }{}'
    log_check 'cpltest|get|-o|my'
    check $'cpltest get -o "my f\t' 'line: {cpltest get -o "my file.txt" }{}'
    log_check 'cpltest|get|-o|my f'
    check $'cpltest get -o my\\ f\t' 'line: {cpltest get -o my\ file.txt }{}'
    log_check 'cpltest|get|-o|my f'
    check $'cpltest put c\t' 'line: {cpltest put c.bin }{}'
    check $'cpltest put ~/files/su\t' 'line: {cpltest put ~/files/sub\ dir/}{}'
    check $'cpltest get --dir \t' \
        'line: {cpltest get --dir }{}' \
        'DESCRIPTION:{directory}' \
        'DI:{data}' \
        'DI:{sub\ dir}'
    check $'cpltest get --dir=s\t' 'line: {cpltest get --dir=sub\ dir/}{}'
    check $'cpltest --host cpltesthost2\t' 'line: {cpltest --host cpltesthost2 }{}'
    check $'cpltest -H=\t' 'line: {cpltest -H=}{}'
    check $'cpltest --host=cpltesthost\t' \
        'line: {cpltest --host=cpltesthost}{}' \
        'DESCRIPTION:{host}' \
        'NO:{cpltesthost1}' \
        'NO:{cpltesthost2}'
    check $'cpltest get alpha x \t' 'line: {cpltest get alpha x }{}'
    # redirections: zsh completes them itself and leaves them out of $words
    check $'cpltest get > my\t' 'line: {cpltest get > my\ file.txt }{}'
    check $'cpltest get 2>/dev/null g\t' 'line: {cpltest get 2>/dev/null gamma:1 }{}'

    # directives and output that cpltest does not produce
    fake_set 'k=v\tpair\nkx\n:1\n'
    check $'fakeprog k=\t' 'line: {fakeprog k=v}{}'
    fake_set ':0\n'
    check $'fakeprog my\t' 'line: {fakeprog my\ file.txt }{}'
    fake_set ':16\n'
    check $'fakeprog my\t' 'line: {fakeprog my}{}'
    fake_set ''
    check $'fakeprog my\t' 'line: {fakeprog my\ file.txt }{}'

    # the cursor inside a word: the part before it counts
    check $'cpltest ge xyz\C-b\C-b\C-b\C-b\t' 'line: {cpltest get }{ xyz}'
}

for mode in fpath source; do
    shell_start $mode || exit 1
    cases
done
zpty -d cpl

if (( failed )); then
    print "$failed of $cases_n cases failed"
    exit 1
fi
print "all $cases_n zsh cases passed"
