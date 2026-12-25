#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
"""Completion of the real iqnet in a real interactive bash and zsh, each under a pseudo terminal.

The line is typed with TAB as a user types it; the shell splits the words, calls the wrapper,
and the wrapper calls `iqnet __complete`. What is checked is the line after TAB and the
candidates the shell got:
- bash: COMPREPLY (the completion function of the wrapper is wrapped to record it), once with the
  script of `iqnet completion bash` sourced, once with the installed file found by the loader of
  the bash-completion package (if it is installed);
- zsh: the listing, once with the installed _iqnet autoloaded from $fpath, once with
  `iqnet completion zsh` sourced after compinit.

Environment (ctest sets it): IQNET_TOOL, IQNET_COMPLETION_DIR (the files of complete_generate(),
one directory per shell of the build), IQNET_TEST_WORK. Arguments: bash or zsh. Exit status 77:
that shell is not installed.
"""

import os
import pty
import re
import select
import shlex
import shutil
import signal
import struct
import sys
import tempfile
import time

try:
    import fcntl
    import termios
except ImportError:  # Windows
    sys.exit(77)

TOOL = os.environ.get("IQNET_TOOL", "")
COMPLETION_DIR = os.environ.get("IQNET_COMPLETION_DIR", "")
WORK = os.environ.get("IQNET_TEST_WORK", tempfile.gettempdir())
TIMEOUT = 20

# The files and hosts the cases complete; odd/ has names with the break characters of bash
FILES = [
    "capture.cs16",
    "my file.cf32",
    "-dash.cs8",
    "data/x.cs8",
    "odd/a:b.cs16",
    "odd/x=y.cs16",
    "odd/cap 12:30.cs16",
]
HOSTS = ["iqnettest1", "iqnettest2"]

COMMANDS = ["completion", "help", "info", "rx", "scan", "set", "tx"]
FORMATS = ["cf32", "cs12", "cs16", "cs8", "cu8"]
WIRES = ["ad6-b32", "ad8-b32", "auto", "cs12", "cs16", "cs8"]
FILES_TOP = ["-dash.cs8", "capture.cs16", "data", "my file.cf32", "odd"]


def shells_built():
    """The shells with a wrapper in this build: complete_generate() makes a directory for each."""
    return sorted(
        name
        for name in os.listdir(COMPLETION_DIR)
        if os.path.isdir(os.path.join(COMPLETION_DIR, name))
    )


class Shell:
    """An interactive shell under a pseudo terminal."""

    def __init__(self, argv, env, prompt):
        self.prompt = prompt
        self.buffer = b""
        self.pid, self.fd = pty.fork()
        if 0 == self.pid:
            try:
                os.execvpe(argv[0], argv, env)
            finally:
                os._exit(127)
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", 50, 400, 0, 0))

    def send(self, text):
        os.write(self.fd, text.encode())

    def read_until(self, marker):
        """Everything up to and including the regular expression marker."""
        pattern = re.compile(marker.encode(), re.DOTALL)
        deadline = time.monotonic() + TIMEOUT
        while True:
            m = pattern.search(self.buffer)
            if m:
                text = self.buffer[: m.end()]
                self.buffer = self.buffer[m.end() :]
                return text.decode(errors="replace"), m
            left = deadline - time.monotonic()
            if 0 >= left:
                tail = self.buffer[-2000:].decode(errors="replace")
                raise TimeoutError(f"no {marker!r} from the shell; got {tail!r}")
            ready, _, _ = select.select([self.fd], [], [], left)
            if ready:
                try:
                    data = os.read(self.fd, 65536)
                except OSError:
                    data = b""
                if not data:
                    raise EOFError(
                        f"the shell ended; got {self.buffer.decode(errors='replace')!r}"
                    )
                self.buffer += data

    def drain(self):
        while select.select([self.fd], [], [], 0.2)[0]:
            try:
                if not os.read(self.fd, 65536):
                    return
            except OSError:
                return
        self.buffer = b""

    def close(self):
        try:
            self.send("\x03exit\n")
        except OSError:
            pass
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            pid, _ = os.waitpid(self.pid, os.WNOHANG)
            if pid:
                break
            time.sleep(0.05)
        else:
            os.kill(self.pid, signal.SIGKILL)
            os.waitpid(self.pid, 0)
        os.close(self.fd)


def work_prepare(name):
    """The home of the shell, with the files and hosts of the cases; the same on every run."""
    home = os.path.join(WORK, name)
    os.makedirs(home, exist_ok=True)
    for f in FILES:
        path = os.path.join(home, "files", f)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        open(path, "w").close()
    with open(os.path.join(home, "hosts"), "w") as f:
        f.write("127.0.0.1 " + " ".join(HOSTS) + "\n")
    return home


def env_make(home, **extra):
    env = {
        "HOME": home,
        "PATH": os.path.dirname(os.path.abspath(TOOL)) + os.pathsep + os.environ.get("PATH", ""),
        "TERM": "dumb",
        "LC_ALL": "C",
        "HOSTFILE": os.path.join(home, "hosts"),
    }
    env.update(extra)
    return env


class Cases:
    def __init__(self, mode):
        self.mode = mode
        self.failed = 0
        self.n = 0

    def fail(self, text):
        self.failed += 1
        print(f"FAIL [{self.mode}] {text}")


# ---------------------------------------------------------------- bash

BASH_SETUP = r"""
set +o history
bind 'set bell-style none'
bind 'set show-all-if-ambiguous off'
bind 'set enable-bracketed-paste off'
bind 'set colored-stats off'
bind 'set completion-ignore-case off'
__test_line()
{
    printf '<LINE>%s<CURSOR>%s</LINE>\n' "${READLINE_LINE:0:READLINE_POINT}" \
        "${READLINE_LINE:READLINE_POINT}"
}
bind -x '"\C-x\C-p": __test_line'
__test_wrap()
{
    "$__test_function" "$@"
    local status=$?
    printf '%s\n' "${COMPREPLY[@]}" >"$__test_dump"
    return $status
}
__test_install()
{
    local spec
    spec=$(complete -p iqnet) || return 1
    __test_function=$(sed -E 's/.* -F ([^ ]+) .*/\1/' <<<"$spec")
    eval "${spec/-F $__test_function/-F __test_wrap}"
}
"""


def bash_start(mode, home):
    rc = os.path.join(home, "setup.bash")
    dump = os.path.join(home, "compreply")
    extra = {"PS1": "<PROMPT>", "INPUTRC": os.path.join(home, "inputrc")}
    with open(extra["INPUTRC"], "w") as f:
        f.write("")
    with open(rc, "w") as f:
        f.write(f"__test_dump={shlex.quote(dump)}\n")
        f.write(BASH_SETUP)
        if "plain" == mode:
            f.write("source <(iqnet completion bash)\n")
        else:
            f.write(f"source {shlex.quote(bash_completion_path())}\n")
            # The loader finds the installed file, as it finds that of any other program.
            f.write("_comp_load iqnet 2>/dev/null || __load_completion iqnet\n")
        f.write("__test_install || echo 'NO COMPLETION FOR iqnet'\n")
        f.write("cd ~/files\n")
    if "bash-completion" == mode:
        user_dir = os.path.join(home, "bash-completion")
        os.makedirs(os.path.join(user_dir, "completions"), exist_ok=True)
        shutil.copy(
            os.path.join(COMPLETION_DIR, "bash", "iqnet"),
            os.path.join(user_dir, "completions", "iqnet"),
        )
        extra["BASH_COMPLETION_USER_DIR"] = user_dir
    shell = Shell(["bash", "--norc", "--noprofile", "-i"], env_make(home, **extra), "<PROMPT>")
    shell.read_until("<PROMPT>")
    shell.send(f". {shlex.quote(rc)}\n")
    text, _ = shell.read_until("<PROMPT>")
    if "NO COMPLETION" in text:
        raise RuntimeError(f"[{mode}] iqnet has no completion: {text!r}")
    shell.drain()
    return shell, dump


def bash_completion_path():
    for path in (
        "/usr/share/bash-completion/bash_completion",
        "/usr/local/share/bash-completion/bash_completion",
        "/etc/bash_completion",
    ):
        if os.path.isfile(path):
            return path
    return None


def bash_check(cases, shell, dump, typed, line, candidates=None, keys=""):
    """Type typed (and keys before the TAB), then compare the line and COMPREPLY."""
    cases.n += 1
    if os.path.exists(dump):
        os.remove(dump)
    shell.send(typed + keys + "\t\x18\x10")
    _, m = shell.read_until(r"<LINE>(.*?)<CURSOR>(.*?)</LINE>")
    got_line = m.group(1).decode() + "|" + m.group(2).decode()
    shell.send("\x01\x0b")  # empty the line: C-a C-k
    got = None
    if os.path.exists(dump):
        with open(dump) as f:
            got = sorted(x for x in f.read().split("\n") if x)
    want_line = line if "|" in line else line + "|"
    if got_line != want_line:
        cases.fail(f"{typed!r}: line {got_line!r}, expected {want_line!r}")
    if candidates is not None and got != sorted(candidates):
        cases.fail(f"{typed!r}: COMPREPLY {got}, expected {sorted(candidates)}")


def bash_cases(cases, shell, dump):
    def check(*args, **kwargs):
        bash_check(cases, shell, dump, *args, **kwargs)

    # commands; __complete is hidden
    check("iqnet ", "iqnet ", COMMANDS)
    check("iqnet r", "iqnet rx ", ["rx"])
    check("iqnet s", "iqnet s", ["scan", "set"])
    check("iqnet co", "iqnet completion ", ["completion"])
    check("iqnet _", "iqnet _", [])
    check("iqnet nope ", "iqnet nope ", [])
    # the cursor inside a word: the part before it counts; readline adds no space there
    check("iqnet r", "iqnet rx| xyz", ["rx"], keys=" xyz\x02\x02\x02\x02")

    # global options; a repeatable one again, a given one not
    check("iqnet --h", "iqnet --h", ["--help", "--host"])
    check("iqnet --ho", "iqnet --host ", ["--host"])
    check("iqnet --no", "iqnet --no-radio ", ["--no-radio"])
    check("iqnet --version --ver", "iqnet --version --verbose ", ["--verbose"])
    check("iqnet -v --verb", "iqnet -v --verbose ", ["--verbose"])
    check("iqnet --ctrl-port ", "iqnet --ctrl-port ", [])

    # host names
    check("iqnet --host iqnettest", "iqnet --host iqnettest", HOSTS)
    check("iqnet --host iqnettest2", "iqnet --host iqnettest2 ", ["iqnettest2"])
    check("iqnet -H iqnettest1", "iqnet -H iqnettest1 ", ["iqnettest1"])
    check("iqnet --host=iqnettest1", "iqnet --host=iqnettest1 ", ["iqnettest1"])
    check("iqnet -v --host iqnettest2 r", "iqnet -v --host iqnettest2 rx ", ["rx"])

    # options of a command, values with choices, '=' and attached short values
    check("iqnet rx --wi", "iqnet rx --wire ", ["--wire"])
    check("iqnet rx --wire ", "iqnet rx --wire ", WIRES)
    check("iqnet rx --wire ad8", "iqnet rx --wire ad8-b32 ", ["ad8-b32"])
    check("iqnet rx --wire c", "iqnet rx --wire cs", ["cs12", "cs16", "cs8"])
    check("iqnet rx --wire=cs1", "iqnet rx --wire=cs1", ["cs12", "cs16"])
    check("iqnet rx --wire=cs8", "iqnet rx --wire=cs8 ", ["cs8"])
    check("iqnet rx -w cs8", "iqnet rx -w cs8 ", ["cs8"])
    check("iqnet rx -wcs1", "iqnet rx -wcs1", ["-wcs12", "-wcs16"])
    check("iqnet rx --format ", "iqnet rx --format c", FORMATS)
    check("iqnet rx --format cf", "iqnet rx --format cf32 ", ["cf32"])
    check("iqnet rx -F cu", "iqnet rx -F cu8 ", ["cu8"])
    check("iqnet -v rx --format=cs", "iqnet -v rx --format=cs", ["cs12", "cs16", "cs8"])
    check("iqnet rx --channels A", "iqnet rx --channels A", ["A", "AB"])
    check("iqnet rx -c AB", "iqnet rx -c AB ", ["AB"])
    check("iqnet rx --agc h", "iqnet rx --agc hybrid ", ["hybrid"])
    check("iqnet rx --bandwidth a", "iqnet rx --bandwidth a", [])
    check("iqnet rx --factor ", "iqnet rx --factor ", ["1", "2", "4", "8"])
    check("iqnet rx --sigmf --s", "iqnet rx --sigmf --samples ", ["--samples"])
    check("iqnet rx --sigmf --sig", "iqnet rx --sigmf --sig", [])
    check("iqnet rx -f 1G --fr", "iqnet rx -f 1G --fr", [])
    check("iqnet rx --cs", "iqnet rx --cs16-full ", ["--cs16-full"])
    # numbers: nothing, and no file names instead
    check("iqnet rx --freq ", "iqnet rx --freq ", [])
    check("iqnet rx --freq c", "iqnet rx --freq c", [])
    check("iqnet rx -d ", "iqnet rx -d ", [])

    # files: FILE of rx and tx, quoted, in a directory, under ~, after --
    check("iqnet rx ", "iqnet rx ", FILES_TOP)
    check("iqnet rx cap", "iqnet rx capture.cs16 ", ["capture.cs16"])
    check("iqnet rx my", "iqnet rx my\\ file.cf32 ", ["my file.cf32"])
    check('iqnet rx "my', 'iqnet rx "my file.cf32" ', ["my file.cf32"])
    check("iqnet rx da", "iqnet rx data/", ["data"])
    check("iqnet rx data/", "iqnet rx data/x.cs8 ", ["data/x.cs8"])
    check("iqnet rx ~/files/cap", "iqnet rx ~/files/capture.cs16 ", ["~/files/capture.cs16"])
    check("iqnet rx -- -", "iqnet rx -- -dash.cs8 ", ["-dash.cs8"])
    check("iqnet rx -q -", "iqnet rx -q -", None)
    check("iqnet rx capture.cs16 ", "iqnet rx capture.cs16 ", [])
    check("iqnet tx ", "iqnet tx ", FILES_TOP)
    check("iqnet tx -l cap", "iqnet tx -l capture.cs16 ", ["capture.cs16"])

    # ':' and '=' in file names: readline splits the word there only outside quotes
    check("iqnet rx odd/a:", "iqnet rx odd/a:b.cs16 ", ["b.cs16"])
    check('iqnet rx "odd/a:', 'iqnet rx "odd/a:b.cs16" ', ["odd/a:b.cs16"])
    check("iqnet rx 'odd/a:", "iqnet rx 'odd/a:b.cs16' ", ["odd/a:b.cs16"])
    check("iqnet rx odd/a\\:", "iqnet rx odd/a\\:b.cs16 ", ["odd/a:b.cs16"])
    check("iqnet rx odd/x=", "iqnet rx odd/x=y.cs16 ", ["y.cs16"])
    check('iqnet rx "odd/x=', 'iqnet rx "odd/x=y.cs16" ', ["odd/x=y.cs16"])
    check("iqnet rx odd/x\\=", "iqnet rx odd/x\\=y.cs16 ", ["odd/x=y.cs16"])
    check("iqnet rx odd/cap\\ 12:", "iqnet rx odd/cap\\ 12:30.cs16 ", ["30.cs16"])
    check('iqnet rx "odd/cap 12:3', 'iqnet rx "odd/cap 12:30.cs16" ', ["odd/cap 12:30.cs16"])

    # redirections are the shell's: file names after them, and the program does not see them
    check("iqnet rx -F cs8 - > my", "iqnet rx -F cs8 - > my\\ file.cf32 ", ["my file.cf32"])
    check("iqnet tx -F cf32 - < my", "iqnet tx -F cf32 - < my\\ file.cf32 ", ["my file.cf32"])
    check("iqnet rx - >my", "iqnet rx - >my\\ file.cf32 ", ["my file.cf32"])
    check("iqnet rx - 2>cap", "iqnet rx - 2>capture.cs16 ", ["capture.cs16"])
    check('iqnet rx - >> "my', 'iqnet rx - >> "my file.cf32" ', ["my file.cf32"])
    check("iqnet rx --freq > ", "iqnet rx --freq > ", FILES_TOP)
    check("iqnet rx > out.cs8 ", "iqnet rx > out.cs8 ", FILES_TOP)
    check("iqnet rx 2>/dev/null ", "iqnet rx 2>/dev/null ", FILES_TOP)
    check("iqnet rx 2> err.txt --wi", "iqnet rx 2> err.txt --wire ", ["--wire"])

    # tx, set, completion, help
    check("iqnet tx --wave ", "iqnet tx --wave ", ["pattern", "tone"])
    check("iqnet tx -W t", "iqnet tx -W tone ", ["tone"])
    check("iqnet tx --gain k", "iqnet tx --gain k", [])
    check("iqnet tx --lo", "iqnet tx --loop ", ["--loop"])
    check("iqnet set ", "iqnet set ", ["rx", "tx"])
    check("iqnet set t", "iqnet set tx ", ["tx"])
    check("iqnet set rx --agc f", "iqnet set rx --agc fast ", ["fast"])
    check("iqnet set rx tx ", "iqnet set rx tx ", [])
    check("iqnet completion ", "iqnet completion ", shells_built())
    check("iqnet completion z", "iqnet completion zsh ", ["zsh"])
    check("iqnet help ", "iqnet help ", COMMANDS)
    check("iqnet help t", "iqnet help tx ", ["tx"])
    check("iqnet info -", "iqnet info -", ["--help", "-h"])
    check("iqnet scan --", "iqnet scan --help ", ["--help"])


# ---------------------------------------------------------------- zsh

ZSH_SETUP = r"""
export LC_ALL=C
emulate -R zsh
bindkey -e
LISTMAX=10000000
stty 38400 columns 400 rows 50 tabs -icanon -iexten susp undef
TERM=vt100
KEYTIMEOUT=1
setopt zle
unsetopt beep
autoload -U compinit
compinit -u -d ~/zcompdump
zstyle ":completion:*:default" list-colors "no=<NO>" "fi=<FI>" "di=<DI>" "ln=<LN>" \
    "ex=<EX>" "tc=<TC>" "sp=<SP>" "lc=<LC>" "ec=<EC>\n" "rc=<RC>"
zstyle ":completion:*" group-name ""
zstyle ":completion:*:messages" format "<MESSAGE>%d</MESSAGE>
"
zstyle ":completion:*:descriptions" format "<DESCRIPTION>%d</DESCRIPTION>
"
zstyle ":completion:*:hosts" hosts iqnettest1 iqnettest2
setopt noalwayslastprompt listrowsfirst completeinword
zmodload zsh/complist
complete-word-with-report() {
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
bindkey "^Zc" comp-finish
cd ~/files
"""

# FILES_TOP as zsh lists them
ZSH_FILES_TOP = ["-dash.cs8", "capture.cs16", "data", "my\\ file.cf32", "odd"]

ITEM = re.compile(
    r"<LC><(..)><RC>(.*?)<EC>|<DESCRIPTION>(.*?)</DESCRIPTION>|<MESSAGE>(.*?)</MESSAGE>", re.DOTALL
)


def zsh_start(mode, home):
    rc = os.path.join(home, "setup.zsh")
    with open(rc, "w") as f:
        if "fpath" == mode:
            fpath = os.path.join(home, "fpath")
            os.makedirs(fpath, exist_ok=True)
            shutil.copy(os.path.join(COMPLETION_DIR, "zsh", "_iqnet"), fpath)
            f.write(f"fpath=({shlex.quote(fpath)} $fpath)\n")
        f.write(ZSH_SETUP)
        if "source" == mode:
            f.write("source <(iqnet completion zsh)\n")
    shell = Shell(["zsh", "-f", "+Z"], env_make(home, PS1="<PROMPT>"), "<PROMPT>")
    shell.read_until("<PROMPT>")
    shell.send(f". {shlex.quote(rc)}\n")
    shell.read_until("<PROMPT>")
    shell.drain()
    return shell


def zsh_type(shell, typed):
    """The line after TAB and the listed items (colour, text)."""
    shell.send(typed + "\x1ac")
    text, _ = shell.read_until(r"<WIDGET><finish>.*?<PROMPT>")
    line = None
    items = []
    for entry in text.split("<WIDGET>")[1:]:
        m = re.search(r"<LBUFFER>(.*?)</LBUFFER>\r\n<RBUFFER>(.*?)</RBUFFER>", entry, re.DOTALL)
        if m:
            line = m.group(1) + "|" + m.group(2)
        for m in ITEM.finditer(entry):
            if m.group(1) is not None:
                item = m.group(2).rstrip()
                if "TC" != m.group(1) and item:
                    items.append((m.group(1), item))
            elif m.group(3) is not None:
                items.append(("DESCRIPTION", m.group(3)))
    return line, items


def zsh_check(cases, shell, typed, line, candidates=None, keys="", described=None):
    """candidates: the listed values (a description after " -- " is cut off); described:
    {value: text that its description must contain}."""
    cases.n += 1
    got_line, items = zsh_type(shell, typed + keys + "\t")
    want_line = line if "|" in line else line + "|"
    if got_line != want_line:
        cases.fail(f"{typed!r}: line {got_line!r}, expected {want_line!r}")
    values = {}
    for kind, item in items:
        if "DESCRIPTION" == kind or item.startswith("-- "):
            continue
        value, _, help_text = item.partition(" -- ")
        values[value.strip()] = help_text.strip()
    if candidates is not None and sorted(values) != sorted(candidates):
        cases.fail(f"{typed!r}: listed {sorted(values)}, expected {sorted(candidates)}")
    for value, text in (described or {}).items():
        if text not in values.get(value, ""):
            cases.fail(f"{typed!r}: {value!r} without the description {text!r}: {items}")


def zsh_cases(cases, shell):
    def check(*args, **kwargs):
        zsh_check(cases, shell, *args, **kwargs)

    # commands with descriptions; __complete is hidden
    check("iqnet ", "iqnet ", COMMANDS, described={"rx": "receive I/Q"})
    check("iqnet r", "iqnet rx ", [])
    check("iqnet s", "iqnet s", ["scan", "set"])
    check("iqnet co", "iqnet completion ", [])
    check("iqnet _", "iqnet _", [])
    check("iqnet nope ", "iqnet nope ", [])
    check("iqnet r", "iqnet rx | xyz", [], keys=" xyz\x02\x02\x02\x02")

    # global options; a repeatable one again, a given one not
    check("iqnet --h", "iqnet --h", ["--help", "--host"])
    check("iqnet --ho", "iqnet --host ", [])
    check("iqnet --version --ver", "iqnet --version --verbose ", [])
    check("iqnet -v --verb", "iqnet -v --verbose ", [])
    check("iqnet --ctrl-port ", "iqnet --ctrl-port ", [])

    # host names
    check("iqnet --host iqnettest", "iqnet --host iqnettest", HOSTS)
    check("iqnet --host iqnettest2", "iqnet --host iqnettest2 ", [])
    check("iqnet -H iqnettest1", "iqnet -H iqnettest1 ", [])
    check("iqnet --host=iqnettest1", "iqnet --host=iqnettest1 ", [])
    check("iqnet -v --host iqnettest2 r", "iqnet -v --host iqnettest2 rx ", [])

    # options of a command, values with choices, '=' and attached short values
    check("iqnet rx --wi", "iqnet rx --wire ", [])
    check(
        "iqnet rx --wire ",
        "iqnet rx --wire ",
        WIRES,
        described={"cs8": "2 bytes per sample"},
    )
    # zsh lists only when TAB could not add anything
    check("iqnet rx --wire c", "iqnet rx --wire cs", [])
    check("iqnet rx --wire cs", "iqnet rx --wire cs", ["cs12", "cs16", "cs8"])
    check("iqnet rx --wire=cs1", "iqnet rx --wire=cs1", ["--wire=cs12", "--wire=cs16"])
    check("iqnet rx --wire=cs8", "iqnet rx --wire=cs8 ", [])
    check("iqnet rx -wcs1", "iqnet rx -wcs1", ["-wcs12", "-wcs16"])
    check("iqnet rx --format ", "iqnet rx --format c", [])
    check("iqnet rx --format c", "iqnet rx --format c", FORMATS, described={"cu8": "rtl_sdr"})
    check("iqnet rx --format cf", "iqnet rx --format cf32 ", [])
    check("iqnet -v rx --format=cs", "iqnet -v rx --format=cs", None)
    check("iqnet rx --channels A", "iqnet rx --channels A", ["A", "AB"])
    check("iqnet rx -c AB", "iqnet rx -c AB ", [])
    check("iqnet rx --agc h", "iqnet rx --agc hybrid ", [])
    check("iqnet rx --bandwidth a", "iqnet rx --bandwidth a", [])
    check("iqnet rx --factor ", "iqnet rx --factor ", ["1", "2", "4", "8"])
    check("iqnet rx --sigmf --s", "iqnet rx --sigmf --samples ", [])
    check("iqnet rx --sigmf --sig", "iqnet rx --sigmf --sig", [])
    check("iqnet rx -f 1G --fr", "iqnet rx -f 1G --fr", [])
    # numbers: nothing, and no file names instead
    check("iqnet rx --freq ", "iqnet rx --freq ", [])
    check("iqnet rx --freq c", "iqnet rx --freq c", [])

    # files: FILE of rx and tx, quoted, in a directory, under ~, after --
    check("iqnet rx ", "iqnet rx ", ZSH_FILES_TOP)
    check("iqnet rx cap", "iqnet rx capture.cs16 ", [])
    check("iqnet rx my", "iqnet rx my\\ file.cf32 ", [])
    check('iqnet rx "my', 'iqnet rx "my file.cf32" ', [])
    check("iqnet rx da", "iqnet rx data/", [])
    check("iqnet rx data/", "iqnet rx data/x.cs8 ", [])
    check("iqnet rx ~/files/cap", "iqnet rx ~/files/capture.cs16 ", [])
    check("iqnet rx -- -", "iqnet rx -- -dash.cs8 ", [])
    check("iqnet rx capture.cs16 ", "iqnet rx capture.cs16 ", [])
    check("iqnet tx -l cap", "iqnet tx -l capture.cs16 ", [])
    check('iqnet rx "odd/a:', 'iqnet rx "odd/a:b.cs16" ', [])
    check("iqnet rx odd/x", "iqnet rx odd/x=y.cs16 ", [])
    check('iqnet rx "odd/cap 12:3', 'iqnet rx "odd/cap 12:30.cs16" ', [])

    # redirections: the completion of zsh itself
    check("iqnet rx -F cs8 - > my", "iqnet rx -F cs8 - > my\\ file.cf32 ", [])
    check("iqnet tx -F cf32 - < my", "iqnet tx -F cf32 - < my\\ file.cf32 ", [])
    check("iqnet rx - 2>cap", "iqnet rx - 2>capture.cs16 ", [])
    check("iqnet rx > out.cs8 ", "iqnet rx > out.cs8 ", ZSH_FILES_TOP)
    check("iqnet rx 2> err.txt --wi", "iqnet rx 2> err.txt --wire ", [])

    # tx, set, completion, help
    check("iqnet tx --wave ", "iqnet tx --wave ", ["pattern", "tone"])
    check("iqnet tx -W t", "iqnet tx -W tone ", [])
    check("iqnet tx --gain k", "iqnet tx --gain k", [])
    check("iqnet set ", "iqnet set ", ["rx", "tx"])
    check("iqnet set rx --agc f", "iqnet set rx --agc fast ", [])
    check("iqnet completion ", "iqnet completion ", shells_built())
    check("iqnet help t", "iqnet help tx ", [])


# ---------------------------------------------------------------- main


def main():
    if 2 != len(sys.argv) or sys.argv[1] not in ("bash", "zsh"):
        print("usage: test_completion.py bash|zsh", file=sys.stderr)
        return 2
    shell_name = sys.argv[1]
    if not shutil.which(shell_name):
        print(f"no {shell_name}: skipped")
        return 77
    if not os.path.isfile(TOOL) or not os.path.isdir(COMPLETION_DIR):
        print("set IQNET_TOOL and IQNET_COMPLETION_DIR", file=sys.stderr)
        return 2
    failed = 0
    n = 0
    if "bash" == shell_name:
        modes = ["plain"]
        if bash_completion_path():
            modes.append("bash-completion")
        else:
            print("bash-completion is not installed: tested without it only")
    else:
        modes = ["fpath", "source"]
    for mode in modes:
        cases = Cases(mode)
        home = work_prepare(f"{shell_name}_{mode}")
        if "bash" == shell_name:
            shell, dump = bash_start(mode, home)
            try:
                bash_cases(cases, shell, dump)
            finally:
                shell.close()
        else:
            shell = zsh_start(mode, home)
            try:
                zsh_cases(cases, shell)
            finally:
                shell.close()
        print(f"{shell_name} [{mode}]: {cases.n - cases.failed} of {cases.n} cases passed")
        failed += cases.failed
        n += cases.n
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
