#!/usr/bin/env python3
"""PreToolUse hook for Bash: refuse kubectl/helm with no explicit cluster on the same command line.

Why: the default kube context can point at any cluster, a production one included. A bare
'kubectl --namespace ci label secret ...' typed into a fresh shell goes wherever that default points.

A kubectl/kubecolor/helm/stern call passes when the same command line pins the cluster:
  --context NAME / --kube-context NAME (helm) / --kubeconfig FILE, with or without =,
  or KUBECONFIG=FILE as a prefix (also via env), or an earlier 'export KUBECONFIG=FILE' not undone by unset.
A FILE that is ~/.kube/config is the default, not a pin. Flags after -- belong to the container, not kubectl.
Local subcommands pass too: kubectl config get-contexts/current-context/view/get-clusters/get-users,
kubectl config unset current-context (it removes the default, the safe direction),
kubectl version --client, help, completion, kustomize, plugin, --help; helm version/template (no --validate)/repo/...
kubectx/kubens with an argument switch the default and are refused unless KUBECONFIG is pinned.
aws eks update-kubeconfig needs --kubeconfig (or --dry-run): without it, it makes its cluster the default.
Looked into: $(...) and backticks (also inside double quotes), bash/sh/zsh -c and <<<, eval, watch, xargs,
and the command text of tmux send-keys/new-window/split-window/respawn-*/run-shell. That text runs in another
shell, so a pin in this one does not reach it.
Unparsable input naming kubectl/helm/stern with no pin word anywhere is refused; other unparsable input passes.

Also refuses a `kubectl get` of secrets whose output can carry their values (an agent once wrote .data to a file
under the default umask): -o yaml/json/*-file, -v 8 and up (the response body), --raw under /secrets, and a
jsonpath/custom-columns/template that prints the whole object or any path but .type/.kind/.apiVersion/.immutable or a
safe .metadata field (name, labels.*, ownerReferences.*, ...). No opt-out: a umask cannot be checked here, because
redirect targets are not seen. Gaps: ssh, -f/-k, a resource in a variable, view-last-applied, create --dry-run -o yaml.

Reads the hook JSON on stdin. Exit 2 with the reason on stderr refuses; exit 0 allows.
Gaps: scripts and Makefiles that call kubectl, ssh, find -exec, a heredoc fed to a shell,
aliases and functions are not looked into. A --context "$VAR" counts as a pin even if VAR is empty.
"""
import json
import os
import re
import sys

KUBE_TOOLS = {"kubectl", "kubecolor", "helm", "stern"}
CTX_TOOLS = {"kubectx", "kubens"}
KUBE_WORD = re.compile(r"\b(kubectl|kubecolor|helm|stern|kubectx|kubens)\b")
PIN_WORD = re.compile(r"--context|--kube-context|--kubeconfig|KUBECONFIG=")
PIN_FLAGS = {"--context", "--kube-context", "--kubeconfig"}
KUBECTL_LOCAL = {"help", "completion", "kustomize", "plugin"}
KUBECTL_CONFIG_READ = {"current-context", "get-contexts", "view", "get-clusters", "get-users"}
HELM_LOCAL = {"version", "template", "repo", "lint", "package", "show", "inspect", "search", "completion",
              "env", "help", "create", "dependency", "dep", "plugin", "pull", "fetch", "verify", "registry"}
# Flags whose value is the next word, so that word is not taken for the subcommand.
VALUE_FLAGS = {"-n", "--namespace", "--cluster", "--user", "-s", "--server", "--token", "--as", "--as-group",
               "-o", "--output", "-l", "--selector", "-f", "--filename", "-c", "--container", "-v", "--v",
               "--request-timeout", "--field-selector", "--sort-by", "-L", "--label-columns", "--username",
               "--password", "--certificate-authority", "--client-key", "--client-certificate",
               "--tls-server-name", "--cache-dir", "--chunk-size", "--as-uid", "--profile", "--profile-output",
               "--vmodule", "--log-flush-frequency", "--template", "--raw"} | PIN_FLAGS
TMUX_RUNS = {"send-keys", "send", "new-window", "neww", "split-window", "splitw", "respawn-window", "respawnw",
             "respawn-pane", "respawnp", "new-session", "new", "run-shell", "run"}

PREFIXES = {"sudo", "env", "command", "exec", "nohup", "time", "doas", "nice", "stdbuf", "timeout", "watch", "xargs"}
PREFIX_VALUE_FLAGS = {"sudo": "ug", "doas": "u", "nice": "n", "timeout": "ks", "watch": "n", "xargs": "nILPdsaE"}
LONG_VALUE_FLAGS = {"--user", "--group", "--interval", "--kill-after", "--signal", "--adjustment", "--max-args",
                    "--max-procs", "--delimiter", "--arg-file", "--max-lines", "--replace"}
SHELL_CMDS = {"bash", "sh", "zsh", "dash"}
RESERVED = {"{", "!", "if", "then", "elif", "else", "while", "until", "do"}
ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*\+?=")
OPERATOR_CHARS = ";&|"
DEFAULT_KUBECONFIG = os.path.expanduser("~/.kube/config")
REASON = ("{tool} with no explicit cluster: every kube command must name its cluster, because a default context "
          "can point anywhere, production included. "
          "Pin it on the same command line: --context NAME (helm: --kube-context NAME), --kubeconfig FILE, or a "
          "KUBECONFIG=FILE prefix. 'kubectl config get-contexts' lists the names.")
# update-kubeconfig switches the default file's current-context to the new cluster: how prod became the default
UPDATE_REASON = ("aws eks update-kubeconfig with no --kubeconfig writes ~/.kube/config and makes this cluster the "
                 "host's default context. Write it to its own file: --kubeconfig ~/.kube/<cluster>.yaml.")
CTX_REASON = ("{tool} with an argument rewrites ~/.kube/config, the host's default context. "
              "Use --context NAME on each call instead.")
SECRET_RESOURCES = {"secret", "secrets"}
# Paths a jsonpath/template may print from a secret. Annotations are out: last-applied-configuration holds the data.
SECRET_SAFE_TOP = {"type", "kind", "apiVersion", "immutable"}
SECRET_SAFE_META = {"name", "namespace", "uid", "resourceVersion", "creationTimestamp", "deletionTimestamp",
                    "generation", "finalizers", "labels"}
TEMPLATE_FORMATS = {"jsonpath", "jsonpath-as-json", "custom-columns", "go-template", "template"}
SECRET_DUMP_FORMATS = {"yaml", "json", "go-template-file", "jsonpath-file", "templatefile"}
# A label key may hold escaped dots and a slash: .metadata.labels.app\.kubernetes\.io/name
FIELD_PATH = re.compile(r"(range\s+)?((?:\.[A-Za-z_](?:\\\.|[\w/-])*|\[[^\]]*\])+)")
# The whole object: {{.}}, {@}, {$}, {..x}, printf "%v" . -- a dot or @/$ not starting a field name.
ROOT_REF = re.compile(r"[@$]|\.(?![A-Za-z_\[])")
QUOTED_OR_FILTER = re.compile(r'"(?:\\.|[^"\\])*"|\'[^\']*\'|\[[^\]]*\]')
# kubectl reads `{data.x}` and custom-columns `V:data.x` as `.data.x`: add the dot so the path is seen whole.
DOTLESS = {"jsonpath": re.compile(r"(?<=\{)(?!range\b|end\b)(?=[A-Za-z_])"),
           "jsonpath-as-json": re.compile(r"(?<=\{)(?!range\b|end\b)(?=[A-Za-z_])"),
           "custom-columns": re.compile(r"(?<=:)(?=[A-Za-z_])")}
SECRET_REASON = ("this `get secret` can print the secret's values. "
                 "Names and byte counts only: `kubectl describe secret` shows each key with its byte count; for names "
                 "use `-o name` or a jsonpath of .metadata.name/.type. If the data itself is needed, ask the user first.")
PARSE_REASON = ("cannot parse this command, and it names a kube tool with no pin. Simplify the quoting, or add "
                "--context NAME (helm: --kube-context NAME) / --kubeconfig FILE.")


def matching_paren(s, i):
    """Index of the ) closing the ( at s[i], or raise ValueError."""
    depth = 0
    for j in range(i, len(s)):
        depth += {"(": 1, ")": -1}.get(s[j], 0)
        if depth == 0:
            return j
    raise ValueError("unterminated $(")


def scan(s):
    """(segments, substitutions). Segments are lists of words split at ; & | ( ) and newlines, with quotes
    folded into their word and comments and heredoc bodies dropped. Substitutions are (segment index, text)
    of each $(...) inside double quotes and each backtick, which the shell runs as commands; the index is
    the segment they sit in, so an export earlier on the line covers them. An unquoted $(...) is already
    split into segments by its parens. Raises ValueError on an unterminated quote."""
    segs, subs, words, cur, heredocs = [], [], [], [], []
    i, n = 0, len(s)
    target = False

    def flush():
        nonlocal cur, target
        if cur:
            if not target:
                words.append("".join(cur))
            cur, target = [], False

    def cut():
        nonlocal words, target
        flush()
        target = False
        if words:
            segs.append(words)
        words = []

    def backtick(i):
        end = s.find("`", i + 1)
        if end == -1:
            raise ValueError("unterminated backtick")
        subs.append((len(segs), s[i + 1:end]))
        cur.append(s[i:end + 1])
        return end + 1

    while i < n:
        c = s[i]
        if c == "\n":
            cut()
            i += 1
            for delim, strip_tabs in heredocs:
                while i < n:
                    end = s.find("\n", i)
                    end = n if end == -1 else end
                    line = s[i:end]
                    i = min(end + 1, n)
                    if (line.lstrip("\t") if strip_tabs else line) == delim:
                        break
            heredocs = []
        elif c in " \t":
            flush()
            i += 1
        elif c == "\\":
            if i + 1 < n and s[i + 1] != "\n":
                cur.append(s[i + 1])
            i += 2
        elif c == "'":
            end = s.find("'", i + 1)
            if end == -1:
                raise ValueError("unterminated single quote")
            cur.append("")
            cur.append(s[i + 1:end])
            i = end + 1
        elif c == "`":
            i = backtick(i)
        elif c == '"':
            cur.append("")
            i += 1
            while True:
                if i >= n:
                    raise ValueError("unterminated double quote")
                if s[i] == '"':
                    i += 1
                    break
                if s[i] == "`":
                    i = backtick(i)
                    continue
                if s.startswith("$(", i):
                    end = matching_paren(s, i + 1)
                    subs.append((len(segs), s[i + 2:end]))
                    cur.append(s[i:end + 1])
                    i = end + 1
                    continue
                if s[i] == "\\" and i + 1 < n and s[i + 1] in '"\\$`':
                    i += 1
                cur.append(s[i])
                i += 1
        elif c == "#" and not cur:
            while i < n and s[i] != "\n":
                i += 1
        elif (c in "<>" or s.startswith("&>", i)) and not s.startswith("<<", i):
            # A redirection and its target are not arguments: `kubectl config unset current-context > f`
            # is still the allowed unset, and `> f kubectl get pods` is still a kubectl.
            if "".join(cur).isdigit():
                cur = []
            flush()
            i += 2 if c == "&" else 1
            if i < n and s[i] in ">|&":
                i += 1
            # The next word is the target (the 1 of 2>&1 too). In >(cmd) the paren cuts first, and a cut
            # clears target, so the command is kept.
            target = True
        elif c in OPERATOR_CHARS or c in "()":
            cut()
            i += 1
        elif s.startswith("<<<", i):
            flush()
            words.append("<<<")
            i += 3
        elif s.startswith("<<", i):
            flush()
            i += 2
            strip_tabs = s.startswith("-", i)
            i += strip_tabs
            while i < n and s[i] in " \t":
                i += 1
            delim = ""
            while i < n and s[i] not in " \t\n;&|()<>":
                if s[i] not in "'\"\\":
                    delim += s[i]
                i += 1
            heredocs.append((delim, strip_tabs))
        else:
            cur.append(c)
            i += 1
    cut()
    return segs, subs


def base(word):
    return word.rsplit("/", 1)[-1]


def split_prefixes(seg):
    """(prefix words, command words). timeout takes a duration before its command."""
    i = 0
    while i < len(seg):
        w = seg[i]
        if ASSIGNMENT.match(w) or w in RESERVED:
            i += 1
        elif base(w) in PREFIXES:
            name = base(w)
            values = PREFIX_VALUE_FLAGS.get(name, "")
            i += 1
            while i < len(seg) and seg[i].startswith("-") and len(seg[i]) > 1:
                takes_value = (len(seg[i]) == 2 and seg[i][1] in values) or seg[i] in LONG_VALUE_FLAGS
                i += 2 if takes_value else 1
            if name == "timeout":
                i += 1
            while i < len(seg) and ASSIGNMENT.match(seg[i]):
                i += 1
        else:
            break
    return seg[:i], seg[i:]


def real_kubeconfig(value):
    if not value:
        return False
    path = os.path.expanduser(value.replace("${HOME}", "~").replace("$HOME", "~"))
    return os.path.normpath(path) != DEFAULT_KUBECONFIG


def sets_kubeconfig(word):
    name, eq, value = word.partition("=")
    return name == "KUBECONFIG" and bool(eq) and real_kubeconfig(value)


def own_args(args):
    """kubectl's own arguments: what follows -- is the container's command."""
    return args[:args.index("--")] if "--" in args else args


def pins(args):
    args = own_args(args)
    for k, w in enumerate(args):
        flag, eq, value = w.partition("=")
        if flag not in PIN_FLAGS:
            continue
        if not eq:
            value = args[k + 1] if k + 1 < len(args) and not args[k + 1].startswith("-") else ""
        if value and (flag != "--kubeconfig" or real_kubeconfig(value)):
            return True
    return False


def positionals(args):
    out, skip = [], False
    for w in args:
        if skip:
            skip = False
        elif w.startswith("-"):
            skip = w in VALUE_FLAGS
        else:
            out.append(w)
    return out


def is_local(tool, args):
    args = own_args(args)
    if "--help" in args or "-h" in args:
        return True
    pos = positionals(args)
    verb = pos[0] if pos else ""
    if tool == "stern":
        return False
    if tool == "helm":
        if verb == "template":
            return not any(w == "--validate" or w.startswith("--validate=") for w in args)
        return verb in HELM_LOCAL
    if verb == "config":
        return len(pos) > 1 and (pos[1] in KUBECTL_CONFIG_READ or pos[1:] == ["unset", "current-context"])
    if verb == "version":
        return any(w == "--client" or w == "--client=true" for w in args)
    return verb in KUBECTL_LOCAL


def output_spec(args):
    """(format, -o's own expression, --template). kubectl prints with --template when both are given."""
    value, template = "", ""
    for k, w in enumerate(args):
        nxt = args[k + 1] if k + 1 < len(args) else ""
        if w in ("-o", "--output"):
            value = nxt
        elif w.startswith("--output="):
            value = w.partition("=")[2]
        elif w.startswith("-o") and not w.startswith("--"):
            value = w[2:].removeprefix("=")
        elif w == "--template":
            template = nxt
        elif w.startswith("--template="):
            template = w.partition("=")[2]
    fmt, _, expr = value.partition("=")
    return fmt, expr, template


def names_secret(word):
    return any(r.split("/")[0].split(".")[0].lower() in SECRET_RESOURCES for r in word.split(","))


def gets_secret(args):
    """`get secret[s] ...`, a comma list holding it, or any TYPE/NAME word naming one."""
    pos = positionals(args)
    if len(pos) < 2 or pos[0] != "get":
        return False
    return names_secret(pos[1]) or any("/" in w and names_secret(w) for w in pos[2:])


def verbosity(args):
    for k, w in enumerate(args):
        joined = re.fullmatch(r"--?v(\d+)", w)
        if joined:
            return int(joined.group(1))
        flag, eq, value = w.partition("=")
        if flag in ("-v", "--v"):
            value = value if eq else (args[k + 1] if k + 1 < len(args) else "")
            if value.isdigit():
                return int(value)
    return 0


def safe_path(path):
    """`.type`, `.metadata.name`, `.metadata.labels.app`, `.metadata.ownerReferences.name`, also under `.items`."""
    parts = path.split(".")[1:]
    if parts[:1] == ["items"]:
        parts = parts[1:]
    if len(parts) == 1:
        return parts[0] in SECRET_SAFE_TOP
    if len(parts) < 2 or parts[0] != "metadata":
        return False
    return parts[1] in ("labels", "ownerReferences") or (len(parts) == 2 and parts[1] in SECRET_SAFE_META)


def prints_values(fmt, expr):
    """Can this output show a secret's data? Unknown formats count as yes."""
    if fmt in ("", "name", "wide"):
        return False
    if fmt in SECRET_DUMP_FORMATS or fmt not in TEMPLATE_FORMATS:
        return True
    if fmt in DOTLESS:
        expr = DOTLESS[fmt].sub(".", expr)
    if ROOT_REF.search(QUOTED_OR_FILTER.sub("", expr)):
        return True
    # A range path only iterates; every printed path must be safe, and printing no path dumps the object.
    printed = [re.sub(r"\[[^\]]*\]", "", path) for in_range, path in FIELD_PATH.findall(expr) if not in_range]
    return not printed or not all(safe_path(p) for p in printed)


def secret_dump(args):
    args = own_args(args)
    raw = next((v for k, w in enumerate(args) for v in [w.partition("=")[2] if w.startswith("--raw=")
                else (args[k + 1] if w == "--raw" and k + 1 < len(args) else None)] if v is not None), "")
    if "/secrets" in raw:
        return True
    if not gets_secret(args):
        return False
    fmt, expr, template = output_spec(args)
    if verbosity(args) >= 8:
        return True
    if not template:
        return prints_values(fmt, expr)
    # Which one kubectl prints is not checked here, so both must be safe; a bare `-o go-template` only names the
    # --template's format.
    names_format = fmt in TEMPLATE_FORMATS and not expr
    return prints_values(fmt if fmt in TEMPLATE_FORMATS else "go-template", template) or (
        bool(fmt) and not names_format and prints_values(fmt, expr))


def judge(tool, args, pinned):
    if tool == "kubectl" and secret_dump(args):
        return SECRET_REASON
    if pinned or not args or pins(args) or is_local(tool, args):
        return None
    return REASON.format(tool=tool)


def judge_segment(cmd, prefix, here, depth):
    name = base(cmd[0])
    if any(base(w) == "watch" for w in prefix) and depth < 3:
        # watch joins its arguments and runs them with sh -c
        return check(" ".join(cmd), depth + 1, here)
    if name in KUBE_TOOLS:
        return judge("kubectl" if name == "kubecolor" else name, cmd[1:], here)
    if name in CTX_TOOLS:
        return None if here or not positionals(cmd[1:]) else CTX_REASON.format(tool=name)
    if name == "aws" and "eks" in cmd and "update-kubeconfig" in cmd:
        return None if here or pins(cmd) or "--dry-run" in cmd else UPDATE_REASON
    if depth >= 3:
        return None
    if name == "eval":
        return check(" ".join(cmd[1:]), depth + 1, here)
    if name == "tmux":
        runs = next((k for k, w in enumerate(cmd) if w in TMUX_RUNS), None)
        if runs is None:
            return None
        # each argument may be command text run in another shell: no pin carries over
        return next((r for r in (check(w, depth + 1) for w in cmd[runs + 1:]) if r), None)
    if name in SHELL_CMDS:
        for k, w in enumerate(cmd[1:-1], start=1):
            if re.match(r"^-[A-Za-z]*c$", w) or w == "<<<":
                return check(cmd[k + 1], depth + 1, here)
    return None


def check(command, depth=0, pinned=False):
    try:
        segs, subs = scan(command)
    except ValueError:
        return PARSE_REASON if KUBE_WORD.search(command) and not PIN_WORD.search(command) else None
    assigned = False
    for index, seg in enumerate(segs):
        words = [w for w in seg if w not in RESERVED]
        if words and words[0] == "export":
            for w in words[1:]:
                if w == "KUBECONFIG":
                    pinned = assigned
                elif w.startswith("KUBECONFIG="):
                    pinned = sets_kubeconfig(w)
        elif words and words[0] == "unset" and "KUBECONFIG" in words[1:]:
            pinned = False
        prefix, cmd = split_prefixes(seg)
        here = pinned or any(sets_kubeconfig(w) for w in prefix)
        inner = [text for at, text in subs if at == index]
        why = next((r for r in (check(t, depth + 1, here) for t in inner) if r), None) if depth < 3 else None
        if why:
            return why
        if not cmd:
            assigned = any(sets_kubeconfig(w) for w in prefix) or assigned
            continue
        why = judge_segment(cmd, prefix, here, depth)
        if why:
            return why
    return None


def main():
    try:
        payload = json.load(sys.stdin)
        if payload.get("tool_name") != "Bash":
            return 0
        command = (payload.get("tool_input") or {}).get("command", "")
        if not isinstance(command, str):
            return 0
    except (ValueError, AttributeError, RecursionError):
        return 0
    why = check(command)
    if why:
        sys.stderr.write(f"Refused by guard-kube: {why}\n")
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
