# TTS 安装与首次使用

## Windows

[下载 Windows x64 便携 ZIP](https://github.com/yuzhou4t/translate-the-screenshot/releases/download/v0.3.0-windows.1/TTS-0.3.0-Windows-x64.zip)，将整个文件夹解压到本机，再双击 `TTS.exe`。按 `Ctrl+Alt+A` 试译，或按 `Ctrl+Alt+O` 只在本机识别。适用系统、校验、账号与离线包配置见 [Windows 专页](WINDOWS.md)。

## macOS 下载

[下载 0.3.0 预览版 DMG](https://github.com/yuzhou4t/translate-the-screenshot/releases/download/v0.3.0-rc.2/TTS-0.3.0-macOS-universal.dmg) · [备用 ZIP](https://github.com/yuzhou4t/translate-the-screenshot/releases/download/v0.3.0-rc.2/TTS-0.3.0-macOS-universal.zip) · [发布说明与校验文件](https://github.com/yuzhou4t/translate-the-screenshot/releases/tag/v0.3.0-rc.2)

任选一个安装包即可。`Source code` 是项目源代码。希望继续使用上一版时，可前往[稳定版发布页](https://github.com/yuzhou4t/translate-the-screenshot/releases/latest)。

- 要求 macOS 15 或更新版本。
- 通用包包含 Apple 芯片（arm64）和 Intel（x86_64）程序，无需安装 Swift、Xcode 或自行编译。
- macOS 14 及更早版本和 Linux 暂不支持。以下步骤适用于 Mac。

如需核对下载完整性，可在“终端”输入 `shasum -a 256 `，留一个空格后将安装包拖进终端，回车。与同一发布页 `SHA256SUMS.txt` 中该文件名对应的值核对。校验值不符请停止安装。

## 安装和打开

1. 如果已有旧版，请先停止并保存录屏，再从菜单栏退出 TTS。打开 DMG，将 `TTS.app` 拖入 `Applications`。如果下载的是 ZIP，解压后把 `TTS.app` 移入“应用程序”。
2. 从“应用程序”打开 TTS。它常驻屏幕右上角菜单栏，没有独立的主窗口。
3. 当前发布包使用 ad hoc 签名，**未使用 Apple Developer ID 签名，也未经过 Apple 公证**。第一次打开可能被 macOS 阻止。确认来源是本仓库后，在“系统设置 → 隐私与安全性”中找到对应提示，选择“仍要打开”，再按系统提示确认。具体步骤见 [Apple 官方说明](https://support.apple.com/en-us/102445)。
4. 点击菜单栏 TTS 图标，在弹窗中选择“设置”，配置需要的功能。

无需关闭系统的全局安全检查。受单位管理的 Mac 可能不允许打开未公证软件，应遵从设备管理规则。

## 用一分钟确认安装成功

- 按 `Option + A`，输入 `The train will arrive at nine tomorrow morning.`，选择“自动检测 -> 中文”，按 `Command + Enter`。首次默认使用 MyMemory 公共服务，无需注册。联网翻译会发送输入文字，建议只用非敏感示例试用。
- 要在本机试用，打开菜单栏 TTS，选择图片文件 OCR，打开一张有文字的图片。这个入口无需录屏权限、联网翻译或 API Key。
- 需要截图时按 `Ctrl + A`，授权后框选，点“复制”或按回车，再到可粘贴图片的应用中检查结果。若系统要求重新打开 TTS，请先退出再启动。

## 权限

- **屏幕与系统音频录制**：截图、截图 OCR、截图翻译和录屏需要。
- **辅助功能**：用于划词翻译读取选中文字，必要时模拟复制。
- **麦克风**：仅在主动开启录屏麦克风时需要。
- 图片文件 OCR 不需要屏幕录制权限。

按功能需要在“系统设置 → 隐私与安全性”授权。如果已授权仍有提示，完全退出并重新打开 `/Applications/TTS.app`。更新后如权限失效，可重新授权；不要同时运行多个位置的 TTS。

## 翻译与 AI 功能

安装包包含当前版本的截图、标注、OCR、翻译、录屏、AI 用量查看和 Codex 账号切换界面。第三方账号、订阅、额度和密钥不随软件提供：

- 截图标注、OCR 和录屏在本机完成；录屏保存到“下载”文件夹。
- `Option + W` 使用 Apple 本地坐标翻译，首次使用某个语言组合时可能需要下载系统语言包。
- MyMemory 每次最多接收 500 个 UTF-8 字节。长文请分段，或使用支持长文本的服务。可用性和翻译质量受公共服务影响。可在“设置 → 翻译服务”选择自己的服务商和模型。
- API 翻译需要使用者填写自己的 Key、Endpoint 和模型。密钥保存在本机钥匙串，清空输入框再保存会保留已有密钥。删除时请使用专用删除按钮并确认。
- Codex 订阅翻译需要本机可用的 Codex CLI 或带有 CLI 的桌面客户端，并已通过自己的 ChatGPT 账号登录；可用模型和额度取决于账号及服务端。
- TTS 会检测本机已有的 AI 工具，按设置定期刷新已显示服务的额度。用量查询需要对应服务的登录状态或监控 Key，可在设置中调整。历史统计需要自行导入，跨设备定时任务不会随应用自动安装。
- 查看 Cursor 额度前，请先登录本机 Cursor。点菜单栏 TTS 图标，进入 Cursor 详情页后点右上角刷新。若提示需要钥匙串授权，点“连接 Cursor”，核实系统弹窗中的应用和请求后自行选择。只允许一次时，重启后可能需要重新连接。后台刷新不会主动弹出授权请求。
- 遇到“数据陈旧”时，请以数据源旁的上次成功时间为准。若提示数据库忙，请等 Cursor 完成更新再刷新。若登录已失效，请在 Cursor 中重新登录。
- Codex 账号切换依赖本机已登记的账号；主动切换时会更新本机 Codex 登录并重启 Codex 桌面客户端，请先处理正在运行的任务。
- 火山图片翻译 Beta 需要自己的火山 AccessKey，并在首次使用时同意上传整张截图。

软件不附带开发者的 API Key、登录状态或个人数据。联网翻译会将所选文字发给对应服务；火山整图翻译会上传整张截图。

## 常用入口

- `Ctrl + A`：截图、标注、复制。
- `Option + D`：划词翻译。
- `Option + A`：输入翻译。
- `Option + S`：截图 OCR 后显示文字译文。
- `Option + W`：Apple 本地坐标翻译。
- `Ctrl + Shift + Z`：原生录屏。

快捷键可在设置中修改。更多功能与说明见 [项目首页](https://github.com/yuzhou4t/translate-the-screenshot)。
