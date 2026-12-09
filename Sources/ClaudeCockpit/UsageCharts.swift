import AppKit

/// Ein Messpunkt der Auslastung, einmal pro Minute aus dem Kontostand und dem sichtbaren Tab.
struct UsageSample {
    let time: Date
    let five: Double?
    let seven: Double?
    let context: Double?
    let contextTokens: Int
    let cwd: String?
}

/// Verlauf der Auslastung in usage-history.jsonl unter Application Support.
enum UsageHistory {
    static let file = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/ClaudeCockpit/usage-history.jsonl")
    private static var lastWrite: Date?

    /// Schreibt höchstens einmal pro Minute einen Punkt. Ohne Statusline-Daten passiert nichts.
    static func recordIfDue() {
        if let lastWrite, Date().timeIntervalSince(lastWrite) < 60 { return }
        let account = UsageLimits.latest
        let tab = UsageLimits.visibleTab
        guard tab != nil || account.fiveHour != nil || account.sevenDay != nil else { return }
        lastWrite = Date()
        var entry: [String: Any] = ["t": Date().timeIntervalSince1970, "ctxTokens": tab?.contextTokens ?? 0]
        if let five = account.fiveHour, !five.isOver { entry["five"] = five.percent }
        if let seven = account.sevenDay, !seven.isOver { entry["seven"] = seven.percent }
        if let context = tab?.contextPercent { entry["ctx"] = context }
        if let cwd = tab?.cwd { entry["cwd"] = cwd }
        guard var line = try? JSONSerialization.data(withJSONObject: entry) else { return }
        line.append(10)
        append(line)
    }

    private static func append(_ data: Data) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        handle.seekToEndOfFile()
        handle.write(data)
        try? handle.close()
    }

    static func samples(since start: Date) -> [UsageSample] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line -> UsageSample? in
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let t = object["t"] as? Double, t >= start.timeIntervalSince1970 else { return nil }
            return UsageSample(time: Date(timeIntervalSince1970: t), five: object["five"] as? Double,
                               seven: object["seven"] as? Double, context: object["ctx"] as? Double,
                               contextTokens: object["ctxTokens"] as? Int ?? 0, cwd: object["cwd"] as? String)
        }
    }
}

/// Tokens je Projekt aus den Verläufen von Claude. Gelesen wird nur, was seit dem letzten Mal dazukam.
enum ProjectUsage {
    struct Entry {
        let time: Date
        let project: String
        let tokens: Int
    }

    private struct FileState {
        var offset: UInt64 = 0
        var entries: [Entry] = []
        var seenMessages: Set<String> = []
    }

    private static var states: [String: FileState] = [:]
    private static let root = NSHomeDirectory() + "/.claude/projects"
    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    /// Ordnername relativ zu „Claude Projects“, sonst der letzte Teil des Pfads.
    static func name(for cwd: String) -> String {
        let base = NSHomeDirectory() + "/Claude Projects/"
        return cwd.hasPrefix(base) ? String(cwd.dropFirst(base.count)) : (cwd as NSString).lastPathComponent
    }

    /// Alle Verbrauchseinträge seit einem Zeitpunkt. Eingabe und Ausgabe zählen, der Cache nicht.
    static func entries(since start: Date) -> [Entry] {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-8 * 86400)
        var result: [Entry] = []
        for folder in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
            let folderPath = root + "/" + folder
            for file in (try? fm.contentsOfDirectory(atPath: folderPath)) ?? [] where file.hasSuffix(".jsonl") {
                let path = folderPath + "/" + file
                guard let attributes = try? fm.attributesOfItem(atPath: path),
                      let modified = attributes[.modificationDate] as? Date, modified >= cutoff else { continue }
                let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
                result += update(path, size: size).filter { $0.time >= start }
            }
        }
        return result
    }

    private static func update(_ path: String, size: UInt64) -> [Entry] {
        var state = states[path] ?? FileState()
        if size < state.offset { state = FileState() }
        if size > state.offset, let handle = FileHandle(forReadingAtPath: path) {
            defer { try? handle.close() }
            handle.seek(toFileOffset: state.offset)
            let data = handle.readDataToEndOfFile()
            if let lastNewline = data.lastIndex(of: 10) {
                let complete = data[data.startIndex...lastNewline]
                for line in complete.split(separator: 10) {
                    parse(Data(line), into: &state)
                }
                state.offset += UInt64(complete.count)
            }
        }
        states[path] = state
        return state.entries
    }

    private static func parse(_ line: Data, into state: inout FileState) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              object["type"] as? String == "assistant",
              let message = object["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let stamp = (object["timestamp"] as? String).flatMap({ isoFormatter.date(from: $0) }),
              let cwd = object["cwd"] as? String else { return }
        // Claude schreibt eine Nachricht in mehreren Zeilen, jede mit denselben Tokens. Gezählt wird sie einmal.
        let id = message["id"] as? String ?? UUID().uuidString
        guard state.seenMessages.insert(id).inserted else { return }
        let tokens = ["input_tokens", "output_tokens", "cache_creation_input_tokens"]
            .reduce(0) { $0 + ((usage[$1] as? NSNumber)?.intValue ?? 0) }
        state.entries.append(Entry(time: stamp, project: name(for: cwd), tokens: tokens))
    }
}

extension ProjectUsage {
    /// Anteil je Projekt am aktuellen 5-Stunden-Limit, in Prozent des Limits. Leer ohne gültigen Messwert.
    static func fiveHourShares() -> [String: Double] {
        guard let limit = UsageLimits.latest.fiveHour, !limit.isOver else { return [:] }
        let start = limit.resetsAt.addingTimeInterval(-5 * 3600)
        var totals: [String: Int] = [:]
        for entry in entries(since: start) { totals[entry.project, default: 0] += entry.tokens }
        let total = max(totals.values.reduce(0, +), 1)
        return totals.mapValues { Double($0) / Double(total) * limit.percent }
    }

    /// Anteil eines Projektordners, Unterordner eingeschlossen. Nil, wenn dort nichts verbraucht wurde.
    static func share(of folder: String, in shares: [String: Double]) -> Double? {
        let key = name(for: folder)
        let matching = shares.filter { $0.key == key || $0.key.hasPrefix(key + "/") }
        return matching.isEmpty ? nil : matching.values.reduce(0, +)
    }
}

enum UsageMetric: Hashable {
    case fiveHour, sevenDay, context

    var title: String {
        switch self {
        case .fiveHour: return "5 Stunden"
        case .sevenDay: return "7 Tage"
        case .context: return "Kontext"
        }
    }
}

/// Verlauf eines Limits im Hauptfenster: gleitet aus der unteren Leiste nach oben über den Projektrahmen.
/// Ein erneuter Klick auf den Titel oder auf eine freie Stelle der unteren Leiste schließt ihn. Alle 5 Sekunden wird neu gerechnet.
final class UsageChartPanel: NSView {
    private(set) var metric: UsageMetric = .fiveHour
    private(set) var isOpen = false
    private var heightConstraint: NSLayoutConstraint!
    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let infoLabel = NSTextField(wrappingLabelWithString: "")
    private let chart = UsageChartView()
    private let projectHeading = NSTextField(labelWithString: "Verbrauch nach Projekt · × = Tempo der letzten 30 Min. gegenüber dem Schnitt")
    private let projectStack = NSStackView()
    private var timer: Timer?
    private static let openHeight: CGFloat = 360

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        styleAsCard(self, radius: 12)
        layer?.backgroundColor = cockpitBackground.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = cockpitAccent.withAlphaComponent(0.25).cgColor
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = cockpitText
        let close = NSButton()
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Schließen")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        close.isBordered = false
        close.contentTintColor = cockpitAccent
        close.target = self
        close.action = #selector(closePressed)
        let heading = NSStackView(views: [titleLabel, NSView(), close])
        valueLabel.font = .systemFont(ofSize: 18, weight: .semibold)
        valueLabel.textColor = cockpitText
        infoLabel.font = .systemFont(ofSize: 11)
        infoLabel.textColor = .secondaryLabelColor
        projectHeading.font = .systemFont(ofSize: 10, weight: .semibold)
        projectHeading.textColor = .tertiaryLabelColor
        projectStack.orientation = .vertical
        projectStack.alignment = .leading
        projectStack.spacing = 6
        let stack = NSStackView(views: [heading, valueLabel, infoLabel, chart, projectHeading, projectStack])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 14, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.wantsLayer = true
        addSubview(stack)
        heightConstraint = heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            heightConstraint,
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            heading.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            infoLabel.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            chart.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            chart.heightAnchor.constraint(equalToConstant: 140),
            projectStack.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28)
        ])
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    /// Öffnet die Grafik für ein Limit. Ist sie schon offen, wechselt nur der Inhalt.
    func show(_ metric: UsageMetric) {
        self.metric = metric
        titleLabel.stringValue = "Verlauf · " + metric.title
        valueLabel.stringValue = "Lade …"
        infoLabel.stringValue = ""
        if !isOpen {
            isOpen = true
            isHidden = false
            superview?.layoutSubtreeIfNeeded()
            fitHeight(animated: true)
        }
        // Erst öffnen, dann rechnen: die Karte soll sofort reagieren, auch wenn die Daten noch laden.
        DispatchQueue.main.async { [weak self] in self?.refresh() }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refresh() }
        }
    }

    /// Passt die Höhe an den aktuellen Inhalt an, damit oben nie etwas abgeschnitten wird.
    private func fitHeight(animated: Bool) {
        guard isOpen, let stack = subviews.first else { return }
        let fitted = stack.fittingSize.height
        let target = min(max(fitted, 120), 520)
        guard abs(target - heightConstraint.constant) > 0.5 else { return }
        guard animated else {
            heightConstraint.constant = target
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self.heightConstraint.animator().constant = target
        }
    }

    func hide() {
        guard isOpen else { return }
        isOpen = false
        timer?.invalidate()
        timer = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            self.heightConstraint.animator().constant = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.isOpen else { return }
            self.isHidden = true
        })
    }

    @objc private func closePressed() {
        hide()
    }

    private func refresh() {
        crossfade { self.update() }
        fitHeight(animated: true)
    }

    /// Überblendet den Inhalt sanft, wenn sich Werte oder Kennzahl ändern.
    private func crossfade(_ change: () -> Void) {
        if let layer = subviews.first?.layer {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.35
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(fade, forKey: "crossfade")
        }
        change()
    }

    private func update() {
        switch metric {
        case .fiveHour, .sevenDay:
            refreshLimit()
        case .context:
            refreshContext()
        }
    }

    private func refreshLimit() {
        projectHeading.isHidden = false
        let limits = UsageLimits.latest
        guard let limit = metric == .fiveHour ? limits.fiveHour : limits.sevenDay, !limit.isOver else {
            let isReset = (metric == .fiveHour ? limits.fiveHour : limits.sevenDay) != nil
            valueLabel.stringValue = isReset ? "Zurückgesetzt" : "Keine Daten"
            infoLabel.stringValue = isReset ? "Neue Werte kommen mit der nächsten Anfrage." : "Die Statusline hat noch keine Werte geliefert."
            return
        }
        let length: TimeInterval = metric == .fiveHour ? 5 * 3600 : 7 * 86400
        let now = Date()
        let start = limit.resetsAt.addingTimeInterval(-length)
        let elapsedHours = max(now.timeIntervalSince(start) / 3600, 0.1)
        let percent = limit.percent
        valueLabel.stringValue = "\(Int(percent.rounded())) % verbraucht"

        // Im Zeitraum steigt der Verbrauch nur. Kleinere Werte stammen aus der Zeit, als ruhende Tabs alte Stände gemeldet haben.
        var highest = 0.0
        let samples = UsageHistory.samples(since: start).compactMap { sample -> (time: Date, value: Double)? in
            guard let value = metric == .fiveHour ? sample.five : sample.seven else { return nil }
            highest = min(max(highest, value), percent)
            return (sample.time, highest)
        }
        var lines: [String] = []
        let average = percent / elapsedHours
        lines.append("Im Schnitt \(Self.number(average)) % pro Stunde.")
        if let older = samples.last(where: { $0.time <= now.addingTimeInterval(-1800) }) {
            let recent = (percent - older.value) / 0.5
            lines.append("In den letzten 30 Minuten \(Self.number(recent)) % pro Stunde" + (recent > average * 1.2 ? ", deutlich über dem Schnitt." : "."))
        }
        var projection: (from: Date, fromValue: Double, to: Date, toValue: Double)?
        if elapsedHours >= length / 3600 * 0.05 {
            let atReset = average * (length / 3600)
            lines.append(atReset >= 100 ? "Hochrechnung zum Reset: \(Int(atReset.rounded())) %. Das Limit wird vorher erreicht." : "Hochrechnung zum Reset: \(Int(atReset.rounded())) %.")
            projection = (now, percent, limit.resetsAt, atReset)
        }
        infoLabel.stringValue = lines.joined(separator: " ")
        chart.configure(points: samples, start: start, end: limit.resetsAt, projection: projection, timeFormat: metric == .sevenDay ? "EE HH:mm" : "HH:mm")
        refreshProjects(since: start, now: now, elapsedHours: elapsedHours)
    }

    private func refreshProjects(since start: Date, now: Date, elapsedHours: Double) {
        projectStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let entries = ProjectUsage.entries(since: start)
        let total = max(entries.reduce(0) { $0 + $1.tokens }, 1)
        var totals: [String: Int] = [:]
        for entry in entries { totals[entry.project, default: 0] += entry.tokens }
        var recent: [String: Int] = [:]
        for entry in entries where entry.time >= now.addingTimeInterval(-1800) { recent[entry.project, default: 0] += entry.tokens }
        let rows = totals.sorted { $0.value > $1.value }.prefix(8)
        if rows.isEmpty {
            projectStack.addArrangedSubview(Self.caption("Noch kein Verbrauch in diesem Zeitraum."))
            return
        }
        for (project, tokens) in rows {
            let averageRate = Double(tokens) / elapsedHours
            let recentRate = Double(recent[project] ?? 0) / 0.5
            var detail = "\(Int((Double(tokens) / Double(total) * 100).rounded())) %"
            var hot = false
            if recentRate > 0, averageRate > 0 {
                let ratio = recentRate / averageRate
                detail += " · \(Self.number(ratio))×"
                hot = ratio > 1.2
            }
            projectStack.addArrangedSubview(Self.projectRow(name: project, fraction: Double(tokens) / Double(total),
                                                            detail: detail, hot: hot))
        }
    }

    private func refreshContext() {
        let now = Date()
        let tab = UsageLimits.visibleTab
        // Nur dieses Projekt. Der Kontext anderer Tabs hat in dieser Kurve nichts zu suchen.
        let samples = UsageHistory.samples(since: now.addingTimeInterval(-86400)).filter { $0.cwd == tab?.cwd }
        let points = samples.compactMap { sample -> (time: Date, value: Double)? in sample.context.map { (sample.time, $0) } }
        valueLabel.stringValue = tab?.contextPercent.map { "\(Int($0.rounded())) % belegt" } ?? "Keine Daten"
        infoLabel.stringValue = "Tokens in diesem Tab: \(tab?.tokensText ?? "–"). Verlauf der letzten 24 Stunden."
        chart.configure(points: points, start: now.addingTimeInterval(-86400), end: now, projection: nil, timeFormat: "HH:mm", showsStartLabel: false)
        projectStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        projectStack.addArrangedSubview(Self.caption("Der Kontext gehört zur aktiven Sitzung. Die Projektaufteilung gibt es nur bei den Limits."))
        projectHeading.isHidden = true
    }

    private static func caption(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .tertiaryLabelColor
        return label
    }

    private static func projectRow(name: String, fraction: Double, detail: String, hot: Bool) -> NSStackView {
        let title = NSTextField(labelWithString: name)
        title.font = .systemFont(ofSize: 12)
        title.textColor = cockpitText
        title.lineBreakMode = .byTruncatingMiddle
        title.widthAnchor.constraint(equalToConstant: 150).isActive = true
        let bar = UsageBar()
        bar.fraction = CGFloat(fraction)
        bar.heightAnchor.constraint(equalToConstant: 6).isActive = true
        let value = NSTextField(labelWithString: detail)
        value.font = .systemFont(ofSize: 11)
        value.textColor = hot ? .systemOrange : .secondaryLabelColor
        value.alignment = .right
        value.widthAnchor.constraint(equalToConstant: 110).isActive = true
        let row = NSStackView(views: [title, bar, value])
        row.spacing = 10
        return row
    }

    private static func number(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.maximumFractionDigits = 1
        return formatter.string(from: NSNumber(value: value)) ?? "0"
    }
}

/// Verlaufsdiagramm: Linie der Messwerte, gestrichelt die Hochrechnung bis zum Reset, rot die 100-Prozent-Grenze.
final class UsageChartView: NSView {
    private var points: [(time: Date, value: Double)] = []
    private var start = Date()
    private var end = Date()
    private var projection: (from: Date, fromValue: Double, to: Date, toValue: Double)?
    private var timeFormat = "HH:mm"
    private var showsStartLabel = true

    func configure(points: [(time: Date, value: Double)], start: Date, end: Date,
                   projection: (from: Date, fromValue: Double, to: Date, toValue: Double)?, timeFormat: String,
                   showsStartLabel: Bool = true) {
        self.showsStartLabel = showsStartLabel
        self.points = points
        self.start = start
        self.end = end
        self.projection = projection
        self.timeFormat = timeFormat
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(0.03).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        let plot = NSRect(x: 44, y: 26, width: bounds.width - 60, height: bounds.height - 48)
        let highest = max(100, points.map(\.value).max() ?? 0, projection.map { max($0.fromValue, $0.toValue) } ?? 0)
        let span = max(end.timeIntervalSince(start), 1)
        func x(_ date: Date) -> CGFloat {
            plot.minX + CGFloat(min(max(date.timeIntervalSince(start) / span, 0), 1)) * plot.width
        }
        func y(_ value: Double) -> CGFloat {
            plot.minY + CGFloat(value / highest) * plot.height
        }
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.tertiaryLabelColor]

        for level in stride(from: 0.0, through: highest, by: 25) {
            let grid = NSBezierPath()
            grid.move(to: NSPoint(x: plot.minX, y: y(level)))
            grid.line(to: NSPoint(x: plot.maxX, y: y(level)))
            grid.lineWidth = 1
            (level == 100 ? NSColor.systemRed.withAlphaComponent(0.6) : NSColor.white.withAlphaComponent(0.08)).setStroke()
            grid.stroke()
            ("\(Int(level)) %" as NSString).draw(at: NSPoint(x: 6, y: y(level) - 6), withAttributes: small)
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.dateFormat = timeFormat
        let startText = formatter.string(from: start) as NSString
        let endText = formatter.string(from: end) as NSString
        if showsStartLabel { startText.draw(at: NSPoint(x: plot.minX, y: 6), withAttributes: small) }
        endText.draw(at: NSPoint(x: plot.maxX - endText.size(withAttributes: small).width, y: 6), withAttributes: small)

        if points.isEmpty {
            let note = "Noch keine Messwerte. Der Verlauf wird ab jetzt jede Minute aufgezeichnet." as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]
            let size = note.size(withAttributes: attributes)
            note.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attributes)
        }

        if points.count >= 2 {
            let line = NSBezierPath()
            for (index, point) in points.enumerated() {
                let position = NSPoint(x: x(point.time), y: y(point.value))
                if index == 0 { line.move(to: position) } else { line.line(to: position) }
            }
            let area = line.copy() as! NSBezierPath
            if let last = points.last {
                area.line(to: NSPoint(x: x(last.time), y: plot.minY))
                area.line(to: NSPoint(x: x(points[0].time), y: plot.minY))
                area.close()
                cockpitAccent.withAlphaComponent(0.15).setFill()
                area.fill()
            }
            line.lineWidth = 2
            cockpitAccent.setStroke()
            line.stroke()
        }

        if let projection {
            let dashed = NSBezierPath()
            dashed.move(to: NSPoint(x: x(projection.from), y: y(projection.fromValue)))
            dashed.line(to: NSPoint(x: x(projection.to), y: y(projection.toValue)))
            dashed.lineWidth = 2
            dashed.setLineDash([5, 4], count: 2, phase: 0)
            NSColor.systemOrange.setStroke()
            dashed.stroke()

            // Schnittpunkt der Hochrechnung mit 100 %: gestrichelt nach unten zur Zeitachse, dort Wochentag und Uhrzeit.
            if projection.fromValue < 100, projection.toValue >= 100 {
                let fraction = (100 - projection.fromValue) / (projection.toValue - projection.fromValue)
                let when = projection.from.addingTimeInterval(fraction * projection.to.timeIntervalSince(projection.from))
                let xLimit = x(when)
                let drop = NSBezierPath()
                drop.move(to: NSPoint(x: xLimit, y: y(100)))
                drop.line(to: NSPoint(x: xLimit, y: plot.minY))
                drop.lineWidth = 1.5
                drop.setLineDash([4, 3], count: 2, phase: 0)
                NSColor.systemOrange.setStroke()
                drop.stroke()

                let weekdayFormatter = DateFormatter()
                weekdayFormatter.locale = Locale(identifier: "de_DE")
                weekdayFormatter.dateFormat = "EE HH:mm"
                let limitText = weekdayFormatter.string(from: when) as NSString
                let labelAttributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor]
                let labelWidth = limitText.size(withAttributes: labelAttributes).width
                // Der Text bleibt zwischen den Beschriftungen am Rand, damit sie sich nicht überdecken.
                let leftBound = plot.minX + (showsStartLabel ? startText.size(withAttributes: small).width + 8 : 0)
                let rightBound = plot.maxX - endText.size(withAttributes: small).width - 8 - labelWidth
                var left = xLimit - labelWidth / 2
                if leftBound <= rightBound { left = min(max(left, leftBound), rightBound) }
                limitText.draw(at: NSPoint(x: left, y: 6), withAttributes: labelAttributes)
            }
        }
    }
}

/// Balken mit Anteil, etwa der Verbrauch eines Projekts.
final class UsageBar: NSView {
    var fraction: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(0.08).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
        let filled = NSRect(x: 0, y: 0, width: bounds.width * min(max(fraction, 0), 1), height: bounds.height)
        cockpitAccent.setFill()
        NSBezierPath(roundedRect: filled, xRadius: 3, yRadius: 3).fill()
    }
}
