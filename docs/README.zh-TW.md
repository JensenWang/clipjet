<p align="center">
  <img src="../Resources/AppIcon-README.png" width="128" height="128" alt="ClipJet Logo" />
</p>

<h1 align="center">ClipJet</h1>

<p align="center">
  <strong>極速、100% 本機儲存、開源原生的 macOS 剪貼簿管理工具（純 Swift &amp; AppKit 打造）。</strong>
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
  <strong>繁體中文</strong> ·
  <a href="README.ja.md">日本語</a> ·
  <a href="README.ko.md">한국어</a> ·
  <a href="README.es.md">Español</a> ·
  <a href="README.fr.md">Français</a> ·
  <a href="README.de.md">Deutsch</a>
</p>

---

**ClipJet** 是一款從零潔淨室開發的開源 macOS 剪貼簿管理器，專注於瞬間回應與徹底的本機隱私。以原生 Swift、AppKit、SQLite（`WAL` + `FTS5` + `256 MB mmap`）、`Darwin.memmem` 記憶體熱索引與 SHA-256 內容定址 Blob 儲存引擎驅動，即使累積數萬筆紀錄仍能微秒級讀取、毫秒級搜尋。

---

## 核心特色

- **120Hz 瞬時浮層面板（`⌘⇧V`）**：不搶佔焦點的半透明原生面板（底部或頂部），支援虛擬化橫向卡片、開啟時自動選取最新項目、直向滾輪橫向捲動、點擊面板外部立即關閉與零動畫瞬顯模式。
- **原生富文字與程式碼語法高亮**：內建 13+ 程式語言單遍語法高亮與純 Swift HTML/Markdown 解析引擎（零 WebKit 卡頓），同時支援 RTF 排版標準化、即時色票、網址卡片、檔案標記與 ImageIO 非同步縮圖。
- **分類釘選板（Pinboards）與拖曳歸類**：無限本機永久分類與 8 款精選主題色；可直接拖曳單張或多選卡片至分類標籤、`+` 新建分類或貼上佇列，已歸類卡片會自動同步分類主題色。
- **亞毫秒級搜尋引擎**：常駐記憶體 UTF-8 `Darwin.memmem` 熱索引（5 萬筆資料下最近 50 筆僅 `0.003 ms`、ASCII `0.044 ms`、CJK `0.077 ms`），結合 SQLite FTS5 全量歷史檢索與行內指令（`type:code`、`app:Safari`、`date:today`、`is:pinned`）。
- **極速貼上佇列（`⌘⇧C` / `⌘⌥V`）**：永遠置頂且不搶焦點的循序貼上面板，支援錄製模式、FIFO/LIFO 切換、拖曳排序、逐項直貼、全部貼上與純文字模式。
- **Quick Look 預覽（`Space` / `⌘Y`）**：圖片與檔案呼叫原生 `QLPreviewPanel`，文字/程式碼/JSON/色碼使用專屬檢視器，一鍵複製 `HEX` / `RGB` / `HSL` / `SwiftUI Color`。
- **100% 本機隱私主權**：全部資料儲存於 `~/Library/Application Support/ClipJet/`，零網路連線、零雲端同步、零遙測，自動忽略密碼管理器與機密剪貼簿標記。
- **CLI 與本機 MCP 伺服器（`clipjet-cli`）**：內建完整命令列工具與 stdio JSON-RPC 2.0 MCP 伺服器，供本機 AI 開發工具唯讀查詢剪貼簿歷史。

---

## 編譯與安裝

系統需求：**macOS 14+**、**Swift 5.10+ / 6.x**（僅需 Apple Command Line Tools，不需安裝完整 Xcode）：

```bash
git clone https://github.com/JensenWang/clipjet.git
cd clipjet
./scripts/build-app.sh
cp -R dist/ClipJet.app /Applications/
open /Applications/ClipJet.app
```

> 若要啟用「直接貼上至目前使用中的應用程式」（`Return`、雙擊卡片、`⌘1`–`⌘9`、`⌘⌥V`），請至 **系統設定 → 隱私權與安全性 → 輔助使用** 允許 **ClipJet**。

---

## 常用快捷鍵

| 快捷鍵 | 動作 |
| --- | --- |
| `⌘⇧V` | 切換剪貼簿面板（可自訂） |
| `⌘⇧C` | 切換貼上佇列視窗（可自訂） |
| `⌘⌥V` | 貼上佇列下一項（可自訂） |
| `Return` / `⇧Return` | 直接貼上 / 以純文字貼上 |
| `⌘1` – `⌘9` | 快速貼上第 1–9 張可見卡片 |
| `Space` / `⌘Y` | Quick Look 預覽 |
| `⌘P` / `⌘⇧S` | 加入分類釘選板 / 加入貼上佇列 |
| `⌘F` / `Esc` | 聚焦搜尋框 / 關閉面板 |

---

## 實測效能基準（50,000 筆資料，Apple Silicon）

| 項目 | P50 (ms) | P95 (ms) | 吞吐 (Ops/sec) |
| --- | ---: | ---: | ---: |
| SQLite WAL 批次寫入（每筆） | 0.049 | 0.049 | 20,264 |
| HotIndex 最近 50 筆讀取 | 0.003 | 0.004 | 306,235 |
| HotIndex ASCII 搜尋 | 0.044 | 0.046 | 22,856 |
| HotIndex 中日韓文字搜尋 | 0.077 | 0.087 | 12,601 |
| SQLite FTS5 全量歷史搜尋 | 3.023 | 5.554 | 277 |

---

## 授權條款

採用 **MIT License** 釋出，詳見 [LICENSE](../LICENSE)。
