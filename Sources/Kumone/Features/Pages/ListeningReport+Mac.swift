#if os(macOS)
import AppKit
import Combine

@MainActor
final class ListeningReportController: NSViewController {
    private let calendar = Calendar.current
    private var date = Date()
    private var period: Calendar.Component = .month
    private let periods = NSSegmentedControl(labels: [String(localized: "日"), String(localized: "月"), String(localized: "年")],
                                              trackingMode: .selectOne, target: nil, action: nil)
    private let stamp = NSTextField.label(font: .systemFont(ofSize: 14, weight: .semibold))
    private let next = IconButton(symbol: "chevron.right", help: String(localized: "后一页"))
    private var task: Task<Void, Never>?
    private var accountObserver: AnyCancellable?
    private var form = FormScrollView()

    override func loadView() {
        let root = FlippedView(frame: CGRect(x: 0, y: 0, width: 492, height: 540))
        view = root
        preferredContentSize = root.frame.size
        let title = NSTextField.label(String(localized: "听歌统计"), font: .systemFont(ofSize: 22, weight: .bold))
        title.frame = CGRect(x: 23, y: 21, width: 230, height: 30)
        periods.target = self
        periods.action = #selector(changePeriod)
        periods.selectedSegment = 1
        periods.frame = CGRect(x: 295, y: 21, width: 176, height: 30)
        let previous = IconButton(symbol: "chevron.left", help: String(localized: "前一页"))
        previous.onPress = { [weak self] in self?.step(-1) }
        next.onPress = { [weak self] in self?.step(1) }
        previous.frame = CGRect(x: 18, y: 61, width: 26, height: 26)
        next.frame = previous.frame.offsetBy(dx: 428, dy: 0)
        stamp.alignment = .center
        stamp.frame = CGRect(x: 50, y: 65, width: 392, height: 20)
        let clear = FormButton(String(localized: "清空本机统计…"), destructive: true) { [weak self] in self?.confirmClear() }
        let done = NSButton(title: String(localized: "完成"), target: self, action: #selector(closeReport))
        done.bezelStyle = .rounded
        done.keyEquivalent = "\r"
        done.frame = CGRect(x: 382, y: 491, width: 92, height: 33)
        clear.frame = CGRect(x: 20, y: 493, width: 180, height: 30)
        for v in [title, periods, previous, next, stamp, clear, done] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = true
            root.addSubview(v)
        }
        accountObserver = AccountStore.shared.$profile.map { $0?.userId }.removeDuplicates().dropFirst()
            .sinkOnMain { [weak self] _ in self?.closeReport() }
        reload()
    }

    @objc private func closeReport() { task?.cancel(); dismiss(nil) }
    override func cancelOperation(_ sender: Any?) { closeReport() }
    @objc private func changePeriod() {
        period = [Calendar.Component.day, .month, .year][periods.selectedSegment]
        date = Date()
        reload()
    }
    private func step(_ direction: Int) {
        guard let target = calendar.date(byAdding: period, value: direction, to: date) else { return }
        date = min(Date(), target)
        reload()
    }

    private func confirmClear() {
        guard let window = view.window else { return }
        let scope = ListeningHistory.scope
        let alert = NSAlert()
        alert.messageText = String(localized: "清空此账号在本机的全部听歌统计？")
        alert.addButton(withTitle: String(localized: "取消"))
        alert.addButton(withTitle: String(localized: "清空"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, ListeningHistory.scope == scope else { return }
            ListeningHistory.shared.reset()
            Task { @MainActor in
                do { try await ListeningDatabase.shared.clear(scope); self?.reload() }
                catch { NSAlert(error: error).runModal() }
            }
        }
    }

    private func reload() {
        task?.cancel()
        guard let interval = calendar.dateInterval(of: period, for: date) else { return }
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(period == .year ? "yyyy" : period == .month ? "yyyyMMMM" : "yyyyMMMMd")
        stamp.stringValue = formatter.string(from: date)
        next.isEnabled = interval.end < Date()
        let unit: Calendar.Component = period == .year ? .month : .day
        let scope = ListeningHistory.scope
        ListeningHistory.shared.checkpoint()
        task = Task { [weak self] in
            do {
                let report = try await ListeningDatabase.shared.report(scope, interval: interval, unit: unit)
                guard !Task.isCancelled, scope == ListeningHistory.scope else { return }
                self?.render(report, start: interval.start)
            } catch {
                if !Task.isCancelled { NSAlert(error: error).runModal() }
            }
        }
    }

    private func render(_ report: ListeningReport, start: Date) {
        form.removeFromSuperview()
        form = FormScrollView()
        form.frame = CGRect(x: 0, y: 88, width: 492, height: 395)
        view.addSubview(form)
        let total = FormSection()
        let seconds = Int(report.seconds)
        total.add(FormValueRow(String(localized: "收听时长"), value: String(localized: "\(seconds / 60) 分 \(seconds % 60) 秒"), symbol: "headphones"))
        total.add(FormValueRow(String(localized: "播放次数"), value: "\(report.plays)", symbol: "play.fill"))
        total.add(FormValueRow(String(localized: "播完 / 跳过"), value: "\(report.finished) / \(report.skipped)", symbol: "forward.end"))
        form.add(total)
        if report.plays == 0 {
            form.add(FormCaptionRow(String(localized: "此期间暂无本机听歌记录。")))
            return
        }
        if period != .day {
            let count = period == .year ? 12 : (calendar.range(of: .day, in: .month, for: start)?.count ?? 31)
            let offset = period == .year ? 0 : (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
            let columns = period == .year ? 6 : 7
            let grid = ListeningCalendarView(columns: columns, offset: offset, count: count, days: report.days)
            form.add(grid)
        }
        let times = FormSection(String(localized: "收听时段"))
        for first in stride(from: 0, to: 24, by: 6) {
            let value = report.hours[first..<(first+6)].reduce(0,+)
            times.add(FormValueRow(String(format: "%02d:00 – %02d:00", first, first+6), value: Formatters.duration(value)))
        }
        form.add(times)
        let tracks = FormSection(String(localized: "循环最多的歌曲"))
        for (id, count) in report.songs.sorted(by: { $0.value > $1.value }).prefix(5) {
            tracks.add(FormValueRow(report.names[id] ?? "", value: "\(count)"))
        }
        form.add(tracks)
        for (label, values) in [(String(localized: "歌手"), report.artists), (String(localized: "专辑"), report.albums)] {
            let section = FormSection(label)
            for (name, time) in values.sorted(by: { $0.value > $1.value }).prefix(5) {
                section.add(FormValueRow(name, value: Formatters.duration(time)))
            }
            if !values.isEmpty { form.add(section) }
        }
    }
}

private final class ListeningCalendarView: FlippedView {
    private let columns: Int
    private let offset: Int
    private var tiles: [NSView] = []
    init(columns: Int, offset: Int, count: Int, days: [Int: Double]) {
        self.columns = columns
        self.offset = offset
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: CGFloat((offset + count + columns - 1) / columns) * 26 - 4).isActive = true
        let peak = max(1, days.values.max() ?? 0)
        for day in 1...count {
            let duration = days[day] ?? 0
            let tile = NSView()
            tile.wantsLayer = true
            tile.layer?.cornerRadius = 5
            tile.layer?.backgroundColor = (duration == 0 ? NSColor.labelColor.withAlphaComponent(0.05) :
                NativeTheme.accent.withAlphaComponent(0.13 + 0.56 * sqrt(duration / peak))).cgColor
            tile.toolTip = Formatters.duration(duration)
            let label = NSTextField.label(String(day), font: .monospacedDigitSystemFont(ofSize: 11, weight: .medium))
            tile.addSubview(label)
            label.translatesAutoresizingMaskIntoConstraints = false
            label.centerXAnchor.constraint(equalTo: tile.centerXAnchor).isActive = true
            label.centerYAnchor.constraint(equalTo: tile.centerYAnchor).isActive = true
            addSubview(tile)
            tiles.append(tile)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let stride = (bounds.width + 4) / CGFloat(columns)
        for (index, tile) in tiles.enumerated() {
            let i = index + offset
            let x = CGFloat(i % columns) * stride
            tile.frame = CGRect(x: x.rounded(), y: CGFloat(i / columns) * 26,
                                width: max(0, (x + stride).rounded() - x.rounded() - 4), height: 22)
        }
    }
}
#endif
