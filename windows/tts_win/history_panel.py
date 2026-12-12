"""On-demand 53-week activity calendar, fast day lookups and detailed history."""

import datetime as dt
from pathlib import Path

from PySide6.QtCore import Qt, QRect, Signal, QSignalBlocker
from PySide6.QtGui import QColor, QPainter, QPen
from PySide6.QtWidgets import (
    QWidget,
    QApplication,
    QToolTip,
    QTableWidget,
    QHeaderView,
    QTableWidgetItem,
    QAbstractItemView,
    QFileDialog,
    QInputDialog,
    QMenu,
)

from .history import Archive, Report, today, compact, GROUPS, TOOL_LABELS
from .ui import Window, row, column, label, button, combo


class Calendar(QWidget):
    selected = Signal(str)

    def __init__(self):
        super().__init__()
        self.setMinimumSize(540, 148)
        self.setMouseTracking(True)
        self.setAccessibleName("最近 53 周的 Token 用量")
        self.report = Report()
        self.day = ""
        self.dates = []
        self.update_report(self.report)

    def update_report(self, report):
        self.report = report
        self.peak = max([summary.tokens for summary in report.days.values()] + [1])
        now = today()
        begin = now - dt.timedelta(days=364 + now.weekday())
        self.dates = [begin + dt.timedelta(days=n) for n in range((now - begin).days + 1)]
        self.update()

    def cell(self, index):
        col, weekday = divmod(index, 7)
        w = (self.width() - 38) / 53
        h = (self.height() - 26) / 7
        return QRect(36 + round(col * w), 24 + round(weekday * h), max(4, int(w) - 2), max(5, int(h) - 3))

    def paintEvent(self, event):
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)
        dark = QApplication.instance().property("dark")
        shades = (
            ["#293647", "#25485b", "#23677c", "#2493a7", "#50becd", "#86dae1"]
            if dark
            else ["#e9eef5", "#c3e6e9", "#82ccd5", "#37a5b8", "#0e869d", "#086176"]
        )
        p.setPen(QColor("#8c9bb0" if dark else "#506984"))
        for i, name in ((0, "一"), (2, "三"), (4, "五"), (6, "日")):
            p.drawText(2, self.cell(i).center().y() + 5, "周" + name)
        last_month = ""
        for index, date in enumerate(self.dates):
            rect = self.cell(index)
            if index % 7 == 0 and date.month != last_month and self.width() - rect.x() > 30:
                p.drawText(rect.x(), 16, f"{date.month}月")
                last_month = date.month
        for index, date in enumerate(self.dates):
            key = date.isoformat()
            summary = self.report.days.get(key)
            level = 0 if summary is None else min(5, 1 + int(4 * (summary.tokens / self.peak) ** 0.45))
            p.setBrush(QColor(shades[level]))
            p.setPen(QPen(QColor("#f39c3b"), 2) if self.day == key else Qt.PenStyle.NoPen)
            p.drawRoundedRect(self.cell(index), 2, 2)
        p.end()

    def hit(self, point):
        x = int((point.x() - 36) * 53 / (self.width() - 38))
        y = int((point.y() - 24) * 7 / (self.height() - 26))
        index = x * 7 + y
        if (
            0 <= y < 7
            and 0 <= index < len(self.dates)
            and self.cell(index).adjusted(-1, -1, 1, 1).contains(point)
        ):
            return self.dates[index].isoformat()
        return ""

    def mouseMoveEvent(self, event):
        day = self.hit(event.position().toPoint())
        if not day:
            QToolTip.hideText()
            return
        data = self.report.days.get(day)
        message = day + "\n"
        if data:
            top = "\n".join(
                f"{name}   {compact(value)}" for name, value in self.report.top[day].most_common(3)
            )
            message += f"{compact(data.tokens)} Tokens  ·  {data.price}\n{data.tooltip()}\n{top}"
        else:
            message += "暂无记录"
        QToolTip.showText(event.globalPosition().toPoint(), message, self)

    def mousePressEvent(self, event):
        if event.button() == Qt.MouseButton.LeftButton and (day := self.hit(event.position().toPoint())):
            self.day = "" if self.day == day else day
            self.selected.emit(self.day)
            self.update()


class HistoryPanel(Window):
    def __init__(self, ctx):
        super().__init__(ctx, "累计用量", 1040, 734)
        self.archive = Archive(ctx.settings.folder)
        self.snapshots = []
        self.warning = ""
        layout = column(self, 18, 10)
        self.importer = button("导入数据", lambda: None, "primary")
        menu = QMenu(self)
        menu.addAction("本机 CC Switch", lambda: self.load(self.archive.local))
        menu.addAction("Mac / Windows 统计文件…", lambda: self.choose_file(False))
        menu.addAction("同步已连接的 Cursor / Grok Bot 用量", lambda: self.load(self.archive.cursor))
        menu.addAction("Cursor / Grok Bot CSV…", lambda: self.choose_file(True))
        menu.addSeparator()
        menu.addAction("沿用旧版 Windows 设备 ID…", self.adopt_device)
        menu.addAction("导出本机统计快照…", self.export_local)
        self.importer.setMenu(menu)
        self.reload = button("刷新", self.load)
        layout.addLayout(row(label("累计用量", "title"), None, self.reload, self.importer))
        self.period = combo({"all": "全部历史", "month": "本月", "30": "近 30 天", "365": "近一年"})
        self.source, self.tool = combo({"": "全部来源"}), combo({"": "全部工具"})
        for w in (self.period, self.source, self.tool):
            w.currentIndexChanged.connect(self.reset_day)
        layout.addLayout(
            row(self.period, self.tool, self.source, None, label("上海时间   ·   含缓存 Tokens", "muted"))
        )
        self.values = []
        self.stats = QWidget()
        self.stats.setObjectName("card")
        bar = row()
        bar.setContentsMargins(16, 12, 16, 12)
        for text in ("参考成本", "请求数", "消耗 Tokens", "缓存命中率"):
            cell = QWidget()
            value = label("—", "value")
            self.values.append(value)
            group = column(cell, 0, 5)
            group.addWidget(label(text, "muted"))
            group.addWidget(value)
            bar.addWidget(cell, 1)
        self.stats.setLayout(bar)
        layout.addWidget(self.stats)
        self.calendar = Calendar()
        self.calendar.selected.connect(lambda day: self.build())
        self.day_button = button("清除日期", self.reset_day, "link")
        self.group = combo(GROUPS)
        self.group.currentIndexChanged.connect(self.build)
        layout.addLayout(
            row(label("用量热力图", "heading"), label("最近 53 周", "muted"), None, self.day_button)
        )
        layout.addWidget(self.calendar, 2)
        self.selection = label("全部日期", "accent")
        layout.addLayout(
            row(self.group, self.selection, None, label("速度含等待时间   ·   * 部分未计价", "muted"))
        )
        self.table = QTableWidget(0, 8)
        self.table.verticalHeader().hide()
        self.table.setSelectionBehavior(QAbstractItemView.SelectionBehavior.SelectRows)
        self.table.setEditTriggers(QAbstractItemView.EditTrigger.NoEditTriggers)
        self.table.setShowGrid(False)
        self.table.setAlternatingRowColors(False)
        self.table.horizontalHeader().setSectionResizeMode(QHeaderView.ResizeMode.Stretch)
        self.table.horizontalHeader().setMinimumSectionSize(65)
        self.table.horizontalHeader().setSectionResizeMode(0, QHeaderView.ResizeMode.Interactive)
        self.table.setColumnWidth(0, 166)
        layout.addWidget(self.table, 3)
        self.status = label("首次使用可导入 CC Switch 或统计快照。", "muted", True)
        layout.addWidget(self.status)
        self.day_button.hide()
        self.render_report(Report())

    def adopt_device(self):
        path, _ = QFileDialog.getOpenFileName(
            self, "选择本机旧采集目录中的 device-id.txt", "", "设备标识 (device-id.txt)"
        )
        if path:
            archive = self.archive
            self.ctx.jobs.start(
                self,
                "device",
                lambda t: archive.adopt_device(path),
                lambda _: self.notify("已沿用原设备标识。可以导入同一台电脑的用量了。"),
                self.notify,
            )

    def export_local(self):
        path, _ = QFileDialog.getSaveFileName(self, "导出本机快照", "windows-usage.json", "统计快照 (*.json)")
        if path:
            archive = self.archive
            self.ctx.jobs.start(
                self,
                "export",
                lambda t: archive.export_local(path),
                lambda _: self.notify("已导出本机统计，可在另一台设备导入。"),
                self.notify,
            )

    def choose_file(self, csv):
        path, _ = QFileDialog.getOpenFileName(
            self, "选择统计文件", "", "CSV (*.csv)" if csv else "统计快照 (*.json)"
        )
        if not path:
            return
        account = ""
        if csv:
            account, ok = QInputDialog.getText(
                self, "区分账号", "账号邮箱或固定标识（仅保存哈希，重复导入请保持一致）"
            )
            if not ok:
                return
        self.load(lambda: self.archive.import_file(Path(path), account))

    def load(self, action=None):
        self.importer.setEnabled(False)
        self.reload.setEnabled(False)
        self.notify("正在读取统计…")
        self.ctx.jobs.cancel(self, "report")
        archive = self.archive

        def work(token):
            if action:
                action()
            token.check()
            items, warnings = archive.load()
            tools = sorted({r["tool"] for v in items for r in v["records"]})
            return items, warnings, tools

        def fail(message):
            self.reload.setEnabled(True)
            self.importer.setEnabled(True)
            self.notify(message)

        def done(result):
            self.snapshots, self.warning, tools = result
            self.reload.setEnabled(True)
            self.importer.setEnabled(True)
            for selector, choices in (
                (self.source, {"": "全部来源", **{v["sourceID"]: v["label"] for v in self.snapshots}}),
                (self.tool, {"": "全部工具", **{k: TOOL_LABELS.get(k, k) for k in tools}}),
            ):
                selected = selector.currentData()
                with QSignalBlocker(selector):
                    selector.clear()
                    for key, value in choices.items():
                        selector.addItem(value, key)
                    selector.setCurrentIndex(max(0, selector.findData(selected)))
            self.build()

        self.ctx.jobs.start(self, "history", work, done, fail)

    def reset_day(self):
        self.calendar.day = ""
        self.build()

    def build(self):
        state = dict(
            period=self.period.currentData(),
            source=self.source.currentData(),
            tool=self.tool.currentData(),
            day=self.calendar.day,
            group=self.group.currentData(),
        )
        items = self.snapshots
        self.day_button.setVisible(bool(state["day"]))
        self.selection.setText(state["day"] or "全部日期")
        self.ctx.jobs.start(
            self,
            "report",
            lambda t: Report.build(items, **state, check=t.check),
            self.render_report,
            self.notify,
        )

    def render_report(self, report):
        t = report.total
        self.calendar.update_report(report)
        for value, formatted in zip(self.values, (t.price, f"{t.requests:,}", compact(t.tokens), t.rate)):
            value.setText(formatted)
            value.setToolTip(t.tooltip())
        self.table.setHorizontalHeaderLabels(
            [self.group.currentText(), "请求数", "新增输入", "输出", "缓存命中", "Tokens", "tok/s", "成本"]
        )
        order = (
            sorted(report.rows, reverse=True)
            if self.group.currentData() == "month"
            else sorted(report.rows, key=lambda k: report.rows[k].tokens, reverse=True)
        )
        self.table.setRowCount(len(order))
        for i, key in enumerate(order):
            data = report.rows[key]
            values = [
                report.labels[key],
                str(data.requests),
                compact(data.fresh),
                compact(data.output),
                compact(data.cache),
                compact(data.tokens),
                data.speed,
                data.price,
            ]
            for j, value in enumerate(values):
                item = QTableWidgetItem(value)
                item.setToolTip(report.labels[key] + "\n" + data.tooltip())
                if j:
                    item.setTextAlignment(Qt.AlignmentFlag.AlignRight | Qt.AlignmentFlag.AlignVCenter)
                self.table.setItem(i, j, item)
        self.notify(
            self.warning
            or (
                f"{len(self.snapshots)} 个来源   ·   缺少 Tokens {t.missing} 条   ·   未计价 {t.unpriced} 条"
                if self.snapshots
                else "暂无统计。点击“导入数据”选择本机 CC Switch、JSON 快照或 Cursor CSV。"
            )
        )
