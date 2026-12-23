<p align="center">
  <img src="../Resources/AppIcon-README.png" width="128" height="128" alt="ClipJet Logo" />
</p>

<h1 align="center">ClipJet</h1>

<p align="center">
  <strong>极速、100% 本地存储、开源原生的 macOS 剪贴板管理工具（纯 Swift &amp; AppKit 构建）。</strong>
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
  <strong>简体中文</strong> ·
  <a href="README.zh-TW.md">繁體中文</a> ·
  <a href="README.ja.md">日本語</a> ·
  <a href="README.ko.md">한국어</a> ·
  <a href="README.es.md">Español</a> ·
  <a href="README.fr.md">Français</a> ·
  <a href="README.de.md">Deutsch</a>
</p>

---

**ClipJet** 是一款从零净室编写的开源 macOS 剪贴板管理器，专注极致响应速度与绝对本地隐私。底层基于原生 Swift、AppKit、SQLite（`WAL` + `FTS5` + `256 MB mmap`）、`Darwin.memmem` 内存热索引与 SHA-256 内容寻址 Blob 仓库构建，即使累积数万条历史记录也能微秒级响应、毫秒级检索。

> **净室声明**：ClipJet 采用 MIT 协议开源，全部代码与视觉资产均基于公开剪贴板管理工作流从零原创实现，不包含任何闭源商业软件的代码、二进制或资源。

---

## 核心特性

- **120Hz 瞬时底部/顶部浮层（`⌘⇧V`）**：不抢占输入焦点的半透明原生面板，虚拟化横向卡片流，唤出时默认选中最新一条记录；支持竖向滚轮横向滑动、点击外部区域一键关闭及零动画瞬显模式。
- **原生富文本与代码语法高亮预览**：内置单遍词法分析器支持 13+ 主流语言语法高亮，纯 Swift HTML/Markdown 语义解析器告别 WebKit 卡顿，支持 RTF 排版规范化、实时色块、链接域名卡片、文件角标与 ImageIO 异步缩略图。
- **分类固定板（Pinboards）与拖拽归类**：支持无限本地永久分类与 8 款精选主题色。单选或多选卡片均可直接拖入分类标签、拖到 `+` 新建分类，或拖入粘贴队列；归类后的卡片会自动在顶部色条与底部胶囊同步显示分类颜色。
- **亚毫秒级搜索与多维筛选**：常驻内存 UTF-8 `Darwin.memmem` 热索引（5 万条数据下最近 50 条读取 `0.003 ms`、英文检索 `0.044 ms`、中文检索 `0.077 ms`），配合 SQLite FTS5 全量全文索引。支持 `type:code`、`app:Safari`、`date:today`、`is:pinned` 等指令与**跳转历史位置**。
- **极速粘贴队列（`⌘⇧C` / `⌘⌥V`）**：置顶不抢焦点的顺序粘贴面板，支持录制模式自动入队、FIFO/LIFO 切换、拖拽排序、逐项直贴、全部粘贴及纯文本模式。
- **Quick Look 深度预览（`Space` / `⌘Y`）**：图片与文件调用系统原生 `QLPreviewPanel`；文本、代码、JSON 与颜色采用自定义检视器，支持 JSON 格式化及一键复制 `HEX` / `RGB` / `HSL` / `SwiftUI Color`。
- **中英双语实时切换**：设置页与状态栏菜单内置 **简体中文 / English / 跟随系统** 实时切换，无需重启应用。
- **100% 本地隐私主权**：所有数据保存在 `~/Library/Application Support/ClipJet/`，零联网请求、零云端同步、零埋点。自动跳过密码管理器及隐匿/临时剪贴板标记，支持自定义排除应用、保留周期清理、`VACUUM` 压缩及标准 JSON 导入导出。
- **命令行工具与本地 MCP 服务（`clipjet-cli`）**：提供完整 CLI 与 stdio JSON-RPC 2.0 MCP 服务（`clipjet_recent`、`clipjet_search`、`clipjet_get`、`clipjet_boards`、`clipjet_stats`），方便本地 AI 编程助手只读调用剪贴板上下文。

---

## 模块架构

| 模块 | 职责说明 |
| --- | --- |
| `Sources/ClipJetCore` | `Models`、`ContentClassifier`、`PrivacyRules`、`BlobStore`（SHA-256 分片存储 + 缩略图）、`SQLiteDatabase`（WAL / 256 MB mmap / FTS5）、`HotIndex`（UTF-8 `memmem`）、`ClipJetStore`、`BenchmarkRunner` |
| `Sources/ClipJetSystem` | `PasteboardWatcher`（零分配 `changeCount` 轮询）、`PasteService`（`CGEvent` 快速直贴）、`HotkeyManager`（Carbon 全局热键）、`AppIconCache`、`ImageThumbCache` |
| `Sources/ClipJetUI` | `Theme`、`Localization`、`RichPreviewRenderer`、`CardView`、`ShelfPanelController`、`PasteStackController`、`QuickLookController`、`SettingsWindowController`、`StatusBarController` |
| `Sources/ClipJetApp` | 菜单栏常驻主程序入口，带 POSIX `flock` 单实例锁与退出刷盘保护 |
| `Sources/ClipJetCLI` | 独立命令行与 MCP 服务（`list` / `search` / `get` / `copy` / `add` / `pin` / `boards` / `stats` / `prune` / `vacuum` / `export` / `import` / `bench` / `mcp`） |

---

## 编译与安装

环境要求：**macOS 14+** 与 **Swift 5.10+ / 6.x**（仅需 Apple Command Line Tools，无需安装完整 Xcode）：

```bash
git clone https://github.com/JensenWang/clipjet.git
cd clipjet
./scripts/build-app.sh
```

脚本会通过标准 SwiftPM 零第三方依赖编译出两个原生可执行产物：

- `dist/ClipJet.app`（已自动生成多分辨率 `AppIcon.icns` 并完成 ad-hoc 签名）
- `dist/clipjet-cli`（独立 CLI 与 stdio MCP 服务）

安装到应用程序目录并启动：

```bash
cp -R dist/ClipJet.app /Applications/
open /Applications/ClipJet.app
```

### 辅助功能权限（直接粘贴）

全局快捷键通过 Carbon 注册，无需额外权限即可使用。若希望在双击卡片、按 `Return`、`⌘1`–`⌘9` 或 `⌘⌥V` 时直接粘贴到当前活跃应用，请前往 **系统设置 → 隐私与安全性 → 辅助功能** 勾选允许 **ClipJet**。未授权时仍会将选中内容复制到剪贴板并给出提示。

---

## 常用快捷键

| 快捷键 | 功能 |
| --- | --- |
| `⌘⇧V` | 唤出 / 收起剪贴板浮层（可在设置自定义） |
| `⌘⇧C` | 打开 / 关闭粘贴队列窗口（可自定义） |
| `⌘⌥V` | 粘贴队列下一项（可自定义） |
| `←` / `→` / `Home` / `End` | 切换选中卡片（按住 `Shift` 多选） |
| `Return` / `⇧Return` | 直接粘贴选中项 / 以纯文本粘贴 |
| `⌘1` – `⌘9` | 极速粘贴当前可见第 1–9 张卡片 |
| `⌘C` | 复制选中项且不关闭面板 |
| `Space` / `⌘Y` | Quick Look 快速预览 |
| `⌘P` | 加入分类固定板 |
| `⌘⇧S` | 加入粘贴队列 |
| `⌘[` / `⌘]` | 切换历史与各分类标签 |
| `⌘F` | 聚焦搜索框（也可直接打字触发搜索） |
| `Delete` / `⌘Delete` | 删除选中卡片 |
| `Esc` / 点击面板外区域 | 清空搜索 / 取消多选 / 关闭面板 |
| `⌘Q` | 退出 ClipJet |

---

## CLI 与 MCP 用法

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

## 实测性能基准

在 Apple Silicon (`arm64`) 上通过 `./dist/clipjet-cli bench`（Release `-O -whole-module-optimization` 编译）实测得到，所有数据均可在本地一键复现：

### 50,000 条模拟数据（45,901 条去重记录，46.75 MB SQLite + WAL，5.06 MB Blobs）

| 测试项 | 迭代次数 | P50 (ms) | P95 (ms) | P99 (ms) | 均值 (ms) | 吞吐 (Ops/sec) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| SQLite WAL 批量写入（单条） | 50,000 | 0.049 | 0.049 | 0.049 | 0.049 | 20,264 |
| 单条捕获 + 去重置顶 | 120 | 0.150 | 0.246 | 0.382 | 0.196 | 5,098 |
| HotIndex 最近 50 条切片 | 400 | 0.003 | 0.004 | 0.011 | 0.003 | 306,235 |
| HotIndex 英文子串检索 | 200 | 0.044 | 0.046 | 0.049 | 0.044 | 22,856 |
| HotIndex 中文子串检索 | 200 | 0.077 | 0.087 | 0.171 | 0.079 | 12,601 |
| SQLite FTS5 全量历史检索 | 150 | 3.023 | 5.554 | 5.838 | 3.608 | 277 |
| SQLite 多维条件筛选（代码 + 7天） | 150 | 3.989 | 6.317 | 6.526 | 4.417 | 226 |
| Blob 写入 + 读取（64 KB） | 80 | 0.250 | 0.359 | 0.648 | 0.273 | 3,669 |

---

## 开源协议

基于 **MIT License** 开源，详见 [LICENSE](../LICENSE)。
