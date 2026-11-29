# Reader

A lightweight, distraction-free, cross-platform e-book reader built on a shared Rust core engine with native UIs for **Android**, **iOS**, and **macOS**.

## Features

- **Multi-Format Support**:
  - **TXT**: Automatic encoding detection (UTF-8, UTF-16, GBK/GB18030, Big5, Shift-JIS), regex chapter splitting, and zero-copy SQLite indexing.
  - **EPUB 2/3**: Full OPF/Spine/TOC parsing, embedded fonts, Ruby annotations, footnotes, and fullscreen image preview.
  - **PDF**: Powered by PDFium with tiled zoom, single/continuous/two-page spread modes, dark-mode inversion, outline navigation, and text search.
- **Customizable Reading Experience**: Custom fonts (`.ttf`/`.otf`/`.woff2`), typography and margin controls, built-in & custom themes, paper textures, tablet/foldable multi-column layouts, Simplified/Traditional Chinese conversion, highlights, and Markdown note export. Layout preferences are scoped per device and per book (never synced).
- **Library & Search**: SHA-256 deduplication, sorting, filtering, custom shelves, metadata/cover editing, and local FTS5 full-text search.
- **WebDAV Sync**: Incremental two-way sync for reading progress, highlights/notes, and book files/covers with on-demand downloads, a remote directory browser, and platform-native credential encryption (Android Keystore / Apple Keychain).
- **Edge TTS**: Built-in Microsoft Edge neural TTS in Rust with local disk LRU audio caching, background/lock-screen playback, real-time `0.5x–3.0x` speed control, sleep timer, and sentence highlight tracking.

## Project Structure

```text
├── crates/
│   ├── reader-model/     # Domain models, BookId, ViewSettings, sync & TTS types
│   ├── reader-storage/   # Bundled SQLite (FTS5), migrations, LRU caches
│   ├── reader-formats/   # TXT, EPUB 2/3, and PDFium parsers/renderers
│   ├── reader-tts/       # Edge TTS WebSocket client and text segmentation
│   ├── reader-sync/      # WebDAV client and two-way sync engine
│   ├── reader-core/      # Cross-platform core facade and async use cases
│   └── reader-ffi/       # UniFFI bindings (Kotlin & Swift) and uniffi-bindgen CLI
├── android/              # Kotlin + Jetpack Compose + Material 3 Adaptive + Media3
├── apple/                # SwiftUI apps for iOS (16+) and macOS (14+) via XcodeGen
├── scripts/              # Build, PDFium fetch, signing, icon, and packaging scripts
├── docs/                 # Product and technical design docs
├── .forgejo/workflows/   # Forgejo Actions (Rust checks, Android CI/Release, TTS smoke)
└── .github/workflows/    # GitHub Actions (cross-platform CI & unified Releases)
```

## Build & Test

### Rust Core

```bash
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
```

Optional live Edge TTS smoke test (requires network access):

```bash
cargo test -p reader-tts -- --ignored --nocapture
```

### Android

1. Initialize the signing keystore (first time only):
   ```bash
   ./scripts/init-keystore.sh
   ```
2. Fetch PDFium and build Rust libraries + UniFFI Kotlin bindings:
   ```bash
   ./scripts/fetch-pdfium-android.sh
   ./scripts/build-android-rust.sh
   ```
3. Test and build APKs with Gradle:
   ```bash
   gradle --no-daemon -p android testDebugUnitTest lintDebug assembleDebug assembleRelease
   ```

### iOS & macOS

Requires macOS, Xcode, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. Fetch PDFium and build the Rust `XCFramework` + UniFFI Swift bindings:
   ```bash
   ./scripts/fetch-pdfium-apple.sh
   ./scripts/build-apple-rust.sh
   ```
2. Generate the Xcode project and open or build it:
   ```bash
   (cd apple && xcodegen generate)
   xcodebuild test -project apple/Reader.xcodeproj -scheme Reader-macOS -destination 'platform=macOS'
   ```

## CI/CD

- **Forgejo Actions** (`.forgejo/workflows/`): Runs Rust checks and Android builds on pushes/PRs (`ci.yml`), publishes signed Android release APKs on `v*.*.*` tags (`release.yml`), and provides a manual Edge TTS smoke test (`tts-smoke.yml`).
  - For signed Android releases, run `./scripts/init-keystore.sh --print-ci-env` and configure `READER_KEYSTORE_BASE64`, `READER_KEYSTORE_PASSWORD`, `READER_KEY_ALIAS`, `READER_KEY_PASSWORD` as repository secrets (plus optional `READER_SIGNING_CERT_SHA256` as a variable).
- **GitHub Actions** (`.github/workflows/`):
  - `build-and-test.yml`: Runs a unified `rust-check` gate followed by parallel Android (`arm64-v8a` APK) and Apple (macOS `.dmg` + unsigned iOS `.ipa`) build/test jobs.
  - `release.yml`: Triggered by `v*.*.*` tags (or manual dispatch) to build signed Android APKs (`arm64-v8a` & `universal`), universal macOS `.dmg`, and unsigned iOS `.ipa`, publishing all assets with a unified `SHA256SUMS.txt` to GitHub Releases.
