"""Tray home with direct tool access and last-successful subscription status."""

from PySide6.QtCore import Qt, QTimer
from PySide6.QtGui import QIcon
from PySide6.QtWidgets import QGridLayout, QProgressBar, QWidget

from .config import ACTIONS, ASSETS, QUOTAS, SERVICES
from .icons import glyph
from .ui import Window, button, column, label, row, scroll


class Dashboard(Window):
    def __init__(self, ctx):
        super().__init__(ctx, "TTS", 568, 671 if ctx.settings["monitors"] else 625)
        self.setWindowTitle("TTS · 截图与翻译")
        layout = column(self, 18, 12)
        icon = label()
        icon.setPixmap(ctx.icon.pixmap(36, 36))
        layout.addLayout(
            row(
                icon,
                label("TTS", "title"),
                None,
                button("累计用量", ctx.history_window),
                button("设置", ctx.settings_window),
            )
        )
        self.body = scroll(QWidget())
        layout.addWidget(self.body, 1)
        self.status = label("", "muted", True)
        footer = row(self.status, button("退出 TTS", ctx.quit, "link"))
        footer.setStretch(0, 1)
        layout.addLayout(footer)
        self.update_timer = QTimer(self, interval=40, singleShot=True)
        self.update_timer.timeout.connect(self.rebuild)
        ctx.quota.changed.connect(self.schedule)
        self.rebuild()

    def schedule(self, _name):
        self.update_timer.start()

    def rebuild(self):
        settings = self.ctx.settings
        quota = self.ctx.quota
        old_position = self.body.verticalScrollBar().value()
        widget = QWidget()
        area = column(widget, 1, 10)
        area.addLayout(
            row(label("快捷工具", "heading"), None, label(SERVICES[settings["primary"]].name, "accent"))
        )
        buttons = QGridLayout()
        buttons.setSpacing(8)
        buttons.setColumnStretch(0, 1)
        buttons.setColumnStretch(1, 1)
        self.tools = {}
        for i, name in enumerate(settings["quick"]):
            title = ACTIONS[name][0]
            key = settings["keys"][name]
            if name == "record" and self.ctx.record_status:
                title = self.ctx.record_status
            item = button("", lambda n=name: self.launch(n), tip=title + "  " + key)
            item.setObjectName("quickAction")
            item.setAccessibleName(title)
            mark = label()
            mark.setPixmap(glyph(name))
            item.caption = label(title)
            item.key_label = label(key, "muted")
            for child in (mark, item.caption, item.key_label):
                child.setAttribute(Qt.WA_TransparentForMouseEvents)
            inside = row(mark, item.caption, None, item.key_label, gap=7)
            inside.setContentsMargins(12, 5, 12, 5)
            item.setLayout(inside)
            self.tools[name] = item
            buttons.addWidget(item, i // 2, i % 2)
        area.addLayout(buttons)
        area.addLayout(
            row(
                label("订阅与余额", "heading"),
                None,
                button("管理", lambda: self.ctx.settings_window("订阅监控"), "link"),
                *([button("全部刷新", quota.refresh_all)] if settings["monitors"] else []),
            )
        )
        if settings["monitors"]:
            normal, attention, missing = quota.summary()
            area.addWidget(label(f"正常 {normal}     需关注 {attention}     暂无数据 {missing}", "muted"))
        else:
            empty = QWidget()
            empty.setObjectName("card")
            text = column(empty, 14, 6)
            text.addWidget(label("尚未开启订阅监控", "heading"))
            text.addWidget(
                label("可以在设置中选择要显示的 AI 工具。默认不会查询你的订阅账号。", "muted", True)
            )
            area.addWidget(empty)
        for name in settings["monitors"]:
            area.addWidget(self.subscription(name))
        area.addStretch()
        self.body.setWidget(widget)
        self.body.verticalScrollBar().setValue(old_position)
        self.status.setText(self.ctx.key_warning or "关闭后常驻系统托盘，右键图标可查看全部工具。")

    def subscription(self, name):
        quota = self.ctx.quota
        box = QWidget()
        box.setObjectName("card")
        layout = column(box, 14, 7)
        stamp, metrics = quota.results.get(name, (None, []))
        icon = label()
        resource = {"agy": "antigravity", "grokBot": "grok"}.get(name, name)
        file = ASSETS / ("ProviderIcon-" + resource + ".svg")
        if file.is_file():
            icon.setPixmap(QIcon(str(file)).pixmap(20, 20))
        busy = name in quota.pending
        reload = button("刷新中…" if busy else "刷新", lambda: quota.refresh(name))
        reload.setEnabled(not busy)
        when = stamp.strftime("%m-%d %H:%M") if stamp else "等待刷新"
        layout.addLayout(
            row(
                icon,
                label(QUOTAS[name], "heading"),
                label(when, "muted"),
                None,
                *(
                    [button("账号", lambda: self.ctx.settings_window("Codex 账号"), "link")]
                    if name == "codex"
                    else []
                ),
                reload,
            )
        )
        for metric in metrics:
            reset = label(metric.reset + " 重置" if metric.reset else "", "muted")
            title = label(metric.name, "", True)
            title.setToolTip(metric.name)
            layout.addLayout(row(title, None, reset, label(metric.text, "accent")))
            if metric.percent is not None:
                bar = QProgressBar()
                bar.setTextVisible(False)
                bar.setRange(0, 1000)
                bar.setValue(round(10 * metric.percent))
                bar.setFixedHeight(6)
                bar.setAccessibleName(metric.name + "  " + metric.text)
                layout.addWidget(bar)
        if name in quota.errors:
            prefix = "上次结果 · " if stamp else ""
            layout.addWidget(label(prefix + quota.errors[name], "muted", True))
            if name in ("cursor", "grokBot") and not self.ctx.vault.has("quota-" + name):
                layout.addLayout(
                    row(button("连接账号", lambda: quota.refresh(name, interactive=True), "link"), None)
                )
        return box

    def launch(self, name):
        self.hide()
        self.ctx.action(name)
