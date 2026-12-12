TTS 0.3.0  ·  Windows x64 预览版

1. 将整个 ZIP 解压到本机普通文件夹，推荐使用 C:\Apps\TTS 这样的短路径。
2. 双击 TTS.exe。关闭面板后，点击右下角系统托盘中的 TTS 图标可以再次打开。
3. 按 Ctrl+Alt+A，输入 Good morning.，按 Ctrl+Enter 试译。默认 MyMemory 需要联网且有用量限制。
4. 只想在本机识别文字，可以按 Ctrl+Alt+O 框选，或选择“图片文件 OCR”。

Ctrl+Alt+Q    截图、标注并复制
Ctrl+Alt+D    划词翻译
Ctrl+Alt+S    截图翻译
Ctrl+Alt+C    静默 OCR 到剪贴板
Ctrl+Alt+W    本地坐标翻译（先在“设置 → 离线语言包”中安装所需语言）
Ctrl+Shift+Z  录屏与录制控制

本包面向 Windows 10 22H2 / 11 x64。内含 Python 与 OCR 运行库，无需管理员权限或手工安装 Python。
保留所有子目录。请从官方仓库下载，核对发布页的 SHA-256。本预览版未使用 Authenticode 签名。
使用在线翻译会把文字发送给所选服务。火山整图翻译需确认上传完整图片。录屏只保存到本机下载目录。
账号、额度与密钥由用户自行提供。网页登录需要 Edge WebView2 Runtime。Codex 等命令行工具需另行安装和登录。
个人设置、受 Windows 账号保护的密钥、离线语言包与用量记录位于 %LOCALAPPDATA%\TTS。
退出 TTS 后可移除程序目录或解压新版至新目录，个人数据与程序文件分开保存。

完整说明和故障排查
https://github.com/yuzhou4t/translate-the-screenshot/blob/codex/windows-port/docs/WINDOWS.md

第三方组件和许可清单见 THIRD-PARTY.txt、runtime 中的 LICENSE 及各依赖的 dist-info 目录。
