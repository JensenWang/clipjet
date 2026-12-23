<p align="center">
  <img src="../Resources/AppIcon-README.png" width="128" height="128" alt="ClipJet Logo" />
</p>

<h1 align="center">ClipJet</h1>

<p align="center">
  <strong>Gestor de portapapeles nativo para macOS, ultrarrápido, 100 % local y de código abierto (Swift y AppKit).</strong>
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
  <strong>Español</strong> ·
  <a href="README.fr.md">Français</a> ·
  <a href="README.de.md">Deutsch</a>
</p>

---

**ClipJet** es un gestor de portapapeles nativo de código abierto (MIT) para macOS, diseñado desde cero para ofrecer velocidad instantánea y privacidad local absoluta. Combina Swift, AppKit, SQLite (`WAL` + `FTS5` + `256 MB mmap`), un índice en memoria acelerado con `Darwin.memmem` y un almacén de blobs SHA-256 sin dependencias externas.

---

## Características principales

- **Panel instantáneo a 120 Hz (`⌘⇧V`)**: Barra flotante translúcida que no roba el foco, con tarjetas horizontales virtualizadas, selección automática del último elemento al abrir, desplazamiento horizontal con rueda vertical y cierre al hacer clic fuera.
- **Vistas previas nativas y resaltado de sintaxis**: Resaltado de código en más de 13 lenguajes, renderizador HTML y Markdown en Swift puro sin WebKit, tarjetas RTF normalizadas, muestras de color en vivo, tarjetas de URL y miniaturas con ImageIO.
- **Tableros (Pinboards) y arrastrar para organizar**: Colecciones locales ilimitadas con 8 colores de acento. Arrastra una o varias tarjetas a cualquier tablero, al botón `+` o a la cola de pegado; las tarjetas fijadas adoptan el color de su tablero.
- **Búsqueda en submilisegundos**: Índice caliente en memoria (`0.003 ms` en los últimos 50 elementos, `0.044 ms` ASCII, `0.077 ms` CJK sobre 50 000 registros) combinado con SQLite FTS5 y filtros rápidos (`type:code`, `app:Safari`, `date:today`, `is:pinned`).
- **Cola de pegado rápido (`⌘⇧C` / `⌘⌥V`)**: Ventana flotante secuencial con modo captura, conmutación FIFO/LIFO, reordenación por arrastre, Pegar siguiente, Pegar todo y modo Texto plano.
- **Vista rápida Quick Look (`Espacio` / `⌘Y`)**: `QLPreviewPanel` nativo para imágenes y archivos, más inspector personalizado para JSON formateado, código y copia directa de colores `HEX` / `RGB` / `HSL` / `SwiftUI Color`.
- **100 % local y privado**: Todo se guarda en `~/Library/Application Support/ClipJet/`. Cero tráfico de red, cero nube y cero telemetría; omite automáticamente gestores de contraseñas y marcadores confidenciales.
- **CLI y servidor MCP local (`clipjet-cli`)**: Interfaz de línea de comandos completa más servidor MCP stdio JSON-RPC 2.0 para herramientas locales de programación con IA.

---

## Compilación e instalación

Requisitos: **macOS 14+** y **Swift 5.10+ / 6.x** (basta con Apple Command Line Tools, no requiere Xcode completo):

```bash
git clone https://github.com/JensenWang/clipjet.git
cd clipjet
./scripts/build-app.sh
cp -R dist/ClipJet.app /Applications/
open /Applications/ClipJet.app
```

> Para pegar directamente en la aplicación activa (`Return`, doble clic, `⌘1`–`⌘9`, `⌘⌥V`), concede permiso en **Ajustes del Sistema → Privacidad y seguridad → Accesibilidad** a **ClipJet**.

---

## Atajos de teclado

| Atajo | Acción |
| --- | --- |
| `⌘⇧V` | Abrir / cerrar el panel (personalizable) |
| `⌘⇧C` | Abrir / cerrar la cola de pegado |
| `⌘⌥V` | Pegar el siguiente elemento de la cola |
| `Return` / `⇧Return` | Pegar selección / Pegar como texto sin formato |
| `⌘1` – `⌘9` | Pegar al instante la tarjeta visible 1–9 |
| `Espacio` / `⌘Y` | Vista previa Quick Look |
| `⌘P` / `⌘⇧S` | Fijar en tablero / Añadir a la cola |
| `⌘F` / `Esc` | Enfocar búsqueda / Cerrar panel |

---

## Rendimiento medido (50 000 elementos, Apple Silicon)

| Prueba | P50 (ms) | P95 (ms) | Ops/seg |
| --- | ---: | ---: | ---: |
| Inserción por lotes SQLite WAL (por ítem) | 0.049 | 0.049 | 20 264 |
| Lectura de los últimos 50 ítems (HotIndex) | 0.003 | 0.004 | 306 235 |
| Búsqueda ASCII (HotIndex) | 0.044 | 0.046 | 22 856 |
| Búsqueda CJK (HotIndex) | 0.077 | 0.087 | 12 601 |
| Búsqueda historial completo (SQLite FTS5) | 3.023 | 5.554 | 277 |

---

## Licencia

Distribuido bajo **Licencia MIT** — consulta [LICENSE](../LICENSE).
