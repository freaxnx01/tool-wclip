#!/usr/bin/env bash
# Dependency-light checks for client/wclip: run `bash tests/wclip-client.test.sh`.
# Needs bash, curl, base64, cmp, python3 and pwsh. Never talks to a real receiver: every run
# defaults to an unreachable port and an empty config dir.
set -u

# Immune to a developer shell that points at a real receiver: tests set these per call.
unset WCLIP_PORT WCLIP_TOKEN WCLIP_PS_WARN

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
wclip="$here/../client/wclip"
d="$(mktemp -d)"
recv_pid=""
cleanup() {
  if [ -n "$recv_pid" ]; then kill "$recv_pid" 2>/dev/null; wait "$recv_pid" 2>/dev/null; fi
  rm -rf "$d"
}
trap cleanup EXIT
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

# start_receiver STATUS BODY -> one-shot fake receiver; sets $recv_port, writes
# $d/recv.body and $d/recv.ctype for the single request it answers.
start_receiver() {
  rm -f "$d/recv.port" "$d/recv.body" "$d/recv.ctype"
  cat > "$d/recv.py" <<'PY'
import http.server, sys
status, reply, outdir = int(sys.argv[1]), sys.argv[2].encode(), sys.argv[3]
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        n = int(self.headers.get('Content-Length', 0))
        body = self.rfile.read(n)
        with open(outdir + '/recv.ctype', 'w') as f:
            f.write(self.headers.get('Content-Type', ''))
        with open(outdir + '/recv.body', 'wb') as f:
            f.write(body)
        self.send_response(status)
        self.send_header('Content-Length', str(len(reply)))
        self.end_headers()
        self.wfile.write(reply)
    def log_message(self, *a):
        pass
srv = http.server.HTTPServer(('127.0.0.1', 0), H)
with open(outdir + '/recv.port.tmp', 'w') as f:
    f.write(str(srv.server_address[1]))
import os
os.rename(outdir + '/recv.port.tmp', outdir + '/recv.port')
srv.timeout = 10
srv.handle_request()
PY
  python3 -I "$d/recv.py" "$1" "$2" "$d" &
  recv_pid=$!
  local i
  for i in $(seq 1 100); do [ -s "$d/recv.port" ] && break; sleep 0.1; done
  if [ -s "$d/recv.port" ]; then recv_port="$(cat "$d/recv.port")"; else recv_port=1; fail 'fake receiver did not start'; fi
}
# The client has returned by now, so the one request is done (files are written before
# the reply); kill instead of waiting so a client that never connected can't hang the suite.
stop_receiver() {
  if [ -n "$recv_pid" ]; then kill "$recv_pid" 2>/dev/null; wait "$recv_pid" 2>/dev/null; recv_pid=""; fi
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

check 'line uses GZipStream' contains "$line" 'IO.Compression.GZipStream'

cat "$here"/../windows/*.ps1 > "$d/src/Large.ps1"
run_wclip --ps-file "$d/src/Large.ps1"
check 'large script: line under 60% of source size' \
  bash -c '[ $(( ${#1} * 100 )) -lt $(( $(wc -c < "$2") * 60 )) ]' _ "$out" "$d/src/Large.ps1"
mkdir -p "$d/rtL"; roundtrip "$out" "$d/rtL"
{ printf '\xEF\xBB\xBF'; LC_ALL=C sed '1s/^\xEF\xBB\xBF//' "$d/src/Large.ps1"; } > "$d/expectL"
check 'large script round-trips (bytes)' cmp -s "$d/rtL/Large.ps1" "$d/expectL"

head -c 3000 /dev/urandom > "$d/src/rand.bin"
run_wclip --ps-file "$d/src/rand.bin"
mkdir -p "$d/rtR"; roundtrip "$out" "$d/rtR"
check 'random bytes round-trip (bytes)' cmp -s "$d/rtR/rand.bin" "$d/src/rand.bin"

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
for n in '../x' '..' '.' '...' 'x.' "a'b" 'a b'; do
  run_wclip --ps-file "$d/src/Deploy.ps1" --name "$n"
  check "unsafe name rejected: $n" \
    bash -c '[ "$1" = 1 ] && [ -z "$2" ] && [[ "$3" == *"unsafe target name"* ]]' _ "$rc" "$out" "$err"
done

# --- wildcard characters in the target directory ------------------------------
mkdir -p "$d/[x]dir"
roundtrip "$line" "$d/[x]dir"
check 'round-trip in a [x] directory prints the real byte count' \
  bash -c '[[ "$1" == *"($(wc -c < "$2") bytes)" ]]' _ "$pwsh_out" "$d/[x]dir/Deploy.ps1"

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

run_wclip --ps-file "$d/src/Deploy.ps1" "$d/src/x.cmd"
check 'usage: --ps-file with extra positional FILE' \
  bash -c '[ "$1" = 1 ] && [ -z "$2" ] && [[ "$3" == "wclip: "* ]]' _ "$rc" "$out" "$err"

# --- delivery to a receiver ---------------------------------------------------
start_receiver 200 copied
WCLIP_PORT="$recv_port" run_wclip --ps-file "$d/src/Deploy.ps1"
stop_receiver
check 'delivers line: rc 0, stdout empty' bash -c '[ "$1" = 0 ] && [ -z "$2" ]' _ "$rc" "$out"
check 'delivers line as text: body is the line' \
  bash -c '[ "$(cat "$1")" = "$2" ]' _ "$d/recv.body" "$line"
check 'delivers line without trailing newline' \
  bash -c '[ "$(tail -c1 "$1" | od -An -c | tr -d " ")" != "\\n" ]' _ "$d/recv.body"
check 'delivers line as text/plain' starts "$(cat "$d/recv.ctype")" 'text/plain'
check 'success message names target and bytes' contains "$err" 'write Deploy.ps1 ('
check 'success message has bytes)' contains "$err" 'bytes)'
check 'success message byte count includes BOM' contains "$err" "($(wc -c < "$d/expect1") bytes)"

start_receiver 401 unauthorized
WCLIP_PORT="$recv_port" run_wclip --ps-file "$d/src/Deploy.ps1"
stop_receiver
check '401 still prints line: rc 1' bash -c '[ "$1" = 1 ]' _ "$rc"
check '401 still prints line: stdout is the line' bash -c '[ "$1" = "$2" ]' _ "$out" "$line"
check '401 still prints line: stderr says 401' contains "$err" '401'

# size warning
head -c 1000 /dev/zero | tr '\0' 'a' > "$d/src/big.txt"
start_receiver 200 copied
WCLIP_PS_WARN=100 WCLIP_PORT="$recv_port" run_wclip --ps-file "$d/src/big.txt"
stop_receiver
check 'size warning shown over threshold' contains "$err" 'warning: line is'
check 'size warning: line still delivered' bash -c '[ "$1" = 0 ] && [ -s "$2" ]' _ "$rc" "$d/recv.body"
start_receiver 200 copied
WCLIP_PORT="$recv_port" run_wclip --ps-file "$d/src/Deploy.ps1"
stop_receiver
check 'no size warning for small file' bash -c '[[ "$1" != *warning* ]]' _ "$err"

# non-numeric WCLIP_PS_WARN falls back quietly
start_receiver 200 copied
WCLIP_PS_WARN=abc WCLIP_PORT="$recv_port" run_wclip --ps-file "$d/src/Deploy.ps1"
stop_receiver
check 'non-numeric WCLIP_PS_WARN: rc 0' bash -c '[ "$1" = 0 ]' _ "$rc"
check 'non-numeric WCLIP_PS_WARN: no bash error' bash -c '[[ "$1" != *"expression"* ]]' _ "$err"

# plain text mode unchanged
start_receiver 200 copied
WCLIP_PORT="$recv_port" run_wclip "$d/src/x.cmd"
stop_receiver
check 'plain text mode unchanged: rc 0' bash -c '[ "$1" = 0 ]' _ "$rc"
check 'plain text mode unchanged: body is the file' cmp -s "$d/recv.body" "$d/src/x.cmd"

# BOM on a non-PowerShell extension is stripped, none added
{ printf '\xEF\xBB\xBF'; cat "$d/src/x.cmd"; } > "$d/src/bom.cmd"
run_wclip --ps-file "$d/src/bom.cmd"
mkdir -p "$d/rt7"; roundtrip "$out" "$d/rt7"
check 'BOM-prefixed .cmd: BOM stripped, none added' cmp -s "$d/rt7/bom.cmd" "$d/src/x.cmd"

# --- help --------------------------------------------------------------------
run_wclip --help
check 'help mentions --ps-file' contains "$out" '--ps-file FILE [--name NAME]'
check 'help mentions WCLIP_PS_WARN' contains "$out" 'WCLIP_PS_WARN'
check 'help includes the whole config block' contains "$out" 'XDG_CONFIG_HOME'

# --- summary -----------------------------------------------------------------
if [ "$failed" -ne 0 ]; then echo "$failed check(s) failed"; exit 1; fi
echo "all passed"
