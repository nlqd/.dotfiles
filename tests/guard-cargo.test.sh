#!/usr/bin/env bash
# guard-cargo.test.sh: pins guard-cargo.py, the PreToolUse hook that refuses a compiling cargo command inside a sandbox lane.
# Why: an agent ran `cargo --jobs 8` in its memory-capped sandbox and was OOM-stopped twice; the rule "no cargo in the
# sandbox" lived only in memory and in briefs, and a restart brief dropped it. Builds go to CI.
# No side effects: the hook only reads its stdin; the tests feed it the JSON Claude Code would send.
# Run: bash tests/guard-cargo.test.sh                  .claude/hooks/guard-cargo.py
#      bash tests/guard-cargo.test.sh --script FILE    another copy (GUARD_CARGO_HOOK=FILE works too)
#      bash tests/guard-cargo.test.sh --list           the case names
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "${1:-}" = --list ] && { grep --only-matching --perl-regexp '^(\S+=\S* )*(refuse|allow) "\K[^"]+' "$0"; exit 0; }
script=${GUARD_CARGO_HOOK:-$here/../.claude/hooks/guard-cargo.py}
[ "${1:-}" = --script ] && script=$2
[ -f "$script" ] || { echo "no such script: $script"; exit 1; }
export GUARD_ZSH_PATH=${GUARD_ZSH_PATH:-$(dirname "$script")/guard-zsh.py}
unset CARGO_BUILD_JOBS CARGO_TARGET_DIR
pass=0 fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (wanted '$2', got '$3')"; fi; }
feed() { err=$(jq --null-input --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}' \
               | python3 -I "$script" 2>&1 >/dev/null); rc=$?; }
refuse() { DBOX_LANE=${LANE-builder} feed "$2"; check "refuse: $1" 2 "$rc"; }   # LANE= (empty) means a host session
allow() { DBOX_LANE=${LANE-builder} feed "$2"; check "allow: $1" 0 "$rc"; }

# --- compiling subcommands in a sandbox lane ---
refuse "cargo build" 'cargo build --release'
refuse "cargo test" 'cargo test --lib expand_native'
refuse "cargo check" 'cargo check -p app'
refuse "cargo clippy" 'cargo clippy --all-targets'
refuse "cargo run" 'cargo run --bin app -- --help'
refuse "cargo bench" 'cargo bench'
refuse "cargo doc" 'cargo doc --no-deps'
refuse "cargo nextest" 'cargo nextest run'
refuse "cargo llvm-cov" 'cargo llvm-cov --lcov'
refuse "cargo install" 'cargo install cargo-deny'
refuse "short alias b" 'cargo b'
refuse "short alias t" 'cargo t'
refuse "short alias c" 'cargo c'
refuse "short alias r" 'cargo r'
refuse "the jobs flag that OOMed a sandbox" 'cargo --jobs 8 build'
refuse "a toolchain before the subcommand" 'cargo +nightly build'
refuse "global flags before the subcommand" 'cargo --locked --offline test'
refuse "a -Z value before the subcommand" 'cargo -Z unstable-options build'
refuse "a --config value before the subcommand" 'cargo --config net.offline=true check'
refuse "after cd &&" 'cd ~/dev/app && cargo test'
refuse "after a semicolon" 'echo hi; cargo build'
refuse "in a pipeline" 'cargo test 2>&1 | tail -5'
refuse "after env and variables" 'env RUST_LOG=debug CARGO_TARGET_DIR=/tmp/t cargo test'
refuse "after VAR= only" 'CARGO_TERM_COLOR=never cargo build'
refuse "after timeout" 'timeout 600 cargo test'
refuse "after nice" 'nice -n 10 cargo build'
refuse "after nohup" 'nohup cargo build'
refuse "after time" 'time cargo build'
refuse "a quoted command word still runs cargo" '"cargo" build'
refuse "a full path to cargo" '/home/user/.cargo/bin/cargo build'
refuse "guarded-build.sh guards disk, not memory: still in the sandbox" 'bash ~/bin/guarded-build.sh -- cargo test'
refuse "guarded-build.sh with a floor" 'bash /home/user/bin/guarded-build.sh --floor 160 -- cargo build'
refuse "inside a subshell" '( cd x && cargo build )'
refuse "inside braces" '{ cargo build; }'
refuse "on the second line" $'echo start\ncargo build'
allow "systemd-run --scope gives the build its own memory-capped scope" 'systemd-run --user --scope --quiet -p MemoryMax=24G cargo nextest run -p app'
DBOX_LANE=builder feed 'cargo build --release'
check "the reason names the lane and points at CI" "1|1" "$(grep -c 'builder' <<<"$err")|$(grep -c 'No builds on this host, use CI' <<<"$err")"
check "the reason does not point at a host build" "0|0|0" "$(grep -c 'new-window' <<<"$err")|$(grep -c 'guarded-build.sh' <<<"$err")|$(grep -c 'hostrelay' <<<"$err")"

# --- not a compile, or not run in the sandbox ---
allow "cargo metadata" 'cargo metadata --format-version 1'
allow "cargo tree" 'cargo tree -p app'
allow "cargo fmt" 'cargo fmt --check'
allow "cargo fetch" 'cargo fetch'
allow "cargo update" 'cargo update -p serde'
allow "cargo --version" 'cargo --version'
allow "cargo -V" 'cargo -V'
allow "cargo help" 'cargo help build'
allow "cargo locate-project" 'cargo locate-project'
allow "a version check of a compiling plugin" 'cargo nextest --version'
allow "help of a compiling subcommand" 'cargo build --help'
refuse "nextest list builds the test binaries" 'cargo nextest list'
allow "an unknown plugin subcommand (not in the compile list)" 'cargo machete'
allow "cargo in a quoted host window command" "tmux new-window -d -n build 'bash ~/bin/guarded-build.sh -- cargo build --release'"
allow "cargo inside a podman container" 'podman run --rm -v x:/w img cargo test'
allow "cargo inside docker run" 'docker run --rm img sh -c "cargo build"'
allow "cargo in a quoted string" 'echo "run cargo build on the host"'
allow "cargo in a single-quoted string" "grep -n 'cargo test' Makefile"
allow "cargo in a comment" '# cargo build later'
allow "cargo in a heredoc body" $'cat > notes.md <<\'EOF\'\ncargo build\nEOF'
allow "cargo as an argument" 'which cargo'
allow "cargo as a path argument" 'ls ~/.cargo/bin/cargo'
allow "rg for cargo" 'rg "cargo build" scripts/'
allow "a word that contains cargo" 'cargo-deny check'
allow "git log about cargo" 'git log --oneline -- Cargo.toml'
allow "empty command" ''
LANE= allow "no DBOX_LANE: a host session may build" 'cargo build'
CARGO_GUARD_ALLOW_LANES=worker1,builder allow "a lane on the allow list may build" 'cargo build'
CARGO_GUARD_ALLOW_LANES=worker1 LANE=builder refuse "a lane not on the allow list is still refused" 'cargo build'
CARGO_GUARD_ALLOW_LANES=worker1x LANE=worker1 refuse "the allow list matches whole lane names" 'cargo build'

# --- robustness: never break a session ---
printf 'not json' | DBOX_LANE=builder python3 -I "$script" >/dev/null 2>&1; check "garbage stdin exits 0" 0 "$?"
jq --null-input '{hook_event_name:"PreToolUse",tool_name:"Read",tool_input:{file_path:"x"}}' | DBOX_LANE=builder python3 -I "$script" >/dev/null 2>&1
check "a non-Bash tool is allowed" 0 "$?"
GUARD_ZSH_PATH=/nonexistent/guard-zsh.py DBOX_LANE=builder feed 'cargo build'
check "a missing tokenizer module allows (a broken guard never blocks)" 0 "$rc"
DBOX_LANE=builder feed "cargo build 'unterminated"
check "an unterminated quote never crashes (exit 0 or 2)" yes "$([ "$rc" = 0 ] || [ "$rc" = 2 ] && echo yes || echo "no:$rc")"

# --- the capped form (--jobs <= 2 + a disk target dir) is no longer allowed: no builds on this host at all ---
D=/home/user/.cache/cargo-target/builder
refuse "test with --jobs 2 and a disk target dir" "cargo test --jobs 2 --target-dir $D --lib index_speed_tests"
refuse "build with -j1 and a disk target dir" "cargo build -j1 --target-dir $D"
refuse "check with -j 2" "cargo check -j 2 --target-dir $D"
refuse "clippy with --jobs=1 and --target-dir=" "cargo clippy --jobs=1 --target-dir=$D"
refuse "run with the limits" "cargo run --jobs 2 --target-dir $D --bin app"
refuse "capped, after cd &&" "cd ~/dev/app && cargo test --jobs 2 --target-dir $D"
refuse "a ~/ target dir" "cargo test --jobs 2 --target-dir ~/.cache/cargo-target/x"
refuse "CARGO_BUILD_JOBS and CARGO_TARGET_DIR as prefixes" "CARGO_BUILD_JOBS=2 CARGO_TARGET_DIR=$D cargo test"
refuse "env with the two variables" "env CARGO_BUILD_JOBS=1 CARGO_TARGET_DIR=$D cargo build"
refuse "-j=2" "cargo build -j=2 --target-dir $D"
refuse "-j inside a short-flag cluster" "cargo build -vj2 --target-dir $D"
refuse "-rj2 cluster (release + jobs)" "cargo build -rj2 --target-dir $D"
refuse "a ~/ prefix assignment" "CARGO_BUILD_JOBS=2 CARGO_TARGET_DIR=~/.cache/t cargo test"
refuse "a mount point with an escaped space" "cargo build --jobs 2 --target-dir '/mnt/my disk/t'"
refuse "two capped cargos in a chain" "cargo build --jobs 2 --target-dir $D && cargo test --jobs 2 --target-dir $D"
refuse "exec before a capped cargo" "CARGO_BUILD_JOBS=2 exec cargo build --target-dir $D"
refuse "timeout before a capped cargo" "timeout 3600 cargo test --jobs 2 --target-dir $D"
CARGO_BUILD_JOBS=2 CARGO_TARGET_DIR=$D refuse "capped values in the session environment" "cargo test"
refuse "--jobs 8 with a disk target" "cargo --jobs 8 build --target-dir $D"
DBOX_LANE=builder feed "cargo test --jobs 8"
check "the reason does not offer an in-sandbox build form" "0|0" "$(grep -c -- '--jobs 2' <<<"$err")|$(grep -c -- '--target-dir' <<<"$err")"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
