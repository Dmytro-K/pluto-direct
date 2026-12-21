#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause
# The bash wrapper against cpltest, without and with the bash-completion package: COMP_WORDS,
# COMP_CWORD, COMP_LINE and COMP_POINT are set as bash sets them, then COMPREPLY is checked.
#   bash --norc --noprofile bash_test.sh <directory of cpltest> <generated wrapper> <work dir> \
#       <shells of the build, separated by blanks>
set -u
shopt -s extglob

bin=$1
generated=$2
work=$3
read -ra shells <<<"$4"
failed=0
cases_n=0

mkdir -p "$work/files/data" "$work/files/sub dir" "$work/bin" "$work/odd" || exit 1
: >"$work/odd/a:b.txt"
: >"$work/odd/x=y.txt"
cd "$work/files" || exit 1
: >a.txt
: >b.csv
: >c.bin
: >"my file.txt"
: >data/x.txt
printf '127.0.0.1 cpltesthost1 cpltesthost2\n' >"$work/hosts"
export HOME=$work HOSTFILE=$work/hosts PATH="$bin:$work/bin:$PATH" CPLTEST_LOG=$work/log

# A program that prints what FAKE_OUTPUT says, for directives cpltest does not use.
printf '#!/bin/sh\nprintf "%%b" "$FAKE_OUTPUT"\nexit "${FAKE_STATUS:-0}"\n' >"$work/bin/fakeprog"
chmod +x "$work/bin/fakeprog"

fail()
{
    echo "FAIL: $*"
    failed=$((failed + 1))
}

if ! diff <(cpltest completion bash) "$generated"; then
    fail "cpltest completion bash differs from the file of complete_install()"
fi

# compopt works only inside real completion; record what the wrapper asks for.
compopt()
{
    compopts+=" $*"
}

# Split a command line like bash does for COMP_WORDS: at blanks, and a run of the other
# characters of COMP_WORDBREAKS ('=', ':', '<', '>', ...) is a word of its own, unless quoted
# or escaped; quotes and backslashes are kept.
line_split()
{
    local line=$1 c q='' word='' in_word=0 breaks=${COMP_WORDBREAKS//[[:space:]\"\']/}
    COMP_WORDS=()
    while [[ -n $line ]]; do
        c=${line:0:1}
        line=${line:1}
        if [[ -n $q ]]; then
            word+=$c
            [[ $c == "$q" ]] && q=
        elif [[ $c == '\' ]]; then
            word+=$c${line:0:1}
            line=${line:1}
            in_word=1
        elif [[ $c == [\"\'] ]]; then
            word+=$c
            q=$c
            in_word=1
        elif [[ $c == [[:blank:]] ]]; then
            ((in_word)) && COMP_WORDS+=("$word")
            word=
            in_word=0
        elif [[ -n $breaks && $c == ["$breaks"] ]]; then
            ((in_word)) && COMP_WORDS+=("$word")
            while [[ -n $line && ${line:0:1} == ["$breaks"] ]]; do
                c+=${line:0:1}
                line=${line:1}
            done
            COMP_WORDS+=("$c")
            word=
            in_word=0
        else
            word+=$c
            in_word=1
        fi
    done
    # The word at the cursor; right after a break character, that character is the word.
    if ((in_word)) || [[ -z $1 || $1 == *[[:blank:]] ]]; then
        COMP_WORDS+=("$word")
    fi
}

# check <line> <expected COMPREPLY, sorted, one per line> [<expected compopt options>]
check()
{
    local line=$1 expected=$2 expected_opts=${3-} got
    cases_n=$((cases_n + 1))
    line_split "$line"
    COMP_CWORD=$((${#COMP_WORDS[@]} - 1))
    COMP_LINE=$line
    COMP_POINT=${#line}
    COMPREPLY=()
    compopts=
    __cpltest_complete
    got=$(printf '%s\n' "${COMPREPLY[@]}" | LC_ALL=C sort)
    [[ ${#COMPREPLY[@]} -eq 0 ]] && got=
    if [[ $got != "$expected" || $compopts != "$expected_opts" ]]; then
        fail "[$mode] '$line'"
        printf -- '--- expected (%s)\n%s\n--- got (%s)\n%s\n---\n' "$expected_opts" \
            "$expected" "$compopts" "$got"
    fi
}

log_check()
{
    local expected=$1 got
    got=$(tail -n 1 "$CPLTEST_LOG")
    [[ $got == "$expected" ]] || fail "[$mode] words given: '$got', expected '$expected'"
}

nl=$'\n'
files_all="a.txt${nl}b.csv${nl}c.bin${nl}data${nl}my file.txt${nl}sub dir"
files_out="a.txt${nl}b.csv${nl}data${nl}my file.txt${nl}sub dir"

cases()
{
    # commands
    check 'cpltest ' "completion${nl}get${nl}put"
    check 'cpltest g' 'get'
    check 'cpltest nope ' ''
    check "$(printf %q "$bin")/cpltest g" 'get'
    check './nonexistent g' 'get'

    # options, choices, '=' and ':' in words
    check 'cpltest --h' "--help${nl}--host"
    check 'cpltest -v' "-v${nl}-vH${nl}-vc${nl}-vh${nl}-vv"
    check 'cpltest -c' "-c${nl}-calways${nl}-cauto${nl}-cnever"
    check 'cpltest --color=' "always${nl}auto${nl}never"
    check 'cpltest --color=a' "always${nl}auto"
    check 'cpltest --col=n' 'never'
    check 'cpltest get g' 'gamma:1'
    check 'cpltest get gamma:' '1'
    check 'cpltest get -q' "-q${nl}-qf${nl}-qh${nl}-ql${nl}-qn${nl}-qo${nl}-qt"
    check 'cpltest get -q --q' ''
    check 'cpltest get -t a --t' '--tag'
    check 'cpltest get --format=json --f' ''
    check 'cpltest get --format=json -- -' ''
    check 'cpltest get alpha x ' ''
    check 'cpltest completion ' "$(printf '%s\n' "${shells[@]}" | LC_ALL=C sort)"

    # files, directories, hosts
    check 'cpltest get --output ' "$files_out" ' -o filenames'
    check 'cpltest get --output=' "$files_out" ' -o filenames'
    check 'cpltest get -o da' 'data' ' -o filenames'
    check 'cpltest get --output=data/' 'data/x.txt' ' -o filenames'
    check 'cpltest get --output "my' 'my file.txt' ' -o filenames'
    log_check 'cpltest|get|--output|my'
    check 'cpltest get --output my\ f' 'my file.txt' ' -o filenames'
    log_check 'cpltest|get|--output|my f'
    check "cpltest get --output 'sub d" 'sub dir' ' -o filenames'
    check 'cpltest get --output=x' '' ' -o filenames'
    check 'cpltest get alpha ' "$files_all" ' -o filenames'
    check 'cpltest put ' "$files_all" ' -o filenames'
    check 'cpltest put ~/files/d' '~/files/data' ' -o filenames'
    check 'cpltest get --dir ' "data${nl}sub dir" ' -o filenames'
    check 'cpltest get --dir=s' 'sub dir' ' -o filenames'
    check 'cpltest --host cpltesthost' "cpltesthost1${nl}cpltesthost2"
    check 'cpltest --host=cpltesthost' "cpltesthost1${nl}cpltesthost2"
    check 'cpltest -H cpltesthost2' 'cpltesthost2'
    check 'cpltest get --server=nohost' ''

    # ':' and '=' in file names: bash splits the word there only outside quotes
    check 'cpltest put ../odd/a:' 'b.txt' ' -o filenames'
    check 'cpltest put "../odd/a:' '../odd/a:b.txt' ' -o filenames'
    check "cpltest put '../odd/x=" '../odd/x=y.txt' ' -o filenames'
    check 'cpltest put ../odd/a\:' '../odd/a:b.txt' ' -o filenames'
    check 'cpltest put ../odd/x\=' '../odd/x=y.txt' ' -o filenames'

    # redirections: file names after them; the program does not see them
    check 'cpltest get > my' 'my file.txt' ' -o filenames'
    check 'cpltest get >my' 'my file.txt' ' -o filenames'
    check 'cpltest get 2>>da' 'data' ' -o filenames'
    check 'cpltest get <"my' 'my file.txt' ' -o filenames'
    check 'cpltest get >' "$files_all" ' -o filenames'
    check 'cpltest get <<E' ''
    check 'cpltest get > out g' 'gamma:1'
    log_check 'cpltest|get|g'
    check 'cpltest get 2>/dev/null <in g' 'gamma:1'
    log_check 'cpltest|get|g'

    # directives and output that cpltest does not produce
    FAKE_OUTPUT='a b\tspaced\nk=v\n:1\n' check 'fakeprog ' "a\\ b${nl}k=v" ' -o nospace'
    FAKE_OUTPUT='opt=one\nopt=two\n:0\n' check 'fakeprog opt=' "one${nl}two"
    FAKE_OUTPUT=':0\n' check 'fakeprog x' '' ' -o default'
    FAKE_OUTPUT=':16\n' check 'fakeprog x' ''
    FAKE_OUTPUT='x\n:0\n' FAKE_STATUS=1 check 'fakeprog ' ''
    FAKE_OUTPUT='' check 'fakeprog ' '' ' -o default'
}

mode=plain
# shellcheck disable=SC1090
source "$generated" || exit 1
REPLY=mine
cases
[[ $REPLY == mine ]] || fail "\$REPLY of the user changed to '$REPLY'"

# The cursor inside a word: only the part before it counts.
cases_n=$((cases_n + 1))
COMP_WORDS=(cpltest ge xyz) COMP_CWORD=1 COMP_LINE='cpltest ge xyz' COMP_POINT=10 COMPREPLY=()
__cpltest_complete
[[ ${COMPREPLY[*]} == get ]] || fail "cursor inside a word: '${COMPREPLY[*]}'"

# Without '=' and ':' in COMP_WORDBREAKS bash does not split there.
mode=nobreaks
saved_breaks=$COMP_WORDBREAKS
COMP_WORDBREAKS=${COMP_WORDBREAKS//[=:]/}
check 'cpltest --color=a' "--color=always${nl}--color=auto"
check 'cpltest get gamma:' 'gamma:1'
check 'cpltest get --output=data/' '--output=data/x.txt' ' -o filenames'
COMP_WORDBREAKS=$saved_breaks

# With the bash-completion package: its loader, _known_hosts_real for hosts.
bash_completion=
for path in /usr/share/bash-completion/bash_completion /etc/bash_completion \
    /usr/local/share/bash-completion/bash_completion; do
    if [[ -r $path ]]; then
        bash_completion=$path
        break
    fi
done
if [[ -n $bash_completion ]]; then
    mode=bash-completion
    unset -f compopt
    set +u # bash-completion and its add-ons are not written for nounset
    # shellcheck disable=SC1090
    source "$bash_completion"
    compopt()
    {
        compopts+=" $*"
    }
    # shellcheck disable=SC1090
    source "$generated" || exit 1
    declare -F _known_hosts_real >/dev/null || fail "bash-completion without _known_hosts_real"
    cases
else
    echo "bash-completion not found, tested without it only"
fi

if ((failed)); then
    echo "$failed of $cases_n cases failed"
    exit 1
fi
echo "all $cases_n bash cases passed"
