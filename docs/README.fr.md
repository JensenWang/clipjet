<p align="center">
  <img src="../Resources/AppIcon-README.png" width="128" height="128" alt="ClipJet Logo" />
</p>

<h1 align="center">ClipJet</h1>

<p align="center">
  <strong>Gestionnaire de presse-papiers natif pour macOS, ultra-rapide, 100 % local et open source (Swift &amp; AppKit).</strong>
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
  <strong>Français</strong> ·
  <a href="README.de.md">Deutsch</a>
</p>

---

**ClipJet** est un gestionnaire de presse-papiers open source (MIT) développé intégralement en natif pour macOS. Bâti sur Swift, AppKit, SQLite (`WAL` + `FTS5` + `256 Mo mmap`), un index mémoire accéléré par `Darwin.memmem` et un stockage de blobs SHA-256 sans aucune dépendance tierce, il offre une réactivité instantanée et une confidentialité 100 % locale.

---

## Points forts

- **Panneau instantané 120 Hz (`⌘⇧V`)** : Barre flottante translucide sans perte de focus, cartes horizontales virtualisées, sélection automatique de l'élément le plus récent à l'ouverture, défilement horizontal à la molette verticale et fermeture par clic extérieur.
- **Aperçus natifs et coloration syntaxique** : Coloration syntaxique rapide sur plus de 13 langages, rendu HTML/Markdown en Swift pur sans WebKit, cartes RTF normalisées, nuanciers de couleurs en direct, cartes URL et miniatures ImageIO.
- **Tableaux épinglés (Pinboards) & glisser-déposer** : Collections locales illimitées avec 8 couleurs d'accentuation. Glissez une ou plusieurs cartes directement sur un onglet, sur `+` ou dans la file de collage ; la couleur du tableau habille automatiquement chaque carte.
- **Recherche sous la milliseconde** : Index chaud en mémoire (`0,003 ms` pour les 50 derniers éléments, `0,044 ms` ASCII, `0,077 ms` CJK sur 50 000 entrées) complété par SQLite FTS5 et filtres en ligne (`type:code`, `app:Safari`, `date:today`, `is:pinned`).
- **File de collage rapide (`⌘⇧C` / `⌘⌥V`)** : File séquentielle flottante toujours au premier plan avec mode Capture, bascule FIFO/LIFO, réorganisation par glisser-déposer, Coller suivant, Tout coller et mode Texte brut.
- **Aperçu Quick Look (`Espace` / `⌘Y`)** : `QLPreviewPanel` natif pour images et fichiers, ainsi qu'un inspecteur dédié avec JSON indenté, code complet et copie en un clic `HEX` / `RGB` / `HSL` / `SwiftUI Color`.
- **100 % local et privé** : Stockage exclusivement dans `~/Library/Application Support/ClipJet/`. Aucun appel réseau, aucune synchronisation cloud, aucune télémétrie ; ignore automatiquement les gestionnaires de mots de passe et marqueurs sensibles.
- **CLI & serveur MCP local (`clipjet-cli`)** : Outil en ligne de commande complet et serveur MCP stdio JSON-RPC 2.0 pour les assistants de code locaux.

---

## Compilation et installation

Prérequis : **macOS 14+** et **Swift 5.10+ / 6.x** (Apple Command Line Tools suffit, Xcode complet n'est pas requis) :

```bash
git clone https://github.com/JensenWang/clipjet.git
cd clipjet
./scripts/build-app.sh
cp -R dist/ClipJet.app /Applications/
open /Applications/ClipJet.app
```

> Pour activer le collage direct dans l'application active (`Entrée`, double-clic, `⌘1`–`⌘9`, `⌘⌥V`), autorisez **ClipJet** dans **Réglages Système → Confidentialité et sécurité → Accessibilité**.

---

## Raccourcis clavier

| Raccourci | Action |
| --- | --- |
| `⌘⇧V` | Ouvrir / fermer le panneau (personnalisable) |
| `⌘⇧C` | Ouvrir / fermer la file de collage |
| `⌘⌥V` | Coller l'élément suivant de la file |
| `Entrée` / `⇧Entrée` | Coller la sélection / Coller en texte brut |
| `⌘1` – `⌘9` | Coller instantanément la carte visible 1–9 |
| `Espace` / `⌘Y` | Aperçu Quick Look |
| `⌘P` / `⌘⇧S` | Ajouter à un tableau / Ajouter à la file |
| `⌘F` / `Échap` | Rechercher / Fermer le panneau |

---

## Performances mesurées (50 000 entrées, Apple Silicon)

| Mesure | P50 (ms) | P95 (ms) | Ops/s |
| --- | ---: | ---: | ---: |
| Insertion SQLite WAL (par entrée) | 0,049 | 0,049 | 20 264 |
| Lecture des 50 dernières entrées (HotIndex) | 0,003 | 0,004 | 306 235 |
| Recherche ASCII (HotIndex) | 0,044 | 0,046 | 22 856 |
| Recherche CJK (HotIndex) | 0,077 | 0,087 | 12 601 |
| Recherche historique complet (SQLite FTS5) | 3,023 | 5,554 | 277 |

---

## Licence

Publié sous **licence MIT** — voir [LICENSE](../LICENSE).
