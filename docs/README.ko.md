<p align="center">
  <img src="../Resources/AppIcon-README.png" width="128" height="128" alt="ClipJet Logo" />
</p>

<h1 align="center">ClipJet</h1>

<p align="center">
  <strong>초고속, 100% 로컬 저장, 오픈소스 네이티브 macOS 클립보드 매니저 (순수 Swift &amp; AppKit).</strong>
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
  <strong>한국어</strong> ·
  <a href="README.es.md">Español</a> ·
  <a href="README.fr.md">Français</a> ·
  <a href="README.de.md">Deutsch</a>
</p>

---

**ClipJet**은 즉각적인 반응 속도와 완벽한 로컬 프라이버시를 목표로 처음부터 클린룸으로 개발된 오픈소스(MIT) macOS 클립보드 매니저입니다. 네이티브 Swift, AppKit, SQLite(`WAL` + `FTS5` + `256 MB mmap`), `Darwin.memmem` 기반 인메모리 핫 인덱스, SHA-256 콘텐츠 주소 지정 Blob 저장소를 결합해 수만 건의 기록에서도 마이크로초~밀리초 단위로 작동합니다.

---

## 주요 기능

- **120Hz 인스턴트 셸프 (`⌘⇧V`)**: 활성 앱의 포커스를 뺏지 않는 반투명 플로팅 패널. 열자마자 최신 항목을 자동 선택하며, 세로 휠 가로 스크롤, 바깥 영역 클릭 닫기, 무애니메이션 즉시 전환을 지원합니다.
- **네이티브 리치 텍스트 & 코드 하이라이팅**: 13개 이상 언어를 지원하는 싱글 패스 구문 강조기, WebKit 없이 지연 없는 순수 Swift HTML/Markdown 렌더러, RTF 정규화, 실시간 컬러 스와치, URL 도메인 카드 및 ImageIO 썸네일을 제공합니다.
- **핀보드(Pinboards) & 드래그 정리**: 8가지 테마 색상의 무제한 로컬 컬렉션. 단일/다중 선택 카드를 보드 탭, `+` 새 보드 버튼, 또는 페이스트 스택으로 바로 드래그할 수 있으며 보드 색상이 카드 헤더와 배지에 반영됩니다.
- **서브 밀리초 파워 검색**: 5만 건 기준 최근 50건 조회 `0.003 ms`, ASCII `0.044 ms`, CJK `0.077 ms` 속도의 상주 핫 인덱스와 SQLite FTS5 전체 기록 검색을 결합했습니다. `type:code`, `app:Safari`, `date:today`, `is:pinned` 필터를 지원합니다.
- **고속 페이스트 스택 (`⌘⇧C` / `⌘⌥V`)**: 항상 위에 표시되는 순차 붙여넣기 대기열. 캡처 모드, FIFO/LIFO 전환, 드래그 순서 변경, 순차 붙여넣기, 전체 붙여넣기, 일반 텍스트 붙여넣기를 지원합니다.
- **Quick Look 미리보기 (`Space` / `⌘Y`)**: 이미지·파일은 macOS 기본 `QLPreviewPanel`을 사용하며, 코드·JSON·색상은 전용 인스펙터에서 `HEX` / `RGB` / `HSL` / `SwiftUI Color` 원클릭 복사를 제공합니다.
- **100% 로컬 & 프라이버시 우선**: 모든 데이터는 `~/Library/Application Support/ClipJet/`에만 저장됩니다. 네트워크 요청, 클라우드 동기화, 원격 분석이 전혀 없으며 비밀번호 관리자 및 보안 마커를 자동으로 건너뜁니다.
- **CLI & 로컬 MCP 서버 (`clipjet-cli`)**: 명령줄 검색·백업·벤치마크는 물론 로컬 AI 코딩 도구를 위한 stdio JSON-RPC 2.0 MCP 서버를 내장했습니다.

---

## 빌드 및 설치

요구 사항: **macOS 14+**, **Swift 5.10+ / 6.x** (Apple Command Line Tools만으로 빌드 가능, 전체 Xcode 불필요):

```bash
git clone https://github.com/JensenWang/clipjet.git
cd clipjet
./scripts/build-app.sh
cp -R dist/ClipJet.app /Applications/
open /Applications/ClipJet.app
```

> `Return`, 더블 클릭, `⌘1`–`⌘9`, `⌘⌥V`로 현재 앱에 바로 붙여넣으려면 **시스템 설정 → 개인정보 보호 및 보안 → 손쉬운 사용**에서 **ClipJet**을 허용해 주세요.

---

## 단축키

| 단축키 | 동작 |
| --- | --- |
| `⌘⇧V` | 셸프 열기 / 닫기 (설정에서 변경 가능) |
| `⌘⇧C` | 페이스트 스택 열기 / 닫기 |
| `⌘⌥V` | 페이스트 스택 다음 항목 붙여넣기 |
| `Return` / `⇧Return` | 선택 항목 붙여넣기 / 일반 텍스트로 붙여넣기 |
| `⌘1` – `⌘9` | 화면의 1~9번 카드 즉시 붙여넣기 |
| `Space` / `⌘Y` | Quick Look 미리보기 |
| `⌘P` / `⌘⇧S` | 핀보드에 추가 / 페이스트 스택에 추가 |
| `⌘F` / `Esc` | 검색창 포커스 / 닫기 |

---

## 실측 벤치마크 (50,000건, Apple Silicon)

| 항목 | P50 (ms) | P95 (ms) | Ops/sec |
| --- | ---: | ---: | ---: |
| SQLite WAL 배치 쓰기 (항목당) | 0.049 | 0.049 | 20,264 |
| HotIndex 최근 50건 조회 | 0.003 | 0.004 | 306,235 |
| HotIndex ASCII 부분 검색 | 0.044 | 0.046 | 22,856 |
| HotIndex CJK 검색 | 0.077 | 0.087 | 12,601 |
| SQLite FTS5 전체 기록 검색 | 3.023 | 5.554 | 277 |

---

## 라이선스

**MIT License**로 배포됩니다. 자세한 내용은 [LICENSE](../LICENSE)를 참고하세요.
