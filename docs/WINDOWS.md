# TTS for Windows

[下载 Windows x64 便携版](https://github.com/yuzhou4t/translate-the-screenshot/releases/download/v0.3.0-windows.1/TTS-0.3.0-Windows-x64.zip) · [发布说明和 SHA-256](https://github.com/yuzhou4t/translate-the-screenshot/releases/tag/v0.3.0-windows.1) · [Windows 源码](https://github.com/yuzhou4t/translate-the-screenshot/tree/codex/windows-port)

## 两步试用

1. 在 Windows 10 22H2 或 Windows 11 x64 上将 ZIP **完整解压**，进入 `TTS` 文件夹，双击 `TTS.exe`。无需管理员权限、Python、Xcode 或全局安装。程序目录可以移动，请保留旁边的 `runtime`、`windows`、`App` 和 `scripts`。
2. 按 `Ctrl+Alt+A`，输入 `The train will arrive at nine tomorrow morning.`，再按 `Ctrl+Enter`。默认 MyMemory 需要联网，免填密钥，单次上限为 500 个 UTF-8 字节。只想本地提取文字时按 `Ctrl+Alt+O`，也可以点“图片文件 OCR”。

![Windows 版主面板](images/windows-home.png)

关闭面板后，程序保留在系统托盘。左键图标回到主面板，右键查看全部工具、设置和退出。图标可能位于隐藏图标菜单内。重复运行会唤起已有实例。

ZIP 约 244 MiB，解压后约 653 MiB，建议至少留出 1 GiB 空间，离线语言包另计。预览包没有 Authenticode 签名。请从本仓库的发布页下载，在 PowerShell 里运行 `Get-FileHash .\TTS-0.3.0-Windows-x64.zip -Algorithm SHA256`，与同一发布页的 `SHA256SUMS.txt` 核对。遇到单位策略阻止运行时，请交由管理员审核。无需更改全局执行策略或关闭安全软件。

### 从 GitHub 克隆后启动

```powershell
git clone --depth 1 --branch v0.3.0-windows.1 https://github.com/yuzhou4t/translate-the-screenshot.git
cd translate-the-screenshot
.\Start-TTS.cmd
```

`Start-TTS.cmd` 会从本仓库的指定版本下载便携 ZIP，按脚本内固定的 SHA-256 验证，解压到 `%LOCALAPPDATA%\TTS\Releases`。再次运行复用本机文件。也可以事先把同名 ZIP 放在脚本旁，首次使用时离线校验。脚本使用 Windows PowerShell 5.1。企业策略禁用脚本时，可以直接下载和解压便携包。

上述命令取回这个发布版本的源码。需要跟进开发进度可将标签换成 `codex/windows-port`。启动脚本运行已发布的程序，修改了本机代码的开发者请使用文末的源码运行方式。

## 快捷键和功能

| 工具 | 默认按键 | 使用方式 |
| --- | --- | --- |
| 截图到剪贴板 | `Ctrl+Alt+Q` | 冻结屏幕后拖动，调整选区，添加矩形、箭头、文字或马赛克。`Ctrl+Z` 撤销，回车确认，`Esc` 取消 |
| 划词翻译 | `Ctrl+Alt+D` | 先选中文字，再按快捷键。在允许的窗口中优先通过 Windows 辅助功能获取选区，必要时临时复制并还原剪贴板 |
| 输入翻译 | `Ctrl+Alt+A` | `Ctrl+Enter` 提交，回车换行。可置顶、切换模式、浏览多个译文版本 |
| 截图翻译 | `Ctrl+Alt+S` | 框选，本地 OCR 后将文字发往选定的翻译服务 |
| 截图 OCR | `Ctrl+Alt+O` | 仅识别，支持查看原始识别、复制、AI 修复和继续翻译 |
| 静默截图 OCR | `Ctrl+Alt+C` | 识别后直接复制，如果期间已复制别的内容则保留新内容 |
| 图片文件 OCR | 面板或右键菜单 | 从文件打开图片，识别过程无需联网 |
| 本地坐标翻译 | `Ctrl+Alt+W` | 本机识别、离线翻译、按位置回填。可放大、对照原图、复制或导出 PNG |
| API 高质量坐标翻译 | 面板或自定义 | 只提交分段文字。失败的区域保留先前结果或原文 |
| 火山图片翻译 Beta | 面板或自定义 | 需单独配置凭据并授权上传整图 |
| 录屏 | `Ctrl+Shift+Z` | 选择显示器、一个窗口或同一显示器内的区域，3 秒倒计时后开始。再次按快捷键可暂停、继续、取消或停止保存 |

“设置 → 快捷键”可修改或清空各按键。Windows 的 `Ctrl+A` 仍用于全选。组合键被其他应用占用时，换一组再保存。“快捷入口”可拖动排序或隐藏工具。隐藏后仍可从右键菜单使用。

## 识别与翻译

Windows 版采用内置 RapidOCR 和 Windows OCR。中英混排默认可离线识别。若 Windows 安装了英文识别功能，自动模式会对纯英文结果做交叉检查。需要日文、韩文、繁体中文等系统识别功能时，请在 Windows 语言设置中安装对应语言的 OCR 功能，再在“设置 → 常规”中选择。图片模糊、文字过小或特殊排版仍可能导致误识别。

“设置 → 翻译服务”可选择 MyMemory、本地离线、OpenAI 兼容接口、Codex 订阅、智谱 GLM、硅基流动、DeepSeek、Gemini、DeepL、Google Cloud、Microsoft / Bing、百度、腾讯云和火山翻译。选择服务后填写地址、密钥、模型或区域，点“保存并设为默认”。“常规”里可以设全局备用服务、翻译方向、快速 / 准确 / 自然模式和外观。

- MyMemory 等公共服务受网络和配额影响。不要向未获授权的服务发送敏感文字。测试连接会实际提交短句，有可能计费，测试不使用备用服务。
- OpenAI 兼容接口使用 Chat Completions。OpenAI、智谱、硅基流动、DeepSeek、Gemini 可以获取服务商模型列表或手动填入账号可用的模型。API 计费与订阅分开。AI 修复只处理原文，需支持提示词的服务。
- 密钥留空保存会沿用之前的值。“清空输入”只清除输入框。“删除已存密钥”需确认。更换域名或端口时需重新填写密钥。请勿在服务地址内填入密钥。
- 在线文字翻译失败时最多再尝试一次备用服务。默认服务为本地离线时不向在线服务回退。常规 OCR、截图和标注都不上传像素。
- 在识别、翻译或等待备用服务时修改相关账号、密钥或服务，TTS 会停止后续请求。已识别的原文和已有译文可以继续查看。核对新服务后可再次提交。已经发出的请求无法撤回。

### 完全离线翻译

打开“设置 → 离线语言包”，按需下载，或从本地导入相同版本的官方 `.argosmodel`。安装前校验 SHA-256。英译中、中译英各需一个包，日译中和韩译中经英文中转。程序内置识别引擎，翻译语言包单独安装。暂无离线包的自定义方向需选择支持该方向的在线服务。

| 方向 | 需要的包 |
| --- | --- |
| 英文 → 中文 | [英译中 1.9](https://argos-net.com/v1/translate-en_zh-1_9.argosmodel) |
| 中文 → 英文 | [中译英 1.9](https://argos-net.com/v1/translate-zh_en-1_9.argosmodel) |
| 日文 → 中文 | [日译英 1.1](https://argos-net.com/v1/translate-ja_en-1_1.argosmodel) 和英译中 |
| 韩文 → 中文 | [韩译英 1.1](https://argos-net.com/v1/translate-ko_en-1_1.argosmodel) 和英译中 |

安装后，按 `Ctrl+Alt+W` 使用本地坐标翻译。文字工具要离线工作，请另将默认服务设为“本地离线翻译”。以下为 Windows 构建中对示例句的实际输出。

![离线输入翻译](images/windows-translation.png)

![本地识别与译文回填](images/windows-overlay.png)

### 火山整图翻译

“设置 → 翻译服务 → 火山翻译”需要自己的 AccessKey ID 和 Secret Access Key。首次上传会明确询问，可从“隐私与数据”撤销。完整截图只发送到火山官方地址。提交前查询账号当月用量，并与本机计数取较大值。自然月第 100 次允许，第 101 次阻止。查不到用量时中止，提交后即使超时也计数，不自动重试或换服务。价格和平台配额以服务商为准。

## 录屏与系统权限

录屏保存为下载目录中的 `TTS录屏-日期-时间.mp4`，30 fps H.264，有声录制采用 AAC。最初开启系统声音和光标，关闭麦克风。没有默认播放设备的远程环境可关闭系统声音。麦克风需在 Windows 隐私设置中允许桌面应用访问。录制结果不自动播放，可以打开视频或定位到文件。

截图录制遵守 Windows 的桌面会话、显示器与应用权限。请保持目标窗口可见，受保护的内容、提权程序、安全桌面和部分远程会话可能拒绝读取。单窗口录制不会在失败时改录整个桌面。选择目标、倒计时、录制、暂停和保存期间会禁止再次框选截图。关闭录制面板不会停止正在进行的录屏，退出程序时会询问是否停止保存。

## 订阅、用量和 Codex

默认关闭订阅监控。在“设置 → 订阅监控”中手动勾选，或点“检测本机工具”后确认列表，拖动排序并保存。默认每 5 分钟刷新，打开主面板时会刷新超过 1 分钟的项目。每家可以单独重试。额度百分比和货币余额分开显示。最近一次成功的额度摘要在本机加密保存，刷新失败时显示上次时间及原因。

| 服务 | 需要的条件 |
| --- | --- |
| Codex | 已安装并登录的官方 Codex CLI。支持 PATH、指定的 `CODEX_CLI_PATH` 或可用的本机桌面运行目录 |
| Grok Build、Antigravity | 已登录且可运行的 `grok`、`agy` 命令行工具 |
| Cursor、Grok Bot | 通过独立的 Edge WebView2 窗口连接，或配置有权访问对应接口的监控凭据。网页入口和个人额度取决于服务商是否开放 |
| DeepSeek | 单独配置监控 Key，或明确启用复用翻译密钥 |
| MiniMax | 按账号选择中国站或国际站并保存 Coding Plan 监控 Key |

Windows 版不读取其他应用的登录数据库，也不会导出浏览器 Cookie。网页连接需要 [Microsoft Edge WebView2 Runtime](https://developer.microsoft.com/microsoft-edge/webview2/)。请在连接窗口核对官方地址，登录后点击“已登录，读取额度”。清除网页登录只影响 TTS 的独立浏览资料。外部服务改变接口或不支持嵌入式登录时，可能需要改用监控凭据或从官方用量页导出 CSV。

Codex 多账号切换适用于使用 `auth.json` 的官方 CLI 文件登录。先登记当前账号，再按需添加自己的其他账号。切换前关闭正在运行的 Codex 和相关任务，TTS 会在线核对目标、备份当前文件并验证切换结果。验证失败时尝试恢复原登录。如发现外部登录刚变化则保留新文件。可勾选成功后从开始菜单重新打开 Codex。不会强制关闭进程或切换独立的 ChatGPT 网页登录。

账号过期时，选中已登记的账号，点“重新登录”。只有浏览器返回的身份与所选账号相符，才会更新加密副本。重新登录不会直接改写当前 CLI 登录。过期的当前文件已留有完全匹配的加密备份时，可以切换到已验证账号。若没有匹配备份，请先在官方 CLI 中恢复登录。

### 累计用量

点击“累计用量 → 导入数据”，可导入本机 CC Switch 只读统计、另一台设备的 TTS 快照或官方 Cursor / Grok Bot CSV。首次导入本机数据前，如曾用独立 Windows 脚本采集，请用“沿用旧版 Windows 设备 ID”选择那台电脑原有的 `device-id.txt`。之后可以导出本机快照给另一台设备。重复导入按来源与日期合并，不覆盖更新的快照。

在“设置 → 订阅监控”中连接 Cursor 网页账号后，还可以点“累计用量 → 导入数据 → 同步已连接的 Cursor / Grok Bot 用量”。该功能通过独立窗口内的官方页面请求 CSV，只保存汇总数据和账号标识哈希。自动读取需要网页上能核对唯一账号，CSV 最大 32 MiB。若服务页面变化，请手动导入 CSV，填写相同的账号邮箱以免重复统计。手动导入上限 128 MiB。

热力图显示最近 53 周。悬停查看当天数据，单击筛选明细，再点一次取消。日期使用上海时间，成本只作参考，缺少价格时保留未计价状态。“设置 → 隐私与数据”可分别开启每月 15 日更新本机 CC Switch 和已连接的 Cursor 用量。TTS 运行时会检查是否漏跑，某一来源失败时保留原统计，也不影响其他来源。两项默认关闭，不安装系统任务。独立采集和跨设备同步参阅[累计用量说明](AI_USAGE_HISTORY.md)。

## 更新、排查与数据位置

- 应用打不开时，确认使用 x64 Windows，ZIP 已完整解压，路径足够短，未单独移动 `TTS.exe`。更新前先从系统托盘退出旧版，再把新版解压到另一个目录。
- 个人配置位于 `%LOCALAPPDATA%\TTS`。密钥和登记的 Codex 登录副本由当前 Windows 用户的 DPAPI 保护。账号标识、设置和统计快照仍属个人数据，不要上传整个目录。安装包不含任何个人账号、翻译密钥或使用记录。
- 截图默认只在内存处理。调试选项会在 `Debug` 目录保存原图和结果图，启动及生成时清理早于 3 天的调试图。用户手动保存的 PNG 和 MP4 不参与清理。
- 如果需要验证安装完整性，在解压后的程序目录运行下方命令。它使用临时配置和合成图片，不登录账号。退出码 0 表示自检通过。

```powershell
(Start-Process .\TTS.exe -ArgumentList '--verify-installation' -Wait -PassThru).ExitCode
```

## 从源码开发与打包

在仓库根目录，使用 Windows x64 CPython 3.11 和 PowerShell。源码运行与发行包共用本机配置。调试前退出已经运行的 TTS。

```powershell
py -3.11 -m venv build\env
.\build\env\Scripts\python.exe -m pip install --only-binary=:all: -r windows\requirements.txt -c windows\constraints-win.txt
.\windows\build_dashboard.ps1
.\build\env\Scripts\python.exe -I -B -X utf8 windows\TTS.py
```

账号连接组件用系统 .NET Framework 编译器构建，下载的 WebView2 SDK 先校验再解压。如果只开发 OCR 和翻译，可以暂时跳过该脚本。打包还需要 Visual Studio 2022 的 x64 C++ 可再发行库文件。仅模拟网页导出测试需要 Node.js 20 或更新版本。

```powershell
$env:PYTHONUTF8 = '1'
$env:PYTHONPATH = 'windows;scripts'
.\build\env\Scripts\python.exe -m unittest discover -s scripts -v
.\build\env\Scripts\python.exe -m unittest discover -s windows\tests -v
.\build\env\Scripts\python.exe windows\package.py
.\build\env\Scripts\python.exe windows\verify_package.py
.\build\env\Scripts\python.exe windows\verify_bootstrap.py
```

运行 `node --test windows/tests/test_dashboard.cjs` 可单独检查网页导出脚本。运行 `.\build\env\Scripts\python.exe windows\verify_bootstrap.py --published` 可以在临时目录验证从 GitHub 匿名下载、校验和启动指定发行版。

生成的 ZIP 和校验值在 `build\windows-release`。完整的 [Windows 自动验证流程](../.github/workflows/windows.yml) 会下载并校验真实英译中语言包，PR 和手动验证还会测试中译英、日译中和韩译中。构建机会在隔离桌面执行剪贴板与录屏测试，在含中文及空格的新目录中验证打包后的启动器。自有电脑运行测试时，真实桌面和剪贴板测试默认跳过。

## 验证范围

[预览包对应的 Windows 构建](https://github.com/yuzhou4t/translate-the-screenshot/actions/runs/49018415855)通过 90 项客户端测试、28 项共享脚本测试和 3 项模拟网页导出测试。还从 ZIP 解压到含中文和空格的目录，移除开发环境路径，检查了普通双击启动、托盘驻留、再次打开、退出、15 个界面状态和损坏 ZIP 拦截。

参照此前的 [PR #1](https://github.com/yuzhou4t/translate-the-screenshot/pull/1) 和 [PR #2](https://github.com/yuzhou4t/translate-the-screenshot/pull/2)，本版针对以下情况做了回归。

| 场景 | 预期和检查方式 |
| --- | --- |
| 权限与密钥 | 实测 Windows DPAPI 保存、读取及删除。空白保存保留原值，地址切换要求重新填写凭据，写入失败回滚 |
| 操作中断 | 模拟延迟响应、编辑、关闭与切换服务。过期结果不替换新译文，也不继续调用已变更的备用地址 |
| 剪贴板 | 在隔离的 Windows 桌面实测框选、划词复制回退、富文本还原和新复制内容保护 |
| OCR 与覆盖 | 使用实际英文图片、英译中语言包和 PNG 导出，检查识别原文、译文和输出尺寸 |
| 录屏 | 在 Windows 实测区域录制、暂停、继续、解码和按窗口句柄取图。另以合成音轨检查 MP4 的 AAC 编码 |
| 云端图片 | 用模拟响应检查授权、当月第 100 次和第 101 次、失败计数、用量未知时阻止提交 |
| 账号与用量 | 模拟账号过期、身份不符、并发登录、切换回滚、Cursor 百分比优先、异常 CSV 和旧快照保护 |
| 跨平台数据 | 验证上海日期、热力图和筛选、重复导入、未计价成本、速度和旧版 Windows 采集 ID |

本版本使用 GitHub 托管的 Windows Server 2022 x64 环境作 Windows 端回归，未覆盖每种 Windows 10/11 设备。真实付费 API、订阅权限、网页登录、账号切换、麦克风、系统音频设备和多显示器组合没有全面实机联调。翻译效果取决于输入、识别引擎、模型及网络服务。
