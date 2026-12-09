#!/usr/bin/env python3
"""guard-header-token.py: PreToolUse hook for Bash. Refuses a secret passed as an HTTP header on a command line.

Why: a CircleCI token went on curl's argv as -H "Circle-Token: $T". Anything on argv is readable in
ps by every process in the sandbox, and lands in shell history and transcripts. The fix is a 0600 curl config file.

Refused in every session, lane or host: curl, wget and `gh api` with -H/--header (also -H<value>,
--header=<value>, -sH clusters), and http/xh with a Name:value item, whose header is secret-shaped: the name contains
token, auth, secret, cookie, session, password or api/access/private key, or the value carries a known token prefix.
Also curl -u user:secret, --oauth2-bearer, and wget --password. Found at command position after `cd ... &&`, `;`,
VAR=, env, timeout, xargs, sudo, watch, stdbuf, inside `bash/sh/zsh -c '...'`, inside $(...) or backticks (also within
double quotes), and as the command an argument runs (kubectl exec -- curl, ssh host 'curl ...').
Allowed: other headers (Accept, Idempotency-Key), -H @file, `gh pr create -H <branch>`, the words inside quotes, comments
or heredoc bodies, printf writing the config file (a builtin, never on argv).
Script files (a `bash <script>.sh` once sent a bearer token on curl argv and was allowed): a script run by
bash/sh/zsh/dash <file>, source <file>, . <file>, or by path (./x.sh, /abs/x) is read and checked the same way, two
levels deep, up to SCRIPT_MAX_BYTES; relative paths resolve against the hook's cwd and any earlier `cd`.
GUARD_HEADER_TOKEN_SCRIPTS=refuse refuses a script hit; the default, warn, allows it with a systemMessage, because
128 host scripts put tokens on argv when this shipped and refusing would stop them all at once.
Inside a script, a quoted string is read as a command only when ssh, kubectl, docker or eval runs it, so test
fixtures and echo text pass; comments, single quotes and quoted heredoc bodies are not searched for $(...).
Not caught: a whole header held in a variable (-H "$H") unless the script assigns it, a heredoc fed to a shell, python subprocess;
a script over the size cap, deeper than two levels, or named through a variable the hook cannot expand.
Each refusal appends one line (time, lane, header name; never the value) to GUARD_HEADER_TOKEN_LOG, default
~/.cache/claude-bus/guard-header-token.log: that log is how refusals are counted.
Tokenizing is guard-zsh.py's scan/segments (GUARD_ZSH_PATH, default next to this file). Exit 2 + stderr refuses; anything
unexpected (bad stdin, missing module, unterminated quote) allows: a broken guard never blocks a session.
"""
import importlib.util
import json
import os
import re
import sys
import time

# wrapper -> its options that take the next word as their value (sudo -E takes none: it must not swallow the command)
WRAPPERS = {
    "env": {"-u", "--unset", "-C", "--chdir", "-S", "--split-string"},
    "timeout": {"-s", "--signal", "-k", "--kill-after"},
    "nice": {"-n", "--adjustment"},
    "nohup": set(), "time": set(), "command": set(), "exec": {"-a"},
    "xargs": {"-n", "-s", "-I", "-L", "-P", "-d", "-E", "-a", "--max-args", "--max-procs", "--delimiter", "--arg-file"},
    "sudo": {"-u", "-g", "-C", "-h", "-p", "-U", "-r", "-t", "--user", "--group", "--host", "--prompt"},
    "watch": {"-n", "--interval", "-d"},
    "stdbuf": {"-i", "-o", "-e"},
}
SHELLS = {"bash", "sh", "zsh", "dash"}
HEADER_OPTION_CLIENTS = {"curl", "wget", "gh"}
ITEM_CLIENTS = {"http", "https", "xh", "xhs"}   # HTTPie syntax: headers are Name:value items, not options
CLIENTS = HEADER_OPTION_CLIENTS | ITEM_CLIENTS
HTTPIE_HEADER_ITEM = re.compile(r"[A-Za-z][\w-]*:(?![/=])")
SUBSTITUTION = re.compile(r"\$\(((?:[^()]|\([^()]*\))*)\)|`([^`]*)`")
ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*\+?=")
DURATION = re.compile(r"\d+(?:\.\d+)?[smhd]?$")
SHORT_CLUSTER_ENDING_IN_H = re.compile(r"-[A-Za-z]*H$")
PREFILTER = re.compile(r"curl|wget|gh|xh|http|sh\b|source|(?:^|[\s;&|(])\.\s|/")
SHELL_VALUE_OPTIONS = {"-o", "+o", "-O", "+O", "--rcfile", "--init-file"}
RUNNERS = {"ssh", "kubectl", "docker", "podman", "nerdctl", "eval"}   # run a quoted string as a command
SCRIPT_MAX_BYTES = 256 * 1024
SCRIPT_MAX_DEPTH = 2
SECRET_NAME = re.compile(r"token|auth|secret|cookie|session|password|(?:api|access|private)[-_]?key", re.IGNORECASE)
TOKEN_PREFIX = re.compile(r"\b(?:ghp_|gho_|ghs_|github_pat_|glpat-|CCIPAT_|xox[abpr]-|sk-|eyJ)[\w.-]{16,}")


def load_tokenizer():
    path = os.environ.get("GUARD_ZSH_PATH") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "guard-zsh.py")
    spec = importlib.util.spec_from_file_location("guard_zsh", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def command_index(words, reserved):
    """Index of the word that runs, after reserved words, assignments and wrappers; None when none."""
    i = 0
    while i < len(words):
        t = words[i].text
        name = os.path.basename(t)
        if t in reserved or ASSIGNMENT.match(t):
            i += 1
        elif name in WRAPPERS:
            i += 1
            while i < len(words) and (words[i].text.startswith("-") or ASSIGNMENT.match(words[i].text)
                                      or (name == "timeout" and DURATION.match(words[i].text))):
                i += 2 if words[i].text in WRAPPERS[name] else 1
        else:
            return i
    return None


def header_values(client, args):
    """The header values the client is given in args."""
    if client in ITEM_CLIENTS:
        return [a for a in args if HTTPIE_HEADER_ITEM.match(a)]
    if client == "gh" and args[:1] != ["api"]:
        return []   # gh pr create/list -H is --head <branch>
    values, k = [], 0
    while k < len(args):
        a = args[k]
        if a == "--header" or SHORT_CLUSTER_ENDING_IN_H.match(a):
            if k + 1 < len(args):
                values.append(args[k + 1])
            k += 2
            continue
        if a.startswith("--header="):
            values.append(a.split("=", 1)[1])
        elif a.startswith("-H"):
            values.append(a[2:])
        k += 1
    return values


def secret_header(value):
    """The header's name when it is secret-shaped, else None. -H @file reads headers from a file: the safe form."""
    if value.startswith("@") or ":" not in value:
        return None
    name, _, rest = value.partition(":")
    if SECRET_NAME.search(name) or TOKEN_PREFIX.search(rest):
        return name.strip()
    return None


def credential_option(client, args):
    """The option that puts a password or bearer on argv (curl -u user:pw, --oauth2-bearer, wget --password), or None."""
    for k, a in enumerate(args):
        value = args[k + 1] if k + 1 < len(args) else ""
        if client == "curl" and a == "--oauth2-bearer" or a.startswith("--oauth2-bearer="):
            return "--oauth2-bearer"
        if client == "curl" and (a in ("-u", "--user") and ":" in value.strip(":")
                                 or a.startswith("--user=") and ":" in a[7:].strip(":")):
            return "-u user:password"
        if client == "wget" and (a in ("--password", "--http-password") or a.startswith(("--password=", "--http-password="))):
            return "--password"
    return None


def shell_script(args):
    """The script of `bash -c '<script>'` (also -lc, -ec ...), or None."""
    for k, a in enumerate(args):
        if a.startswith("-") and not a.startswith("--") and "c" in a[1:] and k + 1 < len(args):
            return args[k + 1]
    return None


def shell_file_arg(args):
    """The script file of `bash [options] <file> [args]` or `bash < file`, or None."""
    k = 0
    while k < len(args):
        a = args[k]
        if a == "<":
            return args[k + 1] if k + 1 < len(args) else None
        if a.startswith("<"):
            return a[1:]
        if re.fullmatch(r"-[A-Za-z]*s[A-Za-z]*", a):
            return None
        if a in SHELL_VALUE_OPTIONS or (re.fullmatch(r"[-+][A-Za-z]*[oO]", a) and not a.startswith("--")):
            k += 2
        elif a.startswith(("-", "+")):
            k += 1
        else:
            return a
    return None


def script_path(words):
    """The file a segment runs as a script, or None."""
    name = os.path.basename(words[0])
    if name in SHELLS:
        return shell_file_arg(words[1:])
    if name in ("source", "."):
        return words[1] if len(words) > 1 else None
    if "/" in words[0] and name not in CLIENTS:
        return words[0]
    return None


SCRIPT_ASSIGNMENT = re.compile(r"""(?:^|[\s;])([A-Za-z_][A-Za-z0-9_]*)=("[^"\n]*"|'[^'\n]*'|[^\s;"'\n]*)""")
PLAIN_VALUE = re.compile(r"[^\"'`()<>|;&\\]*")


def expand_assignments(text):
    """The script with $NAME / ${NAME} replaced by values assigned in it, so -H "$HDR" shows its header.
    One pass, plain values only (no quotes inside), so a secret built from variables is still read by name."""
    values = {}
    for name, raw in SCRIPT_ASSIGNMENT.findall(text):
        value = raw[1:-1] if raw[:1] in "\"'" and len(raw) >= 2 else raw
        value = SUBSTITUTION.sub("x", value)   # H="Circle-Token: $(cat f)" still names its header
        if PLAIN_VALUE.fullmatch(value):
            values[name] = value
    for name, value in values.items():
        text = re.sub(r"\$(?:\{" + name + r"\}|" + name + r"(?![A-Za-z0-9_]))", lambda _m: value, text)
    return text


HEREDOC = re.compile(r"""<<-?\s*(['"])(\w+)\1[^\n]*\n""")


def live_text(text):
    """text without comments, single-quoted and $'...' strings, escapes and quoted-heredoc bodies: where $(...) and
    `...` really run. Inside double quotes an apostrophe is a plain character."""
    out, i, n, in_double = [], 0, len(text), False
    while i < n:
        c = text[i]
        if c == "\\":
            out.append("  ")
            i += 2
        elif c == '"':
            in_double = not in_double
            out.append(c)
            i += 1
        elif in_double:
            out.append(c)
            i += 1
        elif c == "$" and text.startswith("$'", i):
            j = i + 2
            while j < n and text[j] != "'":
                j += 2 if text[j] == "\\" else 1
            i = j + 1
        elif c == "'":
            j = text.find("'", i + 1)
            i = n if j < 0 else j + 1
        elif c == "#" and (i == 0 or text[i - 1] in " \t\n;&|("):
            j = text.find("\n", i)
            i = n if j < 0 else j
        elif c == "<" and (m := HEREDOC.match(text, i)):
            end = re.compile(r"^[ \t]*" + m.group(2) + r"[ \t]*$", re.MULTILINE).search(text, m.end())
            out.append("\n")
            i = n if end is None else end.end()
        else:
            out.append(c)
            i += 1
    return "".join(out)


ANSI_STRING = re.compile(r"\$'(?:[^'\\]|\\.)*'")   # $'...' with \' inside; guard-zsh's scan loses quote sync on it


SCRIPT_CACHE = {}


def script_file(path, cwd):
    """The script's full path, trying the process cwd and then the calling script's directory, or None."""
    rel = os.path.expanduser(os.path.expandvars(path))
    for base in cwd:
        full = os.path.realpath(os.path.join(base or os.getcwd(), rel))
        if os.path.isfile(full):
            return full
    return None


def first_line_naming(text, header):
    needle = header.split(" ", 1)[0].lower()   # "-u user:password" is found by its option
    for number, line in enumerate(text.splitlines(), 1):
        if needle in line.lower():
            return number
    return 0


def check_script(path, cwd, tok, depth):
    """(header, "file:line") when the script puts a secret on argv, else None. cwd is (process cwd, script dir)."""
    if depth >= SCRIPT_MAX_DEPTH:
        return None
    full = script_file(path, cwd)
    if full is None:
        return None
    if (full, depth) in SCRIPT_CACHE:   # a script run 40 times is read once
        return SCRIPT_CACHE[full, depth]
    SCRIPT_CACHE[full, depth] = None    # a script that runs itself stops here
    try:
        if os.path.getsize(full) > SCRIPT_MAX_BYTES:
            return None
        with open(full, errors="replace") as f:
            text = f.read()
    except OSError:
        return None
    inner_cwd = (cwd[0], os.path.dirname(full))
    try:
        found = check(expand_assignments(ANSI_STRING.sub("''", text)), tok, inner_cwd, depth + 1)
    except Exception:   # an untokenizable script is allowed alone; it must not hide a refusal elsewhere in the command
        return None
    if isinstance(found, tuple):   # found in a script this one runs: that file is the one to fix
        SCRIPT_CACHE[full, depth] = found
        return found
    result = (found, f"{full}:{first_line_naming(text, found)}") if found else None
    SCRIPT_CACHE[full, depth] = result
    return result


def check_client(words):
    """The secret's name when words (a client and its args) put one on argv, else None."""
    client, args = os.path.basename(words[0]), words[1:]
    for value in header_values(client, args):
        found = secret_header(value)
        if found:
            return found
    return credential_option(client, args)


def check(command, tok, cwd=(None, None), depth=0):
    """The secret header's name when the command passes one on argv, or (header, "file:line") for a script hit,
    else None."""
    previous = cwd[0]
    for m in SUBSTITUTION.finditer(live_text(command)):
        found = check(m.group(1) if m.group(1) is not None else m.group(2), tok, cwd, depth)
        if found:
            return found
    for seg in tok.segments(tok.scan(command)):
        i = command_index(seg, tok.RESERVED)
        if i is None:
            continue
        words = [w.text for w in seg[i:]]
        if words[0] in ("cd", "pushd") and len(words) > 1:
            target = previous if words[1] == "-" else os.path.join(cwd[0] or os.getcwd(), os.path.expanduser(words[1]))
            previous, cwd = cwd[0], (target, cwd[1])
            continue
        if os.path.basename(words[0]) in SHELLS and shell_script(words[1:]):
            found = check(shell_script(words[1:]), tok, cwd, depth)
            if found:
                return found
            continue
        path = script_path(words)
        if path:
            found = check_script(path, cwd, tok, depth)
            if found:
                return found
            if os.path.basename(words[0]) in SHELLS | {"source", "."}:
                continue
        # The client may be the command itself, or the command another one runs: kubectl exec -- curl, ssh h 'curl ...'.
        for k, word in enumerate(words):
            if os.path.basename(word) in CLIENTS:
                found = check_client(words[k:])
            elif word.split(" ", 1)[0] in CLIENTS and " " in word and (depth == 0 or os.path.basename(words[0]) in RUNNERS):
                found = check(word, tok, cwd, depth)
            else:
                continue
            if found:
                return found
            break
    return None


def log_refusal(lane, header, where=""):
    path = os.environ.get("GUARD_HEADER_TOKEN_LOG") or os.path.expanduser("~/.cache/claude-bus/guard-header-token.log")
    try:
        with open(path, "a") as f:
            f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S%z')}\t{lane or 'host'}\t{header}\t{where}\n")
    except OSError:
        pass


def main():
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return 0
    if payload.get("tool_name") != "Bash":
        return 0
    command = (payload.get("tool_input") or {}).get("command") or ""
    if not isinstance(command, str) or not PREFILTER.search(command):
        return 0
    found = check(command, load_tokenizer(), (payload.get("cwd"), None))   # an error here falls to the catch-all: allow
    if not found:
        return 0
    header, where = found if isinstance(found, tuple) else (found, "")
    lane = os.environ.get("DBOX_LANE", "")
    if where and os.environ.get("GUARD_HEADER_TOKEN_SCRIPTS", "warn") != "refuse":
        log_refusal(lane, header, f"warn {where}")
        json.dump({"systemMessage": f"guard-header-token: {where} puts the {header} header on curl's command line "
                   f"(readable in ps). Allowed for now; move it to a 0600 curl config file."}, sys.stdout)
        return 0
    log_refusal(lane, header, where)
    place = f"{where} puts the '{header}' header" if where else f"'{header}' puts a secret"
    sys.stderr.write(
        f"Refused by guard-header-token: {place} on the command line, where ps, shell "
        f"history and the transcript can read it. Use a 0600 curl config file instead:\n"
        f"  cfg=$(mktemp); chmod 600 \"$cfg\"; printf 'header = \"{header}: %s\"\\n' \"$T\" > \"$cfg\"; "
        f"curl --config \"$cfg\" <url>; rm -f \"$cfg\"\n"
        f"(curl's config also takes user = and oauth2-bearer =; gh reads GH_TOKEN from the environment.)\n")
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception:
        sys.exit(0)
