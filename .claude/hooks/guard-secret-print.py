#!/usr/bin/env python3
"""guard-secret-print.py: PreToolUse hook for Bash. Refuses a command that prints other processes' command lines or
environments, unless that output goes through a masking filter named redact.py.

Why: ps printed full args three times, and the context7 API key, which an MCP server takes on its command line, landed
in transcripts, a sample file and a world-readable file. Every earlier fix was a rule.

Refused:
- ps with -f/-F/-O (any cluster), a format naming args, cmd, command or %a (also PS_FORMAT=), or a dashless first word
  (aux, ax, x, a bare pid) unless it is a BSD o-format without e.
- pgrep -a/--list-full, or -l with -f; pstree -a; systemctl status; systemd-cgls; loginctl *-status; busybox ps.
- kubectl logs or events (also get/describe events): a truncated ECR token once reached a local event.
- any word naming /proc/.../cmdline or environ (also after <, with $(...) or a glob for the pid, task paths, $p/cmdline),
  find over /proc for them, and grep -r or rg on /proc.
Found as the command, after cd/;/&&/groups/wrappers, inside bash -c, eval, $(...) and backticks, and in what a runner
runs (tmux new-window/send-keys, ssh, watch, setsid, ionice, taskset, chrt, docker/kubectl exec, nsenter, flock).
Allowed: a later stage of the same pipeline runs redact.py as its command, with no stdout redirect or tee before it
(either leaves a raw copy on disk). Text in single quotes and quoted heredoc bodies is prose, except as a runner's script.
Not caught: a script file that runs ps (a sampler script did), text piped into a shell, python/psutil, top -c,
obfuscation (P=ps; $P aux), and printed URLs with a token in the query (a guard sees the command, not the log).
- AWS account ids (4 prints in 2 days): kubectl get with a jsonpath, custom-columns or template naming
  image, or json/yaml of a workload, pod or node, or wide of a workload (pods wide has no image column); logcli query
  and instant-query; curl or wget to a Loki /loki/api/ query or tail; aws sts get-caller-identity, aws ecr
  describe-repositories and describe-images. redact.py masks the ids too, so the fix is the same pipe.
Cluster logs, not caught: describe pod (its Events section; refusing it blocks everyday reads), a shell
alias such as k, docker logs, stern, journalctl. Counts (logs | wc -l) are refused too; pipe through redact.py first.
Each refusal appends one line (time, lane, rule; never the command) to GUARD_SECRET_PRINT_LOG, default
~/.cache/claude-bus/guard-secret-print.log. GUARD_REDACT and GUARD_ALIVE name the redact and liveness commands each
refusal suggests. Exit 2 + stderr refuses; anything unexpected allows.
"""
import importlib.util
import json
import os
import re
import sys
import time

PREFILTER = re.compile(r"\bps\b|pgrep|/proc|cmdline|environ|pstree|systemctl|systemd-cgls|loginctl|\blogs\b|\bevents?\b|\bev\b|/log\b"
                       r"|kubectl|\boc\b|logcli|/loki/|\baws\b")
ARGS_FIELD = re.compile(r"(?:^|[,\s=]|^-[a-zA-Z]*o)(?:args|cmd|command|%a)(?=$|[,\s=:])")
PS_FORMAT = re.compile(r"PS_FORMAT=\S*(?:args|cmd|command|%a)")
PROC_WORD = re.compile(r"/proc/\S*(?:cmdline|environ)|[/<](?:cmdline|environ)$")
PROC_DIR = re.compile(r"^/proc(?:/[^/]*)?/?$")
SUBSTITUTION = re.compile(r"\$\(((?:[^()]|\([^()]*\))*)\)|`([^`]*)`")
RUNNERS = {"tmux", "ssh", "eval", "watch", "setsid", "ionice", "taskset", "chrt", "docker", "kubectl", "nsenter",
           "flock", "busybox", "systemd-run"}
GROUPING = {"(", ")", "{", "}"}
PROCESS_TOOLS = {"ps", "pgrep", "pstree", "systemctl", "systemd-cgls", "loginctl"}
ACCOUNT_TOOLS = {"logcli", "curl", "wget", "aws"}
LOKI_READ = re.compile(r"/loki/api/v1/(?:query|tail)")
AWS_ACCOUNT_READS = [("sts", "get-caller-identity"), ("ecr", "describe-repositories"), ("ecr", "describe-images")]


def load(env, name):
    path = os.environ.get(env) or os.path.join(os.path.dirname(os.path.abspath(__file__)), name)
    spec = importlib.util.spec_from_file_location(name.replace("-", "_")[:-3], path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def ps_leak(args):
    first = args[0] if args else ""
    return (any(ARGS_FIELD.search(a) for a in args)
            or any(re.fullmatch(r"-[a-zA-Z]*[fFO][a-zA-Z]*", a) for a in args)
            or bool(re.fullmatch(r"[a-zA-Z]+|\d+", first)) and ("o" not in first or "e" in first))


def pgrep_leak(args):
    short = "".join(a[1:] for a in args if re.fullmatch(r"-[a-zA-Z]+", a))
    return "a" in short or "--list-full" in args or ("l" in short or "--list-name" in args) and ("f" in short or "--full" in args)


def tool_leak(name, args):
    """The rule a process tool breaks, else None."""
    if name == "ps" and ps_leak(args):
        return "ps"
    if name == "pgrep" and pgrep_leak(args):
        return "pgrep"
    if name == "pstree" and any(re.fullmatch(r"-[a-zA-Z]*a[a-zA-Z]*|--arguments", a) for a in args):
        return "pstree"
    if name == "logcli" and any(a in ("query", "instant-query") for a in args):
        return "aws-acct"
    if name in ("curl", "wget") and any(LOKI_READ.search(a) for a in args):
        return "aws-acct"
    if name == "aws":
        words = [a for a in args if not a.startswith("-")]
        if any(pair in AWS_ACCOUNT_READS for pair in zip(words, words[1:])):
            return "aws-acct"
    if name == "systemctl" and "status" in args or name == "systemd-cgls" or name == "loginctl" and any(a.endswith("-status") for a in args):
        return "systemd"
    return None


# Global flags whose value is the next word, so "-n y logs" names logs, not y.
KUBE_VALUE_FLAGS = {"-n", "--namespace", "--context", "--kubeconfig", "--cluster", "--user", "-s", "--server",
                    "--as", "--as-group", "--as-uid", "--token", "--request-timeout", "-l", "--selector", "-c",
                    "--container", "-v", "--v", "-o", "--output", "--cache-dir", "--certificate-authority",
                    "--client-certificate", "--client-key", "--tls-server-name", "--username", "--password", "--raw"}
KUBE_CLIS = ("kubectl", "oc")
EVENT_RESOURCE = re.compile(r"(events?|ev)(\.|$)")  # event, ev, events.events.k8s.io
RAW_LEAK = re.compile(r"/(events|log)(\?|/|$)")
# Kinds whose json/yaml prints an image ref (nodes list theirs under status.images); wide adds an IMAGES column to
# the controllers only.
WIDE_IMAGE_KINDS = {"deployment", "deployments", "deploy", "daemonset", "daemonsets", "ds", "statefulset",
                    "statefulsets", "sts", "replicaset", "replicasets", "rs", "job", "jobs", "cronjob", "cronjobs", "cj",
                    "replicationcontroller", "replicationcontrollers", "rc", "all"}
DOC_IMAGE_KINDS = WIDE_IMAGE_KINDS | {"pod", "pods", "po", "node", "nodes", "no"}
TEMPLATE_OUTPUT = re.compile(r"(?:jsonpath|custom-columns|go-template|template)\b")


def kube_output(args):
    """The -o/--output value of a cluster CLI call, else ""."""
    for k, a in enumerate(args):
        if a in ("-o", "--output") and k + 1 < len(args):
            return args[k + 1]
        for prefix in ("--output=", "-o=", "-o"):
            if a.startswith(prefix) and a != prefix:
                return a[len(prefix):]
    return ""


def kube_image_leak(args):
    """True when kubectl get prints image refs, which name the AWS account in their ECR host."""
    words, flag = [], None
    for a in args:
        if flag:
            flag = None
        elif a in KUBE_VALUE_FLAGS:
            flag = a
        elif not a.startswith("-"):
            words.append(a)
    if words[:1] != ["get"]:
        return False
    output = kube_output(args)
    if TEMPLATE_OUTPUT.match(output):
        return "image" in output.lower()
    kinds = {part.split("/")[0].split(".")[0].lower() for w in words[1:2] for part in w.split(",")}
    if output in ("json", "yaml"):
        return bool(kinds & DOC_IMAGE_KINDS)
    return output == "wide" and bool(kinds & WIDE_IMAGE_KINDS)


def kube_leak(args):
    """The rule a cluster CLI call breaks, else None."""
    if kube_print_leak(args):
        return "kube-logs"
    return "aws-acct" if kube_image_leak(args) else None


def kube_print_leak(args):
    """True when a cluster CLI call prints pod logs or events, where tokens and pull secrets show up."""
    words, flag = [], None
    for a in args:
        if flag:
            if flag == "--raw" and RAW_LEAK.search(a):
                return True
            flag = None
        elif a in KUBE_VALUE_FLAGS:
            flag = a
        elif a.startswith("--raw=") and RAW_LEAK.search(a):
            return True
        elif not a.startswith("-"):
            words.append(a)
    if words[:1] in (["logs"], ["events"]) or words[:2] in (["alpha", "events"], ["adm", "node-logs"]):
        return True
    return words[:1] in (["get"], ["describe"]) and \
        any(EVENT_RESOURCE.match(part) for w in words[1:] for part in w.split(","))


def runner_leak(words, tok, ht):
    """What a runner runs: a later word holding a script, or a process tool word with its args."""
    if os.path.basename(words[0]) == "busybox" and words[1:2] == ["ps"]:
        return "ps"
    for k, word in enumerate(words[1:], start=1):
        if re.search(r"\s", word):
            found = check(word, tok, ht)
            if found:
                return found
        elif os.path.basename(word) in PROCESS_TOOLS | ACCOUNT_TOOLS:
            return tool_leak(os.path.basename(word), words[k + 1:])
        elif os.path.basename(word) in KUBE_CLIS and kube_leak(words[k + 1:]):
            return kube_leak(words[k + 1:])
    return None


def stage_leak(seg, tok, ht):
    """The rule one pipeline stage breaks, else None."""
    words = [w.text for w in seg]
    if any(PROC_WORD.search(w) for w in words):
        return "proc"
    i = ht.command_index(seg, tok.RESERVED)
    if i is None:
        return None
    if re.search(r"\s", words[i]):  # watch 'ps aux': the wrapper's command is one quoted word
        return check(words[i], tok, ht)
    name, args = os.path.basename(words[i]), words[i + 1:]
    if name == "find" and any(PROC_DIR.match(w) for w in args) and any(re.search(r"cmdline|environ", w) for w in args):
        return "proc"
    if (name == "rg" or name == "grep" and any(re.fullmatch(r"-[a-zA-Z]*[rR][a-zA-Z]*|--recursive", a) for a in args)) \
            and any(PROC_DIR.match(w) for w in args):
        return "proc"
    if name in ht.SHELLS:
        script = ht.shell_script(args)
        return check(script, tok, ht) if script else None
    if name in KUBE_CLIS and kube_leak(args):
        return kube_leak(args)
    if name in RUNNERS:
        return runner_leak(words[i:], tok, ht)
    return tool_leak(name, args)


def python_script(args):
    """The basename of the first word after python's flags, else None. After -c or -m that word is code or a module
    name, never redact.py, so those stay refused."""
    k = 0
    while k < len(args) and args[k].startswith("-"):
        k += 2 if args[k] in ("-W", "-X") else 1
    return os.path.basename(args[k]) if k < len(args) else None


def redacted_later(stages, k, ht, tok):
    """True when stage k's output reaches a redact.py stage with no raw copy on the way."""
    if any(re.match(r"(?:1|&)?>", w.text) for w in stages[k]):
        return False
    for seg in stages[k + 1:]:
        i = ht.command_index(seg, tok.RESERVED)
        if i is None:
            continue
        words = [w.text for w in seg]
        name = os.path.basename(words[i])
        if name == "tee":
            return False
        if name == "redact.py" or name.startswith("python") and python_script(words[i + 1:]) == "redact.py":
            return True
    return False


def pipelines(tokens):
    """Pipelines as lists of stages (Words). Separators inside ( ) or { } stay in the pipeline, so
    `{ ps aux; } | redact.py` is one; a newline right after | continues it."""
    stages, cur, depth, prev = [], [], 0, None
    for t in list(tokens) + [";"]:
        if not isinstance(t, str):
            if t.text in GROUPING:
                depth += 1 if t.text in "({" else -1
            else:
                cur.append(t)
            prev = t
            continue
        if t in GROUPING:
            depth += 1 if t == "(" else -1
            continue
        if t == "\n" and prev in ("|", "|&"):
            continue
        if cur:
            stages.append(cur)
        cur, prev = [], t
        if t not in ("|", "|&") and depth <= 0:
            yield stages
            stages = []


def prose_removed(command):
    """command without single-quoted text and quoted heredoc bodies, which the shell never expands."""
    kept, delim = [], None
    for line in command.split("\n"):
        if delim is not None:
            if line.strip() == delim:
                delim = None
            continue
        m = re.search(r"<<-?\s*['\"\\]([^\s'\";&|()<>]+)", line)
        delim = m.group(1) if m else None
        kept.append(line)
    return re.sub(r"'[^']*'", "''", "\n".join(kept))


def check(command, tok, ht):
    """The rule command breaks, else None."""
    command = re.sub(r"\$'(?:[^'\\]|\\.)*'", "''", command)
    for m in SUBSTITUTION.finditer(prose_removed(command)):
        found = check(m.group(1) if m.group(1) is not None else m.group(2), tok, ht)
        if found:
            return found
    if PS_FORMAT.search(command) and re.search(r"\bps\b", command):
        return "ps"
    outer = re.sub(r"&>", ">", re.sub(r"\d*>&\d*-?", " ", command))
    try:
        tokens = tok.scan(outer)
    except ValueError:
        return None
    for stages in pipelines(tokens):
        for k, seg in enumerate(stages):
            found = stage_leak(seg, tok, ht)
            if found and not redacted_later(stages, k, ht, tok):
                return found
    return None


def log_refusal(lane, rule):
    path = os.environ.get("GUARD_SECRET_PRINT_LOG") or os.path.expanduser("~/.cache/claude-bus/guard-secret-print.log")
    try:
        with open(path, "a") as f:
            f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S%z')}\t{lane or 'host'}\t{rule}\n")
    except OSError:
        pass


def main():
    # Lanes only: the user's own sessions have no DBOX_LANE.
    if not os.environ.get("DBOX_LANE"):
        return 0
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return 0
    if payload.get("tool_name") != "Bash":
        return 0
    command = (payload.get("tool_input") or {}).get("command") or ""
    if not isinstance(command, str) or not PREFILTER.search(command):
        return 0
    rule = check(command, load("GUARD_ZSH_PATH", "guard-zsh.py"), load("GUARD_HEADER_TOKEN_PATH", "guard-header-token.py"))
    if not rule:
        return 0
    log_refusal(os.environ.get("DBOX_LANE", ""), rule)
    redact = os.environ.get("GUARD_REDACT") or "redact.py"
    if rule == "aws-acct":
        sys.stderr.write(
            f"Refused by guard-secret-print (aws-acct): this prints image refs, Loki lines or aws identity output, "
            f"which carry the AWS account id. To see it, append | {redact}, which masks the id to its last 4 digits. "
            f"For the caller, use --query Arn and pipe through redact.py; --query Account --output text prints a bare "
            f"id redact.py cannot see.\n")
        return 2
    alive = os.environ.get("GUARD_ALIVE") or "pgrep --count"
    sys.stderr.write(
        f"Refused by guard-secret-print ({rule}): this prints other processes' command lines or environments, where "
        f"tokens live (the context7 API key leaked this way three times). For liveness or counts use {alive} "
        f"PATTERN; for a list use ps -eo pid,rss,comm; for a cluster's logs or events, or anything else, pipe the "
        f"output through {redact}.\n")
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception:
        sys.exit(0)
