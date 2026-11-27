# 技术架构与工程设计文档（Tech Design v1.1 定稿版）

## 1. 仓库与工程目录规划

- 本地工作目录：`/home/eidnoat/dev/others/git.eidnoat.com/eidnoat/reader`
- 远程仓库：`https://code.eidnoat.com/eidnoat/reader.git`（默认分支 `main`）
- 打包标识：`applicationId = "com.eidnoat.reader"`

```text
reader/
├── .gitignore
├── .agents/skills/forgejo-actions-monitor/   # Forgejo Actions CI/CD 监控与操作 Skill
├── .forgejo/workflows/                       # Forgejo Actions 流水线 (ubuntu-latest)
│   ├── ci.yml                                # Push/PR: Rust 门禁 + 多 ABI 固定签名 APK + apksigner 校验
│   ├── release.yml                           # Tag v*.*.*: 正式签名 Release APK + SHA256SUMS + Forgejo Release
│   └── tts-smoke.yml                         # 手动触发: Edge TTS 实网连通性冒烟测试
├── assets/branding/app_icon_source.png       # 原始 1024x1024 品牌图标
├── docs/{PRD.md,TECH_DESIGN.md}
├── Cargo.toml & rust-toolchain.toml
├── crates/
│   ├── reader-model/                         # 领域模型、SHA-256 BookId、ViewSettings、ReaderError
│   ├── reader-storage/                       # SQLite(rusqlite bundled + FTS5)、迁移、LRU 缓存
│   ├── reader-formats/                       # TXT 流式编码分章 / EPUB ZIP+OPF+Nav / PDFium
│   ├── reader-tts/                           # Microsoft Edge TTS (api.msedgeservices.com + Sec-MS-GEC v2)
│   ├── reader-sync/                          # 独立 WebDAV Client + CRDT/LWW 同步引擎
│   ├── reader-core/                          # 应用门面与异步用例编排
│   └── reader-ffi/                           # UniFFI proc-macro 导出 + uniffi-bindgen CLI
├── android/                                  # Android 原生工程 (Kotlin + Jetpack Compose + Material 3 Adaptive)
└── scripts/
    ├── init-keystore.sh                      # 生成固定签名密钥库与本地 keystore.properties
    ├── generate-android-icons.py             # 生成各密度 legacy mipmap 图标
    ├── fetch-pdfium-android.sh               # 拉取固定版本 Android libpdfium.so
    └── build-android-rust.sh                 # cargo-ndk 编译多 ABI libreader_ffi.so + 生成 Kotlin UniFFI 绑定
```

## 2. 分层架构

1. **Rust Core（`crates/*`）**：承担全部跨端可复用逻辑（格式解析、SQLite 持久化、FTS5 搜索、WebDAV 同步、Edge TTS 合成与缓存），不耦合任何平台 UI。
2. **UniFFI 桥接层（`reader-ffi`）**：通过 `#[uniffi::export(async_runtime = "tokio")]` 生成类型安全的 Kotlin 挂起函数与回调接口（未来可直接生成 Swift 绑定对接 iOS/macOS）。
3. **Android 原生客户端（`android/`）**：
   - 应用壳层与导航：100% Jetpack Compose + Material 3 Adaptive（`WindowSizeClass` + `FoldingFeature` 铰链感知）。
   - TXT/EPUB 内容渲染视口：极薄受控 `WebView` + `WebViewAssetLoader` 直连 Rust 资源流，仅注入约 300 行纯原生 CSS/JS 桥（零 React/Next.js 框架）。
   - PDF 渲染：Rust 侧通过 `pdfium-render` 动态加载预编译 `libpdfium.so` 提供渲染、大纲与文本层。
   - TTS 后台音频：Jetpack Media3 `MediaSessionService` + `ExoPlayer`（`FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK`）原生播放与本地实时变速。

## 3. 核心数据与协议设计

### 3.1 BookId 与 SQLite Schema
- 对文件计算流式 **SHA-256** 取前 32 位小写十六进制作为 `book_id`。
- `rusqlite`（`bundled` + `fts5`，WAL 模式）核心表：`books`、`txt_chapters`、`txt_meta`、`book_progress`、`book_notes`、`view_settings`（三层继承：`global:phone` / `global:tablet` / `book:<book_id>`）、`custom_assets`、`tts_cache`、`sync_kv`、`book_fts`。

### 3.2 独立 WebDAV 协议 v1（`<rootPath>/Reader/`）
- `<rootPath>/Reader/index.json`：全库索引与独立时钟（`updatedAt`、`metaUpdatedAt`、`statusUpdatedAt`、`deletedAt`）。
- `<rootPath>/Reader/books/<book_id>/{<safe-title>.<ext>, cover.jpg, state.json}`：单书文件、封面及阅读进度/批注 CRDT 状态。
- 严格隔离设备本地字段：`localPath` 与 `viewSettings` 永不上传；WebDAV 密码经 Android Keystore AES-GCM 加密。

### 3.3 Microsoft Edge TTS 协议
- 端点：`wss://api.msedgeservices.com/tts/cognitiveservices/websocket/v1`
- 鉴权：`Ocp-Apim-Subscription-Key=6A5AA1D4EAFF4E9FB37E23D68491D6F4` + `Sec-MS-GEC` v2（Windows FILETIME 5 分钟时间桶 + CS64 XOR + SHA-256）+ `Sec-MS-GEC-Version=2-143.0.3650.75` + Edge Desktop UA / Origin / muid。
- 合成与缓存策略：请求固定 `rate="1.0"`，以 `md5(voice + text + pitch)` 缓存 MP3 与 `WordBoundary`（100ns ticks）到本地磁盘 LRU；播放倍速由 `ExoPlayer` 本地实时完成。

## 4. 固定签名与 Forgejo Actions CI/CD 规范

### 4.1 固定 APK 签名机制
- `scripts/init-keystore.sh` 生成一次性 10000 天 PKCS12 密钥库（默认 `~/.config/eidnoat-reader/reader.keystore`）与未入库的 `android/keystore.properties`。
- `android/app/build.gradle.kts` 优先读取环境变量 `READER_KEYSTORE_PATH/PASSWORD/ALIAS/KEY_PASSWORD`（供 CI 使用），次选读取 `android/keystore.properties`，并让 **`debug` 与 `release` 均使用同一套固定签名**；默认禁止静默回退到随机临时 debug 密钥。

### 4.2 Forgejo Actions 流水线（`ubuntu-latest`）
- **`ci.yml`**：
  - `rust-check`：`cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace`。
  - `android-build`（依赖 `rust-check`）：安装 JDK 17 / Android SDK & NDK r27 / `cargo-ndk`，拉取固定版 `libpdfium.so`，构建 `libreader_ffi.so` 与 UniFFI Kotlin 绑定，使用 Secrets 中的固定密钥库编译 `testDebugUnitTest lintDebug assembleDebug assembleRelease`，并用 `apksigner verify --print-certs` 断言 APK 签名 SHA-256 与变量 `READER_SIGNING_CERT_SHA256` 一致，最后上传 APK Artifacts。
- **`release.yml`**：`v*.*.*` Tag 触发，输出固定签名 `arm64-v8a` 与 `universal` Release APK + `SHA256SUMS.txt` 并发布 Forgejo Release。
- **`tts-smoke.yml`**：手动触发实网验证 Edge TTS 端点与 `Sec-MS-GEC` v2。
- 推送后使用 `.agents/skills/forgejo-actions-monitor/scripts/forgejo_actions.py watch --head` 闭环监控至绿灯。
