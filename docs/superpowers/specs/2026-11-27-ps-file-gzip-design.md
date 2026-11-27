# --ps-file gzip payload — design (#2)

## Intent

`wclip --ps-file` embeds the file as plain base64, so the pasted line is ~1.33× the file
size and the 8000-char warning hits at ~6 KB. Scripts up to ~20 KB should fit in one paste.

## Goals / non-goals

- Goal: always gzip the payload so ~15–20 KB scripts produce a line under 8000 chars.
- Non-goal: multi-paste chunking for larger files; an opt-out flag.
- Anti-goal: any change to the bytes written on the target (BOM rule included).

## Approaches

1. **gzip + `GZipStream` (picked).** `gzip -9n` on Linux, `IO.Compression.GZipStream` on the
   paste side, built into Windows PowerShell 5.1 and PowerShell 7. ~40 % of today's line.
2. Deflate (`DeflateStream`): slightly shorter, but no standard raw-deflate CLI on Linux.
3. Multi-paste chunking: handles any size, but several pastes and much more code; not needed
   up to 20 KB (user decision).

## Design

- Payload = (BOM for .ps1/.psm1/.psd1) + source without its BOM, as today, then
  `gzip -9n -c`, then `base64 -w0`.
- Line: decode base64, wrap in `IO.MemoryStream`, decompress through `GZipStream` into a
  second `MemoryStream`, `[IO.File]::WriteAllBytes($p, ...)`, then the existing
  `"saved $p (<n> bytes)"` with `Get-Item -LiteralPath`.
- `ps_bytes` (client success message) stays the uncompressed byte count.
- Unchanged: `--name` validation, stdout fallback on failure, `WCLIP_PS_WARN` (8000).
- Docs: README ~20 KB guidance, Linux host needs `gzip`; CHANGELOG entry.

## Left to the builder

Exact PowerShell spelling of the stream construction (must work on 5.1 and 7).
