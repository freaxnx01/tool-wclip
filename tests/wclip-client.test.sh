#!/usr/bin/env bash
# Dependency-light checks for client/wclip: run `bash tests/wclip-client.test.sh`.
# Needs bash, curl, base64, cmp and pwsh. Never talks to a real receiver: every run
# defaults to an unreachable port and an empty config dir.
set -u

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
wclip="$here/../client/wclip"
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/src" "$d/cfg"
failed=0

ok()   { echo "ok   $1"; }
fail() { echo "FAIL $1"; failed=$((failed + 1)); }
check() { # check NAME CONDITION-COMMAND...
  local name="$1"; shift
  if "$@"; then ok "$name"; else fail "$name"; fi
}

# run_wclip ARGS... -> $out $err $rc. Override env by prefixing the call
# (e.g. WCLIP_PORT=1234 run_wclip ...), never by relying on the real defaults.
run_wclip() {
  local ef="$d/stderr"
  out="$(WCLIP_TOKEN="${WCLIP_TOKEN-test}" WCLIP_PORT="${WCLIP_PORT:-1}" \
    XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$d/cfg}" "$wclip" "$@" 2>"$ef")"
  rc=$?
  err="$(cat "$ef")"
}

# roundtrip LINE DIR -> runs the generated line in PowerShell with cwd DIR; $pwsh_out
roundtrip() {
  pwsh_out="$(cd "$2" && pwsh -NoProfile -Command "$1" 2>&1)"
}

contains() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
starts()   { case "$1" in "$2"*) return 0 ;; *) return 1 ;; esac; }
empty()    { [ -z "$1" ]; }

bom=$'\xEF\xBB\xBF'

# --- fixtures ---------------------------------------------------------------
{
  printf 'Write-Host "Gr\xC3\xBCsse \xE2\x80\x93 '"'"'quoted'"'"' $x"\r\n'
  printf 'second line\n'
} > "$d/src/Deploy.ps1"
{ printf '\xEF\xBB\xBF'; cat "$d/src/Deploy.ps1"; } > "$d/src/Bom.ps1"
printf '@echo off\r\necho "hi" & rem \xC3\xA4\n' > "$d/src/x.cmd"
: > "$d/src/e.ps1"
: > "$d/src/e.txt"

# --- no receiver: line goes to stdout ---------------------------------------
run_wclip --ps-file "$d/src/Deploy.ps1"
check 'fallback prints line, exit 1' \
  bash -c '[ "$1" = 1 ]' _ "$rc"
check 'fallback: stderr says no receiver' contains "$err" 'no receiver'
check 'fallback: stdout starts with Join-Path for basename only' \
  starts "$out" "\$p=Join-Path (Get-Location).ProviderPath 'Deploy.ps1';"
line="$out"

# --- round trips -------------------------------------------------------------
mkdir -p "$d/rt1"; roundtrip "$line" "$d/rt1"
{ printf '\xEF\xBB\xBF'; cat "$d/src/Deploy.ps1"; } > "$d/expect1"
check 'round-trip .ps1 adds BOM (bytes)' cmp -s "$d/rt1/Deploy.ps1" "$d/expect1"
check 'round-trip prints saved line' \
  bash -c '[[ "$1" =~ saved\ .*Deploy.ps1\ \([0-9]+\ bytes\) ]]' _ "$pwsh_out"

run_wclip --ps-file "$d/src/Bom.ps1"
mkdir -p "$d/rt2"; roundtrip "$out" "$d/rt2"
check 'existing BOM not doubled (bytes)' cmp -s "$d/rt2/Bom.ps1" "$d/expect1"

run_wclip --ps-file "$d/src/x.cmd"
mkdir -p "$d/rt3"; roundtrip "$out" "$d/rt3"
check 'non-ps1 verbatim (bytes)' cmp -s "$d/rt3/x.cmd" "$d/src/x.cmd"

run_wclip --ps-file "$d/src/Deploy.ps1" --name Other.ps1
mkdir -p "$d/rt4"; roundtrip "$out" "$d/rt4"
check '--name overrides (file written as Other.ps1)' cmp -s "$d/rt4/Other.ps1" "$d/expect1"
check '--name overrides (no Deploy.ps1)' bash -c '[ ! -e "$1" ]' _ "$d/rt4/Deploy.ps1"

run_wclip --ps-file "$d/src/Deploy.ps1" --name Upper.PSM1
mkdir -p "$d/rt4b"; roundtrip "$out" "$d/rt4b"
check 'extension match is case-insensitive' cmp -s "$d/rt4b/Upper.PSM1" "$d/expect1"

run_wclip --ps-file "$d/src/e.ps1"
mkdir -p "$d/rt5"; roundtrip "$out" "$d/rt5"
check 'empty .ps1 is a 3-byte BOM file' bash -c '[ "$(wc -c < "$1")" = 3 ]' _ "$d/rt5/e.ps1"
run_wclip --ps-file "$d/src/e.txt"
mkdir -p "$d/rt6"; roundtrip "$out" "$d/rt6"
check 'empty .txt is a 0-byte file' bash -c '[ -f "$1" ] && [ "$(wc -c < "$1")" = 0 ]' _ "$d/rt6/e.txt"

# --- unsafe names ------------------------------------------------------------
for n in '../x' '..' '.' "a'b" 'a b'; do
  run_wclip --ps-file "$d/src/Deploy.ps1" --name "$n"
  check "unsafe name rejected: $n" \
    bash -c '[ "$1" = 1 ] && [ -z "$2" ] && [[ "$3" == *"unsafe target name"* ]]' _ "$rc" "$out" "$err"
done

# --- no token ----------------------------------------------------------------
mkdir -p "$d/emptycfg"
WCLIP_TOKEN= XDG_CONFIG_HOME="$d/emptycfg" run_wclip --ps-file "$d/src/Deploy.ps1"
check 'no token still prints line: exit 1' bash -c '[ "$1" = 1 ]' _ "$rc"
check 'no token still prints line: stderr' contains "$err" 'no token'
check 'no token still prints line: stdout is the line' bash -c '[ "$1" = "$2" ]' _ "$out" "$line"

# --- usage errors ------------------------------------------------------------
run_wclip --name x.ps1 "$d/src/Deploy.ps1"
check 'usage: --name without --ps-file' bash -c '[ "$1" = 1 ] && [ -z "$2" ]' _ "$rc" "$out"
run_wclip --ps-file "$d/src/Deploy.ps1" --html
check 'usage: --ps-file with --html' bash -c '[ "$1" = 1 ] && [ -z "$2" ]' _ "$rc" "$out"
run_wclip --ps-file "$d/src/Deploy.ps1" --check
check 'usage: --ps-file with --check' bash -c '[ "$1" = 1 ] && [ -z "$2" ]' _ "$rc" "$out"
run_wclip --ps-file "$d/src/nope.ps1"
check 'usage: unreadable --ps-file' bash -c '[ "$1" = 1 ] && [ -z "$2" ]' _ "$rc" "$out"

# --- summary -----------------------------------------------------------------
if [ "$failed" -ne 0 ]; then echo "$failed check(s) failed"; exit 1; fi
echo "all passed"
