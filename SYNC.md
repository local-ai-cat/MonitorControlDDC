# MonitorControlDDC — vendored engine & upstream sync

This package vendors **only the DDC I/O layer** of MonitorControl (MIT) — the two
files that carry upstream's ongoing monitor-compatibility fixes (service matching,
retry/timing, per-panel quirks):

- `Sources/MonitorControlDDC/_Vendored_Arm64DDC.swift`  (Apple Silicon, IOAVService)
- `Sources/MonitorControlDDC/_Vendored_IntelDDC.swift`  (Intel, IOFramebuffer I2C)

They are **byte-identical copies** of upstream's `MonitorControl/Support/{Arm64DDC,IntelDDC}.swift`,
compiled **unmodified**. Everything they need that normally comes from MonitorControl's
`Bridging-Header.h` is provided by `PrivateSymbols.swift`; our stable public API is
`MonitorControlDDC.swift`.

The higher-level model layer (`DisplayManager`, `Display`, `OtherDisplay`,
`AppleDisplay`) is **not** vendored (it is welded to MonitorControl's app globals).
That is a possible Phase 2 — see the plan.

## Why copies, not a git submodule

We briefly used a pinned submodule + symlinks. It broke CI and any fresh checkout
that didn't `git submodule update --init` (dangling symlinks → the vendored types
vanish → `FeatureMonitorControl` fails to build). Committed copies build everywhere
— CI, fresh clones, all worktrees — with zero init ceremony. The only cost is that
sync is a scripted copy rather than a submodule bump (below).

## Pin

- Upstream: https://github.com/MonitorControl/MonitorControl (MIT)
- Vendored from commit **`3cfc40598abbe3d36f5235b9535234a2ab525459`** (2026-04-19)

## Propagating an upstream update

```bash
UP=$(mktemp -d)
git clone https://github.com/MonitorControl/MonitorControl.git "$UP"
git -C "$UP" checkout <new-upstream-sha>
cp "$UP/MonitorControl/Support/Arm64DDC.swift" \
   Packages/MonitorControlDDC/Sources/MonitorControlDDC/_Vendored_Arm64DDC.swift
cp "$UP/MonitorControl/Support/IntelDDC.swift" \
   Packages/MonitorControlDDC/Sources/MonitorControlDDC/_Vendored_IntelDDC.swift
rm -rf "$UP"
# update the pinned SHA above, then rebuild + verify:
swift build --package-path Packages/MonitorControlDDC
swift test  --package-path Packages/FeatureMonitorControl
```

Keep the copies **unmodified** (all our code lives in `PrivateSymbols.swift` /
`MonitorControlDDC.swift`), so a bump is a clean overwrite. Re-check only the two
things upstream can change out from under us:

1. **Bridging-Header surface** — if the vendored files start using a new private
   symbol, add it to `PrivateSymbols.swift`.
2. **Public API used by the wrapper** — if upstream renames `getServiceMatches` /
   `Arm64Service` fields / `IntelDDC.read/write`, update `MonitorControlDDC.swift`.

## Known deltas from a naive verbatim port

- **CoreDisplay moved.** On macOS 15 `CoreDisplay_DisplayCreateInfoDictionary` lives
  in `/System/Library/Frameworks` (was `PrivateFrameworks`). `PrivateSymbols.swift`
  dlopens both paths. Our old hand-port only knew the private path, so display
  scoring silently returned 0 and needed a score-0 matching fallback — resolving
  CoreDisplay correctly makes upstream's real scoring work, so no fallback is needed.
- **No score-0 fallback upstream.** Upstream's `getServiceMatches` drops displays
  that score 0. With CoreDisplay resolving, real displays score > 0, so this is fine.
  If a future monitor legitimately scores 0, reintroduce a fallback in the wrapper
  (`MonitorControlDDC.swift`), never by editing the vendored copies.
- **Our Apple Silicon read (2026-11-30).** `MonitorArm64DDCService.read` no longer calls upstream's
  `Arm64DDC.read`; it uses `MonitorDDCVCPRead.swift`. Upstream starts a one-byte read request's
  checksum from 0x6E alone, where DDC/CI (and upstream's own writes) start from 0x6E ^ 0x51; an MSI
  MPG321UX OLED ignored every such request and answered every standard one. Upstream also checks
  only the reply's checksum, so a monitor repeating its previous reply (the MSI does, after a
  rejected request) could hand back another control's value, and an "unsupported" reply read as 0.
  Ours sends the standard checksum first and the old one only when that gets no well-formed reply
  (3 + 2 attempts: upstream's 5, so a silent monitor still costs 450 ms), and accepts a reply only
  when its source, length, opcode, result code, VCP code and checksum are all right; unsupported is
  `.unsupported`. Writes and the Intel path are upstream's, unchanged. On an upstream bump, check
  whether upstream fixed its read; if it did, this file can go.
