# --ps-file gzip payload Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `wclip --ps-file` gzips its payload so scripts up to ~20 KB fit in one pasted line under 8000 chars (#2).

**Architecture:** In `client/wclip`, pipe the existing payload (BOM rule applied) through `gzip -9n -c` before `base64 -w0`; the generated PowerShell line decompresses with `IO.Compression.GZipStream` before `WriteAllBytes`. Everything else in the client is unchanged.

**Tech Stack:** bash, coreutils, gzip; Windows PowerShell 5.1 / PowerShell 7 on the paste side; tests in bash with pwsh round trips.

**Spec:** `docs/superpowers/specs/2026-11-27-ps-file-gzip-design.md`

## Global Constraints

- Use Test-Driven Development for every task: write a failing test first, watch it fail, implement minimally to pass, verify green.
- Bytes written on the target are identical to today's (BOM rule: PowerShell extensions get exactly one UTF-8 BOM, others verbatim).
- The generated line must run on Windows PowerShell 5.1 (.NET Framework 4.x) and PowerShell 7: no `Add-Type`, no PS7-only syntax (`?:`, `??`, `&&`).
- `gzip -9n` (no name/timestamp, deterministic output).
- The line still starts with `$p=Join-Path (Get-Location).ProviderPath '<NAME>';` and ends with the existing `"saved $p (... bytes)"` expression using `Get-Item -LiteralPath`.
- `ps_bytes` (client success message) stays the uncompressed written byte count.
- Tests never reach port 17790 or the real `~/.config/wclip/token` (the suite already isolates this; keep it so).
- Commits reference #2. No internal hostnames, domains, usernames or emails anywhere.

## Review Focus

- Empty file (0-byte `.txt`, BOM-only `.ps1`): gzip of empty input must still decompress to 0 / 3 bytes — existing tests cover; must stay green.
- Path with `[ ]` in the target directory: existing test must stay green.
- Windows PowerShell 5.1 compatibility of the stream construction (cannot be run here; reviewer checks the syntax is 5.1-safe: `New-Object` with `(,$bytes)` or equivalent, `CopyTo` exists on .NET 4.0+).
- Incompressible content (random bytes) still round-trips byte-for-byte, even though the line gets longer.
- The size-warning test still fires (1000 × 'a' compresses to a tiny payload, but the line overhead must stay above `WCLIP_PS_WARN=100`).

---

### Task 1: gzip the --ps-file payload

**Files:**
- Modify: `client/wclip` (payload/`ps_line` construction around lines 61-65; header comment if it describes the line)
- Modify: `tests/wclip-client.test.sh`
- Modify: `README.md` ("Moving a script to an RDP-only host" section; Install prerequisites: Linux host needs `gzip`)
- Modify: `CHANGELOG.md` (`## [Unreleased]` → add `### Changed` bullet)

**Interfaces:**
- Consumes: existing `ps_file`, `ps_name`, `ps_bom` variables in `client/wclip`; test helpers `run_wclip`, `roundtrip`, `check`, `contains`.
- Produces: same CLI, same output contract.

- [ ] **Step 1: Write the failing tests** in `tests/wclip-client.test.sh`, next to the round-trip block:
  - `check 'line uses GZipStream' contains "$line" 'IO.Compression.GZipStream'`
  - Large script: `cat windows/*.ps1 > "$d/src/Large.ps1"` (≈15.5 KB, resolve the repo path relative to the test script), `run_wclip --ps-file "$d/src/Large.ps1"`, then
    `check 'large ~15 KB script: line under 8000 chars' bash -c '[ "${#1}" -lt 8000 ]' _ "$out"`,
    round-trip it and `cmp` against BOM + the file → `check 'large script round-trips (bytes)' ...`
  - Incompressible: `head -c 3000 /dev/urandom > "$d/src/rand.bin"`, round-trip, `check 'random bytes round-trip (bytes)' cmp -s ...`

- [ ] **Step 2: Run** `bash tests/wclip-client.test.sh` — expected: the GZipStream and line-length checks FAIL, the rest pass.

- [ ] **Step 3: Implement.** Payload: `{ BOM?; sed-strip-BOM file; } | gzip -9n -c | base64 -w0`. `ps_bytes`: compute the uncompressed byte count (e.g. pipe the same payload into `wc -c`, or decode+gunzip `b64`). Line shape (one line, 5.1-safe):
  `$p=Join-Path (Get-Location).ProviderPath '<NAME>'; $z=New-Object IO.Compression.GZipStream((New-Object IO.MemoryStream(,[Convert]::FromBase64String('<B64>'))),[IO.Compression.CompressionMode]::Decompress); $m=New-Object IO.MemoryStream; $z.CopyTo($m); [IO.File]::WriteAllBytes($p,$m.ToArray()); "saved $p (...)"`
  (exact spelling may vary; must satisfy the constraints).

- [ ] **Step 4: Run** `bash tests/wclip-client.test.sh` — expected: `all passed`.

- [ ] **Step 5: Docs.** README: the line is gzip-compressed (~40 % of plain base64), scripts up to ~20 KB stay under the 8000-char warning; Linux host prerequisites list `gzip`. CHANGELOG `### Changed`: `--ps-file` gzips the payload (#2).

- [ ] **Step 6: Commit**
  ```bash
  git add client/wclip tests/wclip-client.test.sh README.md CHANGELOG.md
  git commit -m "feat(ps-file): gzip the payload so ~20 KB scripts fit in one paste (#2)"
  ```
