#!/usr/bin/env bash
# guard-kube.test.sh: pins guard-kube.py, the PreToolUse hook that refuses kubectl/helm with no explicit cluster on
# the same command line (--context, --kube-context, --kubeconfig, or a KUBECONFIG= assignment).
# Why: a bare 'kubectl --namespace ci label secret ...' typed into a fresh shell goes wherever the default context
# points, a production cluster included.
# The guard runs nothing; this suite only feeds it hook JSON. No kubectl, helm or tmux is called.
# Run: bash tests/guard-kube.test.sh                  .claude/hooks/guard-kube.py
#      bash tests/guard-kube.test.sh --script FILE    another copy (a missing or no-op stand-in shows the cases red)
#      bash tests/guard-kube.test.sh --list           the case names
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${1:-}" = --list ] && { grep --only-matching --perl-regexp '^(refuse|allow|raw) "\K[^"]+' "$0"; exit 0; }
script=$here/../.claude/hooks/guard-kube.py
[ "${1:-}" = --script ] && script=$2
t=$(mktemp --directory); trap 'rm --recursive --force "$t"' EXIT
[ "${1:-}" = --script ] && [ ! -f "$script" ] && echo "(script missing: $script, every refuse case runs red)"

pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
feed() { out=$(printf '%s' "$1" | timeout 10 python3 -I "$script" 2>"$t/err"); rc=$?; }
bash_json() { jq --null-input --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}'; }
has() { grep --quiet --fixed-strings -- "$1" "$t/err" && echo yes || echo no; }
# refuse "name" 'command' [text the reason must contain]
refuse() { feed "$(bash_json "$2")"; check "refuse: $1" 2 "$rc"
           [ -n "${3:-}" ] && check "refuse: $1 (reason has '$3')" yes "$(has "$3")"; }
allow() { feed "$(bash_json "$2")"; check "allow: $1" "0/" "$rc/$(cat "$t/err")"; }
raw() { feed "$2"; check "allow: $1" 0 "$rc"; }

# --- the shape that started it ---
refuse "an unpinned label typed via tmux send-keys" "tmux send-keys -t host 'kubectl --namespace ci label secret webhook-secret --overwrite scope=system' Enter"
refuse "an unpinned label run directly" "kubectl --namespace ci label secret webhook-secret --overwrite scope=system"
refuse "reason names the tool and the fix" "kubectl get pods" "--context"
refuse "reason starts with the guard name" "kubectl get pods" "Refused by guard-kube: "
refuse "reason says the cluster must be named" "kubectl get pods" "must name its cluster"

# --- kubectl: what pins the cluster ---
allow "--context NAME" "kubectl --context staging get pods"
allow "--context=NAME" "kubectl --context=staging get pods"
allow "--context after the verb" "kubectl get pods --context staging"
allow "--kubeconfig PATH" "kubectl --kubeconfig ~/.kube/staging.yaml get pods"
allow "--kubeconfig=PATH" "kubectl --kubeconfig=/k/c get pods"
allow "a variable context is still explicit" 'kubectl --context "$CTX" get pods'
allow "KUBECONFIG= assignment prefix" "KUBECONFIG=/k/c kubectl get pods"
allow "env KUBECONFIG=" "env KUBECONFIG=/k/c kubectl get pods"
allow "export KUBECONFIG earlier on the same line" "export KUBECONFIG=/k/c; kubectl get pods"
allow "export inside a { } group" '{ export KUBECONFIG=$HOME/.kube/ci.yaml; kubectl get pods; }'
allow "send-keys of an export inside a { } group" "tmux send-keys -t host '{ export KUBECONFIG=/k/c; kubectl get pods; } > /tmp/o 2>&1' Enter"
allow "kustomize is local" "kubectl kustomize deployment/k8s/staging"
refuse "a bare KUBECONFIG assignment is not exported to kubectl" "KUBECONFIG=/k/c && kubectl get pods"
allow "KUBECONFIG= before bash -c reaches the inner call" "KUBECONFIG=/k/c bash -c 'kubectl get pods'"
refuse "a pin in this shell does not reach the pane send-keys types into" "export KUBECONFIG=/k/c; tmux send-keys -t host 'kubectl get pods' Enter"
refuse "--context with no value" "kubectl get pods --context"
refuse "--context= with an empty value" "kubectl get pods --context="
refuse "--contexts is not --context" "kubectl get pods --contexts x"
refuse "-n alone does not pin a cluster" "kubectl -n ci get pods"
refuse "--namespace alone does not pin a cluster" "kubectl --namespace ci get pods"
refuse "--cluster alone is refused (it needs the right kubeconfig too)" "kubectl --cluster x get pods"
refuse "KUBECONFIG= with an empty value" "KUBECONFIG= kubectl get pods"
refuse "a context on one call does not cover the next" "kubectl --context k get pods; kubectl delete pod x"
refuse "unset KUBECONFIG before the call" "export KUBECONFIG=/k/c; unset KUBECONFIG; kubectl get pods"

# --- kubectl: local, read-only subcommands ---
allow "config current-context" "kubectl config current-context"
allow "config get-contexts" "kubectl config get-contexts"
allow "config view" "kubectl config view --minify"
allow "config get-clusters" "kubectl config get-clusters"
allow "config view after a -n value" "kubectl -n x config view"
allow "config get-users" "kubectl config get-users"
refuse "config use-context changes the default" "kubectl config use-context prod-cluster"
refuse "config set-context changes the default" "kubectl config set-context --current --namespace x"
refuse "config delete-context" "kubectl config delete-context x"
allow "config unset current-context removes the default (the safe direction)" "kubectl config unset current-context"

# redirections are not arguments (a chained unset sent via send-keys was once refused)
allow "config unset with stdout to a file" "kubectl config unset current-context > f"
allow "config unset with 2>&1" "kubectl config unset current-context > f 2>&1"
allow "config unset with &> and >>" "kubectl config unset current-context &> f; kubectl config unset current-context >> f"
allow "config unset with a quoted target" "kubectl config unset current-context > 'out file'"
allow "a chained unset via send-keys" "tmux send-keys -t x 'cp a b && kubectl config unset current-context > f 2>&1; echo rc' Enter"
allow "pinned get with stdin from a file" "kubectl --context staging apply -f - < m.yaml"
refuse "a redirect does not hide an unpinned get" "kubectl get pods > f"
refuse "a redirect target is not a pin" "kubectl get pods > --context"
refuse "a redirect before the command does not hide it" "> f kubectl get pods"
refuse "process substitution after > is a command, not a target" "tee >(kubectl get pods) < /dev/null"
refuse "process substitution after < is a command, not a target" "cat <(kubectl get pods)"
refuse "a redirect does not swallow the next command" "echo hi >f; kubectl get pods"
refuse "fd dup then an unpinned get" "echo hi 2>&1 && kubectl delete ns x"
allow "&> keeps a prefix assignment on its command" "KUBECONFIG=/tmp/k &> f kubectl get pods"
refuse "a dangling redirect does not swallow the next command" "echo hi > ; kubectl get pods"
refuse "config unset of anything else" "kubectl config unset contexts.x.namespace"
allow "version --client" "kubectl version --client"
refuse "version without --client asks the server" "kubectl version"
allow "--help" "kubectl get pods --help"
allow "help" "kubectl help"
allow "completion" "kubectl completion zsh"

# --- helm ---
refuse "helm upgrade with no context" "helm upgrade jenkins jenkins/jenkins -n ci"
refuse "helm list with no context" "helm list -A"
allow "helm --kube-context" "helm --kube-context staging list -A"
allow "helm --kube-context=" "helm list -A --kube-context=staging"
allow "helm --kubeconfig" "helm --kubeconfig /k/c list"
allow "helm KUBECONFIG=" "KUBECONFIG=/k/c helm list"
allow "helm version" "helm version"
allow "helm template is local" "helm template x ./chart"
allow "helm repo update is local" "helm repo update"
allow "helm lint is local" "helm lint ./chart"
allow "helm show values is local" "helm show values jenkins/jenkins"
allow "helm --help" "helm upgrade --help"
refuse "helm template --validate asks the cluster" "helm template x ./chart --validate"

# --- aws eks update-kubeconfig writes ~/.kube/config and switches its current-context ---
refuse "update-kubeconfig into the default file" "aws eks update-kubeconfig --region eu-west-2 --name prod-cluster --profile prod" "--kubeconfig"
refuse "update-kubeconfig after AWS_PROFILE=" "AWS_PROFILE=prod aws eks update-kubeconfig --name x"
allow "update-kubeconfig into its own file" "aws eks update-kubeconfig --name x --kubeconfig ~/.kube/x.yaml"
allow "update-kubeconfig --kubeconfig=" "aws eks update-kubeconfig --name x --kubeconfig=/k/x"
allow "update-kubeconfig with KUBECONFIG= set" "KUBECONFIG=/k/x aws eks update-kubeconfig --name x"
allow "update-kubeconfig --dry-run" "aws eks update-kubeconfig --name x --dry-run"
allow "other aws eks calls" "aws eks describe-cluster --name x"
allow "other aws calls" "aws s3 ls"

# --- where the call may sit ---
refuse "after sudo" "sudo kubectl get pods"
refuse "after env" "env FOO=1 kubectl get pods"
refuse "after timeout" "timeout 30 kubectl get pods"
refuse "after timeout with flags" "timeout --kill-after=5 30 kubectl get pods"
refuse "after watch" "watch -n 5 kubectl get pods"
refuse "full path" "/usr/local/bin/kubectl get pods"
refuse "kubecolor wrapper" "kubecolor get pods"
refuse "in a pipe" "kubectl get pods | grep x"
refuse "second in a pipe" "echo x | kubectl apply -f -"
allow "a separator inside a trailing comment" "ls # note; kubectl get pods"
refuse "after &&" "cd /x && kubectl get pods"
refuse "in a command substitution" 'echo $(kubectl get pods)'
refuse "inside bash -c" "bash -c 'kubectl get pods'"
refuse "inside zsh -lc" "zsh -lc 'kubectl get pods'"
refuse "in an if body" "if true; then kubectl get pods; fi"
refuse "after a heredoc" $'cat <<EOF\nbody\nEOF\nkubectl get pods'
allow "inside a heredoc body" $'cat <<EOF\nkubectl get pods\nEOF'
allow "in a comment" "# kubectl get pods"
allow "as an argument to echo" "echo kubectl get pods"
allow "in quoted text" "git commit -m 'kubectl get pods'"
allow "grep for kubectl" "grep --recursive kubectl ."
allow "which kubectl" "which kubectl"
allow "plain command" "ls -la"

# --- tmux send-keys: the typed text is checked as a command line ---
refuse "send-keys with the command quoted" "tmux send-keys -t host 'kubectl get pods' Enter"
refuse "send-keys -l" "tmux send-keys -l -t host 'kubectl get pods'"
refuse "send-keys glued target" "tmux send-keys -thost 'kubectl get pods' C-m"
refuse "send-keys after a pipe chain" "tmux send-keys -t host 'cd /x && helm list' Enter"
refuse "send alias" "tmux send -t host 'kubectl get pods' Enter"
refuse "send-keys inside bash -c" "bash -c \"tmux send-keys -t host 'kubectl get pods' Enter\""
allow "send-keys of a pinned command" "tmux send-keys -t host 'kubectl --context staging get pods' Enter"
allow "send-keys of a KUBECONFIG= command" "tmux send-keys -t host 'KUBECONFIG=/k/c kubectl get pods' Enter"
allow "send-keys of other text" "tmux send-keys -t host 'ls -la' Enter"
allow "send-keys of key names only" "tmux send-keys -t host C-c"
allow "new-window running a pinned command" "tmux new-window -d -n k 'kubectl --context staging get pods'"
refuse "new-window running an unpinned command" "tmux new-window -d -n k 'kubectl get pods'"
refuse "respawn-window running an unpinned command" "tmux respawn-window -k -t w 'kubectl get pods'"

# --- review: bypasses ---
refuse "-h after -- belongs to the container" "kubectl exec -n ci deploy/jenkins -- df -h"
refuse "a pin flag after -- belongs to the container" "kubectl exec deploy/x -- tool --context k"
allow "--help before -- is still help" "kubectl exec --help"
refuse "command substitution inside double quotes" 'pods="$(kubectl get pods -o name)"'
refuse "command substitution inside echo quotes" 'echo "$(kubectl delete pod x)"'
refuse "backtick substitution" 'for p in `kubectl get pods`; do echo $p; done'
refuse "backtick inside double quotes" 'echo "`kubectl get pods`"'
allow "a pinned substitution" 'pods="$(kubectl --context k get pods -o name)"'
allow "an export before a quoted substitution covers it" 'export KUBECONFIG=/k/c; printf "%s" "$(kubectl get pods)"'
allow "send-keys of an export before a quoted substitution" "tmux send-keys -t w 'export KUBECONFIG=/k/c; printf \"%s\" \"\$(kubectl get pods)\"' Enter"
refuse "a quoted substitution before the export is not covered" 'printf "%s" "$(kubectl get pods)"; export KUBECONFIG=/k/c'
refuse "an unset before a quoted substitution uncovers it" 'export KUBECONFIG=/k/c; unset KUBECONFIG; echo "$(kubectl get pods)"'
allow "backticks inside single quotes are text" "git commit -m 'run \`kubectl get pods\` first'"
refuse "watch with a quoted command" "watch \"kubectl get pods\""
refuse "watch -n with a single-quoted command" "watch -n 5 'kubectl get pods'"
refuse "watch --interval value skipped" "watch --interval 5 kubectl get pods"
refuse "sudo --user value skipped" "sudo --user root kubectl get pods"
refuse "xargs kubectl" "kubectl --context k get pods -o name | xargs kubectl delete"
refuse "xargs -n 1 kubectl" "echo x | xargs -n 1 kubectl delete pod"
allow "xargs pinned kubectl" "echo x | xargs kubectl --context k delete pod"
refuse "bash here-string" "bash <<< 'kubectl get pods'"
refuse "bash here-string, escaped spaces" 'bash <<< kubectl\ get\ pods'
allow "bash here-string of other text" "bash <<< 'echo hi'"
allow "a pinned bash here-string" "bash <<< 'kubectl --context k get pods'"
refuse "export of a never-assigned KUBECONFIG" "export KUBECONFIG; kubectl get pods"
refuse "eval" "eval \"kubectl get pods\""
allow "eval of other text" "eval \"echo hi\""
refuse "KUBECONFIG pointed at the default file" "export KUBECONFIG=~/.kube/config; kubectl get pods"
refuse "KUBECONFIG=\$HOME/.kube/config prefix" 'KUBECONFIG=$HOME/.kube/config kubectl get pods'
refuse "--kubeconfig at the default file" "kubectl --kubeconfig $HOME/.kube/config get pods"
refuse "stern" "stern -n ci jenkins"
allow "stern pinned" "stern --context k -n ci jenkins"
refuse "kubectx switches the default" "kubectx prod-cluster"
allow "kubectx with no args lists" "kubectx"
refuse "unparsable text with kubectl fails closed" "echo \$'it\\'s'; kubectl get pods"
allow "unparsable text without kubectl is allowed" "echo 'oops"
allow "unparsable text with a pin is allowed" "echo \$'it\\'s'; kubectl --context k get pods"

# --- review: false refusals ---
allow "display-message text is not run" "tmux display-message 'kubectl get pods'"
allow "-v value before config" "kubectl -v 6 config view"
allow "--request-timeout value before config" "kubectl --request-timeout 5s config current-context"
allow "assign then export KUBECONFIG" "KUBECONFIG=/k/c; export KUBECONFIG; kubectl get pods"
allow "helm registry login is local" "helm registry login ghcr.io"
allow "kubectl plugin list is local" "kubectl plugin list"

# --- secret reads: an agent once wrote a secret's .data to a file under the default umask ---
K="kubectl --context k"
refuse "secret: custom-columns .data into a file" "$K --namespace ns get secret registry-push --output custom-columns='NAME:.metadata.name,DATA:.data' > dh-ns.raw" "describe secret"
refuse "secret: -o yaml" "$K get secret x -o yaml"
refuse "secret: -ojson glued" "$K get secrets -ojson"
refuse "secret: --output=json" "$K get secret/x --output=json"
refuse "secret: -o first, resource after" "$K get -o yaml secret x"
refuse "secret: secret in a comma list" "$K get configmap,secret -o yaml"
refuse "secret: jsonpath .data" "$K get secret x -o jsonpath='{.data.token}'"
refuse "secret: jsonpath dumping the whole object" "$K get secret x -o jsonpath='{@}'"
refuse "secret: jsonpath .items with no field" "$K get secrets -o jsonpath='{.items}'"
refuse "secret: annotations hold last-applied data" "$K get secret x -o jsonpath='{.metadata.annotations}'"
refuse "secret: go-template index .data" "$K get secret x -o go-template --template='{{index .data \"t\"}}'"
refuse "secret: go-template-file is not readable here" "$K get secret x -o go-template-file=t.tmpl"
refuse "secret: kubecolor" "kubecolor --context k get secret x -o yaml"
refuse "secret: inside bash -c" "bash -c \"$K get secret x -o yaml > f\""
refuse "secret: umask 022 does not count" "umask 022; $K get secret x -o yaml > f"
refuse "secret: umask 077 undone before the read" "umask 077; umask 022; $K get secret x -o yaml > f"
refuse "secret: umask 077 in a tmux pane does not reach it" "umask 077; tmux send-keys -t w '$K get secret x -o yaml > f' Enter"
refuse "secret: no umask opt-out, a pipe still prints" "umask 077; $K get secret x -o jsonpath='{.data.p}' | base64 -d"
refuse "secret: no umask opt-out into a file either" "umask 077; $K get secret x -o yaml > f"
refuse "secret: --template alone is go-template" "$K get secret x --template '{{.data}}'"
refuse "secret: a safe path then the whole object (go-template)" "$K get secret x -o go-template='{{.metadata.name}}{{range .data}}{{.}}{{end}}'"
refuse "secret: printf of the root" "$K get secret x -o go-template='{{.metadata.name}}{{printf \"%v\" .}}'"
refuse "secret: a safe path then {@}" "$K get secret x -o jsonpath='{.metadata.name}{@}'"
refuse "secret: recursive descent" "$K get secret x -o jsonpath='{.metadata.name}{..data}'"
refuse "secret: a TYPE/NAME after another resource" "$K get pod a secret/x -o yaml"
refuse "secret: -v=9 prints the response body" "$K get secret x -v=9"
refuse "secret: -v 8 with a space" "$K get secret x -v 8"
refuse "secret: --raw of a secret" "$K get --raw /api/v1/namespaces/x/secrets/y"
refuse "secret: an unlisted value flag before the resource" "$K get --chunk-size 5 secret -o yaml"
refuse "secret: a template with no path fails closed" "$K get secret x -o go-template"
refuse "secret: --template overrides a safe -o template" "$K get secret x -o jsonpath='{.metadata.name}' --template='{{.data}}'"
refuse "secret: -o yaml next to a safe --template" "$K get secret x -o yaml --template='{{.metadata.name}}'"
allow "secret: -o go-template with a safe --template" "$K get secret x -o go-template --template='{{.metadata.name}}'"
refuse "secret: joined -v8" "$K get secret x -v8"
allow "secret: an escaped label key" "$K get secrets -o jsonpath='{.items[*].metadata.labels.app\\.kubernetes\\.io/name}'"
allow "secret: -v=6 shows no body" "$K get secret x -v=6"
allow "secret: a filter on type with a safe path" "$K get secrets -o jsonpath='{.items[?(@.type==\"kubernetes.io/tls\")].metadata.name}'"
allow "secret: --raw of something else" "$K get --raw /healthz"
allow "secret: names only" "$K get secrets"
allow "secret: -o name" "$K get secrets -o name"
allow "secret: -o wide" "$K get secret x -o wide"
allow "secret: describe shows byte counts" "$K describe secret x"
allow "secret: jsonpath .type" "$K get secret registry-pull -o jsonpath='{.type}'"
allow "secret: jsonpath range over names" "$K get secrets -o jsonpath='{range .items[*]}{.metadata.name}{\"\\n\"}{end}'"
allow "secret: custom-columns metadata" "$K get secrets -o custom-columns='NAME:.metadata.name,TYPE:.type,AGE:.metadata.creationTimestamp'"
allow "secret: a label value" "$K get secret x -o jsonpath='{.metadata.labels.app}'"
allow "secret: custom-columns label value" "$K get secrets -o custom-columns=NAME:.metadata.name,APP:.metadata.labels.app"
allow "secret: deletionTimestamp" "$K get secret x -o jsonpath='{.metadata.deletionTimestamp}'"
refuse "secret: dotless custom-columns into data" "$K get secret x -o custom-columns=V:data.name"
refuse "secret: a data key called name is no metadata name" "$K get secret x -o jsonpath='{.data.name}'"
allow "secret: owner reference name" "$K get secret x -o jsonpath='{.metadata.ownerReferences[0].name}'"
refuse "secret: dotless jsonpath into data" "$K get secret x -o jsonpath='{data.name}'"
refuse "secret: go-template range over data prints values" "$K get secret x -o go-template='{{range \$k,\$v := .data}}{{\$v}}{{end}}'"
refuse "secret: json piped to jq still carries data" "$K get secret x -o json | jq '.data|keys'"
allow "secret: -o yaml of a configmap" "$K get configmap x -o yaml"
allow "secret: a pod named secret is no secret read" "$K get pod secret -o yaml"

# --- robustness ---
raw "garbage stdin" 'not json at all'
raw "empty stdin" ''
raw "json null" 'null'
raw "json list" '[1,2]'
raw "no tool_input" '{"tool_name":"Bash"}'
raw "tool_input null" '{"tool_name":"Bash","tool_input":null}'
raw "command is not a string" '{"tool_name":"Bash","tool_input":{"command":5}}'
raw "non-Bash tool" "$(jq --null-input '{tool_name:"Write",tool_input:{command:"kubectl get pods"}}')"
allow "empty command" ''
refuse "unterminated quote with an unpinned kubectl fails closed" "kubectl get pods 'oops"
allow "bare kubectl prints help" "kubectl"
allow "bare helm prints help" "helm"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
