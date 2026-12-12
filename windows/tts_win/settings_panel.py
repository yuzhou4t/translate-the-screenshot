"""Windows settings. All fields are drafts until the corresponding Save action."""

from contextlib import contextmanager

from PySide6.QtCore import Qt
from PySide6.QtGui import QKeySequence
from PySide6.QtWidgets import (
    QAbstractItemView,
    QCheckBox,
    QComboBox,
    QFileDialog,
    QFormLayout,
    QGridLayout,
    QHBoxLayout,
    QKeySequenceEdit,
    QLineEdit,
    QListWidget,
    QListWidgetItem,
    QSpinBox,
    QStackedWidget,
    QWidget,
)

from . import cli, offline
from .config import ACTIONS, DIRECTIONS, MODES, QUOTAS, SERVICES, Profile, UserError, defaults, error_text
from .desktop import verify_keys
from .quota import dashboard
from .translation import catalog
from .ui import Window, button, column, combo, label, question, row, scroll

OCR = {
    "auto": "自动 · 中英内置，日韩跟随翻译方向",
    "rapid": "内置识别 · 简体中文和英文",
    "system": "Windows · 系统语言",
    "en": "Windows · 英文",
    "zh-Hans": "Windows · 简体中文",
    "zh-Hant": "Windows · 繁体中文",
    "ja": "Windows · 日文",
    "ko": "Windows · 韩文",
}
PAGES = ("常规", "翻译服务", "快捷键", "快捷入口", "订阅监控", "Codex 账号", "离线语言包", "隐私与数据")
MONITOR_KEYS = ("deepseek", "minimax", "cursor", "grokBot")


def spin(minimum, maximum, value, unit):
    field = QSpinBox()
    field.setRange(minimum, maximum)
    field.setValue(value)
    field.setSuffix("  " + unit)
    return field


def card(page, heading=""):
    widget = QWidget()
    widget.setObjectName("card")
    body = column(widget, 16, 10)
    if heading:
        body.addWidget(label(heading, "heading"))
    page.addWidget(widget)
    return body


def form(body):
    layout = QFormLayout()
    layout.setFieldGrowthPolicy(QFormLayout.FieldGrowthPolicy.AllNonFixedFieldsGrow)
    layout.setHorizontalSpacing(18)
    layout.setVerticalSpacing(10)
    layout.setLabelAlignment(Qt.AlignLeft | Qt.AlignVCenter)
    body.addLayout(layout)
    return layout


def ordered(labels, order, enabled, height):
    items = QListWidget()
    items.setDragDropMode(QAbstractItemView.DragDropMode.InternalMove)
    items.setDefaultDropAction(Qt.DropAction.MoveAction)
    items.setMinimumHeight(height)
    for name in order:
        item = QListWidgetItem(labels[name])
        item.setData(Qt.ItemDataRole.UserRole, name)
        item.setFlags(item.flags() | Qt.ItemFlag.ItemIsUserCheckable)
        item.setCheckState(Qt.Checked if name in enabled else Qt.Unchecked)
        items.addItem(item)
    return items


def choices(items):
    order, enabled = [], []
    for i in range(items.count()):
        item = items.item(i)
        key = item.data(Qt.ItemDataRole.UserRole)
        order.append(key)
        if item.checkState() == Qt.Checked:
            enabled.append(key)
    return order, enabled


def key_field():
    edit = QLineEdit()
    edit.setMaxLength(16384)
    edit.setEchoMode(QLineEdit.EchoMode.Password)
    return edit


class ShortcutEditor(QKeySequenceEdit):
    """Relinquish TTS's own registrations while a user records a replacement."""

    def __init__(self, ctx, initial):
        super().__init__(QKeySequence.fromString(initial))
        self.ctx = ctx
        self.suspended = False
        self.setMaximumSequenceLength(1)
        self.setClearButtonEnabled(True)
        edit = self.findChild(QLineEdit)
        if edit:
            edit.setPlaceholderText("按下组合键")

    def focusInEvent(self, event):
        self.suspended = bool(self.ctx.keys.registered)
        if self.suspended:
            self.ctx.keys.clear()
        super().focusInEvent(event)

    def focusOutEvent(self, event):
        super().focusOutEvent(event)
        if self.suspended and not self.ctx.quitting:
            self.ctx.key_status(self.ctx.keys.bind(self.ctx.settings["keys"]))
        self.suspended = False


class SettingsPanel(Window):
    def __init__(self, ctx):
        super().__init__(ctx, "设置", 866, 680)
        self.s = ctx.settings
        self.vault = ctx.vault
        self.drafts = {}
        self.installing = set()
        self.dirty_keys = {}
        self.status = label("各页单独保存。关闭窗口将放弃未保存的输入。", "muted", True)
        self.status.setMinimumHeight(20)
        root = column(self, 18, 12)
        root.addLayout(row(label("设置", "title"), None, button("累计用量", ctx.history_window, "link")))
        self.nav = QListWidget()
        self.nav.setFixedWidth(152)
        self.nav.addItems(PAGES)
        self.stack = QStackedWidget()
        panes = QHBoxLayout()
        panes.setSpacing(14)
        panes.addWidget(self.nav)
        panes.addWidget(self.stack, 1)
        root.addLayout(panes, 1)
        root.addWidget(self.status)
        for build in (
            self.general,
            self.providers,
            self.shortcuts,
            self.quick_actions,
            self.monitors,
            self.accounts,
            self.packs,
            self.privacy,
        ):
            view = QWidget()
            layout = column(view, 1, 12)
            build(layout)
            layout.addStretch()
            self.stack.addWidget(scroll(view))
        self.nav.currentRowChanged.connect(self.stack.setCurrentIndex)
        self.nav.setCurrentRow(0)
        ctx.quota.changed.connect(self.quota_update)

    def page(self, title):
        self.nav.setCurrentRow(PAGES.index(title))

    @contextmanager
    def operation(self):
        try:
            yield
        except Exception as exc:
            self.notify(error_text(exc))

    def save(self, message="设置已保存。", **changes):
        self.ctx.changing_provider(
            change_default=any(k in changes and self.s[k] != changes[k] for k in ("primary", "backup")),
            revoke_upload=changes.get("upload") is False,
        )
        self.s.update(**changes)
        self.ctx.settings_changed()
        self.notify(message)

    def general(self, page):
        info = card(page, "翻译与识别")
        fields = form(info)
        names = {k: v.name for k, v in SERVICES.items()}
        self.primary = combo(names, self.s["primary"])
        self.backup = combo({"": "不使用备用服务", **names}, self.s["backup"])
        self.direction = combo({k: k for k in DIRECTIONS}, self.s["direction"])
        self.target = QLineEdit(self.s["target"])
        self.target.setPlaceholderText("例如 fr、de、繁体中文")
        self.mode = combo(MODES, self.s["mode"])
        self.ocr = combo(OCR, self.s["ocr"])
        self.theme = combo({"system": "跟随系统", "light": "浅色", "dark": "深色"}, self.s["theme"])
        for title, item in (
            ("默认服务", self.primary),
            ("备用服务", self.backup),
            ("翻译方向", self.direction),
            ("目标语言", self.target),
            ("翻译模式", self.mode),
            ("文字识别", self.ocr),
            ("外观", self.theme),
        ):
            fields.addRow(title, item)

        def show_target():
            fields.setRowVisible(self.target, not DIRECTIONS[self.direction.currentData()][1])

        self.direction.currentIndexChanged.connect(show_target)
        show_target()
        info.addWidget(
            label("在线翻译失败后最多尝试一次备用服务。选择本地离线翻译时，文字始终留在本机。", "muted", True)
        )
        info.addLayout(
            row(
                button("配置翻译服务", lambda: self.page("翻译服务"), "link"),
                None,
                button("保存常规设置", self.save_general, "primary"),
            )
        )
        hint = card(page, "第一次使用")
        hint.addWidget(
            label(
                "默认 MyMemory 免密钥，每次最多 500 个 UTF-8 字节。只想提取文字，可直接用截图 OCR 或图片文件 OCR。Windows OCR 需要对应的系统语言包。",
                "muted",
                True,
            )
        )

    def save_general(self):
        with self.operation():
            if self.primary.currentData() == self.backup.currentData():
                raise UserError("默认和备用服务请分别选择。")
            target = self.target.text().strip()
            if not DIRECTIONS[self.direction.currentData()][1] and not (0 < len(target) <= 60):
                raise UserError("请输入有效的目标语言。")
            self.save(
                primary=self.primary.currentData(),
                backup=self.backup.currentData(),
                direction=self.direction.currentData(),
                target=target or self.s["target"],
                mode=self.mode.currentData(),
                ocr=self.ocr.currentData(),
                theme=self.theme.currentData(),
            )

    def providers(self, page):
        area = card(page, "翻译服务")
        self.service = combo({k: v.name for k, v in SERVICES.items()}, self.s["primary"])
        area.addWidget(self.service)
        self.service_hint = label("", "muted", True)
        area.addWidget(self.service_hint)
        self.fields = f = form(area)
        self.address, self.identifier, self.region = (QLineEdit() for _ in range(3))
        self.timeout = spin(3, 180, 30, "秒")
        self.model = QComboBox()
        self.model.setEditable(True)
        self.model.setInsertPolicy(QComboBox.NoInsert)
        self.model.setSizeAdjustPolicy(QComboBox.AdjustToMinimumContentsLengthWithIcon)
        self.model.setMinimumContentsLength(18)
        self.secret = key_field()
        for title, item in (
            ("服务地址", self.address),
            ("模型", self.model),
            ("服务商 ID", self.identifier),
            ("区域", self.region),
            ("API Key", self.secret),
            ("超时", self.timeout),
        ):
            f.addRow(title, item)
        self.models_button = button("获取模型", lambda: self.try_service(True))
        self.reset_button = button("恢复推荐地址和模型", self.restore_endpoint, "link")
        self.clear_button = button("清空输入", self.secret.clear, "link")
        self.remove_button = button("删除已存密钥", self.delete_secret, "danger")
        area.addLayout(
            row(self.reset_button, self.models_button, None, self.clear_button, self.remove_button)
        )
        area.addWidget(
            label(
                "密钥只在此 Windows 账号下解密。留空保存将保留原密钥。测试连接只向当前服务发送一次短句，可能产生用量。",
                "muted",
                True,
            )
        )
        area.addLayout(
            row(
                button("测试连接", lambda: self.try_service(False)),
                None,
                button("保存配置", self.save_service),
                button("保存并设为默认", lambda: self.save_service(True), "primary"),
            )
        )
        self.service_name = ""
        self.service.currentIndexChanged.connect(self.load_service)
        self.load_service()

    def current_profile(self):
        return Profile(
            self.address.text().strip().rstrip("/"),
            self.model.currentText().strip(),
            self.identifier.text().strip(),
            self.region.text().strip(),
            self.timeout.value(),
        )

    def load_service(self):
        self.ctx.jobs.cancel(self, "test")
        if self.service_name:
            self.drafts[self.service_name] = (self.current_profile(), self.secret.text())
        self.service_name = name = self.service.currentData()
        svc = SERVICES[name]
        p, key = self.drafts.pop(name, (self.s.profile(name), ""))
        self.address.setText(p.endpoint)
        self.identifier.setText(p.identifier)
        self.region.setText(p.region)
        self.timeout.setValue(p.timeout)
        self.model.clear()
        self.model.addItems(svc.models)
        self.model.setCurrentText(p.model)
        self.secret.setText(key)
        self.fields.labelForField(self.secret).setText(svc.secret)
        self.fields.labelForField(self.identifier).setText(svc.identifier)
        for widget, visible in (
            (self.address, svc.endpoint and name != "mymemory"),
            (self.model, svc.models),
            (self.identifier, svc.identifier),
            (self.region, svc.region or name == "bing"),
            (self.secret, svc.secret),
            (self.timeout, name != "local"),
        ):
            self.fields.setRowVisible(widget, bool(visible))
        self.reset_button.setVisible(bool(svc.secret))
        self.clear_button.setVisible(bool(svc.secret))
        self.remove_button.setVisible(bool(svc.secret))
        self.models_button.setVisible(svc.ai and name != "codex")
        self.service_hint.setText(
            {
                "local": "在“离线语言包”安装所需语言。日文和韩文到中文还需要英译中语言包。",
                "mymemory": "公共翻译服务，需要联网，免填密钥。请勿提交机密内容。",
                "codex": "使用本机已登录的 Codex CLI。只发起临时翻译会话，模型需在账号权限内。",
                "volcengine": "此地址用于文字翻译。整图翻译始终走火山官方接口，首次使用需确认上传。",
                "openai": "支持 OpenAI 和兼容 Chat Completions 的服务。API 独立计费，未包含在 ChatGPT 订阅中。",
                "bing": "多服务或区域资源请填写对应区域。全球资源可留空。",
            }.get(name, "使用服务商提供的模型与凭据。更换域名后需重新填写对应密钥。")
        )
        self.refresh_key(self.secret, self.remove_button, name)
        self.notify("未保存的服务配置在本窗口内临时保留。")

    def refresh_key(self, edit, remove, name):
        saved = self.vault.has(name)
        edit.setPlaceholderText("已安全保存 · 留空保留" if saved else "未配置")
        remove.setEnabled(saved)

    def restore_endpoint(self):
        svc = SERVICES[self.service_name]
        self.address.setText(svc.endpoint)
        self.model.clear()
        self.model.addItems(svc.models)
        self.region.setText(svc.region)
        self.secret.clear()
        self.notify("已恢复推荐值。点击保存后生效，已保存密钥保持不变。")

    def checked(self):
        name, p, key = self.service_name, self.current_profile(), self.secret.text().strip()
        p.validate(name)
        if self.s.changed_origin(name, p):
            if not key and self.vault.has(name):
                raise UserError("域名或端口已更改，请重新填写此地址使用的密钥。")
        return name, p, key

    def save_service(self, use_default=False):
        with self.operation():
            name, p, key = self.checked()
            self.ctx.jobs.cancel(self, "test")
            self.ctx.changing_provider(name, change_default=use_default)
            self.s.commit_profile(self.vault, name, p, key, use_default)
            self.secret.clear()
            self.refresh_key(self.secret, self.remove_button, name)
            if use_default:
                self.primary.setCurrentIndex(self.primary.findData(name))
                if self.backup.currentData() == name:
                    self.backup.setCurrentIndex(0)
            if name == "deepseek" and self.s["reuseDeepSeek"] and key:
                self.ctx.quota.invalidate(name)
            self.ctx.settings_changed()
            self.notify(SERVICES[name].name + (" · 已设为默认服务" if use_default else " · 已保存配置"))

    def delete_secret(self, quota=False):
        name = "quota-" + self.monitor.currentData() if quota else self.service_name
        if not question(self, "删除本机密钥？", "仅移除本机保存的这个密钥。服务商平台的密钥仍有效。"):
            return
        with self.operation():
            if not quota:
                self.ctx.changing_provider(name)
            self.vault.delete(name, confirmed=True)
            if quota:
                self.ctx.quota.invalidate(self.monitor.currentData())
                self.monitor_key.clear()
                self.monitor_selected()
            else:
                self.ctx.jobs.cancel(self, "test")
                self.secret.clear()
                self.refresh_key(self.secret, self.remove_button, name)
                if name == "deepseek" and self.s["reuseDeepSeek"]:
                    self.ctx.quota.invalidate(name)
            self.ctx.revision += 1
            self.notify("已删除本机密钥。")

    def try_service(self, models):
        with self.operation():
            name, p, key = self.checked()
            engine = self.ctx.engine
            vault = self.vault

            def work(token):
                if models:
                    with self.s.lock:
                        if not key and self.s.changed_origin(name, p):
                            raise UserError("服务地址已变化，请重新填写密钥。")
                        credential = key or vault.read(name)
                    token.check()
                    return catalog(name, p, credential)
                return engine.translate(
                    "Good morning.", "en", "zh-CN", "fast", token, once=name, profile=p, key=key
                )

            def done(result):
                if (name, p, key) != (self.service_name, self.current_profile(), self.secret.text().strip()):
                    self.notify("配置已更改，请重新测试。")
                elif models:
                    self.model.clear()
                    self.model.addItems(result)
                    self.model.setCurrentText(p.model)
                    self.notify(f"已获取 {len(result)} 个模型，可展开选择或手动输入。")
                else:
                    self.notify("连接成功 · " + result.text[:100])

            self.notify("正在获取模型…" if models else "正在测试当前配置…")
            self.ctx.jobs.start(self, "test", work, done, self.notify)

    def shortcuts(self, page):
        area = card(page, "全局快捷键")
        area.addWidget(
            label("点击输入框后按下组合键。清空即可停用。若已被其他应用占用，保留此前配置。", "muted", True)
        )
        self.key_edits = {}
        grid = QGridLayout()
        grid.setColumnStretch(1, 1)
        area.addLayout(grid)
        for i, (key, (title, _)) in enumerate(ACTIONS.items()):
            edit = ShortcutEditor(self.ctx, self.s["keys"][key])
            edit.setAccessibleName(title)
            self.key_edits[key] = edit
            grid.addWidget(label(title), i, 0)
            grid.addWidget(edit, i, 1)
        area.addLayout(
            row(
                button("恢复默认", self.reset_keys, "link"),
                None,
                button("保存快捷键", self.save_keys, "primary"),
            )
        )

    def reset_keys(self):
        for name, value in defaults()["keys"].items():
            self.key_edits[name].setKeySequence(QKeySequence(value))
        self.notify("已填入默认值。保存后生效。")

    def save_keys(self):
        with self.operation():
            values = {
                n: w.keySequence().toString(QKeySequence.PortableText) for n, w in self.key_edits.items()
            }
            verify_keys(values)
            previous = self.s["keys"]
            try:
                failed = self.ctx.keys.bind(values)
                if failed:
                    raise UserError("快捷键已被占用，已保留原设置 · " + "、".join(failed))
                self.s.update(keys=values)
                self.ctx.key_status([])
            except Exception:
                self.ctx.key_status(self.ctx.keys.bind(previous))
                raise
            self.ctx.settings_changed()
            self.notify("已更新全局快捷键。")

    def quick_actions(self, page):
        area = card(page, "托盘快捷入口")
        area.addWidget(label("勾选常用工具，拖动调整顺序。右键托盘图标仍可查看全部工具。", "muted", True))
        self.quick = ordered(
            {k: v[0] for k, v in ACTIONS.items()}, self.s["quickOrder"], self.s["quick"], 390
        )
        area.addWidget(self.quick)

        def commit():
            order, enabled = choices(self.quick)
            with self.operation():
                self.save(quick=enabled, quickOrder=order)

        area.addLayout(row(None, button("保存快捷入口", commit, "primary")))

    def monitors(self, page):
        area = card(page, "订阅与余额")
        area.addWidget(
            label(
                "勾选后启用定期查询，拖动可排序。Codex、Grok Build 和 Antigravity 使用已登录的官方命令行。",
                "muted",
                True,
            )
        )
        self.monitor_order = ordered(QUOTAS, self.s["order"], self.s["monitors"], 262)
        area.addWidget(self.monitor_order)
        self.interval = spin(2, 1440, self.s["refresh"], "分钟")
        area.addLayout(
            row(
                label("刷新间隔"),
                self.interval,
                None,
                button("检测本机工具", self.detect_monitors, "link"),
                button("保存监控列表", self.save_monitors, "primary"),
            )
        )
        credentials = card(page, "监控凭据")
        self.monitor = combo({k: QUOTAS[k] for k in MONITOR_KEYS})
        self.monitor_key = key_field()
        self.reuse = QCheckBox("无单独密钥时使用 DeepSeek 翻译密钥")
        self.reuse.setChecked(self.s["reuseDeepSeek"])
        self.minimax = combo({"cn": "中国站", "global": "国际站"}, self.s["minimaxRegion"])
        self.monitor_hint = label("", "muted", True)
        self.remove_monitor_key = button("删除已存密钥", lambda: self.delete_secret(True), "danger")
        self.connect = button("连接账号", self.login)
        self.clear_login = button("清除登录", self.logout, "link")
        credentials.addLayout(row(self.monitor, self.minimax, None, self.connect, self.clear_login))
        credentials.addWidget(self.monitor_hint)
        credentials.addWidget(self.monitor_key)
        credentials.addWidget(self.reuse)
        credentials.addLayout(
            row(
                button("清空输入", self.monitor_key.clear, "link"),
                self.remove_monitor_key,
                None,
                button("保存凭据", self.save_monitor_key, "primary"),
            )
        )
        self.last_monitor = ""
        self.monitor.currentIndexChanged.connect(self.monitor_selected)
        self.monitor_selected()

    def detect_monitors(self):
        def fill(found):
            for i in range(self.monitor_order.count()):
                item = self.monitor_order.item(i)
                if item.data(Qt.UserRole) in found:
                    item.setCheckState(Qt.Checked)
            self.notify(
                "已勾选检测到的工具，保存监控列表后生效。"
                if found
                else "未检测到兼容的本机工具或已保存的监控密钥。"
            )

        self.ctx.jobs.start(self, "detect", lambda t: cli.detected(self.vault), fill, self.notify)

    def save_monitors(self):
        with self.operation():
            order, enabled = choices(self.monitor_order)
            self.save(
                "已保存监控列表并请求刷新。", monitors=enabled, order=order, refresh=self.interval.value()
            )
            self.ctx.quota.refresh_all()

    def monitor_selected(self):
        if self.last_monitor:
            self.dirty_keys[self.last_monitor] = self.monitor_key.text()
        self.last_monitor = name = self.monitor.currentData()
        self.monitor_key.setText(self.dirty_keys.pop(name, ""))
        web = name in ("cursor", "grokBot")
        self.connect.setVisible(web)
        self.clear_login.setVisible(web)
        self.reuse.setVisible(name == "deepseek")
        self.minimax.setVisible(name == "minimax")
        self.refresh_key(self.monitor_key, self.remove_monitor_key, "quota-" + name)
        self.monitor_hint.setText(
            "可在独立的 Cursor 官方窗口登录，或使用自己的监控凭据。保存的密钥优先。"
            if web
            else "填写此服务的监控 Key。留空保存时将保留已保存的密钥。"
        )
        self.quota_update(name)

    def save_monitor_key(self):
        with self.operation():
            name = self.monitor.currentData()
            self.vault.save("quota-" + name, self.monitor_key.text())
            self.monitor_key.clear()
            self.ctx.quota.invalidate(name)
            self.save(
                "已保存监控凭据。请在上方勾选服务并保存监控列表。",
                **(
                    {"reuseDeepSeek": self.reuse.isChecked()}
                    if name == "deepseek"
                    else {"minimaxRegion": self.minimax.currentData()}
                    if name == "minimax"
                    else {}
                ),
            )
            self.monitor_selected()
            if name in self.s["monitors"]:
                self.ctx.quota.refresh(name)

    def login(self):
        name = self.monitor.currentData()
        if self.vault.has("quota-" + name):
            self.notify("当前已保存独立监控密钥。如需改用网页登录，请先删除此项密钥。")
            return
        self.notify("请在独立窗口核对网站并完成登录，然后点击读取额度。")
        self.ctx.quota.refresh(name, interactive=True)

    def logout(self):
        name = self.monitor.currentData()
        if question(self, "清除登录？", "仅清除此服务在 TTS 独立窗口中的网页数据。"):
            self.ctx.quota.invalidate(name)
            self.ctx.jobs.start(
                self,
                "logout-" + name,
                lambda t: dashboard(name, False, disconnect=True),
                lambda _: self.notify("已清除独立窗口登录。"),
                self.notify,
            )

    def quota_update(self, name):
        if name != self.monitor.currentData():
            return
        pending = name in self.ctx.quota.pending
        self.connect.setEnabled(not pending)
        self.clear_login.setEnabled(not pending)
        if self.nav.currentRow() == PAGES.index("订阅监控"):
            if name in self.ctx.quota.errors:
                self.notify(self.ctx.quota.errors[name])
            elif name in self.ctx.quota.results and not pending:
                self.notify(QUOTAS[name] + " · 额度已更新")

    def accounts(self, page):
        area = card(page, "Codex 账号")
        area.addWidget(
            label(
                "仅登记你选择的 Codex CLI 文件登录。凭据由本机 Windows 账号加密，列表只保存账号标识。切换前请保存工作并退出正在运行的 Codex，切换后再打开。",
                "muted",
                True,
            )
        )
        self.current_account = label("尚未核对当前账号", "muted", True)
        area.addLayout(
            row(
                self.current_account,
                None,
                button("核对当前账号", lambda: self.account_job("current"), "link"),
            )
        )
        self.account_list = QListWidget()
        self.account_list.setMinimumHeight(160)
        area.addWidget(self.account_list)
        self.reopen = QCheckBox("成功切换后从 Windows 开始菜单重新打开 Codex")
        area.addLayout(row(self.reopen, None, button("重新登录", lambda: self.account_job("renew"), "link")))
        area.addLayout(
            row(
                button("登记当前账号", lambda: self.account_job("remember")),
                button("添加账号", lambda: self.account_job("register")),
                None,
                button("移除", lambda: self.account_job("remove"), "danger"),
                button("切换账号", lambda: self.account_job("switch"), "primary"),
            )
        )
        area.addWidget(
            label(
                "添加账号将由官方 CLI 打开浏览器，不改变当前登录。切换前会校验目标账号，发生冲突时保留外部登录。",
                "muted",
                True,
            )
        )
        self.load_accounts()

    def load_accounts(self):
        with self.operation():
            self.account_list.clear()
            for key, identity in self.ctx.accounts.list().items():
                item = QListWidgetItem(identity.label)
                item.setData(Qt.UserRole, key)
                self.account_list.addItem(item)

    def account_job(self, action):
        if self.ctx.quota.switching:
            self.notify("请等待本次账号操作完成。")
            return
        item = self.account_list.currentItem()
        params = ()
        if action in ("switch", "remove", "renew"):
            if item is None:
                self.notify("请先选中一个账号。")
                return
            message = (
                "仅从 TTS 移除此账号和加密副本，不影响当前登录。"
                if action == "remove"
                else "请先保存任务并退出所有 Codex 窗口。本次将备份当前登录并切换至所选账号。"
            )
            if action == "renew":
                message = "将在浏览器中为此账号重新登录。只有身份相符时才会更新已登记的副本，当前登录不变。"
            if not question(self, item.text(), message):
                return
            params = (item.data(Qt.UserRole),)
        reopen = self.reopen.isChecked() and action == "switch"
        self.ctx.quota.switching = True
        if action == "switch":
            self.ctx.changing_provider("codex")
            self.ctx.quota.invalidate("codex")
        self.notify("正在处理账号… 如弹出浏览器，请在官方页面完成登录。")
        task = getattr(self.ctx.accounts, "register" if action == "renew" else action)

        def finish(message):
            self.ctx.quota.switching = False
            self.load_accounts()
            if action == "switch" and "codex" in self.s["monitors"]:
                self.ctx.quota.refresh("codex")
            self.notify(message)

        def completed(identity):
            if action == "remove":
                finish("已移除本机副本。")
                return
            if action in ("current", "remember", "switch"):
                self.current_account.setText("当前账号 · " + identity.label)
            message = {
                "renew": "已更新登记的登录",
                "current": "账号已核对",
                "switch": "切换成功",
                "register": "已登记",
                "remember": "已登记",
            }[action]
            if reopen:
                self.ctx.jobs.start(
                    self,
                    "reopen",
                    lambda t: cli.open_codex(),
                    lambda _: finish("切换成功，已请求打开 Codex。"),
                    lambda reason: finish("账号已切换。" + reason),
                )
            else:
                finish(message + " · " + identity.label)

        self.ctx.jobs.start(self, "account", lambda t: task(*params), completed, finish)

    def packs(self, page):
        area = card(page, "离线语言包")
        area.addWidget(
            label(
                "下载一次后即可离线使用。也可导入匹配版本的 Argos 文件，安装前会校验 SHA-256。日译中与韩译中需同时安装英译中。",
                "muted",
                True,
            )
        )
        self.pack_status = {}
        for name, (title, version, checksum, size) in offline.PACKS.items():
            status = self.pack_status[name] = label("", "muted")
            status.setToolTip("SHA-256  " + checksum)
            area.addLayout(
                row(
                    label(title, "heading"),
                    label(f"{version.replace('_', '.')}   ·   {size} MB", "muted"),
                    None,
                    status,
                    button("导入", lambda n=name: self.install(n, True)),
                    button("下载", lambda n=name: self.install(n), "primary"),
                )
            )
            self.pack_state(name)
        area.addWidget(
            label(
                "OCR 与翻译语言包相互独立。日语、韩语截图请先在 Windows 语言设置中添加相应的 OCR 功能。",
                "muted",
                True,
            )
        )

    def pack_state(self, name):
        ready = offline.installed(self.s.folder / "Models", name)
        self.pack_status[name].setText("已安装" if ready else "未安装")
        return ready

    def install(self, name, local=False):
        if name in self.installing or self.pack_state(name):
            return
        path = None
        if local:
            path, _ = QFileDialog.getOpenFileName(self, "选择 Argos 语言包", "", "Argos (*.argosmodel)")
            if not path:
                return
        folder = self.s.folder / "Models"
        self.installing.add(name)
        self.pack_status[name].setText("安装中…")

        def finished(message):
            self.installing.discard(name)
            self.pack_state(name)
            self.notify(message)

        self.ctx.jobs.start(
            self,
            "pack-" + name,
            lambda t: offline.install(folder, name, path),
            lambda _: finished(offline.PACKS[name][0] + " · 语言包已安装。"),
            finished,
        )

    def privacy(self, page):
        area = card(page, "截图与本地数据")
        area.addWidget(
            label(
                "截图、标注和 OCR 在本机完成。使用网络翻译服务时会发送文字。火山图片翻译会上传整张截图。默认不留存截图和翻译记录。",
                "muted",
                True,
            )
        )
        self.debug = QCheckBox("保存覆盖翻译调试图片，保留 3 天")
        self.debug.setChecked(self.s["debug"])
        area.addWidget(self.debug)

        def submit():
            with self.operation():
                self.save(debug=self.debug.isChecked())

        def revoke():
            with self.operation():
                self.save("授权已撤销。下次使用火山图片翻译会重新询问。", upload=False)

        area.addLayout(row(button("撤销火山整图上传授权", revoke), None, button("保存", submit, "primary")))
        area.addWidget(
            label(
                "密钥使用 DPAPI 加密。账号标识、设置、累计用量与可选的调试图片保存在当前用户的本地应用数据目录，录屏保存在下载文件夹。",
                "muted",
                True,
            )
        )
        area.addLayout(row(button("打开本地数据目录", self.ctx.open_folder, "link"), None))
        sub = card(page, "每月 15 日自动归档")
        self.monthly = QCheckBox("导入本机 CC Switch 用量")
        self.monthly.setChecked(self.s["monthly"])
        sub.addWidget(self.monthly)
        self.monthly_cursor = QCheckBox("通过已连接的 Cursor 网页账号同步 Cursor 和 Grok Bot 用量")
        self.monthly_cursor.setChecked(self.s["monthlyCursor"])
        sub.addWidget(self.monthly_cursor)
        sub.addWidget(
            label(
                "均默认关闭。在 TTS 运行时检查补跑。网页同步请求官方 CSV，只保存汇总与账号标识的哈希值。",
                "muted",
                True,
            )
        )

        def archive():
            with self.operation():
                self.save(monthly=self.monthly.isChecked(), monthlyCursor=self.monthly_cursor.isChecked())
                self.ctx.archive_due()

        sub.addLayout(row(None, button("保存归档设置", archive)))

    def closeEvent(self, event):
        if self.ctx.quota.switching or self.installing:
            self.notify("正在完成账号操作或安装语言包，请完成后关闭。")
            event.ignore()
            return
        self.drafts.clear()
        self.dirty_keys.clear()
        super().closeEvent(event)
