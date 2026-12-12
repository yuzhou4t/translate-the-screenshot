# TTS

#### macOS 与 Windows 截图翻译、OCR 和录屏工具

![platform](https://img.shields.io/badge/platform-macOS%20%7C%20Windows-lightgrey)
![language](https://img.shields.io/badge/language-Swift%20%7C%20Python-orange)
![status](https://img.shields.io/badge/status-active-brightgreen)

TTS 常驻 macOS 菜单栏或 Windows 系统托盘，支持原生录屏、截图到剪贴板、划词翻译、输入翻译、截图翻译、截图 OCR、图片 OCR、截图译文覆盖、AI 用量查看和 Codex 账号切换。

**[下载 Windows x64 便携版 ZIP](https://github.com/yuzhou4t/translate-the-screenshot/releases/download/v0.3.0-windows.1/TTS-0.3.0-Windows-x64.zip)** · [Windows 快速上手](docs/WINDOWS.md) · [SHA-256 和版本说明](https://github.com/yuzhou4t/translate-the-screenshot/releases/tag/v0.3.0-windows.1)

Windows 10 22H2 / 11 x64 请将整个 ZIP 解压，再双击 `TTS.exe`。无需安装 Python。按 `Ctrl+Alt+A` 输入英文，用 `Ctrl+Enter` 翻译。只需本地识别可按 `Ctrl+Alt+O`。克隆 Windows 分支后也可双击根目录的 `Start-TTS.cmd`，首次运行会下载并校验同一预览包。该包未使用 Authenticode 签名。

**[下载 macOS 0.3.0 预览版 DMG](https://github.com/yuzhou4t/translate-the-screenshot/releases/download/v0.3.0-rc.2/TTS-0.3.0-macOS-universal.dmg)** · [ZIP 与校验文件](https://github.com/yuzhou4t/translate-the-screenshot/releases/tag/v0.3.0-rc.2) · [最新稳定版](https://github.com/yuzhou4t/translate-the-screenshot/releases/latest) · [首次安装](docs/INSTALL.md)

适用于 macOS 15 及以上的 Apple 芯片和 Intel Mac，无需编译。当前预览版未经过 Apple 公证。确认来源可信后，首次打开可能需要在“系统设置 → 隐私与安全性”选择“仍要打开”。

首次试用可以按 `Option + A` 输入一句英文，用 `Command + Enter` 翻译成中文。默认 MyMemory 需要联网，免填 Key，每次最多 500 个 UTF-8 字节。只想在本机识别图片时，从菜单栏选图片文件 OCR 即可。更多实测结果见[性能与代码评审](docs/PERFORMANCE_REVIEW.md)。

主要链路是：

```text
截图到剪贴板 -> 框选 -> 标注 -> 复制
划词 / 输入 / 截图 / 图片 OCR -> 文本清理 -> AI 翻译 -> 悬浮结果或图片原位覆盖
```

它适合这些场景：

- 看英文网页、论文、文档时，快速划词翻译。
- 遇到无法复制的图片、截图、软件界面时，直接截图识别并翻译。
- 想把图片里的文字翻译后覆盖回原图，获得更直观的阅读体验。
- 需要在不同翻译服务和 AI 模型之间自由切换。
- 希望从菜单栏或系统托盘直接调用常用工具。

TTS 不是复杂的词典软件，也不是大而全的翻译平台。它更专注于一个核心目标：

> 从选中文字或框选屏幕，到复制译文，尽量少打断手头的工作。

## Windows 预览版

![Windows 系统托盘面板](docs/images/windows-home.png)

Windows 使用本机 OCR、可下载的离线翻译语言包和 Windows 账号加密。两端共用用量导入与去重逻辑。在线翻译、整图上传、额度监控和 Codex 切换的配置与限制，见 [Windows 说明](docs/WINDOWS.md)。

## macOS 功能与快捷键

### 多种翻译方式

| 功能 | 默认快捷键 | 说明 |
| --- | --- | --- |
| 原生录屏 | `Ctrl + Shift + Z` | 录制整块屏幕、单个窗口或显示器内自定义区域，可选系统声音、麦克风与光标 |
| 截图到剪贴板 | `Ctrl + A` | 框选、标注并复制图片，不保存文件 |
| 划词翻译 | `Option + D` | 选中文本后快速翻译 |
| 输入翻译 | `Option + A` | 打开输入窗口，手动输入文本翻译 |
| 截图翻译 | `Option + S` | OCR 后在文字悬浮窗中显示译文 |
| Apple 本地坐标翻译 | `Option + W` | 本地识别文字与坐标，使用 Apple 系统翻译后原位回填 |
| API 高质量坐标翻译 | 设置中自定义 | 本地识别文字与坐标，调用默认 API 翻译后原位回填 |
| 火山图片翻译 Beta | 设置中自定义 | 上传完整截图，由火山生成整图翻译结果 |
| 截图 OCR | `Shift + Option + S` | 截图后只识别文字，不自动翻译 |
| 静默截图 OCR | `Option + C` | 截图识别后直接复制文字到剪贴板 |
| 图片文件 OCR | 菜单栏入口 | 选择本地图片并识别文字 |

### 原生录屏

按 `Ctrl + Shift + Z` 会打开接近 macOS 截图工具栏的选择层。每次打开默认录制系统声音、关闭麦克风并显示光标；选择目标后有 3 秒倒计时。录制中可从菜单栏图标暂停、继续、停止并保存或取消本次录制，再次按快捷键也会打开这些控制。

成品固定为 30fps H.264 MP4，自动保存到 `下载/TTS录屏-日期-时间.mp4`。暂停期间不会进入成片；多段在停止时按顺序无损拼接。TTS 不会上传录屏，麦克风只有在你主动打开开关后才会请求权限。录制结束只显示“打开视频”和“在访达中显示”，不会自动播放。录制期间，菜单栏按钮和计时使用白色显示，方便在深色桌面上辨认。

### 截图到剪贴板

按 `Ctrl + A` 后会先冻结当前屏幕画面，再像 QQ 截图一样拖动框选区域；框选时会实时显示尺寸。选区完成后默认进入移动模式：拖动内部可整体移动，拖动四边或四角可重新调整尺寸，方向键可微调位置；macOS 已开启“三指拖移”时也可直接用触控板拖动。随后可使用矩形、箭头、文字或马赛克进行标注。工具栏优先显示在选区下方，并支持撤销、取消和复制。

这条链路只在内存中处理图片：不保存截图文件，不运行 OCR 或翻译，也不发起网络请求。复制完成后，图片会直接进入系统剪贴板。

### OCR 与文本处理

TTS 的 OCR 主路径基于 Apple Vision 本地识别，不需要远端视觉模型。OCR 结果会先经过本地规则后处理：

- 清理多余空行。
- 修复英文断词和断行。
- 合并同一段落中的短行。
- 修复中英文之间不自然的空格。
- 尽量保留 URL、数字、单位、列表、Markdown 和代码结构。

OCR 面板支持复制文本、查看原始 OCR、AI 修复和继续翻译。AI 修复使用 `TranslationMode.ocrCleanup`，只修复原文，不做翻译。

### Apple 本地坐标翻译

`Option + W` 会在本机使用 Apple Vision OCR 和 `AppleOCRLayoutEngine` 识别文字、段落与坐标，再使用 Apple 系统翻译并按原坐标回填，不把 OCR 文字发送给已配置的第三方翻译服务；首次使用某个语言组合时，系统可能需要下载语言包。

### API 高质量坐标翻译

可在“设置 → 快捷键”中为 API 高质量坐标翻译录制独立快捷键。它在本机使用 Apple Vision OCR 和 `AppleOCRLayoutEngine` 识别文字、段落与坐标，只把 OCR 分段文字和必要的段落结构信息交给当前默认翻译服务，再将译文按原坐标回填。截图像素和坐标不会发送给默认文字翻译 API。

坐标翻译窗口同时保留“API 高质量重译”按钮，可用当前默认服务重新翻译已有的 Apple 本地结果；失败时保留原有可用译文或原文。API 请求直接复用设置中的默认 Provider、Endpoint、模型、Key 和全局备用服务。

### 火山图片翻译 Beta

火山整图翻译可从菜单栏启动，也可在“设置 → 快捷键”中录制独立快捷键。启动后会立即显示冻结的原截图，同时在后台上传整张图片；接口返回后直接替换为翻译图片，不先运行本地 OCR。

当前链路：

1. 用户截图。
2. 立即打开结果窗口并显示原截图。
3. 本地检查图片格式、尺寸和体积，转换为火山接口接受的 JPG / PNG。
4. 在本机自然月 100 次限额内，向火山 `TranslateImage` 发起一次请求。
5. 返回后在同一窗口显示火山生成的翻译图片。
6. 用户可复制 OCR 文本、复制结果图片或保存 PNG。

首次使用时会明确询问是否允许上传完整截图；同意后不再逐次确认，可以在设置中撤销。每次提交前会查询火山账号本自然月的图片用量，并与本机保守计数取较大值：第 100 次允许，第 101 次阻止。请求一旦提交即计数，失败和超时不会返还，也不会自动重试；账号用量查询失败时不会冒险继续提交。

火山服务未配置或请求失败时，不会静默上传到其他服务，也不会自动切换本地链路。用户可以在当前窗口手动选择“Apple 本地坐标翻译”。这条链路使用 Apple Vision OCR、`AppleOCRLayoutEngine` 和 Apple 系统翻译。

火山图片翻译需要在“设置 → 翻译服务 → 火山翻译”填写 AccessKey ID 和 Secret Access Key。密钥保存在 macOS 钥匙串。完整截图固定上传到火山官方 `https://translate.volcengineapi.com`，不使用设置中可编辑的文字翻译 Endpoint。

普通截图、OCR 和坐标翻译在内存中传递图像。主动生成调试资料或开启调试选项时，原图和过程图可能写入临时目录。启动或生成调试资料时会清理超过 3 天的覆盖翻译调试文件和旧版临时截图。手动保存的 PNG 不受影响。

### AI 翻译模式

普通翻译界面只保留三种模式：

- 快速翻译
- 准确翻译
- 自然表达

OCR 修复和图片覆盖翻译仍由对应功能在内部使用，不占用普通翻译界面。

### 多服务商支持

TTS 支持多种翻译服务和 AI 服务商：

- OpenAI 兼容接口
- 智谱 GLM
- 硅基流动
- DeepSeek
- Gemini
- DeepL
- Google Cloud Translation
- Microsoft Translator / Bing
- 百度翻译
- 腾讯云机器翻译 TMT
- 火山翻译
- MyMemory

`Option + W` 默认使用 Apple 本地坐标翻译。API 高质量坐标翻译使用全局默认服务商和模型；火山整图翻译固定使用火山官方接口。三条链路均保留菜单入口，并可在快捷键设置中分别管理。

API Key 保存到 macOS Keychain 中，不会明文写入项目文件。你可以在设置页中管理不同服务商的 API Key、Endpoint 和模型名称。

### OpenAI API 与模型选择

在“设置 → 翻译服务 → OpenAI 兼容接口”点击“使用 OpenAI 官方地址与推荐模型”，填写 OpenAI Platform 的 API Key，选择模型，保存后设为默认。API 计费与 ChatGPT 订阅分开。

内置模型目录于 **2026-11-04** 核对：[OpenAI](https://developers.openai.com/api/docs/guides/latest-model)、[智谱](https://docs.bigmodel.cn/cn/guide/start/model-overview)、[硅基流动](https://www.siliconflow.cn/models)、[DeepSeek](https://api-docs.deepseek.com/quick_start/pricing/)、[Gemini](https://ai.google.dev/gemini-api/docs/models)。提供 GPT-6 Luna、GPT-6.1 Terra / Sol、GPT-6 Astra，以及各服务商的新模型。旧的已保存选择不会被自动替换。

支持以上五类 AI 服务“从服务商获取模型”，使用当前填写的地址和 Key 请求模型列表；不支持列表接口时仍可手动填写模型 ID。服务返回的列表不等于当前账号一定有调用权限；“测试连接”会使用所选模型发起一次简短请求，产生少量 API 用量，不走备用服务、不改变默认服务。OpenAI 兼容接口接受基础地址、`/v1` 或完整 Chat Completions 地址。仅支持 Responses 的模型不能通过此适配器使用。

设置页和监控凭据页先静默读取钥匙串，需要授权时显示解锁按钮。输入新密钥可直接保存。`清空输入` 或留空后保存均保留已有密钥，即使当前已解锁。只有确认专用删除按钮才会移除本机对应密钥，服务商平台的 Key 仍然有效。

授权读取或保存成功后，TTS 会移除旧版对应的明文缓存。后台静默读取旧缓存不会触发迁移弹窗。授权后的密钥只在当前进程中缓存。更换签名、移动安装路径或锁定钥匙串后，macOS 可能再次要求授权。

### 轻量翻译配置

文字翻译统一使用一个全局默认服务商和模型，并可配置一个全局备用服务。主服务不可用时最多尝试一次备用服务，不做按场景定制或复杂评分路由。

### AI 额度与累计用量

菜单栏顶部的图表按钮打开“累计用量”。窗口首次打开时才读取统计文件，关闭后释放历史数据。移动鼠标查看当天用量，点击日期筛选下方明细，再点一次取消。支持按设备、工具、模型和月份汇总。

CC Switch 通过只读数据库导入，兼容近期明细与历史日汇总。Cursor / Grok Bot 通过官方账号用量导出接入，与 Mac / Windows 的本机记录区分来源。重复导入会更新同一来源，不会重复累加。Tokens 包含缓存；CC Switch 成本是模型定价参考值，Cursor 未提供金额的 `Included` 记录不会被当成 0 美元。

可选的每月 15 日系统任务、补跑行为和数据边界见 [累计用量说明](docs/AI_USAGE_HISTORY.md)。

### 悬浮翻译窗口

翻译结果会显示在轻量的悬浮窗口中。

悬浮窗口支持：

- 不抢焦点显示
- 复制译文
- 钉住窗口
- 切换翻译模式后重新翻译
- 查看上一版和当前版结果

## macOS 安装与运行

### 直接下载安装

从 [0.3.0 预览版发布页](https://github.com/yuzhou4t/translate-the-screenshot/releases/tag/v0.3.0-rc.2) 下载 `.dmg`，打开后将 `TTS.app` 拖入 `Applications`，再从“应用程序”启动。也可下载 `.zip`，解压并将 `TTS.app` 放入“应用程序”。

启动后在屏幕右上角菜单栏找到 TTS。首次打开、权限授权、翻译服务和 AI 工具的配置方法见 [安装说明](docs/INSTALL.md)。GitHub 自动提供的 `Source code` 是源码，普通使用请选择 TTS 安装包。

### 从源码运行

开发环境要求：

- macOS 15 或更新版本
- Swift 6 工具链
- Xcode Command Line Tools

从源码运行：

```sh
swift build
swift run
```

启动后，TTS 会出现在 macOS 右上角菜单栏。

运行测试：

```sh
scripts/run_regression_checks.sh
```

该脚本会为仅安装 Xcode Command Line Tools 的环境补齐 Swift Testing 框架路径，并运行可发现的包级回归测试。

打包为 macOS App：

```sh
scripts/build_app.sh
```

构建完成后，产物位于：

```text
build/Release/TTS.app
```

请先退出正在运行的旧版本，再用访达把 `build/Release/TTS.app` 拖入“应用程序”完成安装或替换。

如果希望权限在本地开发构建之间更稳定，可以先创建本地代码签名身份：

```sh
scripts/create_local_codesign_identity.sh
```

`scripts/build_app.sh` 默认要求稳定签名身份；如果找不到会直接停止，避免覆盖安装后反复丢失辅助功能和屏幕录制权限。只有制作无需保留权限的临时包时，才显式使用 `TTS_CODESIGN_IDENTITY=- scripts/build_app.sh`。

也可以使用 Xcode 构建：

```sh
xcodebuild -project tts.xcodeproj -scheme tts -configuration Release build
```

在有完整 Xcode 和图形登录会话的 Mac 上制作并验证 GitHub 通用安装包。

```sh
TTS_VERIFY_LAUNCH=1 scripts/package_release.sh
```

公开包在 `build/distribution/` 单独构建，使用 ad hoc 签名，不覆盖本机签名的 `build/Release/TTS.app`。脚本会分别解压 ZIP 和只读挂载 DMG，检查架构、最低系统、资源、动态依赖、签名与文件内容。启用 `TTS_VERIFY_LAUNCH=1` 后，还会在隔离用户目录中分别启动菜单栏自检。校验完成后，`build/releases/v版本号/` 里会有 DMG、ZIP、安装说明与 SHA-256 清单。

可用 `TTS_VERIFY_LAUNCH=1 scripts/verify_release.sh /path/to/release-assets` 重新检查同一提交生成的整套文件。只对自己信任的构建启用启动自检。签名完整性检查无法代替 Apple 公证。

## macOS 权限说明

TTS 需要以下 macOS 权限：

| 权限 | 用途 |
| --- | --- |
| 辅助功能 | 用于读取当前选中的文字 |
| 屏幕与系统音频录制 | 用于原生录屏、截图到剪贴板、截图 OCR、截图翻译和截图翻译覆盖 |
| 麦克风 | 仅在用户打开录屏麦克风开关后录制默认麦克风 |
| 文件访问 | 用于选择本地图片并进行 OCR |

图片文件 OCR 不需要屏幕录制权限。

如果已经授权但应用仍提示未授权，请完全退出 TTS，然后重新打开 `/Applications/TTS.app`。macOS 会按具体 App 路径记录权限，移动 App 后可能需要重新授权。

## 项目结构

```text
Sources/TTS/App/          应用服务、快捷键、prompt、翻译流程
Sources/TTS/Models/       翻译模式、服务商配置和内部请求类型
Sources/TTS/OCR/          Apple Vision OCR、文本后处理和 layout engine
Sources/TTS/Providers/    各翻译服务商实现
Sources/TTS/Screenshot/   截图、标注、覆盖翻译会话、分批翻译和渲染
Sources/TTS/ScreenRecording/ 原生录屏、目标选择、状态控制和片段合并
Sources/TTS/UI/           设置、悬浮窗和 OCR 面板
Tests/TTSTests/           Swift Package 测试
windows/TTS.py            Windows 客户端入口
windows/tts_win/          系统托盘、截图、录屏、OCR、翻译和用量
windows/native/           Windows 启动器和独立的 WebView2 登录窗口
windows/tests/            Windows 界面与功能回归测试
docs/                     产品路线、差异化、变更记录和截图翻译说明
scripts/                  打包与本地签名脚本
```

## 项目状态

TTS 目前处于持续开发阶段，核心功能已经可用，包括：

- macOS 菜单栏或 Windows 系统托盘常驻
- 整屏、窗口和区域原生录屏
- 截图到剪贴板与基础标注
- 划词翻译
- 输入翻译
- 截图翻译
- 截图 OCR
- 图片 OCR
- 截图翻译覆盖
- 多服务商配置
- 全局默认服务与单一备用服务
- App 打包运行

后续会继续优化截图覆盖翻译效果、OCR 识别后的文本排版、服务商稳定性、UI 细节、App 图标与发布流程。

## 文档

- [Windows 版下载、配置与验证](docs/WINDOWS.md)
- [产品路线图](docs/PRODUCT_ROADMAP.md)
- [差异化说明](docs/DIFFERENTIATION.md)
- [更新记录](docs/CHANGELOG.md)
- [性能与代码评审](docs/PERFORMANCE_REVIEW.md)
- [AI 累计用量](docs/AI_USAGE_HISTORY.md)
- [截图翻译实现说明](docs/SCREENSHOT_TRANSLATION.md)

如果要理解实现层，优先看：

- [TranslationModels.swift](Sources/TTS/Models/TranslationModels.swift)
- [PromptBuilder.swift](Sources/TTS/App/PromptBuilder.swift)
- [TranslationService.swift](Sources/TTS/App/TranslationService.swift)
- [OCRService.swift](Sources/TTS/OCR/OCRService.swift)
- [AppleOCRLayoutEngine.swift](Sources/TTS/OCR/AppleOCRLayoutEngine.swift)
- [ScreenshotAnnotation.swift](Sources/TTS/Screenshot/ScreenshotAnnotation.swift)
- [TextAtom.swift](Sources/TTS/Screenshot/TextAtom.swift)
- [ImageOverlaySession.swift](Sources/TTS/Screenshot/ImageOverlaySession.swift)
- [ImageOverlayTranslationWindow.swift](Sources/TTS/Screenshot/ImageOverlayTranslationWindow.swift)
- [ImageOverlayBatchTranslator.swift](Sources/TTS/Screenshot/ImageOverlayBatchTranslator.swift)
- [ScreenshotTranslationOverlayRenderer.swift](Sources/TTS/Screenshot/ScreenshotTranslationOverlayRenderer.swift)
- [OverlayPipelineDebugWriter.swift](Sources/TTS/Screenshot/OverlayPipelineDebugWriter.swift)
- [SettingsView.swift](Sources/TTS/UI/Settings/SettingsView.swift)

## 贡献

欢迎提交 issue 或 PR。

如果是新的翻译服务商、截图覆盖能力、OCR 优化或 UI 改进，建议先开 issue 说明想法，方便保持项目方向一致。

## 声明

TTS 是一个开源 macOS 翻译与 OCR 工具，主要用于学习、研究和个人效率场景。

请不要将 API Key、访问令牌或其他敏感信息提交到仓库中。使用第三方翻译服务时，请遵守对应服务商的使用条款。
