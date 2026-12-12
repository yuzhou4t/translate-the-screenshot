# AI 累计用量

Windows 托盘版可直接打开“累计用量”，导入本机 CC Switch、Mac / Windows 快照或 Cursor 官方 CSV，也可通过 TTS 内已连接的 Cursor 网页账号同步。两端共用统计格式和账号哈希。首次导入前若已有独立采集任务，请先沿用原设备 ID。操作、自动归档和数据位置见 [Windows 使用说明](WINDOWS.md)。以下菜单栏和系统任务说明对应 Mac 版及独立采集脚本。

实时订阅额度保持原样。菜单栏顶部的图表按钮打开独立的历史统计窗口，支持按工具、模型、来源及月份查看。鼠标悬停热力图日期时立即显示当天的 Tokens、请求数、参考成本、输入输出、缓存和主要工具；点选日期可查看下方明细。

窗口首次打开时在后台读取文件。返回窗口时检查文件变化，只重新解析有变化的来源。关闭后释放该窗口的历史数据。热力图展示最近 53 周，点击日期只筛选下方明细，再点一次取消。

![使用合成数据展示热力图单日明细](images/usage-history.png)

## 数据来源与口径

- Mac / Windows：只读 CC Switch 的 `proxy_request_logs` 和 `usage_daily_rollups`，先统一缓存输入口径，再合并明细与归档。沿用 CC Switch v4.0.21 的代理与会话去重规则。只导出每日、工具、模型、请求数、Tokens、成本及合格速度样本的输出与耗时合计，不导出会话正文、账号密钥或供应商配置。
- Cursor / Grok Bot：通过已登录的 ego 浏览器请求官方历史 CSV，再转换为同样的每日统计。按当前账号标识的哈希归档，一个账号只导入一份。模型标识以 `grok-bot-` 开头的记录归为 Grok Bot，其他记录归为 Cursor。
- Cursor 账号用量可能包含云端和其他电脑；两台电脑的 CC Switch 是各自已有的本机记录。跨设备复制过的会话可能重叠，不能把聚合值称为全平台账单精确总量。
- Tokens 使用原始计数，包含缓存读取和写入，不按字符估算。Cursor 未上报 Tokens 的记录会单独标明，不计入总量。
- CC Switch 成本沿用模型价格估算，未配置价格时可能低估。Cursor 的数值金额按官方字段计入；`Free` 为 0，`Included` 是套餐内调用且未提供美元金额，保持“未计价”。总成本展示已知部分，不能当作订阅实际付款。
- K / M / B 分别表示千 / 百万 / 十亿。热力图和日期筛选使用上海时区，忽略晚于当前上海日期的记录。带时间戳的 CC Switch 明细统一换算到上海日期，已归档且仅保留日期的汇总沿用原日期。
- 速度列单位为 `tok/s`，统一显示“输出 Tokens 合计 ÷ 对应总耗时合计（含等待）”，以 `≈` 标识，不平均每条记录的速度，不把输入或缓存算成输出。仅计输出至少 200 Tokens、总耗时至少 1 秒的明细。Antigravity 使用含思考的输出与原生首字等待加流式时长；代理日志使用含等待的总时长，Codex 等会话使用日志估算的总耗时。去重后同一次请求只计一次，计时精度因来源而异。纯文本流式或扣除首字等待的生成速度仅在悬停说明中补充，缺少总耗时则显示 `—`，不以其他口径替代。悬停还可查看计时来源、样本数及日期范围。Cursor CSV 没有耗时，不推算速度。
- “工具”按 Codex、Grok Build 等入口分组；现有快照没有具体任务或子 Agent 的身份，不能据此细分某个 Agent 实例。

### Antigravity 原生速度

Antigravity 的 CC Switch 明细可能没有耗时。导入组件会只读 `~/.gemini/antigravity/conversations/*.db` 与 `~/.gemini/antigravity-cli/conversations/*.db`，把已被 CC Switch 计入的同一次调用与原生生成记录配对，补充速度，不增加或重算用量和成本，也不修改原生库或 CC Switch 数据库。

原生 `ChatModelMetadata` 的 `streaming_duration`（字段 12）是输出流式时长，字段 11 保存首字前耗时。主列与 Codex 使用相同公式：含思考的输出（usage 字段 3）除以首字前耗时加流式时长，以 `≈` 标识。文本输出（usage 字段 10）除以流式时长的结果仅在悬停说明中补充；两种口径分别计算，不再用纯文本速度替代主列。

只采用完成步骤、匹配生成自身步骤身份、合法时长及已有用量覆盖的记录；重复数据库只计一次，重试不会借用其他步骤的计时。每次原生读取限定 256 个数据库、5 万条响应、512 MiB 元数据与 20 秒。解析只保留计数和计时字段，不输出或保存对话正文。读取失败会显示提示并保留已有原生速度样本。原生库仍保留时，可为 CC Switch 已归档的日汇总补回计时样本。

## 导入与保存

没有配置定时任务时，窗口右上角的“刷新”会重新读取已导入的统计。配置任务后，这个按钮变为“立即同步”。旁边的菜单提供“导入 Mac CC Switch”“导入统计文件”和“刷新已导入数据”。

导入支持版本 1 的 JSON 统计快照。单文件上限为 32 MiB 和 15 万条记录，应用最多读取 32 个统计文件。导入前会检查来源、生成时间、日期、计数和计时字段。较旧或损坏的文件不会覆盖现有快照。手动导入与同步任务同时运行时会提示稍后重试。

统计存放在用户自己的 `~/Library/Application Support/TTS/UsageHistory/`。每个来源使用稳定 ID 和单个快照文件；重复导入替换已覆盖的每日统计，保留上游不再保留的更早日期。源数据读取失败时保留旧快照，并显示同步失败状态。此功能不备份原始会话，因此无法恢复最初导入前已被删除的数据。

TTS 仅读取 CC Switch 已有的统计，依赖 CC Switch 完成自身的会话扫描，不会修改其数据库或触发原始对话的整机扫描。

## 可选系统定时任务

自动化安装是单独的本机配置，不随普通 TTS 安装自动启用，也不依赖 Codex 聊天保持运行。

Windows 把 `scripts/usage_history.py`、`scripts/antigravity_speed.py`、`scripts/install_usage_history_windows.ps1` 和 `App/Resources/cc-switch-usage.sql` 放在同一专用目录，再运行安装脚本。需要已有 Python 3。安装器先试运行只读导出，成功后注册 `TTS-UsageHistory-Export`：上海时间每月 15 日 09:00 导出；用户登录后检查是否漏跑。同一周期已完成就跳过。任务使用当前用户、最低权限，不保存密码。

Mac 使用已有 Python 3 和 ego-browser，运行 `scripts/install_usage_history_mac.py --help` 查看所需的 Windows SSH、Python、导出目录和设备 ID 参数。安装器将采集脚本和私有配置放在 `~/Library/Application Support/TTS/UsageSync/`，注册 `com.yuzhou4tc.tts.usage-history`。Mac 每天 09:10 和用户登录时检查周期，每月 15 日及之后尚未成功导入时采集；正常周期内不会反复请求接口。失败来源至多每天重试一次，可在 TTS 中手动立即同步。

Mac 同步顺序是读取本机 CC Switch、经 SSH 请求 Windows 导出并取回统计 JSON、通过 ego 当前登录账号请求 Cursor CSV。Windows 离线、SSH 失败、浏览器登录过期或接口改变时，该来源保留旧数据，其他来源仍可更新。Cursor 内部网页导出接口没有公开 API 的稳定性保证。

任务可分别在 macOS LaunchAgent 和 Windows 任务计划程序中停用。应用内的计划说明来自最近一次任务状态，手动停用系统任务后需以系统调度器状态为准。

## 验证

`python3 -m unittest discover -s scripts -p test_usage_history.py -v` 覆盖缓存口径、代理去重、WAL、归档转换、重复导入、历史保留、月度周期、缺失 Tokens 和成本口径。

`python3 -m unittest discover -s scripts -p test_antigravity_speed.py -v` 覆盖原生文本与思考口径、首字等待、零号生成、重复库、步骤配对、未入账调用排除、异常时长、读取预算和失败保留。

`scripts/run_regression_checks.sh` 包含快照校验、重复覆盖、旧快照保护以及其他 TTS 回归检查。设置 `TTS_HISTORY_RENDER_DIR` 为已有输出目录可用合成数据渲染浅色、深色与空状态。
