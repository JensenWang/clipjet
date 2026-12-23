<p align="center">
  <img src="../Resources/AppIcon-README.png" width="128" height="128" alt="ClipJet Logo" />
</p>

<h1 align="center">ClipJet</h1>

<p align="center">
  <strong>超高速・100% ローカル保存・オープンソースのネイティブ macOS クリップボードマネージャー（Swift &amp; AppKit）。</strong>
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
  <strong>日本語</strong> ·
  <a href="README.ko.md">한국어</a> ·
  <a href="README.es.md">Español</a> ·
  <a href="README.fr.md">Français</a> ·
  <a href="README.de.md">Deutsch</a>
</p>

---

**ClipJet** は、瞬時のレスポンスと完全なローカルプライバシーを追求してゼロから設計された、オープンソース（MIT）の macOS ネイティブクリップボードマネージャーです。Swift、AppKit、SQLite（`WAL` + `FTS5` + `256 MB mmap`）、`Darwin.memmem` による常駐ホットインデックス、SHA-256 コンテンツアドレス指定の Blob ストアを採用し、数万件の履歴からでもマイクロ秒〜ミリ秒単位で検索・呼び出しが可能です。

---

## 主な機能

- **120Hz インスタントシェルフ（`⌘⇧V`）**：アクティブアプリのフォーカスを奪わない半透明フローティングパネル。起動時に最新履歴を自動選択し、縦スクロールによる横移動、パネル外クリックでの即座の非表示、ゼロアニメーション表示に対応。
- **ネイティブ・リッチテキスト＆シンタックスハイライト**：13 言語以上対応のシングルパス・シンタックスハイライター、WebKit 不使用の純 Swift HTML/Markdown レンダラー、整形済み RTF、ライブカラー見本、URL ドメインカード、ImageIO サムネイルを搭載。
- **ピンボード＆ドラッグ整理**：8 色のアクセントカラー付きローカルコレクションを無制限に作成可能。単一または複数選択したカードをタブ・`+` ボタン・ペーストスタックへ直接ドラッグでき、ボードの色がカードヘッダーとバッジに反映されます。
- **サブミリ秒の高速検索**：5 万件データでも最新 50 件取得 `0.003 ms`、ASCII 検索 `0.044 ms`、CJK 検索 `0.077 ms` を実現するメモリ常駐ホットインデックスと SQLite FTS5 を併用。`type:code`、`app:Safari`、`date:today`、`is:pinned` フィルタに対応。
- **高速ペーストスタック（`⌘⇧C` / `⌘⌥V`）**：常に最前面に表示される連続ペーストキュー。キャプチャモード、FIFO/LIFO 切替、ドラッグ並べ替え、順次ペースト、一括ペースト、プレーンテキスト貼付けに対応。
- **Quick Look プレビュー（`Space` / `⌘Y`）**：画像・ファイルは macOS 標準の `QLPreviewPanel` で表示。コード・JSON・カラーは専用インスペクタで整形表示し、`HEX` / `RGB` / `HSL` / `SwiftUI Color` をワンクリックでコピー可能。
- **100% ローカル＆プライバシー重視**：すべてのデータは `~/Library/Application Support/ClipJet/` に保存され、ネットワーク通信・クラウド同期・テレメトリは一切行いません。パスワードマネージャーや機密ペーストボード属性を自動除外します。
- **CLI ＆ ローカル MCP サーバー（`clipjet-cli`）**：検索・バックアップ・ベンチマーク用 CLI に加え、ローカル AI コーディングツール向けの stdio JSON-RPC 2.0 MCP サーバーを内蔵。

---

## ビルドとインストール

動作要件：**macOS 14+**、**Swift 5.10+ / 6.x**（Apple Command Line Tools のみでビルド可能。Xcode 本体は不要）：

```bash
git clone https://github.com/JensenWang/clipjet.git
cd clipjet
./scripts/build-app.sh
cp -R dist/ClipJet.app /Applications/
open /Applications/ClipJet.app
```

> `Return`・ダブルクリック・`⌘1`–`⌘9`・`⌘⌥V` で前面アプリへ直接ペーストするには、**システム設定 → プライバシーとセキュリティ → アクセシビリティ** で **ClipJet** を許可してください。

---

## キーボードショートカット

| ショートカット | 動作 |
| --- | --- |
| `⌘⇧V` | シェルフの表示／非表示（設定で変更可能） |
| `⌘⇧C` | ペーストスタックの表示／非表示（変更可能） |
| `⌘⌥V` | ペーストスタックから次の項目を貼り付け |
| `Return` / `⇧Return` | 選択項目を貼り付け / プレーンテキストで貼り付け |
| `⌘1` – `⌘9` | 表示中カード 1〜9 番を即時ペースト |
| `Space` / `⌘Y` | Quick Look プレビュー |
| `⌘P` / `⌘⇧S` | ピンボードへ追加 / ペーストスタックへ追加 |
| `⌘F` / `Esc` | 検索バーにフォーカス / 閉じる |

---

## 実測ベンチマーク（50,000 件・Apple Silicon）

| ベンチマーク | P50 (ms) | P95 (ms) | Ops/sec |
| --- | ---: | ---: | ---: |
| SQLite WAL 一括書込（1件あたり） | 0.049 | 0.049 | 20,264 |
| HotIndex 最新 50 件取得 | 0.003 | 0.004 | 306,235 |
| HotIndex ASCII 部分一致検索 | 0.044 | 0.046 | 22,856 |
| HotIndex CJK（漢字・日本語等）検索 | 0.077 | 0.087 | 12,601 |
| SQLite FTS5 全履歴検索 | 3.023 | 5.554 | 277 |

---

## ライセンス

**MIT License** の下で公開されています。詳細は [LICENSE](../LICENSE) をご覧ください。
