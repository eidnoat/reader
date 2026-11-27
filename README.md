# Reader

轻量、克制、原生体验的跨平台电子书阅读器（核心引擎由纯 Rust 构建，UI 采用各平台原生方案；首期交付 Android 手机与平板/折叠屏客户端，包名 `com.eidnoat.reader`）。

## 核心特性

- **书架与多格式解析**
  - **TXT**：自动检测编码（UTF-8 / UTF-16LE/BE / GBK / GB18030 / Big5 / Shift-JIS）并支持手动切换、中英文卷章正则分章与自定义正则、SQLite 字节偏移零副本索引。
  - **EPUB 2/3**：完整解析 OPF / Spine / `nav.xhtml` / `toc.ncx`，支持内嵌字体、Ruby 注音、脚注弹窗、图片全屏预览与按需资源读取。
  - **PDF（基于 PDFium）**：高清分片缩放渲染、适配宽度 / 整页、单页与连续滚动、平板双页对开（封面单页可选）、夜间反色、目录大纲、文字提取与搜索。
  - **自适应书架**：支持文件 SHA-256 去重、最近阅读/添加时间/书名/作者排序、格式/阅读状态/自定义分组筛选、封面与元数据编辑及本地 FTS5 全文检索。
- **TXT & EPUB 深度个性化排版**
  - 三层设置继承：`global:phone` / `global:tablet` / `book:<id>`（绝不上传至同步云端）。
  - 字号、字重、行高、段距、首行缩进、字间距、对齐与连字符、导入自定义 `.ttf/.otf/.woff2` 字体、6 套内置护眼主题 + 自定义配色、纸张纹理、四边独立边距、平板双栏与折叠屏铰链避让、实时简繁转换、划线高亮与 Markdown 笔记导出。
- **独立 WebDAV 双向同步**
  - 独立 `<root>/Reader/` 目录协议（`index.json` + `books/<id>/{book, cover.jpg, state.json}`），密码使用 Android Keystore AES-GCM 加密存储。
  - 支持「阅读进度」「笔记与高亮」「书籍文件与封面」独立开关、冲突策略选择、远端元数据先同步 + 按需下载，以及远程目录浏览器与直接导入。
- **Microsoft Edge 开放 TTS 朗读**
  - Rust 直连 `api.msedgeservices.com` WebSocket 协议与 `Sec-MS-GEC` v2 鉴权，固定 `1.0x` 合成并以 MD5 磁盘 LRU（300MB 上限）缓存 MP3 音频，配合 Android `Media3 MediaSessionService + ExoPlayer` 实现后台/锁屏播放、实时本地 `0.5x–3.0x` 变速、睡眠定时、分组音色试听与逐句跟读高亮。

## 工程结构

```text
├── crates/
│   ├── reader-model/      # 领域模型、SHA-256 BookId、ViewSettings、Sync/TTS 类型
│   ├── reader-storage/    # SQLite (rusqlite bundled + FTS5)、迁移与 LRU 缓存
│   ├── reader-formats/    # TXT 编码与分章、EPUB ZIP/OPF/Nav、PDFium 封装
│   ├── reader-tts/        # Edge TTS WebSocket 客户端、Sec-MS-GEC v2 与断句
│   ├── reader-sync/       # WebDAV 客户端与增量双向合并引擎
│   ├── reader-core/       # 跨平台核心门面与异步用例编排
│   └── reader-ffi/        # UniFFI 0.29 Kotlin 绑定与 uniffi-bindgen CLI
├── android/               # Kotlin + Jetpack Compose + Material 3 Adaptive + Media3
├── scripts/               # 签名生成、图标生成、PDFium 拉取、Android Rust 构建
├── docs/                  # PRD.md & TECH_DESIGN.md
└── .forgejo/workflows/    # Forgejo Actions CI/CD (ci.yml / release.yml / tts-smoke.yml)
```

## 本地构建与测试

### Rust 核心工作区

```bash
export PATH="$HOME/.cargo/bin:$PATH"
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
```

### Edge TTS 实网冒烟测试（可选，需要外网访问 `api.msedgeservices.com`）

```bash
cargo test -p reader-tts -- --ignored --nocapture
```

### Android 工程构建

1. 初始化固定签名（仅首次需要，生成密钥库在 `~/.config/eidnoat-reader/reader.keystore`）：
   ```bash
   ./scripts/init-keystore.sh
   ```
2. 拉取 Android `libpdfium.so` 并编译 Rust 多 ABI `.so` 与 UniFFI Kotlin 绑定：
   ```bash
   ./scripts/fetch-pdfium-android.sh
   ./scripts/build-android-rust.sh
   ```
3. 使用 Gradle 编译与运行单元测试：
   ```bash
   gradle --no-daemon -p android testDebugUnitTest lintDebug assembleDebug assembleRelease
   ```

## Forgejo Actions CI/CD 与固定签名配置

- **`ci.yml`**：每次推送至 `main` 或 PR 自动执行 `rust-check`（`fmt` / `clippy` / `cargo test`）与 `android-build`（多 ABI `cargo-ndk`、PDFium、单元测试、Lint、APK 构建与归档）。
- **`release.yml`**：推送 `v*.*.*` Tag 时构建固定签名的 `arm64-v8a` 与 `universal` Release APK，校验证书指纹并自动创建 Forgejo Release。
- **`tts-smoke.yml`**：支持手动触发探测 `api.msedgeservices.com` 握手与 `WordBoundary` 可用性。

在 Forgejo 仓库 **Settings → Actions → Secrets** 中配置以下 4 项（通过 `./scripts/init-keystore.sh --print-ci-env` 导出）即可启用全自动固定签名 Release 与 CI 验签：

- `READER_KEYSTORE_BASE64`
- `READER_KEYSTORE_PASSWORD`
- `READER_KEY_ALIAS`
- `READER_KEY_PASSWORD`
- （可选，推荐，配置在 **Variables**）`READER_SIGNING_CERT_SHA256`
