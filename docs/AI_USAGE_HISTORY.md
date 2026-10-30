# AI 累计用量

实时订阅额度保持原样。菜单栏顶部的图表按钮打开独立的历史统计窗口，支持按工具、模型、来源及月份查看。鼠标悬停热力图日期时立即显示当天的 Tokens、请求数、参考成本、输入输出、缓存和主要工具；点选日期可查看下方明细。

## 数据来源与口径

- Mac / Windows：只读 CC Switch 的 `proxy_request_logs` 和 `usage_daily_rollups`，先统一缓存输入口径，再合并明细与归档。沿用 CC Switch v4.0.21 的代理与会话去重规则。只导出每日、工具、模型、请求数、Tokens、成本及合格速度样本的输出与耗时合计，不导出会话正文、账号密钥或供应商配置。
- Cursor / Grok Bot：通过已登录的 ego 浏览器请求官方历史 CSV，再转换为同样的每日统计。按当前账号标识的哈希归档，一个账号只导入一份。模型标识以 `grok-bot-` 开头的记录归为 Grok Bot，其他记录归为 Cursor。
- Cursor 账号用量可能包含云端和其他电脑；两台电脑的 CC Switch 是各自已有的本机记录。跨设备复制过的会话可能重叠，不能把聚合值称为全平台账单精确总量。
- Tokens 使用原始计数，包含缓存读取和写入，不按字符估算。Cursor 未上报 Tokens 的记录会单独标明，不计入总量。
- CC Switch 成本沿用模型价格估算，未配置价格时可能低估。Cursor 的数值金额按官方字段计入；`Free` 为 0，`Included` 是套餐内调用且未提供美元金额，保持“未计价”。总成本展示已知部分，不能当作订阅实际付款。
- K / M / B 分别表示千 / 百万 / 十亿。热力图与日期筛选使用上海时区。
- 速度列单位为 `tok/s`，按已导入的计时明细计算“输出 Tokens 合计 ÷ 对应耗时合计”，不平均每条记录的速度，也不把输入或缓存算成输出。优先显示实测生成速度：路由请求输出至少 100 Tokens，生成时间（总耗时减首字等待）至少 0.1 秒。没有实测时使用会话日志的估算耗时（输出至少 200 Tokens、耗时至少 1 秒，包含等待），以 `≈` 标识；两类样本不混算。悬停数值可查看样本数及日期范围。归档汇总没有逐条计时，不据此恢复速度；Cursor CSV 没有耗时，不推算速度。
- “工具”按 Codex、Grok Build 等入口分组；现有快照没有具体任务或子 Agent 的身份，不能据此细分某个 Agent 实例。

## 导入与保存

窗口右上角“立即同步”执行已配置的同步任务；旁边的菜单提供“导入 Mac CC Switch”“导入统计文件”和“刷新已导入数据”。导入文件接受版本 1 的 JSON 统计快照。

统计存放在用户自己的 `~/Library/Application Support/TTS/UsageHistory/`。每个来源使用稳定 ID 和单个快照文件；重复导入替换已覆盖的每日统计，保留上游不再保留的更早日期。源数据读取失败时保留旧快照，并显示同步失败状态。此功能不备份原始会话，因此无法恢复最初导入前已被删除的数据。

TTS 仅读取 CC Switch 已有的统计，依赖 CC Switch 完成自身的会话扫描，不会修改其数据库或触发原始对话的整机扫描。

## 可选系统定时任务

自动化安装是单独的本机配置，不随普通 TTS 安装自动启用，也不依赖 Codex 聊天保持运行。

Windows 把 `scripts/usage_history.py`、`scripts/install_usage_history_windows.ps1` 和 `App/Resources/cc-switch-usage.sql` 放在同一专用目录，再运行安装脚本。需要已有 Python 3。安装器先试运行只读导出，成功后注册 `TTS-UsageHistory-Export`：上海时间每月 15 日 09:00 导出；用户登录后检查是否漏跑。同一周期已完成就跳过。任务使用当前用户、最低权限，不保存密码。

Mac 使用已有 Python 3 和 ego-browser，运行 `scripts/install_usage_history_mac.py --help` 查看所需的 Windows SSH、Python、导出目录和设备 ID 参数。安装器将采集脚本和私有配置放在 `~/Library/Application Support/TTS/UsageSync/`，注册 `com.yuzhou4tc.tts.usage-history`。Mac 每天 09:10 和用户登录时检查周期，每月 15 日及之后尚未成功导入时采集；正常周期内不会反复请求接口。失败来源至多每天重试一次，可在 TTS 中手动立即同步。

Mac 同步顺序是读取本机 CC Switch、经 SSH 请求 Windows 导出并取回统计 JSON、通过 ego 当前登录账号请求 Cursor CSV。Windows 离线、SSH 失败、浏览器登录过期或接口改变时，该来源保留旧数据，其他来源仍可更新。Cursor 内部网页导出接口没有公开 API 的稳定性保证。

任务可分别在 macOS LaunchAgent 和 Windows 任务计划程序中停用。应用内的计划说明来自最近一次任务状态，手动停用系统任务后需以系统调度器状态为准。

## 验证

`python3 -m unittest discover -s scripts -p test_usage_history.py -v` 覆盖缓存口径、代理去重、WAL、归档转换、重复导入、历史保留、月度周期、缺失 Tokens 和成本口径。

`scripts/run_regression_checks.sh` 包含快照校验、重复覆盖、旧快照保护以及其他 TTS 回归检查。设置 `TTS_USAGE_HISTORY_RENDER_PATH` 可用本机已导入的实际统计渲染界面检查图。
