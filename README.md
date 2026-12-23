<p align="center">
  <img src="Resources/AppIcon-README.png" width="128" height="128" alt="ClipJet Logo" />
</p>

<h1 align="center">ClipJet</h1>

<p align="center">
  <strong>Blazing-fast, 100% local, open-source macOS clipboard manager built with pure native Swift &amp; AppKit.</strong>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT" /></a>
  <img src="https://img.shields.io/badge/Platform-macOS%2014%2B-black.svg" alt="Platform: macOS 14+" />
  <img src="https://img.shields.io/badge/Language-Swift-F05138.svg" alt="Language: Swift" />
  <img src="https://img.shields.io/badge/Storage-100%25%20Local-10B981.svg" alt="Storage: 100% Local" />
  <img src="https://img.shields.io/badge/Dependencies-Zero-6366F1.svg" alt="Dependencies: Zero" />
</p>

<p align="center">
  <strong>English</strong> ·
  <a href="docs/README.zh-CN.md">简体中文</a> ·
  <a href="docs/README.zh-TW.md">繁體中文</a> ·
  <a href="docs/README.ja.md">日本語</a> ·
  <a href="docs/README.ko.md">한국어</a> ·
  <a href="docs/README.es.md">Español</a> ·
  <a href="docs/README.fr.md">Français</a> ·
  <a href="docs/README.de.md">Deutsch</a>
</p>

---

**ClipJet** is a native, clean-room macOS clipboard manager engineered for instant responsiveness and complete local privacy. Powered by Swift, AppKit, SQLite (`WAL` + `FTS5` + `256 MB mmap`), a `Darwin.memmem`-accelerated resident hot index, and a content-addressed SHA-256 blob store, ClipJet retrieves recent items in microseconds and searches tens of thousands of entries without breaking stride.

> **Clean-room notice**: ClipJet is an original open-source (MIT) project written from scratch based solely on publicly documented clipboard-manager workflows. It contains zero code, binaries, or visual assets extracted from any proprietary software.

---

## Highlights

- **Instant 120Hz Shelf (`⌘⇧V`)**: Non-activating translucent floating shelf (bottom or top edge) with virtualized horizontal card strip, automatic selection of the newest entry on open, smooth vertical-wheel horizontal scrolling, click-outside dismissal, and zero-animation instant toggle mode.
- **Native Rich & Syntax Previews**: Single-pass syntax highlighter across 13+ languages, pure-Swift HTML & Markdown preview renderer with zero WebKit lag, normalized RTF cards, live color swatches, URL domain cards, file badges, and lazy ImageIO thumbnails.
- **Pinboards & Drag-to-Organize**: Unlimited local pinboards with 8 curated accent colors. Drag single or multi-selected cards directly onto any board tab, onto `+` to create a new board, or into the Paste Stack — pinned cards automatically reflect their board color on the header tint and footer tag.
- **Sub-Millisecond Power Search**: In-memory UTF-8 `Darwin.memmem` hot index (`0.003 ms` recent slice, `0.044 ms` ASCII, `0.077 ms` CJK on 50k items) paired with SQLite FTS5 (`unicode61`) + CJK fallback for full history. Supports inline filters (`type:code`, `app:Safari`, `date:today`, `is:pinned`) and **Jump to History**.
- **Rapid Paste Stack (`⌘⇧C` / `⌘⌥V`)**: Non-activating always-on-top sequential paste queue with Capture Mode, FIFO/LIFO switching, drag reordering, Paste Next fast-path, Paste All, and Plain Text mode.
- **Quick Look Inspector (`Space` / `⌘Y`)**: Native macOS `QLPreviewPanel` for images and files, plus a custom inspector with pretty-printed JSON, full monospaced code/text, and one-click `HEX` / `RGB` / `HSL` / `SwiftUI Color` copy actions.
- **Live Bilingual UI**: Built-in **English** and **Simplified Chinese** interface switching (or Follow System) directly from Settings or the menu bar — no restart required.
- **100% Local & Private**: All data stays under `~/Library/Application Support/ClipJet/`. Zero network requests, zero cloud sync, zero telemetry. Automatically ignores concealed/transient pasteboard markers and common password managers, with custom excluded apps, retention pruning, `VACUUM`, and portable JSON export/import.
- **CLI & Local MCP Server (`clipjet-cli`)**: Full command-line interface plus a stdio JSON-RPC 2.0 MCP server (`clipjet_recent`, `clipjet_search`, `clipjet_get`, `clipjet_boards`, `clipjet_stats`) for local AI coding workflows.

---

## Architecture

| Module | Responsibility |
| --- | --- |
| `Sources/ClipJetCore` | `Models`, `ContentClassifier`, `PrivacyRules`, `BlobStore` (SHA-256 sharded blobs + ImageIO thumbnails), `SQLiteDatabase` (WAL, 256 MB `mmap`, 64 MB cache, FTS5), `HotIndex` (UTF-8 `memmem`), `ClipJetStore`, `BenchmarkRunner` |
| `Sources/ClipJetSystem` | `PasteboardWatcher` (zero-alloc `changeCount` polling), `PasteService` (`CGEvent` direct paste fast-path), `HotkeyManager` (Carbon global hotkeys), `AppIconCache`, `ImageThumbCache` |
| `Sources/ClipJetUI` | `Theme`, `Localization`, `RichPreviewRenderer`, `CardView`, `ShelfPanelController`, `PasteStackController`, `QuickLookController`, `SettingsWindowController`, `StatusBarController` |
| `Sources/ClipJetApp` | Menu-bar accessory entry point with POSIX `flock` single-instance lock and graceful shutdown flush |
| `Sources/ClipJetCLI` | Standalone CLI (`list`, `search`, `get`, `copy`, `add`, `pin`, `boards`, `stats`, `prune`, `vacuum`, `export`, `import`, `bench`, `mcp`) |

---

## Build & Install

Requires **macOS 14+** and **Swift 5.10+ / 6.x** (Apple Command Line Tools is sufficient — full Xcode is not required):

```bash
git clone https://github.com/JensenWang/clipjet.git
cd clipjet
./scripts/build-app.sh
```

This builds two native standalone executables via SwiftPM with **zero third-party dependencies**:

- `dist/ClipJet.app` (release app bundle with generated multi-resolution `AppIcon.icns`, ad-hoc signed)
- `dist/clipjet-cli` (standalone CLI & stdio MCP server)

Install and launch:

```bash
cp -R dist/ClipJet.app /Applications/
open /Applications/ClipJet.app
```

> **Standard SwiftPM**: `Package.swift` supports `swift build` and `swift test` in environments with a full Xcode toolchain.

### Accessibility Permission (Direct Paste)

Global hotkeys use Carbon `RegisterEventHotKey` and work immediately without extra permissions. To enable direct pasting into the active application (`Return`, double-click, `⌘1`–`⌘9`, and `⌘⌥V`), grant Accessibility permission to **ClipJet** in **System Settings → Privacy & Security → Accessibility**. Without it, ClipJet still copies the selected entry cleanly to the clipboard and notifies you.

---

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
| `⌘F` | Focus Search bar (or start typing directly) |
| `Delete` / `⌘Delete` | Delete selected item(s) |
| `Esc` / Click outside | Clear search / multi-select / close shelf |
| `⌘Q` | Quit ClipJet |

---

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

---

## Measured Benchmarks

Measured directly with `./dist/clipjet-cli bench` on Apple Silicon (`arm64`) with release optimization (`-O -whole-module-optimization`). All numbers are reproducible locally using the built-in benchmark command.

### 10,000 Generated Items (9,234 unique rows, 10.76 MB SQLite + WAL, 5.06 MB blobs)

| Benchmark | Iterations | P50 (ms) | P95 (ms) | P99 (ms) | Mean (ms) | Ops/sec |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Batch SQLite WAL ingest (per item) | 10,000 | 0.048 | 0.048 | 0.048 | 0.048 | 20,783 |
| Single capture + dedup bump | 120 | 0.131 | 0.274 | 0.877 | 0.181 | 5,514 |
| HotIndex recent slice (50) | 400 | 0.003 | 0.003 | 0.004 | 0.003 | 305,331 |
| HotIndex substring search (ASCII) | 200 | 0.044 | 0.044 | 0.049 | 0.044 | 22,527 |
| HotIndex CJK search (Chinese) | 200 | 0.079 | 0.092 | 0.235 | 0.085 | 11,767 |
| SQLite FTS5 full-history search | 150 | 0.598 | 1.330 | 1.559 | 0.674 | 1,483 |
| SQLite faceted search (code + 7d) | 150 | 0.691 | 1.504 | 1.970 | 0.777 | 1,287 |
| Blob write + read (64 KB) | 80 | 0.252 | 0.407 | 0.633 | 0.279 | 3,587 |

### 50,000 Generated Items (45,901 unique rows, 46.75 MB SQLite + WAL, 5.06 MB blobs)

| Benchmark | Iterations | P50 (ms) | P95 (ms) | P99 (ms) | Mean (ms) | Ops/sec |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Batch SQLite WAL ingest (per item) | 50,000 | 0.049 | 0.049 | 0.049 | 0.049 | 20,264 |
| Single capture + dedup bump | 120 | 0.150 | 0.246 | 0.382 | 0.196 | 5,098 |
| HotIndex recent slice (50) | 400 | 0.003 | 0.004 | 0.011 | 0.003 | 306,235 |
| HotIndex substring search (ASCII) | 200 | 0.044 | 0.046 | 0.049 | 0.044 | 22,856 |
| HotIndex CJK search (Chinese) | 200 | 0.077 | 0.087 | 0.171 | 0.079 | 12,601 |
| SQLite FTS5 full-history search | 150 | 3.023 | 5.554 | 5.838 | 3.608 | 277 |
| SQLite faceted search (code + 7d) | 150 | 3.989 | 6.317 | 6.526 | 4.417 | 226 |
| Blob write + read (64 KB) | 80 | 0.250 | 0.359 | 0.648 | 0.273 | 3,669 |

---

## License

Released under the **MIT License** — see [LICENSE](LICENSE).
