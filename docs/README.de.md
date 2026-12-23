<p align="center">
  <img src="../Resources/AppIcon-README.png" width="128" height="128" alt="ClipJet Logo" />
</p>

<h1 align="center">ClipJet</h1>

<p align="center">
  <strong>Ultraschneller, 100 % lokaler Open-Source-Zwischenablage-Manager für macOS in reinem Swift &amp; AppKit.</strong>
</p>

<p align="center">
  <a href="../LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT" /></a>
  <img src="https://img.shields.io/badge/Platform-macOS%2014%2B-black.svg" alt="Platform: macOS 14+" />
  <img src="https://img.shields.io/badge/Language-Swift-F05138.svg" alt="Language: Swift" />
  <img src="https://img.shields.io/badge/Storage-100%25%20Local-10B981.svg" alt="Storage: 100% Local" />
  <img src="https://img.shields.io/badge/Dependencies-Zero-6366F1.svg" alt="Dependencies: Zero" />
</p>

<p align="center">
  <a href="../README.md">English</a> ·
  <a href="README.zh-CN.md">简体中文</a> ·
  <a href="README.zh-TW.md">繁體中文</a> ·
  <a href="README.ja.md">日本語</a> ·
  <a href="README.ko.md">한국어</a> ·
  <a href="README.es.md">Español</a> ·
  <a href="README.fr.md">Français</a> ·
  <strong>Deutsch</strong>
</p>

---

**ClipJet** ist ein von Grund auf neu entwickelter Open-Source-Zwischenablage-Manager (MIT) für macOS — gebaut für sofortige Reaktion und vollständige lokale Datensouveränität. Durch natives Swift, AppKit, SQLite (`WAL` + `FTS5` + `256 MB mmap`), einen `Darwin.memmem`-beschleunigten Arbeitsspeicher-Index und SHA-256-Blob-Speicherung läuft ClipJet ganz ohne Drittanbieter-Abhängigkeiten.

---

## Funktionen im Überblick

- **120-Hz-Sofort-Panel (`⌘⇧V`)**: Transluzentes Floating-Panel ohne Fokusverlust mit virtualisiertem horizontalem Kartenband, automatischer Auswahl des neuesten Eintrags beim Öffnen, horizontalem Scrollen per Mausrad und Schließen durch Klick außerhalb.
- **Native Rich-Text- & Syntax-Vorschau**: Single-Pass-Syntax-Highlighter für über 13 Programmiersprachen, reiner Swift-HTML/Markdown-Renderer ohne WebKit-Verzögerung, normalisierte RTF-Karten, Live-Farbfelder, URL-Karten und ImageIO-Thumbnails.
- **Pinboards & Drag-and-Drop**: Unbegrenzte lokale Sammlungen mit 8 Akzentfarben. Ziehe einzelne oder mehrere Karten direkt auf einen Board-Tab, auf `+` oder in den Paste Stack — angepinnte Karten übernehmen die Board-Farbe an Kopfzeile und Tag.
- **Suche unter einer Millisekunde**: Residenter UTF-8-`Darwin.memmem`-Index (`0,003 ms` für die letzten 50 Einträge, `0,044 ms` ASCII, `0,077 ms` CJK bei 50.000 Einträgen) kombiniert mit SQLite FTS5 und Inline-Filtern (`type:code`, `app:Safari`, `date:today`, `is:pinned`).
- **Schneller Paste Stack (`⌘⇧C` / `⌘⌥V`)**: Immer sichtbare Einfüge-Warteschlange ohne Fokusklau mit Aufnahmemodus, FIFO/LIFO-Umschaltung, Drag-Sortierung, Nächstes einfügen, Alle einfügen und Klartext-Modus.
- **Quick Look (`Leertaste` / `⌘Y`)**: Natives `QLPreviewPanel` für Bilder und Dateien sowie ein eigener Inspektor mit formatiertem JSON, Code-Ansicht und Ein-Klick-Kopie für `HEX` / `RGB` / `HSL` / `SwiftUI Color`.
- **100 % lokal & privat**: Alle Daten liegen ausschließlich unter `~/Library/Application Support/ClipJet/`. Keine Netzwerkverbindungen, keine Cloud, keine Telemetrie; Passwortmanager und vertrauliche Markierungen werden automatisch ignoriert.
- **CLI & lokaler MCP-Server (`clipjet-cli`)**: Vollständige Kommandozeile plus stdio JSON-RPC 2.0 MCP-Server für lokale KI-Entwicklungsumgebungen.

---

## Kompilieren & Installieren

Voraussetzungen: **macOS 14+** und **Swift 5.10+ / 6.x** (Apple Command Line Tools genügen — vollständiges Xcode ist nicht erforderlich):

```bash
git clone https://github.com/JensenWang/clipjet.git
cd clipjet
./scripts/build-app.sh
cp -R dist/ClipJet.app /Applications/
open /Applications/ClipJet.app
```

> Für das direkte Einfügen in die aktive App (`Return`, Doppelklick, `⌘1`–`⌘9`, `⌘⌥V`) aktiviere **ClipJet** unter **Systemeinstellungen → Datenschutz & Sicherheit → Bedienungshilfen**.

---

## Tastaturkürzel

| Kürzel | Aktion |
| --- | --- |
| `⌘⇧V` | Panel ein-/ausblenden (anpassbar) |
| `⌘⇧C` | Paste Stack ein-/ausblenden |
| `⌘⌥V` | Nächstes Element aus dem Paste Stack einfügen |
| `Return` / `⇧Return` | Auswahl einfügen / als Klartext einfügen |
| `⌘1` – `⌘9` | Sichtbare Karte 1–9 direkt einfügen |
| `Leertaste` / `⌘Y` | Quick-Look-Vorschau |
| `⌘P` / `⌘⇧S` | Zu Pinboard / zum Paste Stack hinzufügen |
| `⌘F` / `Esc` | Suche fokussieren / Panel schließen |

---

## Gemessene Benchmarks (50.000 Einträge, Apple Silicon)

| Benchmark | P50 (ms) | P95 (ms) | Ops/Sek. |
| --- | ---: | ---: | ---: |
| SQLite WAL Batch-Import (pro Eintrag) | 0,049 | 0,049 | 20.264 |
| HotIndex letzte 50 Einträge | 0,003 | 0,004 | 306.235 |
| HotIndex ASCII-Suche | 0,044 | 0,046 | 22.856 |
| HotIndex CJK-Suche | 0,077 | 0,087 | 12.601 |
| SQLite FTS5 Volltextsuche | 3,023 | 5,554 | 277 |

---

## Lizenz

Veröffentlicht unter der **MIT-Lizenz** — siehe [LICENSE](../LICENSE).
