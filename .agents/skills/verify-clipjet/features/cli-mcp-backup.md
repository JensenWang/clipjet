# CLI, Read-Only MCP Server & Backup/GC

## Sub-features
- `clipjet-cli` (`Sources/ClipJetCLI/main.swift`) supporting global `--storage <path>` and `--json` flags across `list`, `search`, `get`, `copy`, `add` (including stdin `-`), `pin`, `boards`, `stats`, `prune`, `vacuum`, `export` (`--no-images`), `import`, `bench`, and `mcp`.
- Read-only stdio JSON-RPC 2.0 MCP server (`clipjet-cli mcp`) implementing `initialize` (`protocolVersion: "2024-11-05"`), `ping`, `tools/list`, and `tools/call` for 5 tools: `clipjet_recent`, `clipjet_search`, `clipjet_get`, `clipjet_boards`, `clipjet_stats`.
- Content-addressed SHA-256 `BlobStore` (`blobs/` + `thumbs/`), `>64KB` oversized text offloading (`text_blob_hash`), JSON `BackupArchive` v1 export/import with case-insensitive pinboard deduplication, and `prune` / `vacuum` orphan blob garbage collection.

## How to get to it (user path)
1. **CLI**: invoke `./dist/clipjet-cli` (or `.build/debug/clipjet-cli`) from a terminal or automation script; pass `--storage <dir>` for isolated runs or omit it to target `~/Library/Application Support/ClipJet`.
2. **MCP**: configure an AI coding assistant to launch `clipjet-cli mcp` over stdio and exchange newline-delimited JSON-RPC 2.0 messages.
3. **Backup & Maintenance**: run `export` / `import` / `prune` / `vacuum` via CLI or Settings → `Storage`.

## How to drive & verify
- **Primary automated end-to-end driver (100% isolated)**:
  ```bash
  EVIDENCE_DIR="/tmp/clipjet-verify-evidence/$(date +%Y%m%d-%H%M%S)"
  .agents/skills/verify-clipjet/scripts/verify-cli-mcp.sh --evidence-dir "${EVIDENCE_DIR}"
  .agents/skills/verify-clipjet/scripts/cleanup.sh --evidence-dir "${EVIDENCE_DIR}"
  ```
- **What it drives and asserts**:
  1. `add` text/CJK, code, URL, color, and `>70KB` stdin payload (`add -`), checking `textBlobHash` is non-empty;
  2. `pin` + `boards --json`, checking `itemCount == 2`;
  3. `search` (`type:code`, `is:pinned`, CJK substring) + `get <big_id> --json` confirming full untruncated tail marker beyond 64KB;
  4. Direct read-only `sqlite3` check on `items`, `items_fts`, `pinboards`, `pinboard_items`, `paste_stack` AND physical file presence in `<storage>/blobs/`;
  5. `export` → clean second `--storage` → `import` roundtrip verifying item and pinned counts;
  6. Real stdio MCP session sending `initialize`, `notifications/initialized` (asserting **zero** response emitted for notifications), `ping`, `tools/list` (5 tools), `clipjet_stats`, `clipjet_search`, and `clipjet_get` (full `>64KB` text).

## What usually lies
- **`clipjet-cli copy` is NOT isolated**: even when `--storage <tmp>` is passed, `copy <id>` writes directly to the host's live `NSPasteboard.general` (and if the user's live `ClipJet.app` is running, it will capture that clipboard write into the user's real history!). Never run `copy` inside automated Tier-1 checks while a live `ClipJet.app` is running unless you accept mutating the host clipboard.
- **`clipjet-cli add` never appends to Paste Stack**: `Sources/ClipJetCLI/main.swift` passes `appendToStackIfEnabled: false` deliberately, so `add` cannot be used to test Paste Stack Recording Mode.
- **Backup scope traps**: `exportBackup` does **not** export `paste_stack`, and `importBackup` intentionally ignores `archive.settings` (merging pinboards case-insensitively by name). Do not assume importing a backup restores hotkeys or stack entries.
- **MCP stdout framing bugs**: any stray `print(...)` debug log to stdout or emitting a response to `notifications/initialized` breaks real MCP clients even when `tools/call` payloads look valid. Always assert exact response line count equals request-with-`id` count and every line parses as valid JSON-RPC 2.0.
- **Orphan blobs linger until GC**: deleting unreferenced records or interrupting imports can leave unused files in `blobs/`; verify `vacuum` actually shrinks `blobs/` on disk rather than checking only SQLite `COUNT(*)`.
