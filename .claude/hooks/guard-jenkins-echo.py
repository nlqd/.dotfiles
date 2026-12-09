#!/usr/bin/env python3
"""guard-jenkins-echo.py: PreToolUse hook for Bash. Refuses an authenticated curl to Jenkins that prints URLs or headers.

Why (it happened twice): an authenticated curl printed %{redirect_url}; Jenkins put the admin user:password in the
Location URL, so the password landed in the transcript. -i, -I, -D and -v print the same Location
header (and -v the Authorization header too).

Refused when the command mentions jenkins (any case: the host, a JENKINS_URL variable, an in-cluster http://jenkins:8080)
and a curl in it carries credentials and prints a URL or headers:
- credentials: -u/--user, -K/--config, --netrc/--netrc-file/-n, --oauth2-bearer, -H with a secret-shaped header, a @file
  or a $variable, userinfo in an http(s) URL.
- printing: -w/--write-out with %{redirect_url}, %{url_effective}, %{url}, %{url.*}, %{urle.*}, %{json}, %{header_json},
  %header{location} or a @file format; -i/--include/--show-headers, -I/--head, -D/--dump-header (not to /dev/null),
  -v/--verbose, --trace, --trace-ascii, --libcurl.
Found as the command, after cd/;/&&/wrappers, inside bash -c, $(...), backticks, an unquoted heredoc body, and in what
ssh or kubectl exec runs. A line the tokenizer cannot read falls back to shell-splitting each curl's own segment.
Allowed: -w '%{http_code}' (the fix), anonymous reads, other hosts, curl as an argument (grep curl), comments and quoted
heredoc bodies.
Not caught or cut: wget (it sends no credentials until challenged), a helper script that runs curl,
python/requests, http/xh, a heredoc or here-string fed to a shell, tmux/docker runners, options or formats
held in variables, arrays or functions, write-out or credentials set inside the -K file, and a line that reaches Jenkins
with no "jenkins" in it. A $(...) inside single quotes (prose) is refused: reword or use a quoted heredoc.
Also, for any host: a curl whose -u/--user value, or the user line of its -K/--config file, has no ":password"
part. curl then prompts for the password and echoes the user part, which has been a bare token in one case and the whole
basic-auth pair in another. A -u held in a $variable and a -K file that cannot be read here are allowed.
Each refusal appends one line (time, lane, option; never the command) to GUARD_JENKINS_ECHO_LOG, default
~/.cache/claude-bus/guard-jenkins-echo.log.
Command parsing is guard-header-token.py's (GUARD_HEADER_TOKEN_PATH), tokenizing is guard-zsh.py's (GUARD_ZSH_PATH);
both default to files next to this one. Exit 2 + stderr refuses; anything unexpected allows.
"""
import importlib.util
import json
import os
import re
import shlex
import sys
import time

PREFILTER = re.compile(r"(?i)(?=.*jenkins)(?=.*\bcurl\b)", re.DOTALL)
LEAKY_WRITE_OUT = re.compile(r"%\{(?:redirect_url|url_effective|urle?(?:\.\w+)?|json|header_json)\}|%header\{location\}",
                             re.IGNORECASE)
USERINFO_URL = re.compile(r"https?://[^/\s@]+@", re.IGNORECASE)
HEREDOC = re.compile(r"(?<!<)<<(-?)\s*(['\"]|\\)?([^\s'\";&|()<>]+)")
CLIENT_WORD = re.compile(r"\bcurl\b")
CURL_VALUE_SHORT = set("AbcCdDeEFHKmoPQrtTuUwxXyYz")
CURL_CREDENTIAL_LONG = {"--user", "--config", "--netrc", "--netrc-file", "--netrc-optional", "--oauth2-bearer"}
CURL_PRINT = {"-i", "-I", "-v", "--include", "--show-headers", "--head", "--verbose", "--trace", "--trace-ascii", "--libcurl"}
CONFIG_USER = re.compile(r"^\s*(?:--user|-u|user)\b\s*(?:[=:]\s*|\s+)(.*?)\s*$")
# Commands that run a later word as a command or a shell string (an in-cluster Jenkins is reached through kubectl exec).
RUNNERS = {"ssh", "kubectl"}


def load(env, name):
    path = os.environ.get(env) or os.path.join(os.path.dirname(os.path.abspath(__file__)), name)
    spec = importlib.util.spec_from_file_location(name.replace("-", "_")[:-3], path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def curl_options(args):
    """(option, value) pairs curl reads from args; short clusters split, a value-taking letter takes the rest."""
    pairs, k = [], 0
    while k < len(args):
        a = args[k]
        nxt = args[k + 1] if k + 1 < len(args) else ""
        if a.startswith("--"):
            name, eq, value = a.partition("=")
            pairs.append((name, value if eq else nxt))
        elif a.startswith("-") and len(a) > 1:
            for j, letter in enumerate(a[1:], start=1):
                if letter in CURL_VALUE_SHORT:
                    attached = a[j + 1:]
                    pairs.append(("-" + letter, attached or nxt))
                    if not attached:
                        k += 1
                    break
                pairs.append(("-" + letter, ""))
        else:
            pairs.append(("", a))
        k += 1
    return pairs


def curl_credentials(name, value, header_token):
    if name in ("-H", "--header"):
        return value.startswith(("@", "$")) or header_token.secret_header(value)
    return name in CURL_CREDENTIAL_LONG or name in ("-u", "-K", "-n") or USERINFO_URL.search(value)


def curl_leak(args, header_token):
    """The printing option when curl has credentials and prints a URL or headers, else None."""
    pairs = curl_options(args)
    if not any(curl_credentials(name, value, header_token) for name, value in pairs):
        return None
    for name, value in pairs:
        if name in ("-w", "--write-out") and (value.startswith("@") or LEAKY_WRITE_OUT.search(value)):
            return f"{name} {value}"
        if name in ("-D", "--dump-header") and value != "/dev/null" or name in CURL_PRINT:
            return name
    return None


def without_quoted_heredoc_bodies(command):
    """command minus the bodies of <<'EOF' heredocs, which bash never expands (an unquoted <<EOF body runs its $(...))."""
    kept, pending = [], []
    for line in command.split("\n"):
        if pending:
            delim, strip_tabs, quoted = pending[0]
            if (line.lstrip("\t") if strip_tabs else line) == delim:
                pending.pop(0)
            elif not quoted:
                kept.append(line)
            continue
        kept.append(line)
        pending = [(m.group(3), bool(m.group(1)), bool(m.group(2))) for m in HEREDOC.finditer(line)]
    return "\n".join(kept)


def crude_check(command, ht, leak=curl_leak):
    """For a line the tokenizer cannot read: each curl and its words up to ; | & or newline (shell-split if they parse)."""
    for m in CLIENT_WORD.finditer(command):
        rest = re.split(r"[;|&\n]", command[m.end():], maxsplit=1)[0]
        try:
            args = shlex.split(rest)
        except ValueError:
            args = [w.strip("'\"") for w in rest.split()]
        found = leak(args, ht)
        if found:
            return found
    return None


def check(command, tok, ht, leak=curl_leak):
    """What leak finds in any curl the command runs (default: an authenticated curl printing a URL or headers)."""
    try:
        return parsed_check(command, tok, ht, leak)
    except ValueError:
        return crude_check(command, ht, leak)


def client_leak(words, ht, leak=curl_leak):
    return leak(words[1:], ht) if os.path.basename(words[0]) == "curl" else None


def parsed_check(command, tok, ht, leak=curl_leak):
    for m in ht.SUBSTITUTION.finditer(without_quoted_heredoc_bodies(command)):
        found = check(m.group(1) if m.group(1) is not None else m.group(2), tok, ht, leak)
        if found:
            return found
    for seg in tok.segments(tok.scan(command)):
        i = ht.command_index(seg, tok.RESERVED)
        if i is None:
            continue
        words = [w.text for w in seg[i:]]
        name = os.path.basename(words[0])
        if name in ht.SHELLS:
            script = ht.shell_script(words[1:])
            found = check(script, tok, ht, leak) if script else None
        elif name in RUNNERS:
            found = runner_leak(words, tok, ht, leak)
        else:
            found = client_leak(words, ht, leak)
        if found:
            return found
    return None


def runner_leak(words, tok, ht, leak=curl_leak):
    """What ssh or kubectl exec runs: a curl word (and its args) or a shell string."""
    for k, word in enumerate(words[1:], start=1):
        if os.path.basename(word) == "curl":
            return client_leak(words[k:], ht, leak)
        if os.path.basename(word) in ht.SHELLS:
            script = ht.shell_script(words[k + 1:])
            return check(script, tok, ht, leak) if script else None
        if re.search(r"\s", word) and CLIENT_WORD.search(word):
            found = check(word, tok, ht, leak)
            if found:
                return found
    return None


def user_without_password(value):
    return bool(value.strip()) and ":" not in value


def config_prompts(path):
    path = os.path.expanduser(os.path.expandvars(path))
    if "$" in path or path == "-":
        return False
    if not os.path.isfile(path):  # a device or fifo would block the read
        return False
    try:
        with open(path) as f:
            lines = f.read(1 << 16).splitlines()
    except (OSError, UnicodeDecodeError):
        return False
    return any(m and user_without_password(m.group(1)) for m in map(CONFIG_USER.match, lines))


def curl_prompt(args, header_token):
    """What makes this curl prompt for a password (and echo its user part), else None."""
    for name, value in curl_options(args):
        if name in ("-K", "--config") and config_prompts(value):
            return f"{name} file has a user line with no password"
        if name in ("-u", "--user") and "$" not in value and user_without_password(value):
            return f"{name} with no password"
    return None


def log_refusal(lane, option):
    path = os.environ.get("GUARD_JENKINS_ECHO_LOG") or os.path.expanduser("~/.cache/claude-bus/guard-jenkins-echo.log")
    try:
        with open(path, "a") as f:
            f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S%z')}\t{lane or 'host'}\t{option}\n")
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
    if not isinstance(command, str) or not CLIENT_WORD.search(command):
        return 0
    tok, ht = load("GUARD_ZSH_PATH", "guard-zsh.py"), load("GUARD_HEADER_TOKEN_PATH", "guard-header-token.py")
    prompt = check(command, tok, ht, leak=curl_prompt)
    if prompt:
        log_refusal(os.environ.get("DBOX_LANE", ""), prompt.split(" ", 1)[0] + " no-password")
        sys.stderr.write(
            f"Refused by guard-jenkins-echo: curl {prompt}. curl would prompt for the password and echo the user part, "
            f"which has been a bare token or a whole basic-auth pair. Build the value as <user>:<secret> from both "
            f"keys (check the key names first), or use -w '%{{http_code}}' on a file that already has both.\n")
        return 2
    if not PREFILTER.match(command):
        return 0
    option = check(command, tok, ht)
    if not option:
        return 0
    log_refusal(os.environ.get("DBOX_LANE", ""), option.split(" ", 1)[0])
    sys.stderr.write(
        f"Refused by guard-jenkins-echo: '{option}' on an authenticated request to Jenkins prints a URL or headers. "
        f"Jenkins puts the admin user:password in its redirect Location, so the password lands in "
        f"the transcript. Print the status only: -o /dev/null -w '%{{http_code}}\\n'. To see where a "
        f"redirect goes, repeat the request without credentials.\n")
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception:
        sys.exit(0)
