# Paste Stack

## Sub-features
- Always-on-top `.nonactivatingPanel` queue (`PasteStackController` + `PasteStackViews`) with conditional key focus (`canBecomeKey = true`, `becomesKeyOnlyIfNeeded = true`, `show()` uses `orderFrontRegardless()`).
- Session-scoped Recording Mode (`stackCaptureEnabled` resets to `false` on app startup in `StatusBarController.start()`), ambient menu-bar red dot + Shelf toolbar badge/dot, and synchronous `watcher.pollNow()` flush before stopping recording or pasting while recording.
- Top-down execution order in both FIFO (`Oldest First`) and LIFO (`Newest First`): Row 0 is always `#1 / NEXT`, internal drag-to-top immediately becomes next-to-paste, and Shelf multi-select / drag-to-button / drag-into-panel all enqueue in oldest-to-newest copy order aligned with active FIFO/LIFO execution order.
- Non-destructive `peekNextStackEntry()` → `preparePayload` validation/write → `removeStackEntry(entryID:)` commit: invalid payloads (image in plain-text mode, missing blob, deleted files) stay queued and emit clear HUD warnings.
- Mixed-media `Paste All`: merges only valid text/file items top-down, removes only merged entries, and leaves unmergeable images queued.
- Serialized `PendingPasteRequest` queue preventing rapid-fire `⌘⌥V` clipboard overwrite races, with global `FloatingToastController` HUD feedback when hidden and strictly `.pastedDirectly`-only `"Pop"` sound.
- Single priority `warningBanner` slot (`capturePaused` yellow banner with `Resume Now` > `accessibilityRequired` orange clickable banner > hidden) + multi-screen visibility clamping (`≥ 80×80pt` & reachable title bar) + `minSize = (320, 320)`.
- Foreign-key cascade protection: `pruneExpiredItems` and `clearHistory(includePinned: false)` preserve all items referenced by `paste_stack`.

## How to get to it (user path)
1. **Global toggle**: press `⌘⇧C` (default `AppSettings.stackHotkey`) or click ClipJet menu bar → `Paste Stack`, or click the Shelf toolbar stack icon (`toggle()`).
2. **Enqueue items**:
   - Turn on `Recording` switch inside Paste Stack (or menu bar dropdown) and copy items (`⌘C`) in external apps;
   - Or select one/multiple cards in Shelf and press `⌘⇧S`, drag cards onto the Shelf toolbar stack icon, or drag cards directly into the open Paste Stack panel.
3. **Inspect / reorder / remove**: click a row to focus the table (`↑/↓` navigate, `Space` Quick Look, `Delete`/`FwdDel` remove row, `Return`/`⇧Return` paste row, `Esc` unfocus then hide), or drag rows vertically.
4. **Paste**: press `⌘⌥V` anywhere (panel open or hidden), click `Paste Next` / `Paste All`, or double-click a row.

## How to drive & verify
- **Tier 1 (Isolated behavioral regression — run first)**:
  ```bash
  swift test --filter ClipJetPasteStackTests
  ```
  Covers all P0-1~P0-6 and P1-1~P1-6 state machines, focus release, serialized `⌘⌥V`, LIFO/FIFO top-down mapping, mixed-media `Paste All`, single warning banner `hitTest`/`mouseUp` + `320→500→320pt` wrapping, cascade protection, and `ExternalAppTracker`.
- **Tier 2 (Live macOS GUI + SQLite verification)**:
  1. Ensure `doctor.sh` reports `TIER2_LIVE_GUI: READY`, launch `dist/ClipJet.app` per `SKILL.md` Launch, and open a clean TextEdit document as the target editor.
  2. Trigger `cua-driver call hotkey '{"keys":["command","shift","c"]}'` to open Paste Stack and verify via `cua-driver call list_windows` that the target editor stays frontmost (non-activating open).
  3. Toggle Recording via `cua-driver` element token, copy 3 distinct strings (`A`, `B`, `C`) in the external app, and verify SQLite rows directly:
     ```bash
     sqlite3 -header -column "file:$HOME/Library/Application Support/ClipJet/clipjet.sqlite?mode=ro" \
       "SELECT ps.id, ps.sort_order, i.type, substr(i.preview, 1, 40) AS preview FROM paste_stack ps JOIN items i ON i.id = ps.item_id ORDER BY ps.sort_order ASC;"
     ```
  4. Click a row in Paste Stack, press `Delete`, and verify the row is deleted from `paste_stack` **while the TextEdit document text is untouched**.
  5. Switch to LIFO, verify Row 0 displays the newest item (`#1 / NEXT`), close the Paste Stack window, press `⌘⌥V` twice rapidly in TextEdit, and assert:
     - Both items appear in TextEdit in exact LIFO order without duplicate overwrites;
     - `paste_stack` row count decremented by exactly 2.

## What usually lies
- **Fake row focus / swallowed `⌘V`**: a `.nonactivatingPanel` that holds `isKeyWindow = true` while an external app is still `NSWorkspace.shared.frontmostApplication` will silently swallow `CGEvent` `⌘V` posted to `.cgSessionEventTap` unless `releasePanelKeyFocus` (`orderOut(nil)` + `orderFrontRegardless()`) actually relinquished WindowServer key status. Always verify text actually appeared inside a real external editor, not just `NSPasteboard.general`.
- **Buttonless orange warning banner clicks**: `NSTextField(wrappingLabelWithString:)` defaults to `isSelectable = true` and `mouseDownCanMoveWindow = true`. Without `StackBannerView.hitTest(_:)` + `mouseDownCanMoveWindow = false`, clicking the Accessibility banner text appears hovered (`pointingHand`) yet fires nothing.
- **Pop-before-paste data loss**: checking only `paste_stack` count shrinking after `⌘⌥V` lies if the item was an image in Plain Text mode — verify the image **remains** in `paste_stack` and a warning HUD appeared.
- **Stale running PID**: if an old `ClipJetApp` holds `/tmp/clipjet-$(id -u).lock`, `open dist/ClipJet.app` exits `0` and summons the old process — check `lsof -p "${APP_PID}"` against the lockfile.
- **Pure-TIFF async transcode edge**: `PasteboardWatcher.pollNow()` offloads uncompressed TIFF-to-PNG transcoding asynchronously; turning Recording OFF within milliseconds of copying a raw TIFF can save the history item without appending to `paste_stack`.
