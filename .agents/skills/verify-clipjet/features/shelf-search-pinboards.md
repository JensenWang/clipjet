# Shelf Drawer, Power Search & Pinboards

## Sub-features
- Non-activating translucent bottom/top Shelf drawer (`ShelfPanelController`, `⌘⇧V`) with virtualized horizontal card strip, newest-first ordering, multi-select (`Shift` + arrows / `⌘`-click), and `⌘1`–`⌘9` instant paste.
- Power Search combining in-memory UTF-8 `HotIndex` (`Darwin.memmem`) and SQLite `FTS5` (`items_fts`) + `LIKE` fallback for CJK/short/symbol queries, plus inline directives (`type:`/`is:`, `app:`/`source:`, `date:`/`when:`, `is:pinned`) and filter chips/popups.
- Pinboards: unlimited local boards with 8 colors, drag-and-drop single or multi-selected cards onto board tabs / `+` / Paste Stack toolbar button / open Paste Stack window, and `Jump to History` context window.
- Quick Look preview (`Space` / `⌘Y`) and inline `Edit Text…` / `Rename…` popovers.
- 5-second soft-delete Undo toast (flushes real SQLite deletes on timeout, hide, or shutdown) + Paste Stack cascade notice when deleting queued cards.

## How to get to it (user path)
1. Press `⌘⇧V` (default `AppSettings.shelfHotkey`), click menu bar → `Show Shelf`, or relaunch `ClipJet.app` while already running (triggers `dev.clipjet.app.relaunch`).
2. Type directly (or press `⌘F`) to filter with keywords or directives like `type:code app:Xcode date:today is:pinned`.
3. Use `←`/`→` (`Shift` for multi-select), `⌘[`/`⌘]` to cycle `History` / `Pinned` / Pinboards, `⌘P` to assign pinboards, `⌘⇧S` to enqueue to Paste Stack, `Space`/`⌘Y` for Quick Look, `Return`/`⇧Return` to paste, `⌘Delete` to delete, `Esc` to unwind (clear search → collapse multi-select → dismiss).

## How to drive & verify
- **Tier 1 (Core index, FTS5, directives & Pinboards — isolated)**:
  ```bash
  swift test --filter ClipJetCoreTests
  .agents/skills/verify-clipjet/scripts/verify-cli-mcp.sh --evidence-dir "${EVIDENCE_DIR}"
  ```
  Verify `items_fts` row count equals `items` row count, `pinboard_items` matches `boards --json` counts, and `>64KB` text items materialize full untruncated content from `blobs/`.
- **Tier 2 (Live macOS GUI via `cua-driver`)**:
  1. Press `⌘⇧V` (`cua-driver call hotkey '{"keys":["command","shift","v"]}'`), capture `list_windows` and `get_window_state` for the Shelf panel.
  2. Type `type:code` into the search field, confirm visible cards narrow to code items, then press `Esc` once (search clears, shelf stays open) and verify card count restores.
  3. Open Paste Stack (`⌘⇧C`) while Shelf is visible: verify Paste Stack renders **above** Shelf (`statusBar + 1` > `statusBar`) and clicking inside Paste Stack does **not** dismiss Shelf.
  4. Press `⌘Delete` on a test item in Shelf: verify the Undo toast appears, wait >5.5s (or hide Shelf), then confirm the row is actually removed from SQLite `items` and `items_fts`.

## What usually lies
- **5-second Undo soft deletion**: immediately querying `sqlite3` right after pressing `⌘Delete` still shows the row in `items` because deletion is staged for 5 seconds until timer expiry or `flushPendingDeletions()`. Wait for commit or trigger hide/flush before asserting DB deletion.
- **`HotIndex` preview vs `>64KB` full text**: `HotIndex` only stores compact previews; searching a token past 64KB relies on falling through to SQLite (`cachedHasTruncatedText`) and `blobs/`. Always test with an item exceeding `SQLiteDatabase.maxInlineTextBytes` (65,536 bytes).
- **Shelf z-order and outside-click dismissal**: clicking Paste Stack while Shelf is open can silently hide Shelf if `shouldIgnoreOutsideClick` regresses; verify both panels remain listed in `list_windows` after clicking Paste Stack.
- **Edit/Rename refresh lag**: editing text or renaming a card updates `items.title`/`items.preview` and `items_fts` via triggers (`items_au`), and must also refresh an already-open Paste Stack via `RenderSignature` — inspect both SQLite and the visible UI.
