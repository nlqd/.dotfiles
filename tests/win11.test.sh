#!/usr/bin/env bash
# Tests for win11. Run: bash tests/win11.test.sh
# Uses WIN11CTL_DRY=1, which prints the QMP command instead of sending it, so no VM is needed.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
CTL="$HERE/../.local/scripts/win11"

W=$(mktemp --directory)
trap 'rm --recursive --force "$W"' EXIT
export XDG_RUNTIME_DIR="$W" WIN11CTL_DRY=1

pass=0 fail=0
check() {
  local name="$1"
  shift
  if "$@"; then
    printf 'ok   - %s\n' "$name"
    pass=$((pass + 1))
  else
    printf 'FAIL - %s\n' "$name"
    fail=$((fail + 1))
  fi
}
contains() { grep --quiet --fixed-strings -- "$2" <<<"$1"; }

out() { "$CTL" "$@" 2>&1; }
# Screen is 1280x800 in dry mode, so abs = round(px * 32767 / (size - 1)).
check "move to origin is abs 0,0" contains "$(out move 0 0)" '"value": 0'
check "move to bottom-right sets both axes to 32767" test "$(out move 1279 799 | grep --only-matching '"value": 32767' | wc --lines)" -eq 2
check "click presses then releases left" bash -c '[ "$("$0" click | grep --count "\"down\": true")" -eq 1 ] && [ "$("$0" click | grep --count "\"down\": false")" -eq 1 ]' "$CTL"
check "dclick sends two press events" test "$(out dclick | grep --count '"down": true')" -eq 2
check "right click uses right button" contains "$(out click 10 10 right)" '"button": "right"'
check "scroll down uses wheel-down" contains "$(out scroll down 1)" 'wheel-down'
check "uppercase letter holds shift" contains "$(out type A)" '"data": "shift"'
check "'!' types shift+1" contains "$(out type '!')" '"data": "1"'
check "ctrl+alt+delete presses and releases all three" test "$(out key ctrl+alt+delete | grep --count --extended-regexp 'ctrl|alt|delete')" -eq 6
check "win+r maps win to meta_l" contains "$(out key win+r)" 'meta_l'
check "unknown key fails" bash -c '! "$0" key nonsense >/dev/null 2>&1' "$CTL"
check "non-ASCII text is refused" bash -c '! "$0" type é >/dev/null 2>&1' "$CTL"
check "usb attach rejects bad id" bash -c '! "$0" usb attach nope >/dev/null 2>&1' "$CTL"
# Click coordinates follow the last user-facing shot. Fake a 640x400 shot of a 1280x800 screen.
echo '{"nw":1280,"nh":800,"sw":640,"sh":400}' >"$W/win11/last.json"
check "scaled shot doubles click coordinates" test "$(out move 640 400 | grep --only-matching '"value": 32767' | wc --lines)" -eq 2
echo '{"nw":1280,"nh":800,"sw":1280,"sh":800}' >"$W/win11/last.json"
check "unscaled shot leaves coordinates alone" test "$(out move 640 400 | grep --count '"value": 32767')" -eq 0
check "trailing backslash-n types Enter" contains "$(out type 'ls\n')" '"data": "ret"'
check "backslash-n inside a path types literally" bash -c '! "$0" type '"'"'C:\new'"'"' | grep --quiet "\"ret\""' "$CTL"
check "ctrl+plus is accepted" contains "$(out key 'ctrl++')" '"data": "equal"'
check "empty key part fails cleanly" bash -c '"$0" key "ctrl+++x" 2>&1 | grep --quiet --invert-match Traceback' "$CTL"
check "scroll without direction fails cleanly" bash -c '"$0" scroll 2>&1 | grep --quiet "want up|down"' "$CTL"
check "exec builds a cmd.exe guest-exec" contains "$(out exec echo hi)" '"path": "cmd.exe"'
check "exec --ps uses PowerShell" contains "$(out exec --ps 'Get-Date')" '"path": "powershell.exe"'
check "put opens the remote file for writing" contains "$(printf x >"$W/f" && out put "$W/f" 'C:\f.txt')" '"mode": "wb"'
check "usb ids are case-insensitive" test "$(out usb detach 046D:C52B | head --lines=1)" = "$(out usb detach 046d:c52b | head --lines=1)"
check "usb detach targets the lowercase id" contains "$(out usb detach 046D:C52B)" '"id": "usb-046d-c52b"'
check "help lists lifecycle" contains "$(out help)" 'lifecycle'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
