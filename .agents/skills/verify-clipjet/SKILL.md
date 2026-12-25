---
name: verify-clipjet
description: End-to-end verification skill for ClipJet (macOS menu-bar Swift/AppKit app, `clipjet-cli`, and stdio MCP server). Use when verifying code changes, packaging `dist/ClipJet.app`, running isolated CLI/MCP/SQLite checks, or driving the live macOS GUI with real evidence and strict single-instance isolation guardrails.
---

# Verify ClipJet

Cold-start verification runbook for **ClipJet** (pure Swift/AppKit macOS 14+ local-only clipboard manager). Always inspect real side effects (SQLite rows, `blobs/`, `settings.json`, clipboard state, and accessibility snapshots) — never trust exit codes or toast copy alone.

## Surfaces & Isolation Matrix

| Tier | Surface | Entrypoint | Isolation | Concurrency |
| --- | --- | --- | --- | --- |
| **Tier 1 (Default / Safe)** | SwiftPM tests, `clipjet-cli`, `clipjet-cli mcp`, bundle/codesign check | `swift test`, `dist/clipjet-cli --storage <tmp>`, `dist/ClipJet.app` static checks | **100% isolated** via `--storage <temp_dir>` (except `clipjet-cli copy`, which writes `NSPasteboard.general`) | Concurrent-safe alongside a running user `ClipJet.app` |
| **Tier 2 (Live macOS GUI)** | Native menu-bar app (`dev.clipjet.app`) | `dist/ClipJet.app/Contents/MacOS/ClipJetApp` + `cua-driver` | **NOT isolated**: hardcodes `~/Library/Application Support/ClipJet`, `/tmp/clipjet-<uid>.lock`, global Carbon hotkeys, and `NSPasteboard.general` | **Strictly single-instance, non-concurrent** |

> **Hard Isolation Guardrail (Tier 2)**: `Sources/ClipJetApp/main.swift` enforces a single-instance POSIX `flock` on `/tmp/clipjet-$(id -u).lock` and hardcodes `~/Library/Application Support/ClipJet/`. If another `ClipJetApp` is already running, launching `dist/ClipJet.app` posts `dev.clipjet.app.relaunch` to the **existing** process and exits `0` immediately — you would silently test the **old binary**! Never kill an existing user-owned `ClipJetApp` without explicit operator approval, and back up the real store with `clipjet-cli export` before any mutating GUI run.

---

## Launch

### Tier 1 — Build & Test Binaries (Isolated)
1. **Compile & run full unit + behavioral suite** (42 tests across `ClipJetCoreTests` and `ClipJetPasteStackTests`):
   ```bash
   swift build && swift test
   ```
2. **Assemble release bundle + CLI** (writes `dist/ClipJet.app` and `dist/clipjet-cli`, generates `AppIcon.icns`, applies ad-hoc signature):
   ```bash
   ./scripts/build-app.sh
   ```
3. **Readiness signal (Tier 1)**:
   - `swift build` exits `0` with zero `.swift:` compiler warnings;
   - `codesign --verify --deep --strict dist/ClipJet.app` exits `0`;
   - `plutil -lint dist/ClipJet.app/Contents/Info.plist` prints `OK`;
   - `./dist/clipjet-cli --storage "$(mktemp -d)" --json stats` exits `0` and returns JSON with `"totalItems" : 0`.

### Tier 2 — Live macOS GUI App (Single-Instance Only)
1. Run `doctor.sh` first. **Stop** if `TIER2_LIVE_GUI` is `BLOCKED` (for example, an existing `ClipJetApp` already holds `/tmp/clipjet-$(id -u).lock` or `dist/ClipJet.app` is older than `Sources/`).
2. Back up the user's real store before destructive GUI verification:
   ```bash
   ./dist/clipjet-cli export "${EVIDENCE_DIR}/pre-run-backup.json"
   ```
3. Launch the built binary directly so you capture the exact PID you own (never rely on `open -a` when tracking cleanup PIDs):
   ```bash
   mkdir -p "${EVIDENCE_DIR}"
   ./dist/ClipJet.app/Contents/MacOS/ClipJetApp >"${EVIDENCE_DIR}/app.stdout.log" 2>"${EVIDENCE_DIR}/app.stderr.log" &
   APP_PID=$!
   printf 'SPAWNED_PID=%s\n' "${APP_PID}" >> "${EVIDENCE_DIR}/state.env"
   ```
4. **Readiness signal (Tier 2)** — process alive is NOT enough; verify ALL four:
   - `kill -0 "${APP_PID}"` succeeds after ≥ 1s (did not hit `flock` and exit);
   - `lsof -p "${APP_PID}" 2>/dev/null | grep -q "/tmp/clipjet-$(id -u).lock"` confirms **this PID** holds the single-instance lock;
   - `~/Library/Application Support/ClipJet/clipjet.sqlite` is readable and WAL-initialized;
   - `cua-driver call list_apps` (or `list_windows` after summoning Shelf/Stack) sees `dev.clipjet.app` with `pid == APP_PID`.

---

## Doctor

Run the read-only health check before driving anything:

```bash
.agents/skills/verify-clipjet/scripts/doctor.sh --evidence-dir "${EVIDENCE_DIR:-/tmp/clipjet-verify-evidence/doctor}"
```

It answers without mutating any state:
- Git branch, HEAD commit, and dirty status;
- Whether `dist/ClipJet.app` and `dist/clipjet-cli` exist, pass `codesign --verify --deep --strict` + `plutil -lint`, and are **newer** than every `.swift` file in `Sources/`;
- Whether any `ClipJetApp` process is already running and holding `/tmp/clipjet-$(id -u).lock` (and whether that running PID predates `dist/ClipJet.app`);
- Host Accessibility trust (`AXIsProcessTrusted()`) and `cua-driver permissions status --json` (`daemon_running`, `accessibility`, `screen_recording`);
- Read-only `sqlite3 "file:...?mode=ro"` `PRAGMA integrity_check` and row counts (`items`, `pinboards`, `paste_stack`) for `~/Library/Application Support/ClipJet/clipjet.sqlite`.

---

## Drive

### 1. Tier 1 — Scripted CLI, SQLite, Backup & MCP End-to-End
Run the bundled isolated verifier (creates a fresh `--storage` dir, drives real `dist/clipjet-cli` and `clipjet-cli mcp`, cross-checks raw SQLite tables + `blobs/`, and writes structured evidence):

```bash
EVIDENCE_DIR="/tmp/clipjet-verify-evidence/$(date +%Y%m%d-%H%M%S)"
.agents/skills/verify-clipjet/scripts/verify-cli-mcp.sh --evidence-dir "${EVIDENCE_DIR}"
```

To drive a targeted behavior suite in SwiftPM:
```bash
swift test --filter ClipJetPasteStackTests
swift test --filter ClipJetCoreTests
```

### 2. Tier 2 — Live macOS GUI via `cua-driver` (Semantic Elements, No Fragile Coordinates)
Prefer `cua-driver` accessibility snapshots (`element_token`) and real global hotkeys over blind coordinates:
- **Summon Shelf**: `cua-driver call hotkey '{"keys":["command","shift","v"]}'` (or trigger `dev.clipjet.app.relaunch` via `DistributedNotificationCenter`).
- **Summon Paste Stack**: `cua-driver call hotkey '{"keys":["command","shift","c"]}'`.
- **Paste Next from Stack**: `cua-driver call hotkey '{"keys":["command","option","v"]}'`.
- **Inspect live windows & accessibility tree** (filter by `pid` from Launch):
  ```bash
  cua-driver call list_windows '{"pid": '"${APP_PID}"'}'
  cua-driver call get_window_state '{"pid": '"${APP_PID}"', "window_id": <ID>, "query": "Paste Stack"}'
  ```
- **Act by returned `<snapshot_id>:<N>` token** (`click`, `type_text`, `run_steps`), then **re-read** with `since:"latest"` AND cross-check the backing SQLite database (`sqlite3 "file:$HOME/Library/Application Support/ClipJet/clipjet.sqlite?mode=ro"`).
- **Important**: `ClipJet.app` is an accessory app (`LSUIElement=true`) with `.nonactivatingPanel` windows; always verify focus handoff against a real external text editor window (e.g. TextEdit / Notes) before claiming direct paste works.

---

## Evidence

- **Default output directory**: `/tmp/clipjet-verify-evidence/<run-id>/` (override via `--evidence-dir <dir>` or `CLIPJET_EVIDENCE_DIR`; kept outside the git worktree so it never dirties `git status`).
- **Required proof pair** — every claim must pair **surface output** with **underlying persistence/side effect**:
  - CLI/MCP runs: command stdout/stderr + JSON payloads (`cli-steps.log`, `mcp-responses.ndjson`) **AND** direct `sqlite3` table dump (`items`, `items_fts`, `pinboards`, `pinboard_items`, `paste_stack`) + `blobs/` file check (`sqlite-evidence.txt`).
  - GUI runs: `cua-driver` accessibility snapshot / screenshot (`window-*.png`) **AND** direct `sqlite3` / `settings.json` / target-editor text verification.
- **Honest scope disclosure**:
  - Tier 1 (`verify-cli-mcp.sh` + `swift test`) proves Core SQLite/FTS5/Blobs, CLI, MCP JSON-RPC 2.0, backup roundtrip, and headless AppKit controller/focus/layout state machines.
  - Tier 1 **skips** real macOS WindowServer `CGEvent` delivery into third-party apps, real TCC Accessibility grants for an ad-hoc re-signed `ClipJet.app`, physical multi-monitor unplug, and live Carbon hotkey contention with other installed apps. Mark these explicitly as **unverified** unless Tier 2 live GUI ran.

---

## Cleanup

Always clean up temporary sandboxes and any PID spawned by your run — **never** kill pre-existing user processes by generic name (`pkill ClipJet` is forbidden) and **never** delete evidence files:

```bash
.agents/skills/verify-clipjet/scripts/cleanup.sh --evidence-dir "${EVIDENCE_DIR}"
```

`cleanup.sh`:
1. Reads `${EVIDENCE_DIR}/state.env` and terminates **only** `SPAWNED_PID` (after verifying its command still contains `ClipJetApp`);
2. Removes **only** temporary `--storage` directories listed in `TEMP_STORAGE_DIRS`;
3. **Verifies `${EVIDENCE_DIR}` and its evidence files still exist and are non-empty**, failing loudly if cleanup accidentally removed any proof artifact.

---

## Helpers

All helper scripts live under `.agents/skills/verify-clipjet/scripts/` and are executable (`chmod +x`):

- `scripts/doctor.sh [--evidence-dir <dir>]`: Read-only pre-flight check for build freshness, codesign, single-instance lock/PID, Accessibility, `cua-driver`, and read-only SQLite integrity.
- `scripts/verify-cli-mcp.sh --evidence-dir <dir> [--cli <path>]`: Full isolated Tier-1 end-to-end verification of `clipjet-cli`, `>64KB` blob offloading, FTS5/directive search, pinboards, backup export/import roundtrip, SQLite cross-checks, and stdio JSON-RPC 2.0 `mcp` server.
- `scripts/cleanup.sh --evidence-dir <dir>`: Safe cleanup of recorded temp dirs and spawned PID while verifying permanent evidence preservation.

See `.agents/skills/verify-clipjet/features/README.md` for the feature-by-feature verification map and recommended release-regression sweep order.
