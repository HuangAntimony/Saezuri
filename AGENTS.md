# Saezuri 开发约定

## 完成任务时提交

**开发完成并通过相应验证后，当场执行 `git commit`，然后向用户报告提交哈希和验证结果。** 提交前用 `git diff --cached` 核对内容，只纳入本任务的改动。一个提交表达一个目的，相关实现和回归测试一起提交。

提交消息沿用项目的英文标题，用动词原形说明具体变化。格式为 `type(scope): description`，涉及整个仓库时也可用 `type: description`。新功能用 `feat`，修复用 `fix`，其他改动按用途选用 `docs`、`test`、`refactor`、`build` 或 `ci` 等类型。破坏兼容性的变更用 `!` 或 `BREAKING CHANGE:` 页脚标明。详见 [Conventional Commits 1.0.0 规范](https://www.conventionalcommits.org/en/v1.0.0/)。

```text
feat(captions): align EPUB text to cached Japanese speech tokens
fix(library): update listening progress during playback
ci(macos): build and package the app on pushes to main
```

## 项目结构与技术选型

Saezuri 面向 Apple 芯片和 macOS 26 及以上版本。工程使用 Swift Package Manager，要求 Swift 6.2 或更新的工具链。目标、资源和 Swift 语言模式在 `Package.swift` 中配置。

| 位置 | 职责 |
| --- | --- |
| `Sources/SaezuriApp/` | 原生应用入口、书库、播放器、菜单栏和设置。SwiftUI 构建主界面及 Liquid Glass 控件。AppKit 的透明 `NSPanel` 负责悬浮窗的置顶、拖动、缩放和点击穿透，Core Text 负责字幕排版。 |
| `Sources/SaezuriApp/PlayerSession.swift` | 协调 AVPlayer 播放、定位与倍速，把同一播放状态同步到悬浮字幕和系统 MediaPlayer 控件。播放控制从这里接入。 |
| `Sources/SaezuriCore/` | 字幕时间轴、SRT 解析、EPUB 正文提取和匹配。`JapaneseTranscription` 使用系统 Speech 框架识别日语。`CaptionGeneration` 协调转录、匹配、缓存恢复和增量输出。 |
| `Tests/SaezuriCoreTests/`、`Tests/SaezuriAppTests/` | Swift Testing 测试。前者覆盖时间轴、逐字匹配和缓存，后者覆盖书库恢复、来源切换及窗口交互。 |
| `App/`、`Scripts/`、`Makefile` | 应用元数据、图标源文件和打包入口。推送到 `main` 后，GitHub Actions 用同一 Makefile 构建应用，将 ZIP 归档并自动发布为 GitHub 预发布附件。 |

## 字幕与数据

- M4B 按引用播放。SRT 和 EPUB 是一次性导入源，`CompanionStore` 保存解析后的字幕或正文。重开书籍时应能在原 SRT、EPUB 已删除的情况下恢复。
- 日语转录保留识别器返回的 token 文本和时间。EPUB 模式按原文逐字对齐、分段显示，录音中独有的旁白可在「日语转录」来源查看。调整匹配逻辑时可对照相邻仓库 `../Hoshi-Reader-Desktop/src-tauri/src/aligner.rs`。
- 已完成的字幕缓存一次恢复到时间轴。只有实际转录、匹配或从断点继续处理时才报告生成进度。
- 界面以英语为默认语言，支持简体中文。新增界面文案时，使用所属 target 的 `Bundle.saezuriApp` 或 `Bundle.saezuriCore`，并同步其 `Resources/zh-Hans.lproj/`。这两个入口支持发布包的 `Contents/Resources` 和 SwiftPM 的本地构建布局。

## 构建与验收

| 命令 | 用途 |
| --- | --- |
| `make app` / `make run` | 构建 `.build/Saezuri.app` / 构建并打开应用。验证窗口、菜单栏、快捷键和系统播放控件时使用应用包。 |
| `make test` | 运行常规回归测试。 |
| `make acceptance` | 用本地 `testdata/` 下配套的 M4B、SRT、EPUB 执行整体验收。涉及转录、匹配、缓存恢复或来源切换时，用这条路径验证真实书籍。 |

测试书、生成的字幕和构建产物保留在本机。`testdata/` 和 `.build/` 已由 Git 忽略。真实书籍的对照位置、时间误差和既有验收结果见 [验收记录](docs/acceptance.md)。
