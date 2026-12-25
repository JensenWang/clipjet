# ClipJet Verification Feature Map

This directory maps ClipJet's highest-frequency, highest-risk user capabilities to real driving paths, ground-truth persistence checks, and known false-positive traps.

## Feature Index

| Priority | Feature | Primary Surface | Isolation Tier | Map File |
| --- | --- | --- | --- | --- |
| 1 | **Paste Stack (FIFO/LIFO Queue, Recording, Serial Paste)** | Floating utility panel (`⌘⇧C` / `⌘⌥V`) + SQLite `paste_stack` | Tier 1 (`ClipJetPasteStackTests`) + Tier 2 GUI | [paste-stack.md](paste-stack.md) |
| 2 | **Direct Paste, Watcher & Privacy Exclusions** | `PasteboardWatcher` + `PasteService` + `ExternalAppTracker` | Tier 1 (`swift test`) + Tier 2 live editor GUI | [direct-paste-privacy.md](direct-paste-privacy.md) |
| 3 | **Shelf Drawer, Power Search & Pinboards** | Floating bottom/top shelf (`⌘⇧V`) + `HotIndex` / FTS5 / `pinboards` | Tier 1 (`ClipJetCoreTests` + `verify-cli-mcp.sh`) + Tier 2 GUI | [shelf-search-pinboards.md](shelf-search-pinboards.md) |
| 4 | **CLI, Read-Only MCP Server & Backup/GC** | `clipjet-cli` + stdio JSON-RPC 2.0 `mcp` + `blobs/` | Tier 1 (100% isolated via `--storage`) | [cli-mcp-backup.md](cli-mcp-backup.md) |

## Shared Conventions

- **Always run `scripts/doctor.sh` first** to catch stale `dist/ClipJet.app` bundles, pre-existing `ClipJetApp` PIDs holding `/tmp/clipjet-$(id -u).lock`, or missing Accessibility / Screen Recording permissions.
- **Never trust a single signal**: pair every UI/CLI output with direct read-only SQLite inspection (`sqlite3 "file:<db>?mode=ro"`), on-disk `blobs/` verification, or real destination-app state.
- **Never weaken a failing path to get a green result**: if Tier 2 live GUI cannot run because a user `ClipJetApp` already holds the lock or Accessibility trust is absent, report the block explicitly and record it in evidence instead of substituting mocks and claiming GUI verification passed.

## Recommended Release-Regression Sweep Order

1. **Pre-flight**: `.agents/skills/verify-clipjet/scripts/doctor.sh --evidence-dir "${EVIDENCE_DIR}"`
2. **Core + Behavioral Regression (Tier 1)**: `swift build && swift test`
3. **CLI + SQLite + Backup + MCP E2E (Tier 1)**: `.agents/skills/verify-clipjet/scripts/verify-cli-mcp.sh --evidence-dir "${EVIDENCE_DIR}"`
4. **Release Bundle Packaging & Signature**: `./scripts/build-app.sh` then re-run `doctor.sh` to confirm `dist/ClipJet.app` is fresh and `codesign --verify --deep --strict` passes.
5. **Live macOS GUI Spot-Check (Tier 2 — only when single-instance lock is free and backup taken)**:
   - First verify [direct-paste-privacy.md](direct-paste-privacy.md) (proves TCC Accessibility is bound to the freshly signed `dist/ClipJet.app` and external focus handoff works);
   - Then verify [paste-stack.md](paste-stack.md) (focus release, LIFO top-down drag, rapid `⌘⌥V`, single warning banner);
   - Then verify [shelf-search-pinboards.md](shelf-search-pinboards.md) (Power Search, Pinboards drag, Shelf ↔ Paste Stack coexistence).
6. **Cleanup & Proof Check**: `.agents/skills/verify-clipjet/scripts/cleanup.sh --evidence-dir "${EVIDENCE_DIR}"`
