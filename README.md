# ClipJet

Open-source, ultra-fast, local-only macOS clipboard manager built with pure native Swift, AppKit, SQLite (WAL + FTS5 + `mmap`), a `Darwin.memmem`-accelerated in-memory hot index, and a content-addressed blob store.

**Clean-room notice**: ClipJet is an original open-source (MIT) implementation written from scratch based purely on publicly documented clipboard-manager workflows. It contains zero code, binaries, or visual assets extracted from any proprietary application.

---

## Key Features

- **Instant Shelf Overlay (`⌘⇧V`)**: Non-activating floating translucent panel (bottom or top edge) with layer-backed virtualized horizontal card strip, vertical-wheel-to-horizontal scrolling, type-coded headers, smart previews (text, monospaced code, URL domain cards, live color swatches, lazy downsampled image thumbnails, file badges), and zero-animation instant toggle mode.
- **Pinboards**: Unlimited local permanent collections with 8 curated accent colors, drag/context-menu assignment, inline rename/recolor/delete, and automatic exemption from history retention pruning.
- **Power Search & Multi-Facet Filters**: Sub-100μs resident hot index (ASCII & CJK via UTF-8 `Darwin.memmem`) backed by SQLite FTS5 (`unicode61`) + CJK `LIKE` fallback for unlimited history. Inline filter directives (`type:code`, `app:Safari`, `date:today`, `is:pinned`) plus interactive chips and **Jump to History**.
- **Paste Stack (`⌘⇧C` / `⌘⌥V`)**: Always-on-top floating sequential queue with Capture Mode recording, FIFO/LIFO toggle, drag-and-drop reordering, Paste Next, Paste All, and Plain Text mode.
- **Quick Look (`Space` / `⌘Y`)**: Native macOS `QLPreviewPanel` for files and images plus a custom inspector panel with pretty-printed JSON, full monospaced code/text, and one-click `HEX` / `RGB` / `HSL` / `SwiftUI Color` copy buttons.
- **Privacy & Local Sovereignty**: 100% local storage under `~/Library/Application Support/ClipJet/` — zero network requests, zero cloud sync, zero telemetry. Automatically skips concealed/transient pasteboard markers and common password managers, with custom excluded app rules, retention pruning, `VACUUM`, and portable JSON export/import.
- **CLI & Local Stdio MCP Server (`clipjet-cli`)**: Query, add, copy, pin, export/import, benchmark, or expose read-only local clipboard tools (`clipjet_recent`, `clipjet_search`, `clipjet_get`, `clipjet_boards`, `clipjet_stats`) to local AI coding tools over stdio JSON-RPC 2.0.

## Architecture

| Module | Responsibility |
| --- | --- |
| `Sources/ClipJetCore` | `Models`, `ContentClassifier`, `PrivacyRules`, `BlobStore` (SHA-256 sharded blobs + ImageIO thumbnails), `SQLiteDatabase` (WAL, 256 MB `mmap`, 64 MB cache, FTS5), `HotIndex` (UTF-8 `memmem`), `ClipJetStore`, `BenchmarkRunner` |
| `Sources/ClipJetSystem` | `PasteboardWatcher` (zero-alloc `changeCount` polling), `PasteService` (`CGEvent` `⌘V` direct paste), `HotkeyManager` (Carbon global hotkeys), `AppIconCache`, `ImageThumbCache` |
| `Sources/ClipJetUI` | `Theme`, `CardView` (layer-backed reusable AppKit cells), `ShelfPanelController` (virtualized card strip), `PasteStackController`, `QuickLookController`, `SettingsWindowController`, `StatusBarController` |
| `Sources/ClipJetApp` | Menu-bar accessory entry point with POSIX `flock` single-instance lock and graceful shutdown flush |
| `Sources/ClipJetCLI` | Standalone CLI (`list`, `search`, `get`, `copy`, `add`, `pin`, `boards`, `stats`, `prune`, `vacuum`, `export`, `import`, `bench`, `mcp`) |

## Build & Install

Requires macOS 14+ and Swift 5.10+ / 6.x (Apple Command Line Tools is sufficient — Xcode is not required):

```bash
./scripts/build-app.sh
```

This builds two standalone native arm64 executables with zero third-party dependencies:

- `dist/ClipJet.app` (`ClipJetApp` binary ~1.5 MB, ad-hoc signed, generated `AppIcon.icns`)
- `dist/clipjet-cli` (~895 KB, standalone CLI & stdio MCP server)

To install into `/Applications`:

```bash
cp -R dist/ClipJet.app /Applications/
open /Applications/ClipJet.app
```

> **Standard SwiftPM**: `Package.swift` is included for environments with a complete Xcode / clean SwiftPM installation (`swift build`, `swift test`).

### Accessibility Permission (Direct Paste)

Global hotkeys use Carbon `RegisterEventHotKey` and work without Accessibility permission. To paste directly into the previously active app (`Return` / `⌘1`–`⌘9`), grant Accessibility permission to `ClipJet.app` in **System Settings → Privacy & Security → Accessibility**. Without it, ClipJet still copies the selected item cleanly to the clipboard and displays a toast.

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘⇧V` | Toggle Shelf (customizable in Settings) |
| `⌘⇧C` | Toggle Paste Stack window (customizable) |
| `⌘⌥V` | Paste Next item from Paste Stack (customizable) |
| `←` / `→` / `Home` / `End` | Navigate cards (`Shift` extends multi-selection) |
| `Return` / `⇧Return` | Paste selected item(s) / Paste as plain text |
| `⌘1` – `⌘9` | Instant paste visible card slot 1–9 |
| `⌘C` | Copy selected item(s) without closing shelf |
| `Space` / `⌘Y` | Quick Look preview |
| `⌘P` | Add selected item to Pinboard |
| `⌘⇧S` | Add selected item(s) to Paste Stack |
| `⌘[` / `⌘]` | Switch Pinboard tabs |
| `⌘F` | Focus Search bar (or just start typing) |
| `Delete` / `⌘Delete` | Delete selected item(s) |
| `Esc` | Clear search / multi-select / close shelf |

## CLI & MCP Usage

```bash
./dist/clipjet-cli list --limit 10
./dist/clipjet-cli search "type:code app:Terminal"
./dist/clipjet-cli search "中文"
./dist/clipjet-cli stats
./dist/clipjet-cli export ~/clipjet-backup.json
./dist/clipjet-cli bench --size 50000
./dist/clipjet-cli mcp
```

## Measured Benchmarks

Measured directly with `./dist/clipjet-cli bench` on **macOS 27.2.1 (arm64)** after `-O -whole-module-optimization` compilation and `Darwin.memmem` hot-index optimization. Note: these are ClipJet's own reproducible measurements; no comparative benchmark against proprietary third-party apps is claimed here because no proprietary binary was run or measured.

### 10,000 Generated Items (9,234 unique rows, 10.76 MB SQLite + WAL, 5.06 MB blobs)

| Benchmark | Iterations | P50 (ms) | P95 (ms) | P99 (ms) | Mean (ms) | Ops/sec |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Batch SQLite WAL ingest (per item) | 10000 | 0.048 | 0.048 | 0.048 | 0.048 | 20783 |
| Single capture + dedup bump | 120 | 0.131 | 0.274 | 0.877 | 0.181 | 5514 |
| HotIndex recent slice (50) | 400 | 0.003 | 0.003 | 0.004 | 0.003 | 305331 |
| HotIndex substring search (ASCII) | 200 | 0.044 | 0.044 | 0.049 | 0.044 | 22527 |
| HotIndex CJK search (Chinese) | 200 | 0.079 | 0.092 | 0.235 | 0.085 | 11767 |
| SQLite FTS5 full-history search | 150 | 0.598 | 1.330 | 1.559 | 0.674 | 1483 |
| SQLite faceted search (code + 7d) | 150 | 0.691 | 1.504 | 1.970 | 0.777 | 1287 |
| Blob write + read (64 KB) | 80 | 0.252 | 0.407 | 0.633 | 0.279 | 3587 |

### 50,000 Generated Items (45,901 unique rows, 46.75 MB SQLite + WAL, 5.06 MB blobs)

| Benchmark | Iterations | P50 (ms) | P95 (ms) | P99 (ms) | Mean (ms) | Ops/sec |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Batch SQLite WAL ingest (per item) | 50000 | 0.049 | 0.049 | 0.049 | 0.049 | 20264 |
| Single capture + dedup bump | 120 | 0.150 | 0.246 | 0.382 | 0.196 | 5098 |
| HotIndex recent slice (50) | 400 | 0.003 | 0.004 | 0.011 | 0.003 | 306235 |
| HotIndex substring search (ASCII) | 200 | 0.044 | 0.046 | 0.049 | 0.044 | 22856 |
| HotIndex CJK search (Chinese) | 200 | 0.077 | 0.087 | 0.171 | 0.079 | 12601 |
| SQLite FTS5 full-history search | 150 | 3.023 | 5.554 | 5.838 | 3.608 | 277 |
| SQLite faceted search (code + 7d) | 150 | 3.989 | 6.317 | 6.526 | 4.417 | 226 |
| Blob write + read (64 KB) | 80 | 0.250 | 0.359 | 0.648 | 0.273 | 3669 |

## License

MIT — see [LICENSE](LICENSE).
