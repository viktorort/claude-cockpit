import AppKit
import AVFoundation
import Speech
import SwiftTerm

/// Optik wie in der Dateiablage: Nachtblau mit hellblauem Akzent.
let cockpitBackground = NSColor(red: 0.035, green: 0.05, blue: 0.1, alpha: 1)
let cockpitText = NSColor(calibratedWhite: 0.92, alpha: 1)
let cockpitAccent = NSColor(red: 0.36, green: 0.76, blue: 1.0, alpha: 1)
let cockpitIndigo = NSColor(red: 0.36, green: 0.42, blue: 1.0, alpha: 1)
/// Alles auf dieser Stufe gibt nach, wenn das Fenster schmaler gezogen wird. Ab 490 hält eine Vorgabe das Ziehen auf.
let yieldsToWindow = NSLayoutConstraint.Priority(480)

/// Gibt einer Ansicht den Kartenlook: leicht blau getönt, feiner Rand, runde Ecken.
func styleAsCard(_ view: NSView, radius: CGFloat = 10) {
    view.wantsLayer = true
    view.layer?.backgroundColor = NSColor.clear.cgColor
    view.layer?.borderColor = cockpitAccent.withAlphaComponent(0.14).cgColor
    view.layer?.borderWidth = 0
    view.layer?.cornerRadius = radius
    view.layer?.cornerCurve = .continuous
    view.layer?.masksToBounds = true
}

/// Fensterhintergrund: oben fast schwarz, unten Nachtblau.
final class GradientView: NSView {
    private let gradient = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        gradient.colors = [NSColor(red: 0.02, green: 0.025, blue: 0.05, alpha: 1).cgColor,
                           NSColor(red: 0.06, green: 0.09, blue: 0.2, alpha: 1).cgColor]
        // Im Layer von AppKit liegt y = 0 unten.
        gradient.startPoint = CGPoint(x: 0.5, y: 1)
        gradient.endPoint = CGPoint(x: 0.5, y: 0)
        layer?.addSublayer(gradient)
    }

    required init?(coder: NSCoder) { fatalError("nicht unterstützt") }

    override func layout() {
        super.layout()
        gradient.frame = bounds
    }
}

/// Gelber Streifen, der einen Suchtreffer im Terminal markiert. Lässt Mausklicks durch.
final class FlashView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.4).cgColor
        layer?.cornerRadius = 3
    }

    required init?(coder: NSCoder) { fatalError("nicht unterstützt") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Suchleiste über dem Terminal: Enter springt zum älteren Treffer, Umschalt + Enter zum neueren, Esc schließt.
final class TerminalSearchBar: NSView, NSTextFieldDelegate {
    let field = NSTextField()
    private let countLabel = NSTextField(labelWithString: "")
    var onChange: ((String) -> Void)?
    var onStep: ((Int) -> Void)?
    var onClose: (() -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = cockpitBackground.withAlphaComponent(0.97).cgColor
        layer?.borderColor = cockpitAccent.withAlphaComponent(0.35).cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = 8
        field.placeholderString = "Im Verlauf suchen"
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = cockpitText
        field.font = .systemFont(ofSize: 12)
        field.delegate = self
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .tertiaryLabelColor
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        let icon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = cockpitAccent
        let row = NSStackView(views: [icon, field, countLabel,
                                      makeButton("chevron.up", "Älterer Treffer (Enter)", #selector(older)),
                                      makeButton("chevron.down", "Neuerer Treffer (Umschalt + Enter)", #selector(newer)),
                                      makeButton("xmark", "Schließen (Esc)", #selector(close))])
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("nicht unterstützt") }

    private func makeButton(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
        let button = NSButton()
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        button.isBordered = false
        button.contentTintColor = cockpitAccent
        button.toolTip = tip
        button.target = self
        button.action = action
        return button
    }

    @objc private func older() { onStep?(-1) }
    @objc private func newer() { onStep?(1) }
    @objc private func close() { onClose?() }

    func showStatus(current: Int, count: Int, hasQuery: Bool) {
        if !hasQuery { countLabel.stringValue = "" } else if count == 0 { countLabel.stringValue = "kein Treffer" } else {
            countLabel.stringValue = "\(current + 1) von \(count)"
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        onChange?(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            onStep?(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? 1 : -1)
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            onClose?()
            return true
        }
        return false
    }
}

/// Terminal, das Pfade aus Claudes Antworten selbst öffnet: Datei im Standardprogramm, sonst der Ordner im Finder.
final class CockpitTerminalView: LocalProcessTerminalView {
    /// Ordner der Sitzung. Relative Pfade wie „Notizen/Datei.md“ beziehen sich darauf.
    var baseFolder: String?
    private let flash = FlashView()

    /// SwiftTerm gibt den Puffer nicht öffentlich frei, deshalb der Zugriff auf die Terminal-Engine über Reflection.
    private func engine() -> Terminal? {
        var mirror: Mirror? = Mirror(reflecting: self)
        while let current = mirror {
            for child in current.children where child.label == "terminal" {
                if let engine = child.value as? Terminal { return engine }
            }
            mirror = current.superclassMirror
        }
        return nil
    }

    /// Die letzten beschriebenen Zeilen des Bildschirms. In einem frischen Tab stehen sie weit oben, nicht am unteren Rand.
    func lastLines(_ count: Int) -> [String] {
        guard let engine = engine() else { return [] }
        let lines = (0..<engine.rows).compactMap { engine.getLine(row: $0)?.translateToString(trimRight: true) }
        return Array(lines.filter { !$0.isEmpty }.suffix(count))
    }

    /// Alle Zeilen des Verlaufs inklusive Scrollback, die älteste zuerst.
    func historyLines() -> [String] {
        guard let engine = engine() else { return [] }
        var lines: [String] = []
        var row = 0
        var started = false
        while row < 500_000 {
            if let line = engine.getScrollInvariantLine(row: row) {
                started = true
                lines.append(line.translateToString(trimRight: true))
            } else if started {
                break
            }
            row += 1
        }
        return lines
    }

    /// Scrollt die Zeile in die Mitte und lässt sie kurz aufleuchten.
    func reveal(line index: Int, column: Int, length: Int) {
        guard let engine = engine() else { return }
        let rows = max(1, engine.rows)
        scrollTo(row: max(0, index - rows / 2))
        let visible = index - engine.buffer.yDisp
        guard visible >= 0, visible < rows else { return }
        let cellHeight = bounds.height / CGFloat(rows)
        let cellWidth = bounds.width / CGFloat(max(1, engine.cols))
        if flash.superview == nil { addSubview(flash) }
        flash.frame = NSRect(x: CGFloat(column) * cellWidth, y: bounds.height - CGFloat(visible + 1) * cellHeight,
                             width: max(CGFloat(length) * cellWidth, 12), height: cellHeight)
        flash.layer?.removeAllAnimations()
        flash.alphaValue = 1
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 2.5
            flash.animator().alphaValue = 0
        }
    }

    override func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        let fm = FileManager.default
        var path = NSString(string: link).expandingTildeInPath
        if path.hasPrefix("file://"), let url = URL(string: path) { path = url.path }
        if !path.hasPrefix("/"), !path.hasPrefix("http"), let baseFolder {
            path = baseFolder + "/" + path
        }
        if let url = URL(string: link), let scheme = url.scheme, scheme != "file", !fm.fileExists(atPath: path) {
            NSWorkspace.shared.open(url)
            return
        }
        // Satzzeichen am Ende und Zeilenangaben wie „:12“ gehören nicht zum Pfad.
        var candidate = path
        while !candidate.isEmpty, !fm.fileExists(atPath: candidate) {
            if let range = candidate.range(of: #":[0-9]+(:[0-9]+)?$"#, options: .regularExpression) {
                candidate.removeSubrange(range)
            } else if let last = candidate.last, ".,;:)\"'»".contains(last) {
                candidate.removeLast()
            } else {
                break
            }
        }
        if fm.fileExists(atPath: candidate) {
            NSWorkspace.shared.open(URL(fileURLWithPath: candidate))
            return
        }
        // Leerzeichen im Namen bricht den erkannten Link ab: „Ordner/AMEFA“ ist der Anfang von „Ordner/AMEFA Vertrieb.md“.
        let directory = (candidate as NSString).deletingLastPathComponent
        let prefix = (candidate as NSString).lastPathComponent
        if !prefix.isEmpty, let names = try? fm.contentsOfDirectory(atPath: directory) {
            let matches = names.filter { $0.precomposedStringWithCanonicalMapping.hasPrefix(prefix) }
            if matches.count == 1, let name = matches.first {
                NSWorkspace.shared.open(URL(fileURLWithPath: directory + "/" + name))
                return
            }
        }
        // Die Datei gibt es nicht mehr: wenigstens der Ordner darum öffnet sich.
        let parent = (candidate as NSString).deletingLastPathComponent
        if fm.fileExists(atPath: parent) { NSWorkspace.shared.open(URL(fileURLWithPath: parent)) } else { NSSound.beep() }
    }
}

extension Notification.Name {
    static let readAloudChanged = Notification.Name("readAloudChanged")
    static let projectListToggled = Notification.Name("projectListToggled")
}

/// Liest die letzte fertige Antwort aus dem Verlauf, den Claude selbst schreibt (~/.claude/projects).
enum Transcript {
    private static var cache: [String: (modified: Date, result: (id: String, text: String, duration: TimeInterval)?)] = [:]
    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    /// Die letzte Antwort, sobald Claude den Zug beendet hat. Die Dauer reicht von der Eingabe bis zur Antwort.
    static func lastFinishedAnswer(folder: String, sessionId: String) -> (id: String, text: String, duration: TimeInterval)? {
        let encoded = folder.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "-" }.joined()
        let path = NSHomeDirectory() + "/.claude/projects/" + encoded + "/" + sessionId + ".jsonl"
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        guard let modified = attributes?[.modificationDate] as? Date else { return nil }
        if let cached = cache[path], cached.modified == modified { return cached.result }
        let result = parse(path)
        cache[path] = (modified, result)
        return result
    }

    private static var contextCache: [String: (modified: Date, tokens: Int?)] = [:]

    /// Tokens im Kontext laut letzter Antwort. Nach einer Zusammenfassung stimmt die alte Zahl nicht mehr, dann gibt es keine.
    static func lastContextTokens(path: String) -> Int? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        guard let modified = attributes?[.modificationDate] as? Date else { return nil }
        if let cached = contextCache[path], cached.modified == modified { return cached.tokens }
        let tokens = parseContextTokens(path)
        contextCache[path] = (modified, tokens)
        return tokens
    }

    private static func parseContextTokens(_ path: String) -> Int? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let size = handle.seekToEndOfFile()
        handle.seek(toFileOffset: size > 1_000_000 ? size - 1_000_000 : 0)
        let text = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
        for line in text.split(separator: "\n").reversed() {
            if line.contains("\"compact_boundary\"") { return nil }
            guard line.contains("\"usage\""),
                  let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  object["type"] as? String == "assistant", object["isSidechain"] as? Bool != true,
                  let usage = (object["message"] as? [String: Any])?["usage"] as? [String: Any] else { continue }
            return ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"].reduce(0) { $0 + (usage[$1] as? Int ?? 0) }
        }
        return nil
    }

    private static func parse(_ path: String) -> (id: String, text: String, duration: TimeInterval)? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let size = handle.seekToEndOfFile()
        handle.seek(toFileOffset: size > 3_000_000 ? size - 3_000_000 : 0)
        let text = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
        var answer: (id: String, text: String, end: Date?)?
        for line in text.split(separator: "\n").reversed() {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let type = object["type"] as? String, type == "user" || type == "assistant" else { continue }
            let stamp = (object["timestamp"] as? String).flatMap { isoFormatter.date(from: $0) }
            guard let found = answer else {
                guard type == "assistant", let message = object["message"] as? [String: Any],
                      message["stop_reason"] as? String == "end_turn",
                      let content = message["content"] as? [[String: Any]] else { return nil }
                let answerText = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
                guard !answerText.isEmpty else { return nil }
                answer = (object["uuid"] as? String ?? "", answerText, stamp)
                continue
            }
            // Die Eingabe, auf die geantwortet wurde, ist die letzte echte Nachricht davor, kein Werkzeug-Ergebnis.
            if type == "user", let message = object["message"] as? [String: Any], message["content"] is String {
                let duration = found.end.flatMap { end in stamp.map { end.timeIntervalSince($0) } } ?? 0.0
                return (found.id, found.text, duration)
            }
        }
        return answer.map { ($0.id, $0.text, 0.0) }
    }
}

/// Liest Text mit der Piper-Stimme vor. Alles läuft lokal, Stimme und Programm liegen in Application Support.
final class Speaker {
    static let shared = Speaker()
    private var speechProcess: Process?
    private var playProcess: Process?
    private var current = 0

    private static var supportFolder: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path + "/ClaudeCockpit"
    }

    /// Ohne Markdown, Codeblöcke und Links, und lange Antworten nach dem letzten Satz vor 1500 Zeichen gekürzt.
    static func speechText(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "```[\\s\\S]*?```", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "https?://\\S+", with: "Link", options: .regularExpression)
        text = text.replacingOccurrences(of: "[*_#`>|]", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespaces)
        if text.count > 1500 {
            let prefix = String(text.prefix(1500))
            text = prefix.range(of: ". ", options: .backwards).map { String(prefix[..<$0.upperBound]) } ?? prefix
        }
        return text
    }

    func speak(_ text: String) {
        stop()
        let clean = Self.speechText(text)
        let piper = Self.supportFolder + "/piper-venv/bin/piper"
        let model = Self.supportFolder + "/voices/de_DE-thorsten-high.onnx"
        guard !clean.isEmpty, FileManager.default.fileExists(atPath: piper), FileManager.default.fileExists(atPath: model) else { return }
        let textFile = NSTemporaryDirectory() + "cockpit-speech.txt"
        let wav = NSTemporaryDirectory() + "cockpit-speech.wav"
        do { try clean.write(toFile: textFile, atomically: true, encoding: .utf8) } catch { return }
        current += 1
        let token = current
        let process = Process()
        process.executableURL = URL(fileURLWithPath: piper)
        process.arguments = ["--model", model, "--output_file", wav]
        process.standardInput = FileHandle(forReadingAtPath: textFile)
        process.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                guard let self, token == self.current, finished.terminationStatus == 0 else { return }
                self.play(wav)
            }
        }
        do {
            try process.run()
            speechProcess = process
        } catch {
            NSSound.beep()
        }
    }

    private func play(_ file: String) {
        let player = Process()
        player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        player.arguments = [file]
        try? player.run()
        playProcess = player
    }

    func stop() {
        current += 1
        speechProcess?.terminate()
        playProcess?.terminate()
        speechProcess = nil
        playProcess = nil
    }
}

/// Einstellungen der App (ClaudeCockpit > Einstellungen … oder ⌘,).
final class SettingsWindow: NSObject {
    private static var shared: SettingsWindow?
    static let doneSoundKey = "doneSound"
    static let doneSoundOptions = ["Aus", "Tink", "Pop", "Ping", "Morse", "Bottle", "Glass"]
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 246),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let picker = NSPopUpButton()
    private let autoPairBox = NSButton(checkboxWithTitle: "Schreibhilfen im Eingabefeld", target: nil, action: nil)

    static func show() {
        let settings = shared ?? SettingsWindow()
        shared = settings
        settings.window.makeKeyAndOrderFront(nil)
    }

    /// Der gewählte Ton, Standard ist „Tink“.
    static var doneSound: String {
        UserDefaults.standard.string(forKey: doneSoundKey) ?? "Tink"
    }

    static func playDoneSound() {
        guard doneSound != "Aus", let sound = NSSound(named: doneSound) else { return }
        sound.stop()
        sound.play()
    }

    private override init() {
        super.init()
        let heading = NSTextField(labelWithString: "Ton bei langen Aufträgen")
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.textColor = cockpitText
        let hint = NSTextField(wrappingLabelWithString: "Ein kurzer Ton, sobald Claude einen Auftrag beendet hat, der länger als 5 Minuten gedauert hat.")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .tertiaryLabelColor
        let label = NSTextField(labelWithString: "Ton")
        label.textColor = cockpitText
        for name in Self.doneSoundOptions { picker.addItem(withTitle: name) }
        picker.selectItem(withTitle: Self.doneSound)
        picker.target = self
        picker.action = #selector(soundPicked)
        let row = NSStackView(views: [label, picker])
        row.spacing = 12
        let inputHeading = NSTextField(labelWithString: "Eingabefeld")
        inputHeading.font = heading.font
        inputHeading.textColor = cockpitText
        autoPairBox.state = AutoPair.enabled ? .on : .off
        autoPairBox.target = self
        autoPairBox.action = #selector(autoPairToggled)
        let inputHint = NSTextField(wrappingLabelWithString: "Anführungszeichen und Klammern kommen paarweise, markierter Text wird eingeschlossen. Tab springt hinter das schließende Zeichen. Enter setzt Listen fort.")
        inputHint.font = hint.font
        inputHint.textColor = hint.textColor
        let stack = NSStackView(views: [heading, hint, row, inputHeading, autoPairBox, inputHint])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(24, after: row)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            hint.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            inputHint.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40)
        ])
        window.title = "Einstellungen"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = cockpitBackground
        window.contentView = content
        window.isReleasedWhenClosed = false
        window.center()
    }

    @objc private func autoPairToggled() {
        UserDefaults.standard.set(autoPairBox.state == .on, forKey: AutoPair.enabledKey)
    }

    /// Beim Auswählen wird der Ton einmal vorgespielt.
    @objc private func soundPicked() {
        let name = picker.titleOfSelectedItem ?? "Aus"
        UserDefaults.standard.set(name, forKey: Self.doneSoundKey)
        if name != "Aus" { SettingsWindow.playDoneSound() }
    }
}

/// Gruppen der Projektliste. Nur in der App gespeichert, die Ordner auf der Festplatte bleiben, wo sie sind.
enum ProjectGroups {
    struct Group: Codable {
        var id: String
        var name: String
        var parent: String?
        var collapsed: Bool
    }

    struct Store: Codable {
        var groups: [Group] = []
        /// Projektpfad zu Gruppen-ID. Ohne Eintrag steht das Projekt in „Nicht zugeordnet“.
        var projectGroup: [String: String] = [:]
    }

    static let file = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/ClaudeCockpit/groups.json")

    static func load() -> Store {
        guard let data = try? Data(contentsOf: file), let store = try? JSONDecoder().decode(Store.self, from: data) else { return Store() }
        return store
    }

    static func save(_ store: Store) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(store) else { return }
        try? data.write(to: file, options: .atomic)
    }
}

/// Eine Sitzung: oben das Terminal mit `claude`, unten ein normales Textfeld zum Schreiben.
final class MainViewController: NSViewController {
    private let terminal = CockpitTerminalView(frame: .zero)
    private let composerScroll = NSScrollView()
    let composerCard = NSView()
    private let composer = ComposerTextView()
    private let dictation = Dictation()
    private let header = SessionHeader()
    private let micButton = MicButton()
    private let hintLabel = NSTextField(labelWithString: "")
    /// Nur sichtbar, solange eine Nachricht wartet: schickt sie sofort ab, auch wenn Claude noch arbeitet.
    private let releaseButton = NSButton(title: "Jetzt senden", target: nil, action: nil)
    private let sendButton = NSButton()
    private let screenshotButton = NSButton()
    /// Öffnet ein Terminal-Fenster im Ordner des Tabs, für Befehle, die Claude vorschlägt.
    private let terminalButton = NSButton()
    /// Kapsel links im Senden-Balken, solange ein Prompt läuft.
    private let sendCapsule = SendCapsule()
    private static let stopWidth: CGFloat = 96
    /// Linke Kante des Senden-Knopfs: rechts vom Stopp-Block, wenn der eingeblendet ist.
    private var sendButtonLeading: NSLayoutConstraint!
    /// Linke Kante des Stopp-Blocks: außerhalb des Balkens, wenn er ausgeblendet ist.
    private var sendCapsuleLeading: NSLayoutConstraint!
    private let speakerButton = NSButton()
    /// Letzte Antwort, die schon geprüft wurde, damit sie nicht zweimal vorgelesen wird.
    private var spokenAnswerId: String?
    private var answerPrimed = false
    /// Kleine graue Preisübersicht rechts neben dem Eingabefeld.
    private let priceLabel = PriceOverview()
    /// Höhe der Eingabe-Karte ohne langen Text. Mit mehr Text zieht sie sich nach oben auf.
    private static let composerBaseHeight: CGFloat = 226
    /// So hoch bleibt die Terminal-Karte mindestens, darüber scrollt das Eingabefeld.
    private static let minTerminalCardHeight: CGFloat = 180
    /// Unter dieser Breite verschwindet die Preisübersicht und die Befehlsleiste zeigt nur Symbole.
    private static let compactWidth: CGFloat = 700
    private var composerHeight: NSLayoutConstraint!
    private var composerBesidePrices: NSLayoutConstraint!
    private var composerFullWidth: NSLayoutConstraint!
    private var isCompact = false
    private var measuredSize = NSSize.zero
    /// Projektordner, in dem Claude startet. Ohne Angabe der Home-Ordner.
    var folder: String? {
        didSet { terminal.baseFolder = folder }
    }
    /// Sitzungs-ID von Claude, damit der Verlauf nach einem Neustart wieder aufgenommen werden kann.
    var sessionId = UUID().uuidString.lowercased()
    /// Feste Kennung des Tabs für die Statusline. Die Sitzungs-ID taugt dafür nicht, sie ändert sich bei /clear.
    let tabId = UUID().uuidString.lowercased()
    /// Gewähltes Modell und gewählter Aufwand, bis die Statusline sie bestätigt oder die Frist abläuft.
    var pendingModel: (choice: ModelChoice, until: Date)?
    var pendingEffort: (level: String, until: Date)?
    /// Nach der Testzeit wurde Fable in diesem Tab schon einmal auf Opus zurückgestellt.
    var fableReverted = false
    /// Der Verlauf wurde im aktuellen Cache-Zyklus schon zusammengefasst.
    var compactedThisCycle = false
    /// Setzt eine gespeicherte Sitzung fort statt eine neue zu beginnen.
    var resume = false
    /// Ordner, in dem Claude gestartet wurde. Nur dort findet `--resume` den Verlauf.
    var startFolder: String { folder ?? NSHomeDirectory() }
    /// Letzte Ausgabe von Claude und der letzte Blick des Nutzers auf diesen Tab.
    private var lastOutput: Date?
    /// Eigener Name eines Tabs, etwa „Recherche”. Ohne Namen zählt der Ordner.
    var customName: String?
    /// Wird von der Projektliste gesetzt, damit ihre Auswahl mit den Pfeiltasten im leeren Eingabefeld läuft.
    var listArrow: ((Int) -> Bool)?
    var listEnter: (() -> Bool)?
    /// Nachricht, die erst nach dem Ende von Claudes Antwort geschickt wird.
    private var queued: String?
    private var queueTimer: Timer?
    private var lastSeen = Date.distantPast
    private var dictationStart = 0
    private var dictationLength = 0
    /// Die Leertaste ist losgelassen, der Rest des Diktats kommt noch.
    private var dictationEnded = false
    /// Diktat läuft gerade. Ist es aktiv, wird das Eingabefeld nicht ohne Rücksicht geleert.
    private var isDictating = false
    /// Enter kam während des Diktats: Abschicken erst, wenn der letzte Text eingefügt ist.
    private var sendAfterDictation = false
    override func loadView() {
        let home = NSHomeDirectory()
        let env = [
            "TERM=xterm-256color",
            "COLORTERM=truecolor",
            "HOME=\(home)",
            "PATH=\(home)/.local/bin:/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin",
            "LANG=de_DE.UTF-8",
            "COCKPIT_TAB=\(tabId)"
        ]
        terminal.nativeBackgroundColor = .clear
        terminal.nativeForegroundColor = cockpitText
        terminal.startProcess(
            executable: "\(home)/.local/bin/claude",
            args: ["--settings", Self.cockpitSettings, resume ? "--resume" : "--session-id", sessionId],
            environment: env,
            currentDirectory: folder ?? home
        )

        terminal.setProcessOutputHandler { [weak self] in
            DispatchQueue.main.async { self?.lastOutput = Date() }
        }
        terminal.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        // Pfade und Links in Claudes Antworten sind unterstrichen und per Klick zu öffnen: Dateien im Standardprogramm, Ordner im Finder.
        terminal.linkHighlightMode = .hover
        composer.isRichText = false
        composer.allowsUndo = true
        composer.font = .systemFont(ofSize: 14)
        composer.textColor = cockpitText
        composer.insertionPointColor = cockpitText
        composer.placeholder = "Nachricht an Claude …"
        composer.isAutomaticQuoteSubstitutionEnabled = false
        composer.isAutomaticDashSubstitutionEnabled = false
        composer.isVerticallyResizable = true
        composer.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        composer.textContainerInset = NSSize(width: 8, height: 10)
        // Die Höhe des Felds kommt vom Layout Manager. Der Zugriff stellt das Feld gleich am Anfang darauf um, nicht erst beim Tippen.
        _ = composer.layoutManager
        // Jede Änderung zählt, auch Diktat, eingefügte Pfade und das Leeren nach dem Senden.
        NotificationCenter.default.addObserver(self, selector: #selector(composerTextEdited), name: NSTextStorage.didProcessEditingNotification, object: composer.textStorage)
        composer.onSend = { [weak self] in self?.send() }
        composer.onListArrow = { [weak self] step in self?.listArrow?(step) ?? false }
        composer.onListEnter = { [weak self] in self?.listEnter?() ?? false }
        composer.onForwardToClaude = { [weak self] keys in self?.terminal.send(txt: keys) }
        composer.onDictationStart = { [weak self] in self?.startDictation() }
        composer.onDictationStop = { [weak self] in self?.stopDictation() }
        micButton.onStart = { [weak self] in self?.startDictation() }
        micButton.onStop = { [weak self] in self?.stopDictation() }
        composerScroll.documentView = composer
        // Der Balken erscheint nur, wenn der Text höher ist als das Feld an seiner Obergrenze.
        composerScroll.hasVerticalScroller = true
        composerScroll.autohidesScrollers = true
        composerScroll.scrollerStyle = .overlay
        composerScroll.borderType = .noBorder
        composerScroll.drawsBackground = false
        composer.drawsBackground = false
        composer.minSize = NSSize(width: 0, height: 60)
        composer.autoresizingMask = [.width]
        composer.textContainer?.widthTracksTextView = true

        // Terminal als Karte: oben die Kopfzeile mit Projekt und Status, darunter Claude mit etwas Luft zum Rand.
        let terminalCard = NSView()
        styleAsCard(terminalCard, radius: 12)
        terminalCard.layer?.backgroundColor = NSColor.clear.cgColor
        let separator = NSView()
        separator.wantsLayer = true
        separator.layer?.backgroundColor = NSColor.clear.cgColor

        // Eingabe als Karte: oben das Textfeld, unten Hinweis zum Diktat und der Senden-Knopf.
        styleAsCard(composerCard, radius: 12)
        // Rahmen wie bei der Projektübersicht.
        composerCard.layer?.borderWidth = 1
        composerCard.layer?.backgroundColor = cockpitIndigo.withAlphaComponent(0.04).cgColor
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.stringValue = Self.hint
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.setContentCompressionResistancePriority(yieldsToWindow, for: .horizontal)
        sendButton.attributedTitle = NSAttributedString(string: "⌘↩  Senden", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .bold),
            .foregroundColor: cockpitAccent
        ])
        sendButton.isBordered = false
        sendButton.wantsLayer = true
        sendButton.layer?.backgroundColor = cockpitAccent.withAlphaComponent(0.1).cgColor
        // Senden als Leiste oben über die volle Breite der Karte, innerhalb des Rahmens und oben abgerundet.
        sendButton.layer?.cornerRadius = 11
        sendButton.layer?.maskedCorners = [.layerMaxXMinYCorner]
        sendButton.contentTintColor = cockpitText
        sendButton.toolTip = "Senden (⌘↩)"
        sendButton.target = self
        sendButton.action = #selector(sendPressed)
        screenshotButton.image = NSImage(systemSymbolName: "camera", accessibilityDescription: "Screenshot")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        screenshotButton.isBordered = false
        screenshotButton.contentTintColor = cockpitAccent
        screenshotButton.toolTip = "Screenshot machen, der Pfad landet im Eingabefeld"
        screenshotButton.target = self
        screenshotButton.action = #selector(screenshotPressed)
        terminalButton.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: "Terminal")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        terminalButton.isBordered = false
        terminalButton.contentTintColor = cockpitAccent
        terminalButton.toolTip = "Terminal im Ordner dieses Tabs öffnen"
        terminalButton.target = self
        terminalButton.action = #selector(terminalPressed)
        speakerButton.isBordered = false
        speakerButton.contentTintColor = cockpitAccent
        speakerButton.target = self
        speakerButton.action = #selector(speakerPressed)
        updateSpeakerIcon()
        releaseButton.isBordered = false
        releaseButton.font = .systemFont(ofSize: 11, weight: .semibold)
        releaseButton.contentTintColor = cockpitAccent
        releaseButton.isHidden = true
        releaseButton.target = self
        releaseButton.action = #selector(releasePressed)
        let toolbar = NSStackView(views: [micButton, hintLabel, releaseButton, NSView(), speakerButton, terminalButton, screenshotButton])
        toolbar.orientation = .horizontal
        toolbar.spacing = 6

        searchBar.isHidden = true
        searchBar.onChange = { [weak self] text in self?.updateSearch(text) }
        searchBar.onStep = { [weak self] step in self?.stepSearch(step) }
        searchBar.onClose = { [weak self] in self?.closeSearch() }

        // Kleine Befehlsleiste unter dem Senden-Knopf: jeder Knopf führt den Slash-Befehl sofort aus.
        for (index, entry) in Self.quickCommands.enumerated() {
            let button = NSButton()
            button.image = NSImage(systemSymbolName: entry.symbol, accessibilityDescription: entry.command)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
            button.attributedTitle = NSAttributedString(string: " " + entry.hint, attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: cockpitAccent
            ])
            button.imagePosition = .imageLeading
            button.isBordered = false
            button.contentTintColor = cockpitAccent
            button.toolTip = entry.command
            button.tag = index
            button.target = self
            button.action = #selector(quickCommandPressed(_:))
            button.setContentCompressionResistancePriority(yieldsToWindow, for: .horizontal)
            commandBar.addArrangedSubview(button)
        }
        commandBar.addArrangedSubview(NSView())
        commandBar.orientation = .horizontal
        commandBar.spacing = 10
        commandBar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)

        let root = NSView()
        for item in [terminalCard, header, separator, terminal, composerCard, composerScroll, toolbar, sendButton, priceLabel, commandBar, searchBar] {
            item.translatesAutoresizingMaskIntoConstraints = false
        }
        root.addSubview(terminalCard)
        terminalCard.addSubview(header)
        terminalCard.addSubview(separator)
        terminalCard.addSubview(terminal)
        terminalCard.addSubview(searchBar)
        root.addSubview(composerCard)
        composerCard.addSubview(composerScroll)
        composerCard.addSubview(priceLabel)
        composerCard.addSubview(toolbar)
        composerCard.addSubview(sendButton)
        composerCard.addSubview(commandBar)
        composerCard.addSubview(sendCapsule)
        sendCapsule.isHidden = true
        sendButtonLeading = sendButton.leadingAnchor.constraint(equalTo: composerCard.leadingAnchor, constant: 1)
        sendCapsuleLeading = sendCapsule.leadingAnchor.constraint(equalTo: composerCard.leadingAnchor, constant: -(Self.stopWidth + 2))
        sendCapsule.onTap = { [weak self] in self?.stopSending() }
        header.onInsertPath = { [weak self] path in self?.insertIntoComposer(path) }
        NotificationCenter.default.addObserver(self, selector: #selector(readAloudChanged), name: .readAloudChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(projectListToggled), name: .projectListToggled, object: nil)
        header.setListCollapsed(Self.listCollapsed)
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.checkForFinishedAnswer() }
        composerHeight = composerCard.heightAnchor.constraint(equalToConstant: Self.composerBaseHeight)
        composerBesidePrices = composerScroll.trailingAnchor.constraint(equalTo: priceLabel.leadingAnchor, constant: -8)
        composerFullWidth = composerScroll.trailingAnchor.constraint(equalTo: composerCard.trailingAnchor, constant: -8)
        NSLayoutConstraint.activate([
            terminalCard.topAnchor.constraint(equalTo: root.topAnchor),
            terminalCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            terminalCard.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            terminalCard.bottomAnchor.constraint(equalTo: composerCard.topAnchor, constant: -8),
            header.topAnchor.constraint(equalTo: terminalCard.topAnchor),
            header.leadingAnchor.constraint(equalTo: terminalCard.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: terminalCard.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 44),
            separator.topAnchor.constraint(equalTo: header.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: terminalCard.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: terminalCard.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
            terminal.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 8),
            terminal.leadingAnchor.constraint(equalTo: terminalCard.leadingAnchor, constant: 14),
            terminal.trailingAnchor.constraint(equalTo: terminalCard.trailingAnchor, constant: -4),
            terminal.bottomAnchor.constraint(equalTo: terminalCard.bottomAnchor, constant: -8),
            composerCard.leadingAnchor.constraint(equalTo: terminalCard.leadingAnchor),
            composerCard.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            composerCard.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            composerHeight,
            searchBar.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 10),
            searchBar.trailingAnchor.constraint(equalTo: terminalCard.trailingAnchor, constant: -18),
            searchBar.widthAnchor.constraint(equalToConstant: 330),
            searchBar.heightAnchor.constraint(equalToConstant: 30),
            commandBar.topAnchor.constraint(equalTo: sendButton.bottomAnchor, constant: 2),
            commandBar.leadingAnchor.constraint(equalTo: composerCard.leadingAnchor),
            commandBar.trailingAnchor.constraint(equalTo: composerCard.trailingAnchor),
            commandBar.heightAnchor.constraint(equalToConstant: 24),
            composerScroll.topAnchor.constraint(equalTo: commandBar.bottomAnchor, constant: 2),
            composerScroll.leadingAnchor.constraint(equalTo: composerCard.leadingAnchor, constant: 4),
            composerBesidePrices,
            composerScroll.bottomAnchor.constraint(equalTo: toolbar.topAnchor, constant: -4),
            priceLabel.topAnchor.constraint(equalTo: commandBar.bottomAnchor, constant: 10),
            priceLabel.trailingAnchor.constraint(equalTo: composerCard.trailingAnchor, constant: -14),
            toolbar.leadingAnchor.constraint(equalTo: composerCard.leadingAnchor, constant: 14),
            toolbar.trailingAnchor.constraint(equalTo: composerCard.trailingAnchor, constant: -10),
            toolbar.bottomAnchor.constraint(equalTo: composerCard.bottomAnchor, constant: -10),
            sendButtonLeading,
            sendButton.topAnchor.constraint(equalTo: composerCard.topAnchor, constant: 1),
            sendButton.trailingAnchor.constraint(equalTo: composerCard.trailingAnchor, constant: -1),
            sendButton.heightAnchor.constraint(equalToConstant: 28),
            sendCapsuleLeading,
            sendCapsule.topAnchor.constraint(equalTo: composerCard.topAnchor, constant: 1),
            sendCapsule.widthAnchor.constraint(equalToConstant: Self.stopWidth),
            sendCapsule.heightAnchor.constraint(equalTo: sendButton.heightAnchor),
        ])
        view = root
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard view.bounds.size != measuredSize else { return }
        measuredSize = view.bounds.size
        // Erst nach dem Layout-Durchlauf, weil sich dabei Vorgaben ändern.
        DispatchQueue.main.async { [weak self] in
            self?.applyCompactLayout()
            self?.updateComposerHeight()
        }
    }

    /// Schmal rückt die Preisübersicht weg, das Textfeld nimmt ihren Platz, und die Befehlsleiste zeigt nur Symbole.
    private func applyCompactLayout() {
        let compact = view.bounds.width < Self.compactWidth
        guard compact != isCompact else { return }
        isCompact = compact
        priceLabel.isHidden = compact
        composerBesidePrices.isActive = !compact
        composerFullWidth.isActive = compact
        for case let button as NSButton in commandBar.arrangedSubviews {
            button.imagePosition = compact ? .imageOnly : .imageLeading
        }
    }

    @objc private func composerTextEdited() {
        // Während der Bearbeitung darf das Layout des Texts nicht angefasst werden. Beim Diktat bleibt die Höhe stehen, sonst ruckelt das Bild pro Wort; das Ende holt setRecording nach.
        guard !isDictating else { return }
        DispatchQueue.main.async { [weak self] in self?.updateComposerHeight() }
    }

    /// Zieht die Eingabe mit dem Text nach oben auf, das Terminal wird dafür kleiner. An der Obergrenze scrollt das Feld.
    private func updateComposerHeight() {
        guard view.window != nil, let layout = composer.layoutManager, let container = composer.textContainer else { return }
        view.layoutSubtreeIfNeeded()
        layout.ensureLayout(for: container)
        let textHeight = ceil(layout.usedRect(for: container).height) + composer.textContainerInset.height * 2
        let fixedParts = composerCard.frame.height - composerScroll.frame.height
        let limit = max(Self.composerBaseHeight, view.bounds.height - Self.minTerminalCardHeight - 8)
        let target = min(max(Self.composerBaseHeight, textHeight + fixedParts), limit)
        guard abs(target - composerHeight.constant) > 0.5 else { return }
        composerHeight.constant = target
        view.layoutSubtreeIfNeeded()
        if target < limit {
            // Alles passt ins Feld, also steht der Text wieder ganz oben.
            composerScroll.contentView.scroll(to: .zero)
            composerScroll.reflectScrolledClipView(composerScroll.contentView)
        } else {
            composer.scrollRangeToVisible(composer.selectedRange())
        }
    }

    private let commandBar = NSStackView()
    private let searchBar = TerminalSearchBar()
    private var searchMatches: [(line: Int, column: Int, length: Int)] = []
    private var searchIndex = 0
    /// Einträge der Leiste: Slash-Befehle laufen sofort, „order“ und „search“ sind eigene Aktionen.
    private static let quickCommands: [(command: String, symbol: String, hint: String)] = [
        ("/resume", "clock.arrow.circlepath", "Fortsetzen"),
        ("/clear", "trash", "Leeren"),
        ("/context", "chart.pie", "Kontext"),
        ("/cost", "dollarsign.circle", "Kosten"),
        ("/rewind", "arrow.uturn.backward", "Zurück"),
        ("/help", "questionmark.circle", "Hilfe"),
        ("order", "key", "Zugang"),
        ("search", "magnifyingglass", "Suchen")
    ]

    @objc private func quickCommandPressed(_ sender: NSButton) {
        guard Self.quickCommands.indices.contains(sender.tag) else { return }
        let command = Self.quickCommands[sender.tag].command
        switch command {
        case "search": toggleSearch()
        case "order": insertOrderTemplate()
        default: runCommand(command)
        }
    }

    /// Setzt „/zugang“ samt zwei Leerzeilen ins Eingabefeld, der Cursor steht darunter. Anführungszeichen braucht der Skill nicht.
    private func insertOrderTemplate() {
        view.window?.makeFirstResponder(composer)
        composer.insertText("/zugang \n\n", replacementRange: composer.selectedRange())
    }

    /// Öffnet oder schließt die Suche im Verlauf (⌘F).
    func toggleSearch() {
        if !searchBar.isHidden {
            closeSearch()
            return
        }
        searchBar.isHidden = false
        view.window?.makeFirstResponder(searchBar.field)
        searchBar.field.selectText(nil)
        updateSearch(searchBar.field.stringValue)
    }

    private func closeSearch() {
        searchBar.isHidden = true
        focusComposer()
    }

    private func updateSearch(_ text: String) {
        let query = text.trimmingCharacters(in: .whitespaces)
        searchMatches = []
        if !query.isEmpty {
            for (index, line) in terminal.historyLines().enumerated() {
                var range = line.startIndex..<line.endIndex
                while let found = line.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: range) {
                    searchMatches.append((index, line.distance(from: line.startIndex, to: found.lowerBound),
                                          line.distance(from: found.lowerBound, to: found.upperBound)))
                    range = found.upperBound..<line.endIndex
                }
            }
        }
        searchIndex = max(0, searchMatches.count - 1)
        showSearchMatch()
        searchBar.showStatus(current: searchIndex, count: searchMatches.count, hasQuery: !query.isEmpty)
    }

    private func stepSearch(_ step: Int) {
        guard !searchMatches.isEmpty else { return }
        searchIndex = (searchIndex + step + searchMatches.count) % searchMatches.count
        showSearchMatch()
        searchBar.showStatus(current: searchIndex, count: searchMatches.count, hasQuery: true)
    }

    private func showSearchMatch() {
        guard searchMatches.indices.contains(searchIndex) else { return }
        let match = searchMatches[searchIndex]
        terminal.reveal(line: match.line, column: match.column, length: match.length)
    }

    private static let hint = "Mikrofon oder Leertaste halten zum Diktieren · Umschalt + Pfeil steuert Claude"

    @objc private func sendPressed() {
        send()
    }

    /// Auswahl mit dem Fadenkreuz wie bei ⌘⇧4. Die Datei landet im Screenshot-Ordner, ihr Pfad im Eingabefeld. Esc legt keine Datei an.
    /// Öffnet ein Terminal-Fenster in der App, im Ordner des aktuellen Tabs.
    @objc private func terminalPressed() {
        ShellWindowController.show(folder: workingFolder() ?? NSHomeDirectory())
    }

    private static var readAloudOn: Bool {
        UserDefaults.standard.bool(forKey: "readAloud")
    }

    @objc private func speakerPressed() {
        let on = !Self.readAloudOn
        UserDefaults.standard.set(on, forKey: "readAloud")
        if !on { Speaker.shared.stop() }
        NotificationCenter.default.post(name: .readAloudChanged, object: nil)
    }

    /// Die Projektliste ist eingeklappt. Gilt für alle Sitzungen.
    static var listCollapsed = false

    @objc private func projectListToggled() {
        header.setListCollapsed(Self.listCollapsed)
    }

    @objc private func readAloudChanged() {
        updateSpeakerIcon()
    }

    private func updateSpeakerIcon() {
        let on = Self.readAloudOn
        speakerButton.image = NSImage(systemSymbolName: on ? "speaker.wave.2.fill" : "speaker.slash",
                                      accessibilityDescription: "Vorlesen")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        speakerButton.toolTip = on ? "Vorlesen ist an, klicken zum Ausschalten" : "Antworten vorlesen"
    }

    /// Sobald Claude eine Antwort fertig hat: vorlesen (nur der sichtbare Tab) und bei langen Aufträgen den Ton spielen.
    private func checkForFinishedAnswer() {
        let finished = Transcript.lastFinishedAnswer(folder: startFolder, sessionId: sessionId)
        if !answerPrimed {
            answerPrimed = true
            spokenAnswerId = finished?.id
            return
        }
        guard let finished, finished.id != spokenAnswerId else { return }
        spokenAnswerId = finished.id
        if Self.readAloudOn, view.superview != nil { Speaker.shared.speak(finished.text) }
        if finished.duration >= 300 { SettingsWindow.playDoneSound() }
    }

    @objc private func screenshotPressed() {
        let path = Self.screenshotFolder + "/" + Self.screenshotName()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-x", path]
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard FileManager.default.fileExists(atPath: path) else { return }
                self?.insertIntoComposer(path)
            }
        }
        do { try process.run() } catch { NSSound.beep() }
    }

    /// Fügt den Pfad an der Cursorposition ein. Leerzeichen werden maskiert, wie beim Ziehen einer Datei ins Terminal.
    private func insertIntoComposer(_ path: String) {
        view.window?.makeFirstResponder(composer)
        let escaped = path.replacingOccurrences(of: " ", with: "\\ ")
        composer.insertText(escaped + " ", replacementRange: composer.selectedRange())
    }

    /// Der Ordner, den macOS für Screenshots eingestellt hat, sonst der Schreibtisch.
    private static var screenshotFolder: String {
        let location = UserDefaults.standard.persistentDomain(forName: "com.apple.screencapture")?["location"] as? String
        return location.map { NSString(string: $0).expandingTildeInPath }
            ?? NSSearchPathForDirectoriesInDomains(.desktopDirectory, .userDomainMask, true)[0]
    }

    /// Name wie bei macOS, z. B. „Bildschirmfoto 2026-10-28 um 19.11.59.png“.
    private static func screenshotName() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'um' HH.mm.ss"
        return "Bildschirmfoto \(formatter.string(from: Date())).png"
    }

    /// Kopfzeile über dem Terminal: Ordnername, Pfad und ob Claude gerade arbeitet.
    func showHeader(title: String, path: String?, activity: ProjectPicker.Activity) {
        header.show(title: title, path: path ?? folder ?? NSHomeDirectory(), activity: activity)
    }

    /// Statusline-Skript aus dem App-Paket, das die Limit-Daten für die Reset-Anzeige schreibt.
    private static var cockpitSettings: String {
        let script = Bundle.main.path(forResource: "cockpit-statusline", ofType: "sh") ?? ""
        return "{\"statusLine\":{\"type\":\"command\",\"command\":\"\(script)\",\"refreshInterval\":5}}"
    }

    /// Ordner, in dem Claude gerade arbeitet: das Arbeitsverzeichnis des Claude-Prozesses.
    func workingFolder() -> String? {
        let pid = terminal.process.shellPid
        guard pid > 0 else { return nil }
        let lsof = Process()
        lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        lsof.arguments = ["-a", "-p", "\(pid)", "-d", "cwd", "-Fn"]
        let pipe = Pipe()
        lsof.standardOutput = pipe
        lsof.standardError = FileHandle.nullDevice
        do { try lsof.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        lsof.waitUntilExit()
        let line = String(decoding: data, as: UTF8.self).precomposedStringWithCanonicalMapping.split(separator: "\n").first { $0.hasPrefix("n") }
        return line.map { String($0.dropFirst()) }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        focusComposer()
    }

    func focusComposer() {
        view.window?.makeFirstResponder(composer)
    }


    /// Cmd+A immer im Textfeld, nicht im Terminal.
    func selectAllInComposer() {
        focusComposer()
        composer.selectAll(nil)
    }

    /// Diktat ins Eingabefeld, solange die Leertaste gehalten wird. Der Text kommt an der Cursorposition.
    private func startDictation() {
        // Ein markierter Text wird durch das Diktat ersetzt, nicht davor geschoben.
        if composer.selectedRange().length > 0 {
            composer.replaceCharacters(in: composer.selectedRange(), with: "")
        }
        dictationStart = composer.selectedRange().location
        dictationLength = 0
        dictationEnded = false
        sendAfterDictation = false
        setRecording(true)
        dictation.onFinish = { [weak self] in
            guard let self else { return }
            self.setRecording(false)
            self.finishDictation()
            if self.sendAfterDictation {
                self.sendAfterDictation = false
                self.send()
            }
        }
        dictation.start { [weak self] transcript in
            self?.replaceDictation(with: transcript)
        }
    }

    private func replaceDictation(with text: String) {
        // Ist der Bereich inzwischen weg, etwa weil das Feld geleert wurde, wird nichts eingefügt.
        let range = NSRange(location: dictationStart, length: dictationLength)
        guard NSMaxRange(range) <= (composer.string as NSString).length else { return }
        composer.replaceCharacters(in: range, with: text)
        dictationLength = (text as NSString).length
        keepDictationInView()
    }

    /// Das Diktat-Fenster verdeckt den unteren Rand. Darum wird der Text hochgeschoben: die aktuelle Zeile steht oben im Feld.
    private func keepDictationInView() {
        guard let layout = composer.layoutManager, let container = composer.textContainer else { return }
        layout.ensureLayout(for: container)
        let glyph = max(layout.numberOfGlyphs - 1, 0)
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let clip = composerScroll.contentView
        let maxY = max(composer.frame.height - clip.bounds.height, 0)
        let y = min(max(line.minY + composer.textContainerInset.height - 8, 0), maxY)
        clip.scroll(to: NSPoint(x: 0, y: y))
        composerScroll.reflectScrolledClipView(clip)
    }

    /// Während der Aufnahme leuchten Cursor und Mikrofon rot.
    private func setRecording(_ recording: Bool) {
        isDictating = recording
        composer.insertionPointColor = recording ? .systemRed : cockpitText
        micButton.setRecording(recording)
        hintLabel.stringValue = recording ? "Diktat läuft …" : Self.hint
        hintLabel.textColor = recording ? .systemRed : .tertiaryLabelColor
        if !recording {
            // Erst nach dem Diktat die Höhe anpassen, einmal und nicht pro Wort.
            DispatchQueue.main.async { [weak self] in self?.updateComposerHeight() }
        }
    }

    /// Beendet das Diktat, egal ob per Leertaste, Maus oder Schloss.
    private func stopDictation() {
        dictationEnded = true
        setRecording(false)
        dictation.stop()
    }

    /// Nach dem Loslassen der Leertaste: Punkt und Absatz ans Diktat, außer der Text endet schon mit Satzzeichen.
    private func finishDictation() {
        guard dictationEnded else { return }
        dictationEnded = false
        dictationLength = 0
    }

    /// Claude arbeitet, wenn in den letzten 3 Sekunden Ausgabe kam. Fertig und in einem nicht angesehenen Tab heißt: es braucht dich.
    func activity(visible: Bool) -> ProjectPicker.Activity {
        guard let last = lastOutput else { return .open }
        if Date().timeIntervalSince(last) < 3 { return .working }
        return !visible && last > lastSeen ? .attention : .open
    }

    func markSeen() {
        lastSeen = Date()
    }

    /// Schickt einen Befehl wie `/model` direkt an Claude, so als hätte man ihn ins Terminal geschrieben.
    func runCommand(_ command: String) {
        terminal.send(txt: "\u{1b}[200~" + command + "\u{1b}[201~")
        terminal.send(txt: "\r")
    }

    /// Claude wartet im Terminal auf eine Antwort, etwa bei einer Berechtigung. Ein Befehl mit Enter würde sie bestätigen.
    var isAskingUser: Bool {
        let text = terminal.lastLines(8).joined(separator: "\n").lowercased()
        return ["esc to cancel", "enter to confirm", "enter to select"].contains(where: text.contains)
    }

    /// Beendet das Terminal mit `claude`, wenn der Tab geschlossen wird.
    func shutDown() {
        terminal.terminate()
    }

    /// Sendet als Paste (Bracketed Paste), damit Zeilenumbrüche nicht einzeln abgeschickt werden.
    private func send() {
        if isDictating {
            // Das Diktat läuft noch: erst stoppen, der letzte Text kommt, dann wird abgeschickt.
            sendAfterDictation = true
            stopDictation()
            return
        }
        dictation.stop()
        composer.hideSuggestions()
        let text = composer.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        composer.string = ""
        composer.needsDisplay = true
        focusComposer()
        // Arbeitet Claude noch, wird die Nachricht gehalten und erst nach dem Ende der Antwort geschickt.
        if isWorking {
            queued = queued.map { $0 + "\n\n" + text } ?? text
            showQueueHint()
            startQueueTimer()
        } else {
            deliver(text)
        }
    }

    private func deliver(_ text: String) {
        Speaker.shared.stop()
        showSendCapsule()
        terminal.send(txt: "\u{1b}[200~" + text + "\u{1b}[201~")
        // Claude verarbeitet das Einfügen, vor allem bei Bildern, einen Moment. Das Enter kommt danach, sonst geht es verloren.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.terminal.send(txt: "\r")
        }
    }

    /// Claude arbeitet, solange in den letzten 3 Sekunden Ausgabe kam.
    /// Stopp-Kapsel zeigen, sobald ein Prompt rausgeht. Nach 15 Sekunden ist die Füllung voll, dann blendet sie sich aus.
    private func showSendCapsule() {
        sendCapsule.appear()
        slideStop(in: true)
        sendCapsule.countdown(15) { [weak self] in
            self?.hideSendCapsule()
        }
    }

    /// Der Stopp-Block gleitet von links in den Senden-Balken, der Knopf rückt nach rechts. Ausblenden läuft zurück.
    private func slideStop(in shown: Bool) {
        if shown { sendCapsule.isHidden = false }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.35
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            sendCapsuleLeading.animator().constant = shown ? 1 : -(Self.stopWidth + 2)
            sendButtonLeading.animator().constant = shown ? Self.stopWidth + 1 : 1
        }, completionHandler: { [weak self] in
            guard let self, !shown, self.sendCapsuleLeading.constant < 0 else { return }
            self.sendCapsule.isHidden = true
        })
    }

    private func hideSendCapsule() {
        sendCapsule.reset()
        sendCapsule.disappear()
        slideStop(in: false)
    }

    /// Klick auf Stopp: Escape an Claude, die Kapsel verschwindet.
    private func stopSending() {
        terminal.send(txt: "\u{1b}")
        hideSendCapsule()
    }

    private var isWorking: Bool {
        guard let last = lastOutput else { return false }
        return Date().timeIntervalSince(last) < 3
    }

    private func showQueueHint() {
        hintLabel.stringValue = "Wartet auf das Ende von Claudes Antwort"
        hintLabel.textColor = cockpitAccent
        releaseButton.isHidden = false
    }

    /// Klick auf „Jetzt senden“: die wartende Nachricht geht sofort raus, ohne auf die Pause zu warten.
    @objc private func releasePressed() {
        guard let text = queued else { return }
        releaseQueue(text)
    }

    private func releaseQueue(_ text: String) {
        queued = nil
        queueTimer?.invalidate()
        queueTimer = nil
        releaseButton.isHidden = true
        hintLabel.stringValue = Self.hint
        hintLabel.textColor = .tertiaryLabelColor
        deliver(text)
    }

    private func startQueueTimer() {
        guard queueTimer == nil else { return }
        queueTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.releaseQueueIfIdle()
        }
    }

    /// Schickt die gehaltene Nachricht, sobald Claude eine Weile keine Ausgabe mehr geschrieben hat. Die 6 Sekunden überbrücken Pausen mitten in einer Antwort.
    private func releaseQueueIfIdle() {
        guard let text = queued else {
            queueTimer?.invalidate()
            queueTimer = nil
            return
        }
        guard let last = lastOutput, Date().timeIntervalSince(last) >= 6 else { return }
        releaseQueue(text)
    }
}

/// Tabs mit je einer Sitzung. Oben Plus und Projekte-Knopf, rechts die Projektliste mit den offenen Tabs, unten die Limits.
final class TabsViewController: NSViewController {
    /// Neuer Tab. Die offenen Tabs stehen in der Projektliste, eine eigene Tab-Leiste gibt es nicht mehr.
    private let addButton = NSButton()
    /// Zahnrad in der Kopfzeile der Projektliste: Leuchten und Zeilenhöhe einstellen.
    private let layoutButton = NSButton()
    private let restartButton = NSButton()
    private var restartAccessory: NSTitlebarAccessoryViewController?
    private let layoutPanel = ProjectLayoutPanel()
    /// Rechte Kante des Panels: 8 Punkt links vom Rahmen, wenn offen, sonst unter dem Rahmen versteckt.
    private var layoutPanelTrailing: NSLayoutConstraint!
    private var layoutPanelShown = false
    private var layoutMonitor: Any?
    /// Rahmen rechts: Kopfzeile mit Plus und Projekte-Knopf, darunter die Projektliste.
    private let sideCard = NSView()
    private let sideSeparator = NSView()
    private var selectedIndex = 0
    /// Ordner, in dem Claude je Tab gerade arbeitet.
    private var paths: [String?] = []
    private let content = NSView()
    // Breit genug, dass der ganze Reset-Satz („Reset in 5 Tagen, 8 Std., leer in 3 Tagen, 21 Std.“) passt.
    private let fiveHour = LimitRow(caption: "5 Stunden", reset: .hoursMinutes, windowLength: 5 * 3600, width: 290)
    private let sevenDay = LimitRow(caption: "7 Tage", reset: .daysHours, windowLength: 7 * 86400, width: 290)
    private let context = LimitRow(caption: "Kontext", reset: nil)
    private let sessionDuration = InfoCard(caption: "Dauer", width: 150)
    private let sessionCache = LimitRow(caption: "Cache", reset: nil, width: 150)
    private let choiceCard = ChoiceCard(models: ModelChoice.all.map { ChoicePill(model: $0) },
                                        efforts: ModelChoice.effortLevels.map { ChoicePill(effort: $0) })
    private let projectButton = NSButton(title: "", target: nil, action: nil)
    private let newGroupButton = NSButton()
    private let deleteGroupButton = NSButton()
    /// Untere Leiste der Projektliste, im Stil der Ebenen-Leiste von Photoshop.
    private let sideBar = NSView()
    private let sideBarStack = NSStackView()
    /// Liste, Trennlinie und untere Leiste untereinander, so kann sich die Leiste nicht verschieben.
    private let sideColumn = NSStackView()
    private let projectPicker = ProjectPicker()
    private var projectWidth: NSLayoutConstraint!
    private let chartPanel = UsageChartPanel()
    private var contentTrailing: NSLayoutConstraint!
    /// Eingeklappt: die Liste ist nur eine Kopfzeile, Terminal und Eingabe reichen bis zum rechten Rand.
    private var contentTop: NSLayoutConstraint!
    private var contentWide: NSLayoutConstraint!
    private var sideCardBottom: NSLayoutConstraint!
    private var sideCardBottomCollapsed: NSLayoutConstraint!
    private var limitsTrailing: NSLayoutConstraint!
    /// Unter dieser Fensterbreite liegt die Projektliste als Schublade über dem Terminal.
    private static let narrowWidth: CGFloat = 1040
    /// Unter dieser Fensterbreite hat die untere Leiste zwei Reihen.
    /// Die eine Reihe braucht rund 1450 Punkt: Modell und Aufwand 290, 5 Stunden und 7 Tage je 290, Kontext, Cache und Dauer.
    private static let twoRowWidth: CGFloat = 1450
    /// Ab dieser Fensterbreite haben die Karten der unteren Leiste den weiten Abstand.
    private static let fullBarWidth: CGFloat = 1700
    /// So lange wartet ein Klick auf Modell oder Aufwand auf die Bestätigung der Statusline.
    private static let pickPatience: TimeInterval = 12
    private var isNarrow = false
    private var barHasTwoRows = false
    /// Wunsch aus breiten Fenstern: Liste neben dem Terminal.
    private var listWanted = true
    /// Anteil je Projekt am 5-Stunden-Limit, alle 5 Sekunden neu berechnet.
    private var limitShares: [String: Double] = [:]
    private var drawerOpen = false
    private var drawerMonitor: Any?
    private var mainRow: NSStackView!
    private var sideRow: NSStackView!
    private var wideBar: [NSLayoutConstraint] = []
    private var narrowBar: [NSLayoutConstraint] = []
    private var sessions: [MainViewController] = []
    private var timer: Timer?
    private var statusTimer: Timer?
    /// Zählt Tabs, in denen Claude arbeitet (rot) und die deine Aufmerksamkeit brauchen (blau). Für die Menüleiste.
    var onCountsChanged: ((_ working: Int, _ attention: Int) -> Void)?

    var currentSession: MainViewController? {
        sessions.indices.contains(selectedIndex) ? sessions[selectedIndex] : nil
    }

    override func loadView() {
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Neuer Tab")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        addButton.isBordered = false
        addButton.contentTintColor = cockpitAccent
        addButton.toolTip = "Neuer Tab (⌘T)"
        addButton.target = self
        addButton.action = #selector(addPressed)
        addButton.translatesAutoresizingMaskIntoConstraints = false

        content.translatesAutoresizingMaskIntoConstraints = false

        sessionCache.addSettingsButton(target: self, action: #selector(cacheSettingsPressed(_:)))
        sessionCache.addCompactButton(target: self, action: #selector(compactPressed))
        // Modell und Aufwand werden direkt auf der Karte gewählt. Der Klick stellt Claude im aktuellen Tab um.
        choiceCard.onPickModel = { [weak self] index in self?.pick(model: ModelChoice.all[index]) }
        choiceCard.onPickEffort = { [weak self] index in self?.pick(effort: ModelChoice.effortLevels[index]) }
        // Fable hat keinen Knopf in der Reihe, sondern den gesicherten Schalter: Klappe auf, Knopf halten.
        choiceCard.fableSwitch.onLaunch = { [weak self] in self?.pick(model: .fable) ?? false }
        let limits = NSStackView(views: [choiceCard, context, fiveHour, sevenDay])
        // Cache und Dauer stehen rechts unter der Projektübersicht und sind genau so breit wie sie.
        let sideLimits = NSStackView(views: [sessionCache, sessionDuration])
        sideLimits.distribution = .fillEqually
        sideLimits.spacing = 18
        sideLimits.translatesAutoresizingMaskIntoConstraints = false
        sideLimits.setContentCompressionResistancePriority(.required, for: .horizontal)
        let sideLimitsLeading = sideLimits.leadingAnchor.constraint(equalTo: sideCard.leadingAnchor)
        sideLimitsLeading.priority = NSLayoutConstraint.Priority(999)
        limits.distribution = .fill
        // Die Reihe endet an der Kante des Terminals, mit demselben Abstand wie zur Projektübersicht oben.
        limitsTrailing = limits.trailingAnchor.constraint(equalTo: sideLimits.leadingAnchor, constant: -8)
        limitsTrailing.priority = NSLayoutConstraint.Priority(999)
        // Alle Karten gleich hoch, fest 60 Punkt, damit die Reihe ruhig aussieht und kein Text abgeschnitten wird.
        for card in limits.arrangedSubviews + sideLimits.arrangedSubviews {
            card.heightAnchor.constraint(equalToConstant: 60).isActive = true
        }
        limits.orientation = .horizontal
        limits.spacing = 18
        limits.translatesAutoresizingMaskIntoConstraints = false
        limits.setContentHuggingPriority(.required, for: .vertical)
        limits.setContentCompressionResistancePriority(.required, for: .vertical)
        // Jede Karte behält ihre volle Höhe, sonst wird eine gestaucht und der Text wird abgeschnitten.
        for card in limits.arrangedSubviews + sideLimits.arrangedSubviews {
            card.setContentCompressionResistancePriority(.required, for: .vertical)
            card.setContentHuggingPriority(.required, for: .vertical)
        }

        projectButton.setButtonType(.pushOnPushOff)
        projectButton.isBordered = false
        projectButton.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "Projekte")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        projectButton.imagePosition = .imageOnly
        projectButton.contentTintColor = cockpitAccent
        projectButton.state = .on
        projectButton.target = self
        projectButton.action = #selector(projectsPressed)
        projectButton.toolTip = "Projektliste ein- und ausblenden"
        projectButton.translatesAutoresizingMaskIntoConstraints = false
        projectPicker.onPick = { [weak self] path in
            self?.openProject(path)
            self?.closeDrawer()
        }
        projectPicker.onSelectTab = { [weak self] index in
            self?.show(index)
            self?.closeDrawer()
        }
        projectPicker.onRemove = { [weak self] index in self?.remove(tabIndex: index) }
        projectPicker.onRename = { [weak self] index in self?.renameTab(at: index) }

        let root = GradientView()
        layoutPanelTrailing = layoutPanel.trailingAnchor.constraint(equalTo: sideCard.leadingAnchor, constant: 0)
        // Im schmalen Fenster weicht das Panel nach rechts aus, statt links aus dem Fenster zu ragen.
        layoutPanelTrailing.priority = NSLayoutConstraint.Priority(999)
        styleAsCard(sideCard, radius: 12)
        // Der Rahmen bleibt bei der Projektübersicht.
        sideCard.layer?.borderWidth = 1
        // Dunkel wie das Terminal, damit der Rahmen nicht heller wirkt als die Karte daneben.
        sideCard.layer?.backgroundColor = NSColor.clear.cgColor
        sideCard.translatesAutoresizingMaskIntoConstraints = false
        sideSeparator.translatesAutoresizingMaskIntoConstraints = false
        sideSeparator.wantsLayer = true
        sideSeparator.layer?.backgroundColor = cockpitAccent.withAlphaComponent(0.1).cgColor
        layoutPanel.isHidden = true
        // Die Projektliste liegt über dem Inhalt: als Schublade deckt sie das Terminal ab, eingeklappt bleibt ihr Knopf klickbar.
        root.addSubview(content)
        root.addSubview(sideCard)
        sideCard.addSubview(addButton)
        sideCard.addSubview(layoutButton)
        layoutButton.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Einstellungen der Projektliste")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        layoutButton.isBordered = false
        layoutButton.imagePosition = .imageOnly
        layoutButton.contentTintColor = cockpitAccent
        layoutButton.toolTip = "Leuchten und Zeilenhöhe der Projektliste"
        layoutButton.target = self
        layoutButton.action = #selector(layoutPressed)
        layoutButton.translatesAutoresizingMaskIntoConstraints = false
        layoutPanel.onChange = { [weak self] in self?.projectPicker.layoutChanged() }
        fiveHour.onTitleClicked = { [weak self] in self?.toggleChart(.fiveHour) }
        sevenDay.onTitleClicked = { [weak self] in self?.toggleChart(.sevenDay) }
        context.onTitleClicked = { [weak self] in self?.toggleChart(.context) }
        let barClick = NSClickGestureRecognizer(target: self, action: #selector(barClicked(_:)))
        // Sonst hält der Erkenner das Drücken zurück, und der Fable-Schalter bekäme Klappe und Halten nicht mit.
        barClick.delaysPrimaryMouseButtonEvents = false
        limits.addGestureRecognizer(barClick)
        sideLimits.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(barClicked(_:))))
        sideCard.addSubview(projectButton)
        sideCard.addSubview(sideSeparator)
        sideCard.addSubview(projectPicker.scroll)
        // Das Panel liegt über dem Terminal, damit es nicht durchscheint.
        root.addSubview(layoutPanel)
        root.addSubview(limits)
        root.addSubview(sideLimits)
        root.addSubview(chartPanel)
        // Breite des Rahmens: 360 mit Liste, nur die Knöpfe wenn eingeklappt.
        // Untere Leiste: Gruppen, neuer Tab, Einstellungen und Projekte-Knopf in einer Reihe.
        func barButton(_ symbol: String, _ tip: String, _ target: NSButton, _ action: Selector) -> NSButton {
            target.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
            target.imagePosition = .imageOnly
            target.isBordered = false
            target.contentTintColor = cockpitAccent
            target.toolTip = tip
            target.target = self
            target.action = action
            target.widthAnchor.constraint(equalToConstant: 28).isActive = true
            target.heightAnchor.constraint(equalToConstant: 28).isActive = true
            return target
        }
        _ = barButton("folder.badge.plus", "Neue Gruppe", newGroupButton, #selector(newGroupPressed))
        _ = barButton("trash", "Gruppe löschen", deleteGroupButton, #selector(deleteGroupPressed))
        projectButton.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Projekte")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        projectButton.isBordered = false
        projectButton.contentTintColor = cockpitAccent
        projectButton.toolTip = "Projektliste ein- und ausklappen"
        projectButton.widthAnchor.constraint(equalToConstant: 28).isActive = true
        projectButton.heightAnchor.constraint(equalToConstant: 28).isActive = true
        layoutButton.widthAnchor.constraint(equalToConstant: 28).isActive = true
        layoutButton.heightAnchor.constraint(equalToConstant: 28).isActive = true
        addButton.widthAnchor.constraint(equalToConstant: 28).isActive = true
        addButton.heightAnchor.constraint(equalToConstant: 28).isActive = true
        sideBar.wantsLayer = true
        sideBar.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.04).cgColor
        sideBarStack.setViews([layoutButton, newGroupButton, addButton, NSView(), deleteGroupButton, projectButton], in: .leading)
        sideBarStack.orientation = .horizontal
        sideBarStack.distribution = .fill
        sideBarStack.spacing = 14
        sideBarStack.translatesAutoresizingMaskIntoConstraints = false
        sideBar.addSubview(sideBarStack)
        sideColumn.orientation = .vertical
        sideColumn.spacing = 0
        sideColumn.alignment = .leading
        sideColumn.distribution = .fill
        sideColumn.translatesAutoresizingMaskIntoConstraints = false
        sideColumn.setViews([sideBar, sideSeparator, projectPicker.scroll], in: .leading)
        sideCard.addSubview(sideColumn)
        projectWidth = sideCard.widthAnchor.constraint(equalToConstant: 360)
        contentTrailing = content.trailingAnchor.constraint(equalTo: sideCard.leadingAnchor, constant: -8)
        contentTop = content.topAnchor.constraint(equalTo: root.topAnchor, constant: 6)
        sideCardBottom = sideCard.bottomAnchor.constraint(equalTo: limits.topAnchor, constant: -8)
        sideCardBottomCollapsed = sideCard.bottomAnchor.constraint(equalTo: root.topAnchor, constant: 50)
        contentWide = content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8)
        contentWide.isActive = false
        sideCardBottomCollapsed.isActive = false
        // Die Karte mit Modell und Aufwand behält ihre Breite, 5 Stunden und 7 Tage füllen den Rest. Der Kontext braucht weniger Platz.
        let contextShare = context.widthAnchor.constraint(equalTo: fiveHour.widthAnchor, multiplier: 0.75)
        contextShare.priority = NSLayoutConstraint.Priority(481)
        mainRow = limits
        sideRow = sideLimits
        // Breit: eine Reihe, rechts bündig mit der Projektübersicht. Nicht zwingend, damit die App nie breiter wird als der Bildschirm.
        wideBar = [
            contextShare,
            fiveHour.widthAnchor.constraint(equalTo: sevenDay.widthAnchor),
            limitsTrailing,
            limits.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
            sideLimits.widthAnchor.constraint(greaterThanOrEqualToConstant: 318),
            sideLimitsLeading
        ]
        // Schmal: zwei Reihen über die volle Breite, oben Modell und Aufwand, unten Limits, Cache und Dauer.
        narrowBar = [
            limits.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            limits.bottomAnchor.constraint(equalTo: sideLimits.topAnchor, constant: -8),
            sideLimits.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12)
        ]
        // Unten sind alle Karten gleich breit. Die Vorgabe liegt über den Texten, sonst hielte ein langer Text seine Karte breit.
        for card in [context, sevenDay, sessionCache, sessionDuration] as [NSView] {
            let sameWidth = card.widthAnchor.constraint(equalTo: fiveHour.widthAnchor)
            sameWidth.priority = NSLayoutConstraint.Priority(485)
            narrowBar.append(sameWidth)
        }
        NSLayoutConstraint.activate(wideBar)
        NSLayoutConstraint.activate([
            contentTop,
            sideCard.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            sideCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            sideCardBottom,
            projectWidth,
            sideColumn.topAnchor.constraint(equalTo: sideCard.topAnchor),
            sideColumn.leadingAnchor.constraint(equalTo: sideCard.leadingAnchor),
            sideColumn.trailingAnchor.constraint(equalTo: sideCard.trailingAnchor),
            sideColumn.bottomAnchor.constraint(equalTo: sideCard.bottomAnchor),
            sideBar.heightAnchor.constraint(equalToConstant: 40),
            sideBarStack.leadingAnchor.constraint(equalTo: sideBar.leadingAnchor, constant: 12),
            sideBarStack.trailingAnchor.constraint(equalTo: sideBar.trailingAnchor, constant: -12),
            sideBarStack.centerYAnchor.constraint(equalTo: sideBar.centerYAnchor),
            sideSeparator.heightAnchor.constraint(equalToConstant: 1),
            projectPicker.scroll.leadingAnchor.constraint(equalTo: sideColumn.leadingAnchor),
            projectPicker.scroll.trailingAnchor.constraint(equalTo: sideColumn.trailingAnchor),
            // Das Terminal beginnt ganz oben, neben dem Rahmen.
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            contentTrailing,
            // Cache und Dauer bleiben unten rechts an ihrer Stelle, auch eingeklappt. Der Inhalt links endet davor.
            content.bottomAnchor.constraint(equalTo: limits.topAnchor, constant: -8),
            limits.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            layoutPanel.topAnchor.constraint(equalTo: sideCard.topAnchor),
            layoutPanel.widthAnchor.constraint(equalToConstant: 210),
            layoutPanelTrailing,
            layoutPanel.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 8),
            // Rechte Gruppe bündig mit der Projektübersicht, links und rechts. Im eingeklappten Zustand gibt die Mindestbreite nach.
            sideLimits.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            sideLimits.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
            // So breit wie die Projektliste, auch wenn sie eingeklappt ist.
            chartPanel.widthAnchor.constraint(equalToConstant: 360),
            chartPanel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            chartPanel.bottomAnchor.constraint(equalTo: limits.topAnchor, constant: -8)
        ])
        // Blauer Punkt oben rechts: startet die App neu.
        restartButton.image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            cockpitAccent.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        restartButton.isBordered = false
        restartButton.imagePosition = .imageOnly
        restartButton.toolTip = "App neu starten"
        restartButton.target = self
        restartButton.action = #selector(restartPressed)
        restartButton.translatesAutoresizingMaskIntoConstraints = false
        view = root
        view.autoresizingMask = [.width, .height]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        UsageLimits.clearTabs()
        restoreTabs()
        updateLimits()
        projectPicker.refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.updateLimits()
            self?.refreshTabTitles()
            self?.projectPicker.refresh()
        }
        // Status im Sekundentakt, damit „Arbeitet“ sofort erscheint.
        statusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.updateProjectMarks()
        }
    }

    /// Ist für das Projekt schon ein Tab offen, springt man dorthin. Sonst startet ein neuer Tab darin.
    func openProject(_ path: String) {
        if let index = sessions.firstIndex(where: { $0.folder == path }) {
            show(index)
        } else {
            addSession(folder: path)
        }
    }

    /// Neuer Tab. Mit Ordner startet Claude direkt in diesem Projekt.
    func addSession(folder: String? = nil, restoring saved: SavedTab? = nil) {
        let session = MainViewController()
        session.folder = folder
        session.listArrow = { [weak self] step in self?.projectPicker.moveSelection(by: step) ?? false }
        session.listEnter = { [weak self] in self?.projectPicker.openSelection() ?? false }
        if let saved {
            session.sessionId = saved.id
            session.resume = true
            session.customName = saved.name
        }
        addChild(session)
        // Neue Tabs kommen ganz nach oben. Wiederhergestellte bleiben in der gespeicherten Reihenfolge.
        let position = saved == nil ? 0 : sessions.count
        sessions.insert(session, at: position)
        paths.insert(folder, at: position)
        if saved == nil { show(0) }
        refreshTabTitles()
        saveTabs()
    }

    struct SavedTab: Codable {
        var id: String
        var folder: String?
        var name: String? = nil
    }

    private static let savedKey = "offeneTabs"

    /// Merkt sich die offenen Tabs, damit sie nach einem Neustart zurückkommen. Nur der Nutzer entfernt sie per Schließen.
    func saveTabs() {
        guard !restoring else { return }
        let list = sessions.map { SavedTab(id: $0.sessionId, folder: $0.folder, name: $0.customName) }
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: Self.savedKey)
        }
        UserDefaults.standard.set(selectedIndex, forKey: Self.savedKey + "Auswahl")
    }

    private var restoring = false

    /// Stellt gespeicherte Tabs wieder her, sofern Claude zu ihnen einen Verlauf hat. Sonst ein leerer Tab.
    private func restoreTabs() {
        let saved = UserDefaults.standard.data(forKey: Self.savedKey)
            .flatMap { try? JSONDecoder().decode([SavedTab].self, from: $0) } ?? []
        restoring = true
        for tab in saved where Self.hasHistory(tab) { addSession(folder: tab.folder, restoring: tab) }
        restoring = false
        if sessions.isEmpty {
            addSession()
        } else {
            show(0)
            saveTabs()
        }
    }

    private static func hasHistory(_ tab: SavedTab) -> Bool {
        let start = tab.folder ?? NSHomeDirectory()
        let encoded = start.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "-" }.joined()
        return FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.claude/projects/\(encoded)/\(tab.id).jsonl")
    }

    /// Wischen in der Projektliste: schließt nur den Tab, Projektordner bleiben unangetastet.
    private func remove(tabIndex: Int?) {
        guard let index = tabIndex else { return }
        // Ist es der letzte Tab, kommt vorher ein neuer nach oben und der alte rutscht auf Platz 1.
        if sessions.count == 1 {
            addSession()
            closeSession(at: 1)
        } else {
            closeSession(at: index)
        }
    }

    func closeCurrentSession() {
        closeSession(at: selectedIndex)
    }

    /// Der letzte Tab bleibt offen, damit das Fenster nicht leer wird.
    func closeSession(at index: Int) {
        guard sessions.count > 1, sessions.indices.contains(index) else { return }
        let session = sessions.remove(at: index)
        paths.remove(at: index)
        session.shutDown()
        UsageLimits.forget(tab: session.tabId)
        session.view.removeFromSuperview()
        session.removeFromParent()
        let next = index < selectedIndex ? selectedIndex - 1 : min(selectedIndex, sessions.count - 1)
        show(next)
        saveTabs()
    }

    /// Tab-Name = Ordner, in dem Claude gerade arbeitet. Die Abfrage läuft im Hintergrund.
    private func refreshTabTitles() {
        let list = sessions
        DispatchQueue.global(qos: .utility).async {
            let folders = list.map { $0.workingFolder() }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sessions.count == folders.count else { return }
                for (index, folder) in folders.enumerated() where folder != nil {
                    self.paths[index] = folder
                }
                self.renderTabs()
            }
        }
    }

    private func isProject(at index: Int) -> Bool {
        ProjectPicker.projectRoot(for: paths[index] ?? "") != nil
    }

    private func tabTitle(at index: Int) -> String {
        if let name = sessions[index].customName { return name }
        return paths[index].map { URL(fileURLWithPath: $0).lastPathComponent.precomposedStringWithCanonicalMapping } ?? "Claude \(index + 1)"
    }

    /// Öffnet ein Dialogfeld, in dem ein Tab ohne Projekt einen eigenen Namen bekommt. Leer lassen setzt den alten Namen zurück.
    func renameTab(at index: Int) {
        guard sessions.indices.contains(index) else { return }
        let alert = NSAlert()
        alert.messageText = "Tab umbenennen"
        alert.informativeText = "Leer lassen, um den Namen zurückzusetzen."
        alert.addButton(withTitle: "Sichern")
        alert.addButton(withTitle: "Abbrechen")
        let field = NSTextField(string: tabTitle(at: index))
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        sessions[index].customName = name.isEmpty ? nil : name
        saveTabs()
        updateProjectMarks()
        renderTabs()
    }

    /// Zeichnet Tab-Leiste und Kopfzeile des sichtbaren Tabs mit Namen und Status neu.
    private func renderTabs() {
        let visible = currentSession
        let tabs = sessions.enumerated().map { index, session in
            (title: tabTitle(at: index), activity: session.activity(visible: session === visible), isProject: isProject(at: index))
        }
        if let visible {
            visible.showHeader(title: tabs[selectedIndex].title, path: paths[selectedIndex], activity: tabs[selectedIndex].activity)
        }
    }

    @objc private func addPressed() {
        addSession()
    }

    /// Startet die App neu. Ein zweiter Start aktiviert nur die laufende App, falls das Beenden abgebrochen wird.
    @objc private func restartPressed() {
        // Wartet, bis diese App beendet ist, und startet sie dann neu. Nach 30 Sekunden startet es trotzdem,
        // falls das Beenden abgebrochen wurde. Dann aktiviert `open` nur die laufende App.
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "i=0; while kill -0 $PPID 2>/dev/null && [ $i -lt 150 ]; do sleep 0.2; i=$((i+1)); done; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard restartAccessory == nil, let window = view.window else { return }
        // Der Punkt steht in der Titelleiste, auf Höhe der Fensterknöpfe. Im Inhalt wäre er nicht klickbar.
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 28))
        restartButton.frame = NSRect(x: 16, y: 8, width: 12, height: 12)
        box.addSubview(restartButton)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .trailing
        accessory.view = box
        window.addTitlebarAccessoryViewController(accessory)
        restartAccessory = accessory
        NotificationCenter.default.addObserver(self, selector: #selector(applyWidth), name: NSWindow.didResizeNotification, object: window)
        applyWidth()
    }

    /// Passt Projektliste und untere Leiste an die Fensterbreite an.
    @objc private func applyWidth() {
        guard let width = view.window?.frame.width else { return }
        let spacing: CGFloat = width < Self.fullBarWidth ? 8 : 18
        mainRow.spacing = spacing
        sideRow.spacing = spacing
        let twoRows = width < Self.twoRowWidth
        if twoRows != barHasTwoRows {
            barHasTwoRows = twoRows
            applyBarRows()
        }
        let narrow = width < Self.narrowWidth
        guard narrow != isNarrow else { return }
        isNarrow = narrow
        drawerOpen = false
        applyListLayout()
    }

    /// Verteilt die Karten auf eine oder zwei Reihen. Kontext und Limits wandern zu Cache und Dauer, oben bleibt Platz für Modell und Aufwand.
    private func applyBarRows() {
        NSLayoutConstraint.deactivate(barHasTwoRows ? wideBar : narrowBar)
        let cards = [context, fiveHour, sevenDay]
        if barHasTwoRows {
            for (position, card) in cards.enumerated() {
                mainRow.removeArrangedSubview(card)
                sideRow.insertArrangedSubview(card, at: position)
            }
        } else {
            for card in cards {
                sideRow.removeArrangedSubview(card)
                mainRow.addArrangedSubview(card)
            }
        }
        NSLayoutConstraint.activate(barHasTwoRows ? narrowBar : wideBar)
    }

    @objc private func layoutPressed() {
        setLayoutPanel(!layoutPanelShown)
    }

    /// Öffnet oder schließt das Panel. Offen schließt ein Klick außerhalb des Panels und außerhalb des Zahnrads.
    private func setLayoutPanel(_ shown: Bool) {
        guard shown != layoutPanelShown else { return }
        layoutPanelShown = shown
        if shown { layoutPanel.isHidden = false }
        if shown {
            layoutMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, event.window == self.view.window else { return event }
                let point = event.locationInWindow
                let inPanel = self.layoutPanel.convert(self.layoutPanel.bounds, to: nil).contains(point)
                let onButton = self.layoutButton.convert(self.layoutButton.bounds, to: nil).contains(point)
                if !inPanel && !onButton { self.setLayoutPanel(false) }
                return event
            }
        } else {
            if let layoutMonitor { NSEvent.removeMonitor(layoutMonitor) }
            layoutMonitor = nil
        }
        // Das Panel poppt aus der oberen rechten Ecke heraus: erst kleiner, dann mit einer Feder auf volle Größe.
        view.layoutSubtreeIfNeeded()
        let frame = layoutPanel.frame
        let scale: CGFloat = 0.88
        // Skalieren um die obere rechte Ecke statt um die Mitte.
        let squeezed = CATransform3DConcat(
            CATransform3DMakeScale(scale, scale, 1),
            CATransform3DMakeTranslation((1 - scale) * (frame.maxX - frame.midX), (1 - scale) * (frame.maxY - frame.midY), 0)
        )
        let pop = CASpringAnimation(keyPath: "transform")
        pop.fromValue = NSValue(caTransform3D: shown ? squeezed : CATransform3DIdentity)
        pop.toValue = NSValue(caTransform3D: shown ? CATransform3DIdentity : squeezed)
        pop.damping = 16
        pop.stiffness = 260
        pop.duration = pop.settlingDuration
        layoutPanel.layer?.add(pop, forKey: "pop")
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layoutPanelTrailing.animator().constant = shown ? -8 : 0
            layoutPanel.animator().alphaValue = shown ? 1 : 0
        }, completionHandler: { [weak self] in
            guard let self, !self.layoutPanelShown else { return }
            self.layoutPanel.isHidden = true
        })
    }

    @objc private func newGroupPressed() {
        projectPicker.createGroup()
    }

    @objc private func deleteGroupPressed() {
        projectPicker.deleteActiveGroup()
    }

    @objc private func projectsPressed() {
        let visible = projectButton.state == .on
        if isNarrow {
            drawerOpen = visible
        } else {
            listWanted = visible
        }
        applyListLayout()
    }

    /// Stellt die Projektliste ein: neben dem Terminal, als Schublade darüber oder eingeklappt.
    private func applyListLayout() {
        let docked = listWanted && !isNarrow
        let visible = docked || drawerOpen
        projectButton.state = visible ? .on : .off
        projectPicker.scroll.isHidden = !visible
        MainViewController.listCollapsed = !docked
        NotificationCenter.default.post(name: .projectListToggled, object: nil)
        contentTrailing.isActive = docked
        contentWide.isActive = !docked
        sideCardBottom.isActive = visible
        sideCardBottomCollapsed.isActive = !visible
        // Eingeklappt bleiben nur Einstellungen und der Knopf zum Ausklappen, sonst passt die Reihe nicht in die Breite.
        newGroupButton.isHidden = !visible
        deleteGroupButton.isHidden = !visible
        addButton.isHidden = !visible
        projectWidth.constant = visible ? 360 : 96
        projectButton.contentTintColor = visible ? cockpitAccent : .secondaryLabelColor
        // Als Schublade deckt die Liste das Terminal ab.
        sideCard.layer?.backgroundColor = (drawerOpen ? cockpitBackground : NSColor.clear).cgColor
        if visible { projectPicker.refresh() }
        watchDrawerClicks()
    }

    /// Offen schließt ein Klick neben die Schublade sie wieder.
    private func watchDrawerClicks() {
        if drawerOpen, drawerMonitor == nil {
            drawerMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, event.window == self.view.window, !self.layoutPanelShown else { return event }
                if !self.sideCard.convert(self.sideCard.bounds, to: nil).contains(event.locationInWindow) {
                    self.closeDrawer()
                }
                return event
            }
        } else if !drawerOpen, let monitor = drawerMonitor {
            NSEvent.removeMonitor(monitor)
            drawerMonitor = nil
        }
    }

    private func closeDrawer() {
        guard drawerOpen else { return }
        drawerOpen = false
        applyListLayout()
    }

    /// Stellt im aktuellen Tab das Modell um. Der Knopf leuchtet sofort, die Statusline bestätigt kurz danach.
    @discardableResult
    private func pick(model: ModelChoice) -> Bool {
        guard let session = sessionForCommand() else { return false }
        session.pendingModel = (model, Date().addingTimeInterval(Self.pickPatience))
        session.runCommand("/model \(model.command)")
        showChoices(UsageLimits.visibleTab)
        refreshSoon()
        return true
    }

    /// Stellt im aktuellen Tab den Aufwand um.
    private func pick(effort level: String) {
        guard let session = sessionForCommand() else { return }
        session.pendingEffort = (level, Date().addingTimeInterval(Self.pickPatience))
        session.runCommand("/effort \(level)")
        showChoices(UsageLimits.visibleTab)
        refreshSoon()
    }

    /// Wartet Claude auf eine Antwort, würde das Enter des Befehls sie bestätigen. Dann bleibt es beim Hinweiston.
    private func sessionForCommand() -> MainViewController? {
        guard let session = currentSession, !session.isAskingUser else {
            NSSound.beep()
            return nil
        }
        return session
    }

    /// Die Statusline braucht einen Moment, bis sie den neuen Stand meldet.
    private func refreshSoon() {
        for delay in [1.5, 5.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.updateLimits() }
        }
    }

    private func show(_ requested: Int) {
        guard sessions.indices.contains(requested) else { return }
        // Die Reihenfolge der Tabs bleibt, wie sie ist. Nur neue Tabs kommen oben dazu.
        let index = requested
        content.subviews.forEach { $0.removeFromSuperview() }
        let sessionView = sessions[index].view
        sessionView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(sessionView)
        NSLayoutConstraint.activate([
            sessionView.topAnchor.constraint(equalTo: content.topAnchor),
            sessionView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sessionView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sessionView.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        ])
        selectedIndex = index
        sessions[index].markSeen()
        updateProjectMarks()
        updateLimits()
        sessions[index].focusComposer()
    }

    /// Namen der Tabs, in denen Claude gerade arbeitet.
    func workingTabTitles() -> [String] {
        sessions.enumerated().filter { $0.element.activity(visible: false) == .working }.map { tabTitle(at: $0.offset) }
    }

    /// Offene Tabs für die Liste rechts, auch Tabs ohne Projekt.
    private func updateProjectMarks() {
        let visible = currentSession
        let activities = sessions.map { $0.activity(visible: $0 === visible) }
        onCountsChanged?(activities.filter { $0 == .working }.count, activities.filter { $0 == .attention }.count)
        projectPicker.setTabs(sessions.enumerated().map { index, session in
            ProjectPicker.OpenTab(
                title: tabTitle(at: index),
                folder: session.folder,
                activity: activities[index],
                isActive: session === visible,
                share: session.folder.flatMap { ProjectUsage.share(of: $0, in: limitShares) }
            )
        })
        renderTabs()
    }

    /// Kurz vor dem Ablauf des Caches fasst der sichtbare Tab seinen Verlauf zusammen, wenn er groß und ruhig ist.
    /// Danach ist der Neuaufbau des Caches billig. Pro Cache-Zyklus höchstens einmal.
    private func autoCompactIfNeeded(_ session: UsageLimits.TabData) {
        guard let tab = currentSession else { return }
        guard let minutes = session.cacheMinutes else {
            tab.compactedThisCycle = false
            return
        }
        if minutes > CompactSettings.minutes { tab.compactedThisCycle = false }
        guard minutes <= CompactSettings.minutes, !tab.compactedThisCycle, session.contextTokens >= CompactSettings.tokens,
              tab.activity(visible: true) == .open else { return }
        tab.compactedThisCycle = true
        tab.runCommand("/compact")
    }

    /// Menü am Zahnrad: Restzeit und Kontextgröße für die automatische Zusammenfassung.
    @objc private func cacheSettingsPressed(_ sender: NSButton) {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Zusammenfassen bei Restzeit", action: nil, keyEquivalent: ""))
        for minutes in CompactSettings.minuteOptions {
            let item = NSMenuItem(title: "\(minutes) Min.", action: #selector(setCompactMinutes(_:)), keyEquivalent: "")
            item.target = self
            item.tag = minutes
            item.state = minutes == CompactSettings.minutes ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Ab Kontext von", action: nil, keyEquivalent: ""))
        for tokens in CompactSettings.tokenOptions {
            let item = NSMenuItem(title: "\(tokens / 1000)k Tokens", action: #selector(setCompactTokens(_:)), keyEquivalent: "")
            item.target = self
            item.tag = tokens
            item.state = tokens == CompactSettings.tokens ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    /// Fasst den Verlauf des sichtbaren Tabs sofort zusammen, ohne auf die Automatik zu warten.
    @objc private func compactPressed() {
        currentSession?.runCommand("/compact")
    }

    @objc private func setCompactMinutes(_ sender: NSMenuItem) {
        CompactSettings.minutes = sender.tag
    }

    @objc private func setCompactTokens(_ sender: NSMenuItem) {
        CompactSettings.tokens = sender.tag
    }

    private func toggleChart(_ metric: UsageMetric) {
        if chartPanel.isOpen && chartPanel.metric == metric {
            chartPanel.hide()
        } else {
            chartPanel.show(metric)
        }
    }

    /// Ein Klick auf die untere Leiste, aber nicht auf eine Karte, schließt die Grafik.
    @objc private func barClicked(_ gesture: NSClickGestureRecognizer) {
        guard let bar = gesture.view as? NSStackView else { return }
        let point = gesture.location(in: bar)
        if !bar.arrangedSubviews.contains(where: { $0.frame.contains(point) }) {
            chartPanel.hide()
        }
    }

    private func updateLimits() {
        // Jeder Tab hat eine eigene Datei. Die Limits gelten fürs Konto, darum zählen alle Tabs.
        let tabs = sessions.map { UsageLimits.read(tab: $0.tabId) }
        let tab = tabs.indices.contains(selectedIndex) ? tabs[selectedIndex] : nil
        let account = UsageLimits.updateAccount(from: tabs.compactMap { $0 })
        UsageLimits.visibleTab = tab
        UsageHistory.recordIfDue()
        limitShares = ProjectUsage.fiveHourShares()
        LimitWarning.check(account.fiveHour, shares: limitShares)
        fiveHour.update(account.fiveHour)
        sevenDay.update(account.sevenDay)
        context.update(percent: tab?.contextPercent, detail: tab.flatMap { $0.contextPercent == nil ? nil : $0.tokensText } ?? "Keine Daten")
        showChoices(tab)
        sessionDuration.update(tab?.duration ?? "–", detail: tab.map { "seit \($0.started)" } ?? "")
        // Der Cache lebt eine Stunde. Der Balken zeigt, wie viel davon schon vergangen ist.
        if let tab, let minutes = tab.cacheMinutes {
            sessionCache.update(
                percent: max(0, min(100, Double(60 - minutes) / 60 * 100)),
                label: "noch \(minutes) Min.",
                detail: "warm",
                color: .systemGreen
            )
        } else if tab != nil {
            sessionCache.update(percent: 100, label: "abgelaufen", detail: "kalt", color: .systemRed)
        } else {
            sessionCache.update(percent: 0, label: "–", detail: "noch keine Daten", color: .secondaryLabelColor)
        }
        if let tab { autoCompactIfNeeded(tab) }
    }

    /// Zeigt Modell und Aufwand des aktuellen Tabs. Die Faktoren gelten für das gewählte Modell.
    private func showChoices(_ tab: UsageLimits.TabData?) {
        guard let session = currentSession else { return }
        let reported = tab.flatMap { ModelChoice.matching($0.modelName) }
        if let pending = session.pendingModel, pending.choice == reported || pending.until < Date() {
            session.pendingModel = nil
        }
        if let pending = session.pendingEffort, pending.level == tab?.effortLevel || pending.until < Date() {
            session.pendingEffort = nil
        }
        let model = session.pendingModel?.choice ?? reported
        let level = session.pendingEffort?.level ?? tab?.effortLevel
        choiceCard.select(model: model.flatMap { ModelChoice.all.firstIndex(of: $0) })
        choiceCard.select(effort: level.flatMap { ModelChoice.effortLevels.firstIndex(of: $0) })
        let fableIncluded = ModelChoice.fableIncluded
        choiceCard.fableSwitch.isActive = model == .fable
        choiceCard.fableSwitch.isLocked = !fableIncluded
        // Nach der Testzeit kostet Fable Credits. Ein ruhiger Tab mit Fable wird einmal auf Opus gestellt,
        // das setzt auch den Standard für neue Sitzungen zurück.
        if reported == .fable, !fableIncluded, session.pendingModel == nil, !session.fableReverted,
           session.activity(visible: true) == .open, !session.isAskingUser, let opus = ModelChoice.matching("Opus") {
            session.fableReverted = true
            pick(model: opus)
            return
        }
        let basis = model ?? ModelChoice.matching("Opus") ?? ModelChoice.all[0]
        for (pill, step) in zip(choiceCard.effortPills, ModelChoice.effortLevels) {
            pill.show(factor: basis.factor(step), base: basis.defaultEffort)
        }
    }
}

extension ProjectPicker.Activity {
    var title: String {
        switch self {
        case .open: "Bereit"
        case .working: "Arbeitet"
        case .attention: "Aktion nötig"
        }
    }

    var color: NSColor {
        switch self {
        case .open: .systemGreen
        // Rot heißt: Claude arbeitet, jetzt nicht schließen. Blau: du bist dran.
        case .working: .systemRed
        case .attention: cockpitAccent
        }
    }
}

/// Lässt einen Punkt sanft pulsieren, solange Claude arbeitet oder dich braucht.
func setPulsing(_ view: NSView, _ on: Bool) {
    view.layer?.removeAnimation(forKey: "pulse")
    guard on else { return }
    let pulse = CABasicAnimation(keyPath: "opacity")
    pulse.fromValue = 1
    pulse.toValue = 0.25
    pulse.duration = 0.7
    pulse.autoreverses = true
    pulse.repeatCount = .infinity
    view.layer?.add(pulse, forKey: "pulse")
}

/// Runder Statuspunkt in der Farbe des Zustands.
func makeDot(size: CGFloat) -> NSView {
    let dot = NSView()
    dot.wantsLayer = true
    dot.layer?.cornerRadius = size / 2
    dot.translatesAutoresizingMaskIntoConstraints = false
    dot.widthAnchor.constraint(equalToConstant: size).isActive = true
    dot.heightAnchor.constraint(equalToConstant: size).isActive = true
    return dot
}

/// Kopfzeile über dem Terminal: Ordnersymbol, Projektname, Pfad und rechts der Status.
final class SessionHeader: NSView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let pathLabel = NSTextField(labelWithString: "")
    private let badge = StatusBadge()
    /// Öffnet ein Terminal-Fenster im Projektordner.
    private let terminalButton = NSButton()
    private var row = NSStackView()
    private let finderButton = NSButton()
    /// Fügt den Ordnerpfad ins Eingabefeld ein.
    var onInsertPath: ((String) -> Void)?
    /// Unverkürzter Ordner, den der Doppelklick auf den Projektnamen öffnet.
    private var folderPath = NSHomeDirectory()

    init() {
        super.init(frame: .zero)
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        icon.contentTintColor = cockpitAccent
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = cockpitText
        titleLabel.toolTip = "Doppelklick öffnet den Ordner"
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(yieldsToWindow, for: .horizontal)
        pathLabel.font = .systemFont(ofSize: 11)
        pathLabel.textColor = .tertiaryLabelColor
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        terminalButton.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: "Terminal")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        terminalButton.isBordered = false
        terminalButton.contentTintColor = cockpitAccent
        terminalButton.toolTip = "Terminal im Projektordner öffnen"
        terminalButton.target = self
        terminalButton.action = #selector(terminalPressed)
        finderButton.image = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")
        finderButton.image?.size = NSSize(width: 16, height: 16)
        finderButton.isBordered = false
        finderButton.toolTip = "Im Finder öffnen"
        finderButton.target = self
        finderButton.action = #selector(finderPressed)
        row = NSStackView(views: [terminalButton, finderButton, icon, titleLabel, pathLabel, NSView(), badge])
        row.spacing = 10
        row.setCustomSpacing(14, after: finderButton)
        row.setCustomSpacing(12, after: titleLabel)
        row.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        let doubleClick = NSClickGestureRecognizer(target: self, action: #selector(titleDoubleClicked))
        doubleClick.numberOfClicksRequired = 2
        addGestureRecognizer(doubleClick)
    }

    required init?(coder: NSCoder) { fatalError("nicht unterstützt") }

    func show(title: String, path: String, activity: ProjectPicker.Activity) {
        titleLabel.stringValue = title
        folderPath = path
        pathLabel.stringValue = path.precomposedStringWithCanonicalMapping.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        badge.show(activity)
    }

    /// Eingeklappte Projektliste: rechts oben liegt ihre Leiste, der Status rückt davon weg nach links.
    func setListCollapsed(_ collapsed: Bool) {
        row.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: collapsed ? 110 : 12)
    }

    @objc private func titleDoubleClicked() {
        FolderWindow.show(folderPath)
    }

    @objc private func terminalPressed() {
        ShellWindowController.show(folder: folderPath)
    }

    /// Rechtsklick auf die Kopfzeile: Aktionen rund um den Projektordner.
    override func menu(for event: NSEvent) -> NSMenu? {
        let exists = FileManager.default.fileExists(atPath: folderPath)
        let menu = NSMenu()
        func add(_ title: String, _ symbol: String, _ action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            item.isEnabled = enabled
            menu.addItem(item)
        }
        add("Im Finder öffnen", "folder", #selector(finderPressed), enabled: exists)
        add("Im Terminal öffnen", "terminal", #selector(terminalPressed), enabled: exists)
        add("Im Ordnerfenster öffnen", "rectangle.stack", #selector(folderWindowPressed), enabled: exists)
        menu.addItem(.separator())
        add("Pfad ins Eingabefeld einfügen", "text.cursor", #selector(insertPathPressed), enabled: exists)
        add("Pfad kopieren", "doc.on.doc", #selector(copyPathPressed))
        add("Ordnernamen kopieren", "textformat", #selector(copyNamePressed))
        return menu
    }

    @objc private func finderPressed() {
        NSWorkspace.shared.open(URL(fileURLWithPath: folderPath))
    }

    @objc private func folderWindowPressed() {
        FolderWindow.show(folderPath)
    }

    @objc private func insertPathPressed() {
        onInsertPath?(folderPath)
    }

    @objc private func copyPathPressed() {
        copyToPasteboard(folderPath)
    }

    @objc private func copyNamePressed() {
        copyToPasteboard(URL(fileURLWithPath: folderPath).lastPathComponent)
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Ordnerfenster innerhalb der App. Doppelklick auf einen Unterordner öffnet ihn, auf eine Datei öffnet sie sich mit dem Standardprogramm.
final class FolderWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private static var shared: FolderWindow?
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 520),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
    private let table = NSTableView()
    private let pathLabel = NSTextField(labelWithString: "")
    private let upButton = NSButton()
    private var folder = NSHomeDirectory()
    private var items: [URL] = []

    /// Zeigt den Ordner im Fenster der App. Das Fenster wird beim nächsten Aufruf wiederverwendet.
    static func show(_ path: String) {
        let browser = shared ?? FolderWindow()
        shared = browser
        browser.load(path)
        browser.window.makeKeyAndOrderFront(nil)
    }

    private override init() {
        super.init()
        upButton.image = NSImage(systemSymbolName: "chevron.up", accessibilityDescription: "Eine Ebene höher")
        upButton.isBordered = false
        upButton.contentTintColor = cockpitAccent
        upButton.target = self
        upButton.action = #selector(goUp)
        pathLabel.font = .systemFont(ofSize: 11)
        pathLabel.textColor = .tertiaryLabelColor
        pathLabel.lineBreakMode = .byTruncatingHead
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 22
        table.backgroundColor = cockpitBackground
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(rowDoubleClicked)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.registerForDraggedTypes([NSPasteboard.PasteboardType.fileURL])
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let top = NSStackView(views: [upButton, pathLabel])
        top.spacing = 8
        let content = NSView()
        for view in [top, scroll] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            top.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = cockpitBackground
        window.contentView = content
        window.isReleasedWhenClosed = false
        window.center()
    }

    private func load(_ path: String) {
        folder = path
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        items = names.filter { !$0.hasPrefix(".") }
            .map { URL(fileURLWithPath: path + "/" + $0) }
            .sorted { a, b in
                if isFolder(a) != isFolder(b) { return isFolder(a) }
                return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
            }
        window.title = (path as NSString).lastPathComponent
        pathLabel.stringValue = path.precomposedStringWithCanonicalMapping.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        upButton.isEnabled = path != "/"
        table.reloadData()
    }

    private func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    @objc private func goUp() {
        load((folder as NSString).deletingLastPathComponent)
    }

    @objc private func rowDoubleClicked() {
        let row = table.clickedRow
        guard items.indices.contains(row) else { return }
        let url = items[row]
        if isFolder(url) { load(url.path) } else { NSWorkspace.shared.open(url) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let url = items[row]
        let cell = NSTableCellView()
        let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: url.path))
        let label = NSTextField(labelWithString: url.lastPathComponent)
        label.font = .systemFont(ofSize: 12)
        label.textColor = cockpitText
        label.lineBreakMode = .byTruncatingMiddle
        for view in [icon, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        cell.imageView = icon
        cell.textField = label
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func tableView(_ tableView: NSTableView, writeRowsWith rowIndexes: IndexSet, to pboard: NSPasteboard) -> Bool {
        let urls = rowIndexes.compactMap { items[safe: $0]?.absoluteString }
        pboard.setString(urls.joined(separator: "\n"), forType: .string)
        return true
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// Status als kleine farbige Kapsel: Punkt und Text, etwa „Arbeitet“.
/// Eigenes Terminal-Fenster mit einer Shell im Ordner des Tabs, für kurze Befehle, die Claude vorschlägt.
final class ShellWindowController: NSObject {
    private static var openWindows: [ShellWindowController] = []
    private let window: NSWindow
    private let terminal: LocalProcessTerminalView

    /// Öffnet ein neues Terminal-Fenster im Ordner.
    static func show(folder: String) {
        let controller = ShellWindowController(folder: folder)
        openWindows.append(controller)
        controller.window.makeKeyAndOrderFront(nil)
    }

    private init(folder: String) {
        terminal = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 720, height: 420))
        window = NSWindow(
            contentRect: terminal.frame,
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        super.init()
        let home = NSHomeDirectory()
        terminal.nativeBackgroundColor = cockpitBackground
        terminal.nativeForegroundColor = cockpitText
        terminal.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        terminal.startProcess(
            executable: "/bin/zsh",
            args: ["-l"],
            environment: [
                "TERM=xterm-256color",
                "COLORTERM=truecolor",
                "HOME=\(home)",
                "SHELL=/bin/zsh",
                "USER=\(NSUserName())",
                "LOGNAME=\(NSUserName())",
                "PATH=\(home)/.local/bin:/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin",
                "LANG=de_DE.UTF-8"
            ],
            currentDirectory: folder
        )
        window.title = "Terminal · " + URL(fileURLWithPath: folder).lastPathComponent
        // Etwas Luft zum Fensterrand, damit der Text nicht daran klebt.
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = cockpitBackground.cgColor
        terminal.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(terminal)
        NSLayoutConstraint.activate([
            terminal.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            terminal.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
            terminal.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            terminal.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16)
        ])
        window.contentView = container
        window.backgroundColor = cockpitBackground
        window.isReleasedWhenClosed = false
        window.center()
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosed), name: NSWindow.willCloseNotification, object: window)
    }

    @objc private func windowClosed() {
        terminal.terminate()
        ShellWindowController.openWindows.removeAll { $0 === self }
    }
}

/// Symbol, das sich um seine eigene Mitte dreht. Es wird selbst gezeichnet, damit die Drehung genau in der Mitte liegt.
final class SpinningIcon: NSView {
    /// Drehwinkel in Radiant.
    var angle: CGFloat = 0 {
        didSet { needsDisplay = true }
    }
    private let symbol: NSImage?

    init(symbol name: String) {
        symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .bold).applying(.init(paletteColors: [.systemRed])))
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let symbol, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.rotate(by: angle)
        context.translateBy(x: -bounds.midX, y: -bounds.midY)
        symbol.draw(in: bounds)
        context.restoreGState()
    }
}

/// Notfall-Stopp im Senden-Balken. Die Pfeile drehen sich, und eine Füllung läuft über 15 Sekunden.
/// Danach blendet sich die Kapsel aus. Ein Klick davor bricht Claude ab.
final class SendCapsule: NSView {
    /// Geometrie wie der Senden-Balken darüber, damit die Ecken oben übereinstimmen.
    override var isFlipped: Bool { true }
    private let icon = SpinningIcon(symbol: "arrow.triangle.2.circlepath")
    private let label = NSTextField(labelWithString: "Stopp")
    private let stack = NSStackView()
    /// Füllung, geschnitten auf die Kapsel. Der Schein außen bleibt dafür sichtbar.
    private let clip = CALayer()
    private let fill = CALayer()
    private var spinTimer: Timer?
    private var run = 0
    /// Klick auf die Kapsel, bricht Claude ab.
    var onTap: (() -> Void)?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        // Nur die linke obere Ecke ist rund, rechts liegt die Naht zum Senden-Knopf. Der Rahmen wird als Linie gezeichnet, ohne rechte Seite.
        layer?.cornerRadius = 11
        layer?.maskedCorners = [.layerMinXMinYCorner]
        layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.12).cgColor
        layer?.shadowColor = NSColor.systemRed.cgColor
        layer?.shadowOffset = .zero
        layer?.shadowRadius = 8
        layer?.shadowOpacity = 0
        clip.masksToBounds = true
        clip.cornerRadius = 11
        clip.maskedCorners = [.layerMinXMinYCorner]
        layer?.addSublayer(clip)
        // Die Füllung wächst von links, daher der Ankerpunkt am linken Rand.
        fill.anchorPoint = CGPoint(x: 0, y: 0.5)
        fill.backgroundColor = NSColor.systemRed.withAlphaComponent(0.35).cgColor
        clip.addSublayer(fill)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .systemRed
        stack.orientation = .horizontal
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(label)
        addSubview(stack)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 13),
            icon.heightAnchor.constraint(equalToConstant: 13),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(tapped)))
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        clip.frame = bounds
        fill.frame = clip.bounds
        layer?.shadowPath = Self.contour(in: bounds, radius: 11, closed: true)
    }

    /// Umriss mit runder linker oberer Ecke. Oben ist hier minY, wie bei den Masken. Ohne `closed` fehlt die rechte Seite.
    private static func contour(in rect: CGRect, radius r: CGFloat, closed: Bool) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.minX, y: rect.minY + r), radius: r)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        if closed { path.closeSubpath() }
        return path
    }

    @objc private func tapped() {
        onTap?()
    }

    /// Die Pfeile drehen sich, der Schein pulsiert. Das Hineingleiten übernimmt der Senden-Balken.
    func appear() {
        run += 1
        isHidden = false
        if layer?.animation(forKey: "pulse") == nil {
            let pulse = CABasicAnimation(keyPath: "shadowOpacity")
            pulse.fromValue = 0.05
            pulse.toValue = 0.5
            pulse.duration = 1.1
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer?.add(pulse, forKey: "pulse")
        }
        startSpin()
    }

    /// Dreht das Symbol um seine eigene Mitte, etwa 1,2 Sekunden pro Umdrehung.
    private func startSpin() {
        guard spinTimer == nil else { return }
        spinTimer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.icon.angle = (self.icon.angle - 0.09).truncatingRemainder(dividingBy: 2 * .pi)
        }
    }

    private func stopSpin() {
        spinTimer?.invalidate()
        spinTimer = nil
    }

    /// Hört auf zu drehen und zu pulsieren. Das Hinausgleiten übernimmt der Senden-Balken.
    func disappear() {
        run += 1
        stopSpin()
        layer?.removeAnimation(forKey: "pulse")
        icon.angle = 0
    }

    /// Füllt die Kapsel in der gegebenen Zeit und ruft danach `done` auf, sofern nicht inzwischen neu gestartet wurde.
    func countdown(_ seconds: Double, done: @escaping () -> Void) {
        run += 1
        let current = run
        fill.removeAnimation(forKey: "fill")
        let grow = CABasicAnimation(keyPath: "transform.scale.x")
        grow.fromValue = 0
        grow.toValue = 1
        grow.duration = seconds
        grow.timingFunction = CAMediaTimingFunction(name: .linear)
        grow.fillMode = .forwards
        grow.isRemovedOnCompletion = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.run == current else { return }
            done()
        }
        fill.add(grow, forKey: "fill")
        CATransaction.commit()
    }

    /// Bricht die laufende Füllung ab, etwa wenn die Kapsel per Klick geschlossen wird.
    func reset() {
        run += 1
        fill.removeAnimation(forKey: "fill")
    }
}

final class StatusBadge: NSView {
    private let dot = makeDot(size: 6)
    private let label = NSTextField(labelWithString: "")
    private var activity: ProjectPicker.Activity?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 1
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        let row = NSStackView(views: [dot, label])
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    required init?(coder: NSCoder) { fatalError("nicht unterstützt") }

    override func layout() {
        super.layout()
        // Der Schatten folgt der Kapsel. Ohne Pfad hängt er an der halbtransparenten Füllung und ist kaum zu sehen.
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 11, cornerHeight: 11, transform: nil)
    }

    /// `pulse` sagt, ob der Punkt bei „Arbeitet“ pulsiert. In der Projektliste nur beim ausgewählten Projekt.
    func show(_ activity: ProjectPicker.Activity, pulse: Bool = true) {
        guard activity != self.activity else { return }
        self.activity = activity
        label.stringValue = activity.title
        label.textColor = activity.color
        dot.layer?.backgroundColor = activity.color.cgColor
        layer?.backgroundColor = activity.color.withAlphaComponent(0.12).cgColor
        layer?.borderColor = activity.color.withAlphaComponent(0.3).cgColor
        setPulsing(dot, activity == .working && pulse)
        // Aktion nötig: die Kapsel glüht rot, bis du den Tab ansiehst.
        layer?.removeAnimation(forKey: "glow")
        layer?.shadowColor = activity.color.cgColor
        layer?.shadowOffset = .zero
        layer?.shadowRadius = 6
        layer?.shadowOpacity = 0
        guard activity == .attention else { return }
        let glow = CABasicAnimation(keyPath: "shadowOpacity")
        glow.fromValue = ProjectLayout.attentionGlow / 6
        glow.toValue = ProjectLayout.attentionGlow
        glow.duration = 0.9
        glow.autoreverses = true
        glow.repeatCount = .infinity
        glow.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer?.add(glow, forKey: "glow")
        layer?.borderColor = activity.color.withAlphaComponent(0.6).cgColor
    }
}

/// Eine Zeile unten: Caption, Farbbalken mit Prozentangabe, danach die Zeit bis zum Reset.
enum ResetStyle {
    case hoursMinutes
    case daysHours
}

/// Eine Karte unten: oben Name und Prozent, darunter ein dünner Verlauf, zuletzt die Zeit bis zum Reset.
final class LimitRow: NSView {
    /// Klick auf den Titel öffnet den Verlauf.
    var onTitleClicked: (() -> Void)?

    @objc private func titleClicked() {
        onTitleClicked?()
    }

    private let captionLabel = NSTextField(labelWithString: "")
    private let percentLabel = NSTextField(labelWithString: "")
    private let bar = LimitBar()
    private let resetLabel = NSTextField(labelWithString: "Keine Daten")
    /// Leuchtpunkt vor der Zeit: grün = reicht, gelb blinkt = wird knapp, rot blinkt = Limit vor dem Reset erreicht.
    private let trendDot = makeDot(size: 6)
    private let reset: ResetStyle?
    /// Länge des Zeitraums, etwa 5 Stunden. Nur dann gibt es einen Trend.
    private let windowLength: TimeInterval?
    /// Darunter passen die langen Texte nicht mehr: „48 %“ statt „48 % verbraucht“ und nur die Zeit statt des ganzen Satzes.
    private static let compactWidth: CGFloat = 205
    private static let minimumWidth: CGFloat = 84
    private var percentText = ""
    private var resetText = ""
    private var shortResetText: String?

    /// Ein Format für alle Zeiten: mit Tagen „6 Tagen, 2 Std.“, unter einem Tag nur „5 Std.“.
    private static func spanText(_ seconds: Int) -> String {
        let days = seconds / 86400
        if days == 0 { return "\(seconds / 3600) Std." }
        return "\(days) \(days == 1 ? "Tag" : "Tagen"), \(seconds % 86400 / 3600) Std."
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.dateFormat = "EEE dd.MM. HH:mm"
        return formatter
    }()

    init(caption: String, reset: ResetStyle?, windowLength: TimeInterval? = nil, width: CGFloat = 260) {
        self.reset = reset
        self.windowLength = windowLength
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        // Dünner Rahmen wie bei der Projektübersicht.
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.borderColor = cockpitAccent.withAlphaComponent(0.14).cgColor
        captionLabel.stringValue = caption
        captionLabel.font = .systemFont(ofSize: 11, weight: .regular)
        // Die ganze Karte ist klickbar, nicht nur die Überschrift.
        toolTip = "Klick öffnet den Verlauf"
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(titleClicked)))
        captionLabel.textColor = cockpitText
        percentLabel.font = .systemFont(ofSize: 11)
        percentLabel.textColor = .secondaryLabelColor
        resetLabel.font = .systemFont(ofSize: 10.5)
        resetLabel.textColor = cockpitAccent
        // Einzeilig: ein umbrechender Text wurde unten abgeschnitten, weil die Höhe vorher berechnet war.
        resetLabel.maximumNumberOfLines = 1
        resetLabel.lineBreakMode = .byTruncatingTail
        percentLabel.lineBreakMode = .byTruncatingTail
        for view in [captionLabel, percentLabel, bar, resetLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            // Unter der Ziehkraft des Fensters, sonst hält ein langer Text das Schmalerziehen auf.
            view.setContentCompressionResistancePriority(yieldsToWindow, for: .horizontal)
            addSubview(view)
        }

        // Innenabstand zum Rahmen.
        let pad: CGFloat = 8
        // Die Wunschbreite gibt nach, wenn das Fenster schmal wird. Darunter gilt nur noch die feste Untergrenze.
        let preferred = widthAnchor.constraint(greaterThanOrEqualToConstant: width)
        preferred.priority = yieldsToWindow
        var constraints = [
            preferred,
            widthAnchor.constraint(greaterThanOrEqualToConstant: min(width, Self.minimumWidth)),
            captionLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            captionLabel.topAnchor.constraint(equalTo: topAnchor, constant: pad),
            percentLabel.leadingAnchor.constraint(greaterThanOrEqualTo: captionLabel.trailingAnchor, constant: 6),
            percentLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            percentLabel.firstBaselineAnchor.constraint(equalTo: captionLabel.firstBaselineAnchor),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            bar.topAnchor.constraint(equalTo: captionLabel.bottomAnchor, constant: 4),
            bar.heightAnchor.constraint(equalToConstant: 4),
            resetLabel.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 4),
            resetLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            resetLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -pad)
        ]
        // Jede Zeile hat einen Punkt davor: bei Limits zeigt er den Verlauf, beim Kontext die Füllung.
        trendDot.isHidden = true
        trendDot.layer?.shadowOffset = .zero
        trendDot.layer?.shadowRadius = 4
        addSubview(trendDot)
        constraints += [
            trendDot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            trendDot.topAnchor.constraint(equalTo: resetLabel.topAnchor, constant: 4),
            resetLabel.leadingAnchor.constraint(equalTo: trendDot.trailingAnchor, constant: 6)
        ]
        NSLayoutConstraint.activate(constraints)
    }

    required init?(coder: NSCoder) { fatalError("nicht unterstützt") }

    override func layout() {
        super.layout()
        showTexts()
    }

    /// Zeigt lange oder kurze Texte, passend zur aktuellen Breite der Karte.
    private func showTexts() {
        let compact = bounds.width < Self.compactWidth
        let percent = compact ? percentText.replacingOccurrences(of: " verbraucht", with: "").replacingOccurrences(of: "noch ", with: "") : percentText
        if percentLabel.stringValue != percent { percentLabel.stringValue = percent }
        if let shortResetText {
            // Innenabstand und Punkt davor abgezogen. Passt der Satz nicht, reicht die Zeit.
            let room = bounds.width - 28
            let fits = (resetText as NSString).size(withAttributes: [.font: resetLabel.font as Any]).width <= room
            let reset = compact || !fits ? shortResetText : resetText
            if resetLabel.stringValue != reset { resetLabel.stringValue = reset }
        }
    }

    func update(_ limit: UsageLimits.Window?) {
        guard let limit else {
            bar.percent = 0
            percentText = ""
            shortResetText = nil
            showTexts()
            resetLabel.stringValue = "Keine Daten"
            resetLabel.textColor = cockpitAccent
            trendDot.isHidden = true
            setPulsing(trendDot, false)
            return
        }
        // Der Zeitraum ist vorbei, der neue Stand kommt mit der nächsten Anfrage.
        if limit.isOver {
            update(percent: 0, label: "0\u{00A0}% verbraucht", detail: "Zurückgesetzt", color: .systemGreen)
            return
        }
        bar.percent = limit.percent
        percentText = "\(Int(limit.percent.rounded()))\u{00A0}% verbraucht"
        let seconds = limit.remainingSeconds
        if reset != nil && seconds < 3600 {
            // Unter einer Stunde nur noch Minuten.
            let minutes = seconds / 60
            resetLabel.stringValue = minutes == 1 ? "1 Minute" : "\(minutes) Minuten"
        } else {
            switch reset {
            case .daysHours:
                resetLabel.stringValue = Self.spanText(seconds)
            case .hoursMinutes:
                resetLabel.stringValue = "\(seconds / 3600) Std. \(seconds % 3600 / 60) Min."
            case nil:
                break
            }
        }
        updateTrend(limit)
        showTexts()
    }

    /// Rechnet das bisherige Tempo auf den Rest des Zeitraums hoch. Ein Satz in der Farbe des Punkts: „Reset in 1 Std. 12 Min. bei ca. 48 %“.
    private func updateTrend(_ limit: UsageLimits.Window) {
        guard let length = windowLength else { return }
        let elapsed = length - limit.resetsAt.timeIntervalSinceNow
        let time = resetLabel.stringValue
        var text = "Reset in \(time)"
        var color = NSColor.secondaryLabelColor
        var blink = false
        if elapsed >= length * 0.05 {
            if limit.percent <= 0 {
                text = "Reset in \(time) bei ca. 0\u{00A0}%"
                color = .systemGreen
            } else {
                let fullAt = limit.resetsAt.addingTimeInterval(-length).addingTimeInterval(elapsed * 100 / limit.percent)
                let atReset = Int((limit.percent * length / elapsed).rounded())
                if fullAt < limit.resetsAt {
                    let minutes = max(0, Int(fullAt.timeIntervalSinceNow / 60))
                    let empty = minutes >= 60 ? Self.spanText(minutes * 60) : "\(minutes) Min."
                    text = "Reset in \(time), leer in \(empty)"
                    color = .systemRed
                    blink = true
                } else {
                    text = "Reset in \(time) bei ca. \(atReset)\u{00A0}%"
                    // Ab 85 % am Reset wird es knapp.
                    color = atReset >= 85 ? .systemYellow : .systemGreen
                    blink = atReset >= 85
                }
            }
        }
        resetText = text
        shortResetText = time
        // Der Text bleibt blau. Der Punkt davor zeigt den Stand.
        resetLabel.textColor = cockpitAccent
        trendDot.isHidden = false
        trendDot.layer?.backgroundColor = color.cgColor
        trendDot.layer?.shadowColor = color.cgColor
        trendDot.layer?.shadowOpacity = color == .secondaryLabelColor ? 0 : 1
        setPulsing(trendDot, blink)
    }

    /// Für den Cache und abgelaufene Limits: eigener Balken, Beschriftung rechts und unten eine Zeile mit Punkt in der Farbe des Stands.
    func update(percent: Double, label: String, detail: String, color: NSColor) {
        bar.percent = percent
        percentText = label
        shortResetText = nil
        showTexts()
        resetLabel.stringValue = detail
        resetLabel.textColor = cockpitAccent
        trendDot.isHidden = false
        trendDot.layer?.backgroundColor = color.cgColor
        trendDot.layer?.shadowColor = color.cgColor
        trendDot.layer?.shadowOpacity = 1
        setPulsing(trendDot, false)
    }

    /// Zahnrad unten rechts. Es öffnet die Einstellungen der Anzeige.
    func addSettingsButton(target: AnyObject, action: Selector) {
        addIconButton(symbol: "gearshape", tip: "Einstellungen für die automatische Zusammenfassung", trailing: -6, target: target, action: action)
    }

    /// Knopf links neben dem Zahnrad, startet die Zusammenfassung von Hand.
    func addCompactButton(target: AnyObject, action: Selector) {
        addIconButton(symbol: "arrow.down.right.and.arrow.up.left", tip: "Verlauf jetzt zusammenfassen (/compact)", trailing: -28, target: target, action: action)
    }

    private func addIconButton(symbol: String, tip: String, trailing: CGFloat, target: AnyObject, action: Selector) {
        let button = NSButton()
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .regular))
        button.isBordered = false
        button.contentTintColor = cockpitAccent
        button.toolTip = tip
        button.target = target
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: trailing),
            button.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            button.widthAnchor.constraint(equalToConstant: 18),
            button.heightAnchor.constraint(equalToConstant: 18)
        ])
    }

    /// Für Balken ohne Reset, etwa den Kontext.
    func update(percent: Double?, detail: String) {
        bar.percent = percent ?? 0
        percentText = percent.map { "\(Int($0.rounded()))\u{00A0}% verbraucht" } ?? ""
        shortResetText = nil
        showTexts()
        // Grün bis 70 %, gelb ab 70 %, rot ab 90 % und dann blinkend.
        let value = percent ?? 0
        let color: NSColor = value >= 90 ? .systemRed : value >= 70 ? .systemYellow : .systemGreen
        trendDot.isHidden = percent == nil
        trendDot.layer?.backgroundColor = color.cgColor
        trendDot.layer?.shadowColor = color.cgColor
        trendDot.layer?.shadowOpacity = 1
        setPulsing(trendDot, value >= 90)
        // „95k/1000k“: Verbrauch hell und kräftig, die Größe des Kontexts gedämpft.
        let parts = detail.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { resetLabel.stringValue = detail; return }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        let text = NSMutableAttributedString(string: parts[0], attributes: [.font: font, .foregroundColor: cockpitAccent])
        text.append(NSAttributedString(string: " von \(parts[1])", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: cockpitAccent.withAlphaComponent(0.6)
        ]))
        resetLabel.attributedStringValue = text
    }
}

/// Schwellen für die automatische Zusammenfassung. Gespeichert in den Einstellungen der App.
enum CompactSettings {
    static let minuteOptions = [2, 5, 10, 15]
    static let tokenOptions = [50_000, 100_000, 150_000, 200_000]

    static var minutes: Int {
        get { UserDefaults.standard.object(forKey: "compactMinutes") as? Int ?? 5 }
        set { UserDefaults.standard.set(newValue, forKey: "compactMinutes") }
    }

    static var tokens: Int {
        get { UserDefaults.standard.object(forKey: "compactTokens") as? Int ?? 100_000 }
        set { UserDefaults.standard.set(newValue, forKey: "compactTokens") }
    }
}

/// Preistabelle im Eingabebereich. Stand Oktober 2026. Modelle als Zeilen, Eingabe und Ausgabe als Spalten, in USD pro 1 Mio. Tokens.
final class PriceOverview: NSView {
    private static let rows = (ModelChoice.all + [.fable]).map { (model: "\($0.name) \($0.version)", input: $0.input, output: $0.output) }

    init() {
        super.init(frame: .zero)
        func label(_ text: String, weight: NSFont.Weight, color: NSColor, size: CGFloat = 11) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.font = .systemFont(ofSize: size, weight: weight)
            field.textColor = color
            return field
        }
        // Alles in der Schrift des Hinweises unter dem Eingabefeld: 11 Punkt, normal, blassgrau. Preise mit Dollarzeichen.
        let gray = NSColor.tertiaryLabelColor
        var rows: [[NSView]] = [[
            label("USD / 1 Mio.", weight: .regular, color: gray),
            label("Eingabe", weight: .regular, color: gray),
            label("Ausgabe", weight: .regular, color: gray)
        ]]
        for row in Self.rows {
            rows.append([
                label(row.model, weight: .regular, color: gray),
                label("$" + row.input, weight: .regular, color: gray),
                label("$" + row.output, weight: .regular, color: gray)
            ])
        }
        let grid = NSGridView(views: rows)
        grid.columnSpacing = 12
        grid.rowSpacing = 3
        grid.column(at: 1).xPlacement = .trailing
        grid.column(at: 2).xPlacement = .trailing
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor),
            grid.topAnchor.constraint(equalTo: topAnchor),
            grid.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("nicht unterstützt") }
}

/// Kleine Karte im Stil der Limit-Anzeigen: Überschrift, darunter der Wert in einer Zeile mit Punkt davor.
final class InfoCard: NSView {
    private let captionLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "–")

    init(caption: String, width: CGFloat) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.borderColor = cockpitAccent.withAlphaComponent(0.14).cgColor
        captionLabel.stringValue = caption
        captionLabel.font = .systemFont(ofSize: 11)
        captionLabel.textColor = cockpitText
        detailLabel.font = .systemFont(ofSize: 10.5)
        detailLabel.textColor = cockpitText
        valueLabel.font = .systemFont(ofSize: 10.5)
        valueLabel.textColor = cockpitAccent
        valueLabel.maximumNumberOfLines = 1
        valueLabel.lineBreakMode = .byTruncatingTail
        for view in [captionLabel, detailLabel, valueLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // Innenabstand wie bei den Limit-Anzeigen. Oben Name und Uhrzeit, unten der Wert.
        let pad: CGFloat = 8
        // Die Wunschbreite gibt nach, wenn sich fünf Karten eine Reihe teilen.
        let preferred = widthAnchor.constraint(greaterThanOrEqualToConstant: width)
        preferred.priority = yieldsToWindow
        NSLayoutConstraint.activate([
            preferred,
            widthAnchor.constraint(greaterThanOrEqualToConstant: 84),
            captionLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            captionLabel.topAnchor.constraint(equalTo: topAnchor, constant: pad),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            detailLabel.centerYAnchor.constraint(equalTo: captionLabel.centerYAnchor),
            valueLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            valueLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -pad),
            valueLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -pad)
        ])
    }

    required init?(coder: NSCoder) { fatalError("nicht unterstützt") }

    override func layout() {
        super.layout()
        // Schmal stößt die Uhrzeit an den Namen. Der Wert darunter reicht dann.
        detailLabel.isHidden = bounds.width < 118
    }

    func update(_ text: String, detail: String) {
        valueLabel.stringValue = text
        detailLabel.stringValue = detail
    }
}

/// Farbbalken, der die verbrauchten Prozent zeigt. Die Farbe folgt der Ampel der Statusline.
final class LimitBar: NSView {
    var percent: Double = 0 {
        didSet { needsDisplay = true }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 4)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        cockpitIndigo.withAlphaComponent(0.18).setFill()
        shape.fill()

        let share = min(max(percent, 0), 100) / 100
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: bounds.width * share, height: bounds.height)).addClip()
        // Der Verlauf liegt fest über die ganze Breite: links dunkles Indigo, zur Spitze hin helles Akzentblau.
        Self.gradient.draw(in: bounds, angle: 0)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Blauer Verlauf in den Farben des Cockpits.
    private static let gradient = NSGradient(starting: cockpitIndigo, ending: cockpitAccent)!
}

/// Liest die Daten, die das Statusline-Skript des Cockpits je Tab schreibt.
enum UsageLimits {
    struct Window: Equatable {
        let percent: Double
        let resetsAt: Date

        var remainingSeconds: Int { max(0, Int(resetsAt.timeIntervalSinceNow)) }
        var isOver: Bool { resetsAt <= Date() }
    }

    /// Die Limits gelten für das ganze Konto, nicht für einen Tab.
    struct Account: Equatable {
        var fiveHour: Window?
        var sevenDay: Window?
    }

    /// Alles, was die Statusline zu einem Tab gemeldet hat, aus einem einzigen Lesevorgang.
    struct TabData {
        let cwd: String?
        let modelName: String
        let effortLevel: String
        let contextPercent: Double?
        /// Tokens im Kontext, auch für die automatische Zusammenfassung.
        let contextTokens: Int
        let contextSize: Int
        let duration: String
        /// Startzeit der Sitzung, etwa „09:12 Uhr“.
        let started: String
        /// Restzeit des Caches in Minuten, nil wenn der Cache kalt ist.
        let cacheMinutes: Int?
        let fiveHour: Window?
        let sevenDay: Window?

        /// Etwa „183k/1000k“, wie in der Statusline.
        var tokensText: String { "\(contextTokens / 1000)k/\(contextSize / 1000)k" }
    }

    /// Letzter Stand der Limits und des sichtbaren Tabs, für die Verlaufsgrafiken.
    private(set) static var latest = loadAccount()
    static var visibleTab: TabData?

    private static let folder = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Application Support/ClaudeCockpit")
    private static let tabsFolder = folder.appendingPathComponent("tabs")
    private static let accountFile = folder.appendingPathComponent("limits.json")

    private static func tabFile(_ id: String) -> URL {
        tabsFolder.appendingPathComponent(id + ".json")
    }

    /// Beim Start sind die Tabs des letzten Laufs vorbei. Der Kontostand liegt getrennt davon in limits.json.
    static func clearTabs() {
        try? FileManager.default.removeItem(at: tabsFolder)
    }

    static func forget(tab id: String) {
        try? FileManager.default.removeItem(at: tabFile(id))
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static func read(tab id: String) -> TabData? {
        let file = tabFile(id)
        guard let data = try? Data(contentsOf: file),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let cost = root["cost"] as? [String: Any] ?? [:]
        let durationMs = (cost["total_duration_ms"] as? NSNumber)?.doubleValue ?? 0
        let minutes = Int(durationMs / 60_000)
        // Die Datei entsteht bei jedem Statusline-Aufruf neu, daher ist ihr Änderungsdatum der Zeitpunkt der Messung.
        let written = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? Date()
        let cache = root["prompt_cache"] as? [String: Any] ?? [:]
        let left = Int(((cache["expires_at"] as? NSNumber)?.doubleValue ?? 0) - Date().timeIntervalSince1970)
        let warm = cache["warm"] as? Bool == true && left > 0
        let limits = root["rate_limits"] as? [String: Any] ?? [:]
        let window = root["context_window"] as? [String: Any] ?? [:]
        let size = (window["context_window_size"] as? NSNumber)?.intValue ?? 0
        var tokens = (window["total_input_tokens"] as? NSNumber)?.intValue ?? 0
        var percent = (window["used_percentage"] as? NSNumber)?.doubleValue
        // Ein wiederhergestellter Tab meldet bis zur ersten Anfrage keinen Kontext. Das Transkript kennt den letzten Stand.
        if percent == nil, size > 0, let path = root["transcript_path"] as? String, let last = Transcript.lastContextTokens(path: path) {
            tokens = last
            percent = Double(last) / Double(size) * 100
        }
        return TabData(
            cwd: root["cwd"] as? String,
            modelName: (root["model"] as? [String: Any])?["display_name"] as? String ?? "",
            effortLevel: (root["effort"] as? [String: Any])?["level"] as? String ?? "",
            contextPercent: percent,
            contextTokens: tokens,
            contextSize: size,
            duration: minutes >= 60 ? "\(minutes / 60) Std. \(minutes % 60) Min." : "\(minutes) Min.",
            started: timeFormatter.string(from: written.addingTimeInterval(-durationMs / 1000)) + " Uhr",
            cacheMinutes: warm ? left / 60 : nil,
            fiveHour: Self.window(limits["five_hour"]),
            sevenDay: Self.window(limits["seven_day"])
        )
    }

    /// Führt die Meldungen aller Tabs zum Kontostand zusammen und merkt ihn sich über Neustarts hinweg.
    static func updateAccount(from tabs: [TabData]) -> Account {
        let account = Account(
            // Der gespeicherte Stand gilt nur ohne Tab-Meldung, sonst bliebe ein Höchstwert nach einem manuellen Reset für immer stehen.
            fiveHour: merged(tabs.compactMap(\.fiveHour)) ?? latest.fiveHour,
            sevenDay: merged(tabs.compactMap(\.sevenDay)) ?? latest.sevenDay
        )
        if account != latest {
            latest = account
            save(account)
        }
        return account
    }

    /// Jeder Tab kennt nur den Stand seiner letzten Anfrage, ruhende Tabs melden also alte Werte.
    /// Der Zeitraum mit dem spätesten Reset ist der aktuelle, und darin steigt der Verbrauch nur. Der höchste Wert ist darum der neueste.
    static func merged(_ windows: [Window]) -> Window? {
        guard let newest = windows.map(\.resetsAt).max() else { return nil }
        return windows.filter { newest.timeIntervalSince($0.resetsAt) < 60 }.max { $0.percent < $1.percent }
    }

    private static func loadAccount() -> Account {
        guard let data = try? Data(contentsOf: accountFile),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return Account() }
        return Account(fiveHour: window(root["five_hour"]), sevenDay: window(root["seven_day"]))
    }

    private static func save(_ account: Account) {
        func entry(_ window: Window?) -> [String: Any]? {
            window.map { ["used_percentage": $0.percent, "resets_at": $0.resetsAt.timeIntervalSince1970] }
        }
        var root: [String: Any] = [:]
        root["five_hour"] = entry(account.fiveHour)
        root["seven_day"] = entry(account.sevenDay)
        guard let data = try? JSONSerialization.data(withJSONObject: root) else { return }
        try? data.write(to: accountFile, options: .atomic)
    }

    private static func window(_ value: Any?) -> Window? {
        guard let dict = value as? [String: Any],
              let percent = dict["used_percentage"] as? Double ?? (dict["used_percentage"] as? Int).map(Double.init),
              let reset = dict["resets_at"]
        else { return nil }
        let date: Date?
        if let seconds = reset as? Double ?? (reset as? Int).map(Double.init) {
            date = Date(timeIntervalSince1970: seconds)
        } else if let iso = reset as? String {
            date = parse(iso)
        } else {
            date = nil
        }
        return date.map { Window(percent: percent, resetsAt: $0) }
    }

    private static func parse(_ iso: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: iso) { return date }
        return ISO8601DateFormatter().date(from: iso)
    }
}

/// Textfeld, in dem Cmd+Enter die Nachricht abschickt. Alles andere verhält sich wie ein normales Mac-Textfeld.
final class ComposerTextView: PairingTextView {
    var onSend: (() -> Void)?
    var onDictationStart: (() -> Void)?
    var onDictationStop: (() -> Void)?
    var onForwardToClaude: ((String) -> Void)?
    /// Bei leerem Feld: Pfeil hoch/runter wählt in der Projektliste, Enter öffnet das Gewählte. Liefert true, wenn es verarbeitet wurde.
    var onListArrow: ((Int) -> Bool)?
    var onListEnter: (() -> Bool)?
    /// Grauer Hinweistext, solange das Feld leer ist.
    var placeholder = ""

    private var spacePending: DispatchWorkItem?
    /// Zeitpunkt des letzten kurzen Leertastendrucks, für den Punkt bei doppeltem Drücken.
    private var lastSpaceTap: Date?
    private var dictating = false
    private let suggestions = SuggestionList()

    override func keyDown(with event: NSEvent) {
        // Schnell getippt kommt die nächste Taste, bevor die Leertaste oben ist. Das Leerzeichen gehört dann davor.
        if event.charactersIgnoringModifiers != " " { commitPendingSpace() }
        if suggestions.isShown {
            let isAccept = event.keyCode == 48
                || ((event.keyCode == 36 || event.keyCode == 76) && !event.modifierFlags.contains(.command))
            if event.keyCode == 125 {
                suggestions.move(by: 1)
                return
            }
            if event.keyCode == 126 {
                suggestions.move(by: -1)
                return
            }
            if event.keyCode == 53 {
                hideSuggestions()
                return
            }
            if isAccept, let command = suggestions.selected {
                string = "/\(command) "
                hideSuggestions()
                return
            }
        }
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn && event.modifierFlags.contains(.command) {
            onSend?()
            return
        }
        let noModifiers = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        // Umschalt plus Pfeil geht an Claude, etwa für die Auswahl in Rückfragen wie „Yes, I trust this folder“.
        // Nur bei leerem Feld, sonst markieren die Pfeile Text, auch zeilenweise mit Umschalt plus hoch oder runter.
        let claudeArrows: [UInt16: String] = [126: "\u{1b}[A", 125: "\u{1b}[B", 124: "\u{1b}[C", 123: "\u{1b}[D"]
        if event.modifierFlags.contains(.shift), noModifiers, let keys = claudeArrows[event.keyCode], string.isEmpty {
            onForwardToClaude?(keys)
            return
        }
        // Escape bricht Claude ab, egal was im Feld steht.
        if event.keyCode == 53 {
            onForwardToClaude?("\u{1b}")
            return
        }
        // Bei leerem Feld steuern Pfeile hoch und runter die Projektliste, Enter öffnet das Gewählte.
        if string.isEmpty && noModifiers {
            if event.keyCode == 125 || event.keyCode == 126, onListArrow?(event.keyCode == 125 ? 1 : -1) == true {
                return
            }
            if (event.keyCode == 36 || event.keyCode == 76), onListEnter?() == true {
                return
            }
        }
        // Bei leerem Feld gehören Pfeil rechts und Enter Claude: so übernimmt man den Vorschlag im Terminal.
        if string.isEmpty && noModifiers && event.keyCode == 124 {
            onForwardToClaude?("\u{1b}[C")
            return
        }
        if string.isEmpty && noModifiers && (event.keyCode == 36 || event.keyCode == 76) {
            onForwardToClaude?("\r")
            return
        }
        // Nach einer Tottaste wie dem Backtick schließt die Leertaste das Zeichen ab, das erledigt das System.
        if event.charactersIgnoringModifiers == " " && noModifiers && !hasMarkedText() {
            // Kurz getippt ist es ein Leerzeichen, lange gehalten startet das Diktat.
            if !event.isARepeat {
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.spacePending = nil
                    self.dictating = true
                    self.onDictationStart?()
                }
                spacePending = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
            }
            return
        }
        super.keyDown(with: event)
    }

    /// Zeigt passende Befehle, sobald die Eingabe mit „/“ beginnt und noch ein einzelnes Wort ist.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let x = textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0)
        (placeholder as NSString).draw(at: NSPoint(x: x, y: textContainerInset.height), withAttributes: [
            .font: font ?? .systemFont(ofSize: 14),
            .foregroundColor: NSColor.tertiaryLabelColor
        ])
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
        let text = string
        guard text.hasPrefix("/"), !text.contains(where: { $0.isWhitespace }) else {
            hideSuggestions()
            return
        }
        let typed = String(text.dropFirst()).lowercased()
        // Passt der Anfang des Namens oder der Teil nach dem Doppelpunkt, etwa „brain“ für „superpowers:brainstorming“.
        let matches = SlashCommands.all.filter { name in
            let short = name.split(separator: ":").last.map(String.init) ?? name
            return name.lowercased().hasPrefix(typed) || short.lowercased().hasPrefix(typed)
        }
        if matches.isEmpty {
            hideSuggestions()
        } else {
            suggestions.show(matches, from: self)
        }
    }

    func hideSuggestions() {
        suggestions.hide()
    }

    /// Nach dem Ziehen einer Datei aus dem Finder bleibt der Pfad markiert. Der Cursor springt ans Ende, plus Leerzeichen.
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard super.performDragOperation(sender) else { return false }
        let end = NSRange(location: selectedRange().upperBound, length: 0)
        setSelectedRange(end)
        insertText(" ", replacementRange: end)
        return true
    }

    override func keyUp(with event: NSEvent) {
        guard event.charactersIgnoringModifiers == " " else {
            super.keyUp(with: event)
            return
        }
        if spacePending != nil {
            commitPendingSpace()
        } else if dictating {
            dictating = false
            onDictationStop?()
        } else {
            super.keyUp(with: event)
        }
    }

    /// Fügt das Leerzeichen ein, das noch auf das Loslassen der Leertaste wartet.
    private func commitPendingSpace() {
        guard let pending = spacePending else { return }
        pending.cancel()
        spacePending = nil
        let now = Date()
        let location = selectedRange().location
        let isDoubleTap = lastSpaceTap.map { now.timeIntervalSince($0) < 0.4 } ?? false
        if isDoubleTap, location > 0, (string as NSString).character(at: location - 1) == 32 {
            // Zweimal kurz hintereinander: aus dem Leerzeichen wird ein Punkt mit Leerzeichen danach.
            insertText(". ", replacementRange: NSRange(location: location - 1, length: 1))
            lastSpaceTap = nil
        } else {
            insertText(" ", replacementRange: selectedRange())
            lastSpaceTap = now
        }
    }
}

/// Eingebaute Befehle von Claude Code plus eigene Befehle und Skills aus ~/.claude.
enum SlashCommands {
    static let builtIn = [
        "add-dir", "agents", "bug", "clear", "compact", "config", "context", "cost", "doctor", "exit",
        "export", "fast", "feedback", "help", "hooks", "ide", "init", "login", "logout", "mcp", "memory",
        "model", "output-style", "permissions", "plugin", "pr-comments", "release-notes", "resume", "review",
        "rewind", "security-review", "status", "statusline", "tasks", "terminal-setup", "theme", "todos",
        "usage", "vim"
    ]

    static var all: [String] {
        var names = Set(builtIn)
        let folder = "\(NSHomeDirectory())/.claude"
        let files = (try? FileManager.default.contentsOfDirectory(atPath: "\(folder)/commands")) ?? []
        for file in files where file.hasSuffix(".md") {
            names.insert(String(file.dropLast(3)))
        }
        let skills = (try? FileManager.default.contentsOfDirectory(atPath: "\(folder)/skills")) ?? []
        for skill in skills where !skill.hasPrefix(".") {
            names.insert(skill)
        }
        for (plugin, path) in enabledPlugins() {
            for skill in entries(in: "\(path)/skills") {
                names.insert("\(plugin):\(skill)")
            }
            for command in entries(in: "\(path)/commands") where command.hasSuffix(".md") {
                names.insert("\(plugin):\(command.dropLast(3))")
            }
        }
        return names.sorted()
    }

    /// Aktivierte Plugins mit ihrem Installationsordner, z. B. („superpowers“, Pfad).
    private static func enabledPlugins() -> [(String, String)] {
        let folder = "\(NSHomeDirectory())/.claude"
        guard let settings = json("\(folder)/settings.json"),
              let enabled = settings["enabledPlugins"] as? [String: Bool],
              let installed = json("\(folder)/plugins/installed_plugins.json"),
              let plugins = installed["plugins"] as? [String: [[String: Any]]]
        else { return [] }
        return plugins.compactMap { key, installs in
            guard enabled[key] == true, let path = installs.first?["installPath"] as? String else { return nil }
            return (String(key.prefix { $0 != "@" }), path)
        }
    }

    private static func entries(in folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }
    }

    private static func json(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

/// Vorschlagsliste für Befehle. Der Fokus bleibt im Eingabefeld, die Liste folgt über Pfeiltasten.
final class SuggestionList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let popover = NSPopover()
    private let table = NSTableView()
    private var items: [String] = []

    var isShown: Bool { popover.isShown }

    var selected: String? {
        items.indices.contains(table.selectedRow) ? items[table.selectedRow] : nil
    }

    override init() {
        super.init()
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("command")))
        table.headerView = nil
        table.rowHeight = 22
        table.dataSource = self
        table.delegate = self

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 200))
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let controller = NSViewController()
        controller.view = scroll
        popover.contentViewController = controller
        popover.contentSize = NSSize(width: 240, height: 200)
        popover.behavior = .applicationDefined
    }

    func show(_ matches: [String], from view: NSView) {
        items = matches
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        if !popover.isShown {
            popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
            // Die Liste soll nicht den Fokus nehmen, das Tippen geht im Eingabefeld weiter.
            view.window?.makeFirstResponder(view)
            DispatchQueue.main.async { [weak view] in
                view?.window?.makeFirstResponder(view)
            }
        }
    }

    func hide() {
        if popover.isShown { popover.close() }
    }

    func move(by delta: Int) {
        guard !items.isEmpty else { return }
        let row = min(max(table.selectedRow + delta, 0), items.count - 1)
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let label = NSTextField(labelWithString: "/" + items[row])
        label.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        return label
    }
}

/// Liste der Ordner in „Claude Projects“, zuletzt bearbeitete oben. Ein Klick liefert den Pfad.
final class ProjectPicker: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    struct ProjectFolder: Equatable {
        let path: String
        let name: String
        let lastWork: Date
        /// Unterprojekte: Unterordner mit eigener CLAUDE.md.
        var subfolders: [ProjectFolder] = []
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.dateFormat = "dd.MM.yy"
        return formatter
    }()

    let scroll = NSScrollView()
    private let table = HoverTable()
    private var projects: [ProjectFolder] = []
    var onPick: ((String) -> Void)?
    var onSelectTab: ((Int) -> Void)?
    /// Roter Schließen-Knopf in der Zeile: schließt den Tab, löscht nie einen Ordner.
    var onRemove: ((_ tabIndex: Int?) -> Void)?
    /// Wischen nach links auf einem Tab ohne Projekt: Namen ändern.
    var onRename: ((Int) -> Void)?
    /// Zeile, in der das rote Feld nach dem Wischen nach rechts sichtbar ist.
    private var revealedRow = -1
    private var store = ProjectGroups.load()
    /// Zuletzt angeklickte Gruppe, für „Gruppe löschen“ in der unteren Leiste.
    private var activeGroupId: String?
    /// Offene Tabs in Tab-Reihenfolge, auch ohne Projekt. Sie stehen in der Liste ganz oben.
    private var openTabs: [OpenTab] = []
    private var rows: [Row] = []
    /// Mit den Pfeiltasten gewählte Zeile, -1 ohne Auswahl.
    private var selectedRow = -1
    /// Zeile, in der das Feld zum Umbenennen links offen steht.
    private var revealedRename = -1

    struct OpenTab: Equatable {
        let title: String
        let folder: String?
        let activity: Activity
        let isActive: Bool
        /// Anteil des Projekts am aktuellen 5-Stunden-Limit in Prozent, nil ohne Verbrauch.
        var share: Double? = nil
    }

    struct Row: Equatable {
        let title: String
        let tooltip: String
        let project: String?
        let tabIndex: Int?
        let activity: Activity?
        let isActive: Bool
        /// Projektordner unter „Claude Projects“, sonst nil.
        let folder: String?
        /// 1 für ein Unterprojekt, sonst 0. Wird eingerückt.
        let depth: Int
        /// Hat Unterprojekte, also einen Pfeil zum Aufklappen.
        let hasSubfolders: Bool
        let expanded: Bool
        var groupId: String? = nil
        var isGroup: Bool = false
        /// Anteil am 5-Stunden-Limit, nur bei offenen Tabs mit Projekt.
        var share: Double? = nil
    }

    /// Offen: Tab ist da, aber ruhig. Arbeitet: Claude schreibt gerade. Aktion nötig: fertig, und du hast den Tab seitdem nicht angesehen.
    enum Activity: Int {
        case open, working, attention
    }

    override init() {
        super.init()
        let nameColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        nameColumn.resizingMask = .autoresizingMask
        let statusColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("status"))
        statusColumn.width = 118
        statusColumn.minWidth = 118
        statusColumn.maxWidth = 118
        statusColumn.resizingMask = []
        table.addTableColumn(nameColumn)
        table.addTableColumn(statusColumn)
        table.onSwipe = { [weak self] row in self?.swipe(row, leftward: false) }
        table.onLeftSwipe = { [weak self] row in self?.swipe(row, leftward: true) }
        table.onRemoveClick = { [weak self] row in
            guard let self, self.rows.indices.contains(row) else { return }
            self.onRemove?(self.rows[row].tabIndex)
        }
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.rowHeight = 38
        table.intercellSpacing = NSSize(width: 8, height: 0)
        table.backgroundColor = .clear
        // Ein Klick öffnet das Projekt, eine Markierung braucht es nicht. Die Karten zeichnet `ProjectRowView`.
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.registerForDraggedTypes([.string])
        table.setDraggingSourceOperationMask(.move, forLocal: true)

        scroll.documentView = table
        scroll.hasVerticalScroller = false
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        scroll.translatesAutoresizingMaskIntoConstraints = false
    }

    /// Übernimmt die offenen Tabs. Neu gezeichnet wird nur bei Änderung.
    func setTabs(_ tabs: [OpenTab]) {
        guard openTabs != tabs else { return }
        openTabs = tabs
        rebuild()
    }

    /// Lädt die Liste neu und zeichnet sie nur, wenn sich etwas geändert hat.
    /// Nach einer Änderung im Einstellungsfenster: Zeilenhöhe und Leuchten neu zeichnen.
    func layoutChanged() {
        table.reloadData()
    }

    func refresh() {
        let current = Self.loadFolders()
        guard current != projects else { return }
        projects = current
        rebuild()
    }

    /// Erst alle offenen Tabs (mit und ohne Projekt), darunter die übrigen Projekte nach letzter Arbeit.
    /// Aufgeklappte Projekte zeigen ihre Unterprojekte direkt darunter.
    private func rebuild() {
        let expanded = Self.expandedFolders()
        let subfoldersByPath = Dictionary(projects.map { ($0.path, $0.subfolders) }, uniquingKeysWith: { first, _ in first })
        let openFolders = Set(openTabs.compactMap(\.folder))
        func childRows(of folder: String) -> [Row] {
            guard expanded.contains(folder) else { return [] }
            return (subfoldersByPath[folder] ?? []).filter { !openFolders.contains($0.path) }.map {
                Row(title: $0.name, tooltip: $0.path, project: $0.path, tabIndex: nil, activity: nil, isActive: false,
                    folder: $0.path, depth: 1, hasSubfolders: false, expanded: false)
            }
        }
        var tabRows: [Row] = []
        for (index, tab) in openTabs.enumerated() {
            let subs = tab.folder.flatMap { subfoldersByPath[$0] } ?? []
            tabRows.append(Row(title: tab.title, tooltip: tab.folder ?? "Tab ohne Projekt", project: nil, tabIndex: index,
                               activity: tab.activity, isActive: tab.isActive, folder: tab.folder.flatMap(Self.projectFolder),
                               depth: Self.depth(tab.folder), hasSubfolders: !subs.isEmpty,
                               expanded: !subs.isEmpty && expanded.contains(tab.folder ?? ""), share: tab.share))
            if let folder = tab.folder, !subs.isEmpty {
                tabRows += childRows(of: folder)
            }
        }
        var projectRows: [Row] = groupRows(parent: nil, depth: 0, openFolders: openFolders)
        for project in projects where !openFolders.contains(project.path) && groupOf(project.path) == nil {
            let hasSubs = !project.subfolders.isEmpty
            projectRows.append(Row(title: project.name, tooltip: "Zuletzt bearbeitet: \(Self.formatter.string(from: project.lastWork))",
                                   project: project.path, tabIndex: nil, activity: nil, isActive: false, folder: project.path,
                                   depth: 0, hasSubfolders: hasSubs, expanded: hasSubs && expanded.contains(project.path)))
            if hasSubs {
                projectRows += childRows(of: project.path)
            }
        }
        let combined = tabRows + projectRows
        guard combined != rows else { return }
        // Ein offenes rotes Feld bleibt stehen, solange der Tab noch da ist (Aktivität ändert sich ständig).
        let keep = rows.indices.contains(revealedRow) ? rows[revealedRow] : nil
        rows = combined
        if selectedRow >= rows.count { selectedRow = -1 }
        revealedRow = keep.flatMap { old in combined.firstIndex { $0.tabIndex != nil && $0.tabIndex == old.tabIndex && $0.title == old.title } } ?? -1
        table.revealedRow = revealedRow
        table.reloadData()
    }

    private func groupOf(_ path: String) -> String? {
        guard let id = store.projectGroup[path], store.groups.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    /// Gruppen mit ihren Projekten, Untergruppen eingerückt. Zugeklappte Gruppen zeigen nur die Zeile.
    private func groupRows(parent: String?, depth: Int, openFolders: Set<String>) -> [Row] {
        var result: [Row] = []
        let groups = store.groups.filter { $0.parent == parent }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        for group in groups {
            result.append(Row(title: group.name, tooltip: "Gruppe · Klick klappt auf oder zu", project: nil, tabIndex: nil,
                              activity: nil, isActive: false, folder: nil, depth: depth, hasSubfolders: false,
                              expanded: !group.collapsed, groupId: group.id, isGroup: true))
            guard !group.collapsed else { continue }
            result += groupRows(parent: group.id, depth: depth + 1, openFolders: openFolders)
            for project in projects where store.projectGroup[project.path] == group.id && !openFolders.contains(project.path) {
                result.append(Row(title: project.name, tooltip: "Zuletzt bearbeitet: \(Self.formatter.string(from: project.lastWork))",
                                  project: project.path, tabIndex: nil, activity: nil, isActive: false, folder: project.path,
                                  depth: depth + 1, hasSubfolders: false, expanded: false))
            }
        }
        return result
    }

    /// Liegt `group` in `ancestor` oder darunter? Dann darf `ancestor` nicht dort hineingeschoben werden.
    private func isGroup(_ group: String, inside ancestor: String) -> Bool {
        var current: String? = group
        while let id = current {
            if id == ancestor { return true }
            current = store.groups.first { $0.id == id }?.parent
        }
        return false
    }

    /// Neue Gruppe in der obersten Ebene, Name über ein kleines Eingabefeld.
    func createGroup() {
        let alert = NSAlert()
        alert.messageText = "Neue Gruppe"
        alert.informativeText = "Name der Gruppe"
        alert.addButton(withTitle: "Anlegen")
        alert.addButton(withTitle: "Abbrechen")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = "Neue Gruppe"
        alert.accessoryView = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        store.groups.append(ProjectGroups.Group(id: UUID().uuidString, name: name, parent: nil, collapsed: false))
        ProjectGroups.save(store)
        rebuild()
    }

    /// Löscht die aktive Gruppe. Projekte und Untergruppen wandern eine Ebene nach oben, die Ordner bleiben.
    func deleteActiveGroup() {
        guard let id = activeGroupId, let group = store.groups.first(where: { $0.id == id }) else {
            NSSound.beep()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Gruppe „\(group.name)“ löschen?"
        alert.informativeText = "Die Projekte bleiben auf der Festplatte und wandern in die Liste zurück."
        alert.addButton(withTitle: "Löschen")
        alert.addButton(withTitle: "Abbrechen")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.groups.removeAll { $0.id == id }
        store.projectGroup = store.projectGroup.filter { $0.value != id }
        for index in store.groups.indices where store.groups[index].parent == id {
            store.groups[index].parent = group.parent
        }
        activeGroupId = nil
        ProjectGroups.save(store)
        rebuild()
    }

    /// Zieht ein Projekt oder eine Gruppe. Im Pasteboard steht „project:“ mit dem Pfad oder „group:“ mit der ID.
    private static func payload(_ info: NSDraggingInfo) -> (kind: String, id: String)? {
        guard let text = info.draggingPasteboard.string(forType: .string) else { return nil }
        if text.hasPrefix("project:") { return ("project", String(text.dropFirst(8))) }
        if text.hasPrefix("group:") { return ("group", String(text.dropFirst(6))) }
        return nil
    }

    private func dropGroup(at row: Int) -> String? {
        rows.indices.contains(row) ? rows[row].groupId : nil
    }

    @objc private func chevronPressed(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag), let folder = rows[sender.tag].folder else { return }
        var set = Self.expandedFolders()
        if set.contains(folder) { set.remove(folder) } else { set.insert(folder) }
        UserDefaults.standard.set(Array(set), forKey: Self.expandedKey)
        rebuild()
    }

    /// Pfeil hoch oder runter: wählt die nächste Zeile. Ganz oben beginnt die Auswahl bei der ersten.
    func moveSelection(by step: Int) -> Bool {
        guard !rows.isEmpty else { return false }
        let next: Int
        if selectedRow < 0 {
            // Ohne Auswahl startet die Auswahl beim aktiven Projekt, sonst beim untersten offenen Tab.
            let start = rows.firstIndex { $0.isActive } ?? rows.lastIndex { $0.tabIndex != nil }
            next = start.map { min(max($0 + step, 0), rows.count - 1) } ?? (step > 0 ? 0 : rows.count - 1)
        } else {
            next = min(max(selectedRow + step, 0), rows.count - 1)
        }
        setSelected(next)
        // Ein offener Tab wird beim Pfeil gleich aktiviert. Projekte ohne Tab öffnet erst Enter,
        // sonst würde jeder Schritt einen neuen Tab anlegen.
        if let index = rows[next].tabIndex {
            onSelectTab?(index)
        }
        return true
    }

    /// Enter: öffnet die gewählte Zeile, also den Tab oder das Projekt.
    func openSelection() -> Bool {
        guard rows.indices.contains(selectedRow) else { return false }
        let item = rows[selectedRow]
        setSelected(-1)
        if let index = item.tabIndex {
            onSelectTab?(index)
        } else if let path = item.project {
            onPick?(path)
        }
        return true
    }

    private func setSelected(_ row: Int) {
        let old = selectedRow
        selectedRow = row
        for index in [old, row] where rows.indices.contains(index) {
            (table.rowView(atRow: index, makeIfNecessary: false) as? ProjectRowView)?.isPicked = index == row
        }
        if rows.indices.contains(row) {
            table.scrollRowToVisible(row)
        }
    }

    /// Eine Geste: Ist eine Seite offen, schließt die Gegenrichtung nur. Ist alles zu, öffnet Rechts das Löschen, Links das Umbenennen. Row -1 schließt alles.
    private func swipe(_ row: Int, leftward: Bool) {
        guard row >= 0 else {
            setRevealed(-1, rename: false)
            return
        }
        if revealedRow >= 0 || revealedRename >= 0 {
            let openIsLeft = revealedRename >= 0
            if leftward != openIsLeft {
                setRevealed(-1, rename: false)
            }
            return
        }
        setRevealed(row, rename: leftward)
    }

    /// Wischen nach rechts zeigt Löschen, nach links Umbenennen. Immer nur eine Seite offen. Nur Tabs bekommen eine Seite.
    private func setRevealed(_ row: Int, rename: Bool) {
        let eligible = rows.indices.contains(row) && rows[row].tabIndex != nil && (!rename || rows[row].folder == nil)
        let target = eligible ? row : -1
        let newDelete = rename ? -1 : target
        let newRename = rename ? target : -1
        guard newDelete != revealedRow || newRename != revealedRename else { return }
        let touched = Set([revealedRow, revealedRename, newDelete, newRename])
        revealedRow = newDelete
        revealedRename = newRename
        table.revealedRow = newDelete
        for index in touched where rows.indices.contains(index) {
            guard let rowView = table.rowView(atRow: index, makeIfNecessary: false) as? ProjectRowView else { continue }
            rowView.swipe.setRevealed(index == newDelete, animated: true)
            rowView.renameSwipe.setRevealed(index == newRename, animated: true)
            (table.view(atColumn: 1, row: index, makeIfNecessary: false) as? StatusCell)?.setShifted(index == newDelete, animated: true)
            // Das Umbenennen-Feld liegt links über dem Punkt und Namen, die rücken dafür nach rechts.
            (table.view(atColumn: 0, row: index, makeIfNecessary: false) as? ShiftCell)?.setShift(index == newRename ? Self.nameShift : 0, animated: true)
        }
    }

    /// Platz für das Umbenennen-Feld links: Feld 64 px plus Abstand.
    private static let nameShift: CGFloat = 71

    @objc private func renamePressed(_ sender: NSButton) {
        var view: NSView? = sender
        while let current = view, !(current is NSTableRowView) { view = current.superview }
        guard let rowView = view as? NSTableRowView else { return }
        let row = table.row(for: rowView)
        guard rows.indices.contains(row), let index = rows[row].tabIndex else { return }
        onRename?(index)
    }

    @objc private func removePressed(_ sender: NSButton) {
        var view: NSView? = sender
        while let current = view, !(current is NSTableRowView) { view = current.superview }
        guard let rowView = view as? NSTableRowView else { return }
        let row = table.row(for: rowView)
        guard rows.indices.contains(row) else { return }
        onRemove?(rows[row].tabIndex)
    }

    /// Ordner, deren direkte Unterordner je ein Projekt sind. „Claude Projects/Apps“ liegt in „Claude Projects“, seine Apps zählen trotzdem.
    static let projectRoots = [
        NSHomeDirectory() + "/Claude Projects",
        NSHomeDirectory() + "/Claude Projects/Apps"
    ]

    /// Der tiefste Projektordner, zu dem der Pfad gehört.
    static func projectRoot(for path: String) -> String? {
        projectRoots.filter { path.hasPrefix($0 + "/") }.max { $0.count < $1.count }
    }

    /// Nur Ordner direkt unter einem Projektordner zählen als Projekt.
    static func projectFolder(_ path: String) -> String? {
        guard let root = projectRoot(for: path), !path.dropFirst(root.count + 1).isEmpty else { return nil }
        return path
    }

    /// 1 für einen Unterordner unter einem Projekt, sonst 0.
    static func depth(_ path: String?) -> Int {
        guard let path, let root = projectRoot(for: path) else { return 0 }
        return path.dropFirst(root.count + 1).contains("/") ? 1 : 0
    }

    /// Unterprojekte sind Unterordner mit eigener CLAUDE.md, etwa Webseite/Texte.
    private static func subfolders(of path: String) -> [ProjectFolder] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: path)) ?? []
        return names.sorted().compactMap { name -> ProjectFolder? in
            let child = path + "/" + name
            var isDir: ObjCBool = false
            guard !name.hasPrefix("."), fm.fileExists(atPath: child + "/CLAUDE.md"),
                  fm.fileExists(atPath: child, isDirectory: &isDir), isDir.boolValue else { return nil }
            return ProjectFolder(path: child, name: name.precomposedStringWithCanonicalMapping, lastWork: .distantPast)
        }
    }

    private static let expandedKey = "expandedProjects"

    /// Welche Projekte aufgeklappt sind. Bleibt über Neustarts erhalten.
    private static func expandedFolders() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: expandedKey) ?? [])
    }

    @objc private func rowClicked() {
        guard rows.indices.contains(table.clickedRow) else { return }
        let row = rows[table.clickedRow]
        if let index = row.tabIndex {
            onSelectTab?(index)
        } else if let groupId = row.groupId {
            activeGroupId = groupId
            if let index = store.groups.firstIndex(where: { $0.id == groupId }) {
                store.groups[index].collapsed.toggle()
                ProjectGroups.save(store)
            }
            rebuild()
        } else if let path = row.project {
            onPick?(path)
        }
    }

    /// Alle Ordner direkt in den Projektordnern. Zählt die letzte Arbeit mit: den Ordner selbst und den Verlauf, den Claude dort anlegt.
    private static func loadFolders() -> [ProjectFolder] {
        let all = projectRoots.flatMap { folders(in: $0) }
        return all.sorted { $0.lastWork > $1.lastWork }
    }

    private static func folders(in root: String) -> [ProjectFolder] {
        let fm = FileManager.default
        let history = NSHomeDirectory() + "/.claude/projects"
        let names = (try? fm.contentsOfDirectory(atPath: root)) ?? []
        return names.compactMap { name -> ProjectFolder? in
            let path = root + "/" + name
            var isDir: ObjCBool = false
            guard !name.hasPrefix("."), fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
            // Claude ersetzt alles außer Buchstaben und Ziffern durch „-“ und nutzt das als Ordnernamen im Verlauf.
            let encoded = path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "-" }.joined()
            let dates = [path, history + "/" + encoded].compactMap { try? fm.attributesOfItem(atPath: $0)[.modificationDate] as? Date }
            // macOS speichert Umlaute oft zerlegt (u plus Punkte). Zusammengesetzt sieht der Name richtig aus.
            return ProjectFolder(path: path, name: name.precomposedStringWithCanonicalMapping, lastWork: dates.max() ?? .distantPast,
                                 subfolders: Self.subfolders(of: path))
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard rows.indices.contains(row) else { return nil }
        if let groupId = rows[row].groupId { return NSString(string: "group:" + groupId) }
        if let path = rows[row].project { return NSString(string: "project:" + path) }
        return nil
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard let drag = Self.payload(info) else { return [] }
        if let target = dropGroup(at: row) {
            if drag.kind == "group" && (drag.id == target || isGroup(target, inside: drag.id)) { return [] }
            // NSTableView schlägt nur Zwischenräume vor. Auf eine Gruppe zu zielen, muss die Liste selbst angeben.
            tableView.setDropRow(row, dropOperation: .on)
            return .move
        }
        // Zwischen zwei Zeilen: zurück in die oberste Ebene.
        tableView.setDropRow(row, dropOperation: .above)
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation operation: NSTableView.DropOperation) -> Bool {
        guard let drag = Self.payload(info) else { return false }
        let target = dropGroup(at: row)
        if drag.kind == "project" {
            store.projectGroup[drag.id] = target
        } else if let index = store.groups.firstIndex(where: { $0.id == drag.id }) {
            store.groups[index].parent = target
        } else {
            return false
        }
        ProjectGroups.save(store)
        rebuild()
        return true
    }

    /// Die Zeile des aktiven Projekts ist höher, die anderen bleiben bei der Standardhöhe.
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if rows[row].isActive { return ProjectLayout.rowActive }
        return rows[row].activity == nil ? ProjectLayout.rowClosed : ProjectLayout.rowOther
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = ProjectRowView()
        rowView.isActive = rows[row].isActive
        rowView.isOff = rows[row].activity == nil
        // Die sichtbare Zeile bleibt voll deckend, offene und geschlossene Projekte lassen sich abdunkeln.
        // Geschlossene Projekte dunkeln ganz ab. Offene nur die Karte, die Statuskapsel bleibt voll deckend.
        rowView.alphaValue = rowView.isOff ? ProjectLayout.closedOpacity : 1
        rowView.cardOpacity = rowView.isOff || rows[row].isActive ? 1 : ProjectLayout.openOpacity
        rowView.isPicked = row == selectedRow
        rowView.swipe.setSymbol(rows[row].folder == nil ? "trash" : "xmark")
        rowView.swipe.button.target = self
        rowView.swipe.button.action = #selector(removePressed)
        rowView.renameSwipe.setSymbol("pencil")
        rowView.renameSwipe.button.target = self
        rowView.renameSwipe.button.action = #selector(renamePressed)
        rowView.renameSwipe.setRevealed(row == revealedRename, animated: false)
        rowView.swipe.setRevealed(row == revealedRow, animated: false)
        return rowView
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let project = rows[row]
        let activity = project.activity
        if project.isGroup {
            guard tableColumn?.identifier.rawValue == "name" else { return NSView() }
            let chevron = NSImageView(image: NSImage(systemSymbolName: project.expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold)) ?? NSImage())
            chevron.contentTintColor = .tertiaryLabelColor
            let folderIcon = NSImageView(image: NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .regular)) ?? NSImage())
            folderIcon.contentTintColor = cockpitAccent
            let name = NSTextField(labelWithString: project.title)
            name.font = .systemFont(ofSize: 12, weight: .semibold)
            name.textColor = cockpitText
            let cell = NSStackView(views: [chevron, folderIcon, name])
            cell.alignment = .centerY
            cell.spacing = 8
            cell.edgeInsets = NSEdgeInsets(top: 0, left: CGFloat(project.depth) * 18, bottom: 0, right: 0)
            return ShiftCell(content: cell)
        }
        switch tableColumn?.identifier.rawValue {
        case "status":
            guard let activity else { return NSView() }
            // Gleiche Kapsel wie im Hauptfenster: dünner Rahmen, Punkt und Zustand.
            let badge = StatusBadge()
            // Nur das ausgewählte Projekt pulsiert, die anderen Punkte bleiben ruhig.
            badge.show(activity, pulse: project.isActive)
            // Alle Kapseln gleich breit, Inhalt links, damit die Punkte übereinanderliegen.
            let cell = StatusCell(badge: badge)
            cell.setShifted(row == revealedRow, animated: false)
            return cell
        default:
            break
        }
        // Grün leuchtet für das Projekt im sichtbaren Tab, blau für ein Projekt in einem anderen offenen Tab.
        let isActive = project.isActive
        let color: NSColor = activity == .working ? .systemRed : activity == .attention ? cockpitAccent : isActive ? .systemGreen : activity != nil ? .systemBlue : .tertiaryLabelColor
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = color.cgColor
        if isActive {
            // Nur der Punkt des ausgewählten Projekts blinkt. Die anderen bleiben ruhig.
            let blink = CABasicAnimation(keyPath: "opacity")
            blink.fromValue = 1
            blink.toValue = 0.15
            blink.duration = 0.5
            blink.autoreverses = true
            blink.repeatCount = .infinity
            dot.layer?.add(blink, forKey: "blink")
        }
        if isActive {
            dot.layer?.shadowColor = NSColor.systemGreen.cgColor
            dot.layer?.shadowOpacity = 1
            dot.layer?.shadowRadius = 4
            dot.layer?.shadowOffset = .zero
        }
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 8).isActive = true
        let name = NSTextField(labelWithString: project.title)
        // Das aktive Projekt steht mit größerer Schrift da, damit man es sofort findet.
        name.font = .systemFont(ofSize: isActive ? 15 : 13, weight: isActive ? .semibold : .medium)
        name.textColor = activity == nil ? .secondaryLabelColor : cockpitText
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Pfeil zum Aufklappen der Unterprojekte ganz rechts. Ohne Unterprojekte gibt es keinen Platzhalter, die Namen bleiben links.
        var views: [NSView] = [dot, name]
        if project.hasSubfolders {
            let button = NSButton()
            button.image = NSImage(systemSymbolName: project.expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
            button.isBordered = false
            button.contentTintColor = .tertiaryLabelColor
            button.tag = row
            button.target = self
            button.action = #selector(chevronPressed(_:))
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 12).isActive = true
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            // Der Platz dazwischen dehnt sich, so sitzt der Pfeil am rechten Rand. Der Name kürzt sich zuerst.
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            views += [spacer, button]
        }
        let cell = NSStackView(views: views)
        // Nur Tabs ohne Projekt tragen die Sprechblase.
        if project.folder == nil {
            let kind = NSImageView(image: NSImage(systemSymbolName: "bubble.left", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .regular)) ?? NSImage())
            kind.contentTintColor = .tertiaryLabelColor
            cell.insertArrangedSubview(kind, at: 1)
            cell.setCustomSpacing(6, after: kind)
        }
        cell.alignment = .centerY
        cell.spacing = 10
        cell.edgeInsets = NSEdgeInsets(top: 0, left: CGFloat(project.depth) * 18, bottom: 0, right: 0)
        // Balken unter dem Namen, im Stil der Limit-Karten: Anteil am 5-Stunden-Limit. Ohne Verbrauch bleibt der Platz frei, damit alle Zeilen gleich sitzen.
        let column = NSView()
        let usage = LimitBar()
        usage.percent = project.share ?? 0
        usage.alphaValue = project.share == nil ? 0 : 1
        usage.translatesAutoresizingMaskIntoConstraints = false
        cell.translatesAutoresizingMaskIntoConstraints = false
        column.addSubview(cell)
        column.addSubview(usage)
        NSLayoutConstraint.activate([
            cell.topAnchor.constraint(equalTo: column.topAnchor),
            cell.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            cell.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            usage.topAnchor.constraint(equalTo: cell.bottomAnchor, constant: 4),
            usage.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            usage.trailingAnchor.constraint(equalTo: column.trailingAnchor, constant: -8),
            usage.heightAnchor.constraint(equalToConstant: 4),
            usage.bottomAnchor.constraint(equalTo: column.bottomAnchor)
        ])
        let holder = ShiftCell(content: column)
        // Offene, nicht sichtbare Projekte werden samt Titel abgedunkelt, die Statuskapsel nicht.
        holder.alphaValue = project.isActive || project.activity == nil ? 1 : ProjectLayout.openOpacity
        holder.setShift(row == revealedRename ? Self.nameShift : 0, animated: false)
        return holder
    }
}

/// Zelle, deren Inhalt sich nach rechts oder zurück schieben lässt, etwa Punkt und Name beim Umbenennen.
final class ShiftCell: NSView {
    private var leading: NSLayoutConstraint!

    init(content: NSView) {
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        leading = content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7)
        NSLayoutConstraint.activate([
            leading,
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func setShift(_ shift: CGFloat, animated: Bool) {
        let target = 7 + shift
        guard animated else { leading.constant = target; return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = true
            leading.animator().constant = target
        }
    }
}

/// Tabelle, die meldet, in welcher Zeile nach rechts gewischt wurde (-1: zurück oder woanders hin).
final class HoverTable: NSTableView {
    var onSwipe: ((Int) -> Void)?
    /// Wischen nach links auf einer Zeile, also die Gegenrichtung zum Löschen: einmal pro Geste.
    var onLeftSwipe: ((Int) -> Void)?
    /// Pro Geste nur einmal auslösen, sonst schiebt die Gegenrichtung im selben Wisch sofort mit auf.
    private var rightFired = false
    private var leftFired = false
    /// Zeile mit sichtbarem rotem Feld und was bei einem Klick darauf passiert. Das Feld liegt rechts in der Zeile.
    var revealedRow = -1
    var onRemoveClick: ((Int) -> Void)?
    private var swipeSum: CGFloat = 0
    private var swipeRow = -1

    override func scrollWheel(with event: NSEvent) {
        let horizontal = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        if event.phase.contains(.began) {
            swipeSum = 0
            leftFired = false
            rightFired = false
            swipeRow = row(at: convert(event.locationInWindow, from: nil))
        }
        guard horizontal else {
            if abs(event.scrollingDeltaY) > 1 { onSwipe?(-1) }
            super.scrollWheel(with: event)
            return
        }
        swipeSum += event.scrollingDeltaX
        if swipeSum > 30 {
            if !rightFired {
                rightFired = true
                onSwipe?(swipeRow)
            }
        } else if swipeSum < -30 {
            if !leftFired {
                leftFired = true
                let row = swipeRow
                DispatchQueue.main.async { [weak self] in self?.onLeftSwipe?(row) }
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let clicked = row(at: point)
        if clicked >= 0, clicked == revealedRow, point.x > bounds.width - SwipeDeleteView.width - 8 {
            onRemoveClick?(clicked)
            return
        }
        super.mouseDown(with: event)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseExited(with event: NSEvent) {
        onSwipe?(-1)
    }
}

/// Rotes Feld am rechten Zeilenrand, das beim Wischen hereingeschoben wird wie bei Mail auf dem iPhone. Es bleibt innerhalb des Kartenrahmens.
final class SwipeDeleteView: NSView {
    static let width: CGFloat = 64
    let button = NSButton()
    private let field = NSView()
    private var offset: NSLayoutConstraint!
    private var revealed = false
    /// Links aufgeschoben (Umbenennen) statt rechts (Löschen).
    private let fromLeft: Bool
    private let hiddenOffset: CGFloat

    init(fromLeft: Bool = false) {
        self.fromLeft = fromLeft
        hiddenOffset = fromLeft ? -Self.width : Self.width
        super.init(frame: .zero)
        wantsLayer = true
        // Die Karte ist abgerundet: alles, was hereinfährt, wird an ihrer Form abgeschnitten.
        layer?.masksToBounds = true
        layer?.cornerRadius = 7
        field.wantsLayer = true
        field.layer?.backgroundColor = (fromLeft ? cockpitAccent : NSColor.systemRed).cgColor
        field.translatesAutoresizingMaskIntoConstraints = false
        button.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Tab schließen")?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .bold))
        button.isBordered = false
        button.contentTintColor = .white
        button.isEnabled = false
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        field.addSubview(button)
        offset = fromLeft
            ? field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: hiddenOffset)
            : field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: hiddenOffset)
        NSLayoutConstraint.activate([
            offset,
            field.widthAnchor.constraint(equalToConstant: Self.width),
            field.topAnchor.constraint(equalTo: topAnchor),
            field.bottomAnchor.constraint(equalTo: bottomAnchor),
            button.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            button.topAnchor.constraint(equalTo: field.topAnchor),
            button.bottomAnchor.constraint(equalTo: field.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    /// Kreuz bei Projekten (der Ordner bleibt), Mülleimer bei Tabs ohne Projekt (das Gespräch ist danach weg).
    func setSymbol(_ name: String) {
        button.image = NSImage(systemSymbolName: name, accessibilityDescription: "Tab schließen")?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .bold))
        let tips = ["trash": "Tab und Gespräch entfernen", "xmark": "Projekt verlassen, Ordner bleibt", "pencil": "Tab umbenennen"]
        button.toolTip = tips[name]
    }

    /// Das Feld wartet außerhalb der Zelle, rechts oder links, und fährt von dort herein.
    func setRevealed(_ on: Bool, animated: Bool) {
        revealed = on
        button.isEnabled = on
        let target = on ? 0 : hiddenOffset
        guard animated else { offset.constant = target; return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = true
            offset.animator().constant = target
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = revealed ? super.hitTest(point) : nil
        return hit === self ? nil : hit
    }
}

/// Zelle der Statuskapsel. Wenn das rote Feld hereinfährt, rückt die Kapsel nach links.
/// Einstellungen der Projektliste. Die Werte stehen in den Einstellungen und werden über `ProjectLayoutPopover` geändert.
enum ProjectLayout {
    private static func value(_ key: String, default fallback: Double) -> Double {
        UserDefaults.standard.object(forKey: key) as? Double ?? fallback
    }

    /// Stärke des Pulsierens bei „Aktion nötig“.
    static var attentionGlow: Float { Float(value("attentionGlow", default: 0.35)) }
    /// Deckkraft der offenen Projekte, die nicht sichtbar sind, und der Projekte ohne offenen Tab.
    static var openOpacity: CGFloat { CGFloat(value("openOpacity", default: 1)) }
    static var closedOpacity: CGFloat { CGFloat(value("closedOpacity", default: 1)) }
    /// Zeilenhöhe im sichtbaren Projekt, bei offenen Projekten und bei geschlossenen.
    static var rowActive: CGFloat { CGFloat(value("rowActive", default: 50)) }
    static var rowOther: CGFloat { CGFloat(value("rowOther", default: 38)) }
    static var rowClosed: CGFloat { CGFloat(value("rowClosed", default: 38)) }
}

/// Einstellungen der Projektliste. Gleitet links neben der Projektübersicht heraus, damit man die Änderungen sieht.
final class ProjectLayoutPanel: NSView {
    /// Ein Regler: Beschriftung, Schlüssel in den Einstellungen, Standardwert, Bereich und Anzeige in Prozent oder Punkt.
    private struct Control {
        let title: String
        let key: String
        let fallback: Double
        let range: ClosedRange<Double>
        let percent: Bool
    }

    private static let controls = [
        Control(title: "Leuchten, Aktion nötig", key: "attentionGlow", fallback: 0.35, range: 0...1, percent: true),
        Control(title: "Deckkraft, offene Projekte", key: "openOpacity", fallback: 1, range: 0.1...1, percent: true),
        Control(title: "Deckkraft, geschlossene Projekte", key: "closedOpacity", fallback: 1, range: 0.1...1, percent: true),
        Control(title: "Zeilenhöhe, sichtbares Projekt", key: "rowActive", fallback: 50, range: 30...70, percent: false),
        Control(title: "Zeilenhöhe, offene Projekte", key: "rowOther", fallback: 38, range: 30...70, percent: false),
        Control(title: "Zeilenhöhe, geschlossene Projekte", key: "rowClosed", fallback: 38, range: 30...70, percent: false),
    ]

    private let stack = NSStackView()
    private var readouts: [NSTextField] = []
    var onChange: (() -> Void)?

    /// Höhe passt sich dem Inhalt an, das Panel ist nicht so hoch wie die Projektliste.
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: stack.fittingSize.height + 28)
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        styleAsCard(self, radius: 12)
        // Undurchsichtig, sonst scheint der Text des Terminals durch.
        layer?.backgroundColor = cockpitBackground.cgColor
        layer?.borderWidth = 1
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for (tag, control) in Self.controls.enumerated() {
            let title = NSTextField(labelWithString: control.title)
            title.font = .systemFont(ofSize: 11)
            title.textColor = cockpitText
            let slider = NSSlider(
                value: Self.stored(control),
                minValue: control.range.lowerBound,
                maxValue: control.range.upperBound,
                target: self,
                action: #selector(sliderMoved(_:))
            )
            slider.tag = tag
            slider.widthAnchor.constraint(equalToConstant: 120).isActive = true
            let readout = NSTextField(labelWithString: "")
            readout.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            readout.textColor = .secondaryLabelColor
            readout.widthAnchor.constraint(equalToConstant: 46).isActive = true
            readouts.append(readout)
            readout.stringValue = Self.text(slider.doubleValue, tag: tag)
            let row = NSStackView(views: [slider, readout])
            row.spacing = 8
            stack.addArrangedSubview(title)
            stack.addArrangedSubview(row)
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
        ])
    }

    required init?(coder: NSCoder) { fatalError("nicht unterstützt") }

    private static func stored(_ control: Control) -> Double {
        UserDefaults.standard.object(forKey: control.key) as? Double ?? control.fallback
    }

    private static func text(_ value: Double, tag: Int) -> String {
        controls[tag].percent ? "\(Int((value * 100).rounded())) %" : "\(Int(value.rounded())) Pt"
    }

    @objc private func sliderMoved(_ sender: NSSlider) {
        let control = Self.controls[sender.tag]
        UserDefaults.standard.set(sender.doubleValue, forKey: control.key)
        readouts[sender.tag].stringValue = Self.text(sender.doubleValue, tag: sender.tag)
        onChange?()
    }
}

final class StatusCell: NSView {
    private var trailing: NSLayoutConstraint!
    private let badge: StatusBadge

    init(badge: StatusBadge) {
        self.badge = badge
        super.init(frame: .zero)
        badge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badge)
        trailing = badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7)
        NSLayoutConstraint.activate([
            trailing,
            badge.widthAnchor.constraint(equalToConstant: 104),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    /// Schiebt die Kapsel beiseite und blendet sie aus, sobald das rote Feld kommt. So überdeckt sie nie den Namen.
    func setShifted(_ on: Bool, animated: Bool) {
        let target: CGFloat = on ? -69 : -7
        let alpha: CGFloat = on ? 0 : 1
        guard animated else {
            trailing.constant = target
            badge.alphaValue = alpha
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = true
            trailing.animator().constant = target
            badge.animator().alphaValue = alpha
        }
    }
}

/// Projektzeile als blau getönte Karte wie die Termine der Dateiablage. Das Projekt im sichtbaren Tab leuchtet stärker.
final class ProjectRowView: NSTableRowView {
    /// Aktives Projekt: schmalerer Abstand, weil die Karte breiter ist. Die Schiebefelder folgen dem.
    var isActive = false {
        didSet {
            updateInset()
            needsDisplay = true
        }
    }
    /// Projekt ohne offenen Tab: Name gedämpft, Karte ohne blaue Füllung.
    var isOff = false
    /// Deckkraft nur der Karte. Die Statuskapsel bleibt voll deckend.
    var cardOpacity: CGFloat = 1
    /// Mit den Pfeiltasten gewählt: heller Rand.
    var isPicked = false {
        didSet { needsDisplay = true }
    }
    /// Rechts aufgeschoben: Löschen.
    let swipe = SwipeDeleteView()
    /// Links aufgeschoben: Umbenennen, nur bei Tabs ohne Projekt.
    let renameSwipe = SwipeDeleteView(fromLeft: true)

    /// Seitlicher Abstand der Schiebefelder, je eine Leading- und Trailing-Bindung.
    private var sideConstraints: [(leading: NSLayoutConstraint, trailing: NSLayoutConstraint)] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        for view in [swipe, renameSwipe] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            let leading = view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7.5)
            let trailing = view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7.5)
            sideConstraints.append((leading, trailing))
            NSLayoutConstraint.activate([
                leading,
                trailing,
                view.topAnchor.constraint(equalTo: topAnchor, constant: 3.5),
                view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3.5),
            ])
        }
    }

    required init?(coder: NSCoder) { nil }

    private func updateInset() {
        let inset: CGFloat = isActive ? 2.5 : 7.5
        for side in sideConstraints {
            side.leading.constant = inset
            side.trailing.constant = -inset
        }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: isActive ? 2.5 : 7.5, dy: 3.5)
        let card = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        NSGraphicsContext.current?.cgContext.setAlpha(cardOpacity)
        defer { NSGraphicsContext.current?.cgContext.setAlpha(1) }
        // Offene Tabs bekommen wieder ihre Füllung, das aktive ist kräftiger. Geschlossene Projekte bleiben transparent.
        if !isOff {
            (isActive ? cockpitAccent.withAlphaComponent(0.16) : cockpitIndigo.withAlphaComponent(0.1)).setFill()
            card.fill()
        }
        cockpitAccent.withAlphaComponent(isActive ? 0.4 : 0.12).setStroke()
        card.lineWidth = 1
        card.stroke()
        if isPicked {
            cockpitAccent.withAlphaComponent(0.9).setStroke()
            card.lineWidth = 1.5
            card.stroke()
        }
    }
}

/// Mikrofon im Eingabefeld. Lange halten startet das Diktat, loslassen stoppt es. Nach oben aufs Schloss gezogen, läuft es ohne gehaltene Maus weiter.
final class MicButton: NSView {
    /// Nach halten für eine halbe Sekunde.
    var onStart: (() -> Void)?
    var onStop: (() -> Void)?
    private let circle = CALayer()
    private let icon = NSImageView()
    private let lock = NSImageView()
    private var holdWork: DispatchWorkItem?
    private var recording = false
    /// Aufnahme kommt vom Halten des Mikrofons, nicht von der Leertaste. Nur dann gibt es ein Schloss.
    private var fromHold = false
    private var locked = false
    /// Welches Symbol gerade im Knopf steht: Mikrofon oder Stop.
    private var iconName = "mic.fill"

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        circle.backgroundColor = NSColor.systemRed.cgColor
        circle.isHidden = true
        layer?.addSublayer(circle)

        icon.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Diktat")
        icon.wantsLayer = true
        icon.contentTintColor = .tertiaryLabelColor
        lock.wantsLayer = true
        lock.layer?.backgroundColor = NSColor.clear.cgColor
        lock.layer?.cornerRadius = 9
        lock.isHidden = true
        addSubview(icon)
        addSubview(lock)
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("nicht über Storyboard")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 28, height: 28)
    }

    override func layout() {
        super.layout()
        circle.frame = bounds
        circle.cornerRadius = bounds.height / 2
        // Das Schloss sitzt oberhalb des roten Knopfs und liegt damit über dem Eingabefeld.
        lock.frame = NSRect(x: bounds.midX - 9, y: bounds.maxY + 4, width: 18, height: 18)
    }

    /// Lange halten startet das Diktat. Ein kurzer Klick, während es läuft, stoppt es.
    override func mouseDown(with event: NSEvent) {
        if recording {
            onStop?()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.holdWork = nil
            self.fromHold = true
            self.onStart?()
        }
        holdWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Ziehen auf das Schloss rastet es ein, auch noch während die Taste gedrückt bleibt.
    override func mouseDragged(with event: NSEvent) {
        guard recording && fromHold && !locked else { return }
        let point = convert(event.locationInWindow, from: nil)
        if lockArea(contains: point) {
            lockNow()
        } else {
            lockHovered = false
        }
    }

    /// Loslassen stoppt das Diktat. Wird dabei auf dem Schloss losgelassen, bleibt es an.
    override func mouseUp(with event: NSEvent) {
        if let holdWork {
            holdWork.cancel()
            self.holdWork = nil
            return
        }
        guard recording && fromHold else { return }
        let point = convert(event.locationInWindow, from: nil)
        if !locked && lockArea(contains: point) {
            lockNow()
            return
        }
        if !locked {
            onStop?()
        }
    }

    func setRecording(_ on: Bool) {
        recording = on
        if !on {
            fromHold = false
            locked = false
            lockHovered = false
        }
        circle.isHidden = !on
        icon.contentTintColor = on ? .white : .tertiaryLabelColor
        updateLock()
    }

    private func lockArea(contains point: NSPoint) -> Bool {
        !lock.isHidden && lock.frame.insetBy(dx: -8, dy: -8).contains(point)
    }

    /// Das Schloss zeigt beim Hinüberziehen eine rote Vorschau, und beim Einrasten springt es kurz auf.
    private var lockHovered = false {
        didSet {
            guard oldValue != lockHovered else { return }
            updateLock()
        }
    }

    private func lockNow() {
        locked = true
        lockHovered = false
        updateLock()
        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = 1.5
        pop.toValue = 1
        pop.damping = 9
        pop.duration = pop.settlingDuration
        lock.layer?.add(pop, forKey: "pop")
    }

    /// Das Symbol wechselt weich: es blendet über und wächst dabei kurz federnd auf die volle Größe.
    private func swapIcon(to symbol: String) {
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Diktat")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.25
        icon.layer?.add(fade, forKey: "fade")
        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = 0.5
        pop.toValue = 1
        pop.damping = 12
        pop.duration = pop.settlingDuration
        icon.layer?.add(pop, forKey: "pop")
    }

    private func updateLock() {
        // Während der Aufnahme wird das Mikrofon beim Einrasten zum Stop-Knopf.
        let symbol = recording && locked ? "stop.fill" : "mic.fill"
        if symbol != iconName {
            iconName = symbol
            swapIcon(to: symbol)
        }
        lock.isHidden = !(recording && fromHold)
        lock.image = NSImage(systemSymbolName: locked ? "lock.fill" : "lock.open.fill", accessibilityDescription: "Sperren")
        lock.contentTintColor = locked || lockHovered ? .systemRed : .secondaryLabelColor
        lock.layer?.backgroundColor = lockHovered ? NSColor.systemRed.withAlphaComponent(0.25).cgColor
            : NSColor.controlBackgroundColor.cgColor
        // Ganz ruhig pulsieren, solange es noch offen ist. Damit sieht man, dass man einrasten kann.
        lock.layer?.removeAnimation(forKey: "breathe")
        if !locked && !lock.isHidden {
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 1
            breathe.toValue = 0.4
            breathe.duration = 0.9
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            lock.layer?.add(breathe, forKey: "breathe")
        }
        // Vorschau beim Hinüberziehen: das Schloss wird größer, zurück beim Verlassen.
        let scale = lockHovered ? 1.3 : 1.0
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.toValue = scale
        grow.duration = 0.15
        lock.layer?.add(grow, forKey: "grow")
        lock.layer?.setValue(scale, forKeyPath: "transform.scale")
    }
}

/// Diktat mit der Apple-Spracherkennung, solange der Aufruf läuft. Liefert den gesamten bisher erkannten Text.
final class Dictation {
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "de-DE"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    /// Läuft, bis der Nutzer stoppt. Apple beendet eine Erkennung nach etwa einer Minute, dann geht es in einer neuen weiter.
    private var listening = false
    /// Text aus abgeschlossenen Erkennungen und der aktuelle Teil. Zusammen ergeben sie das Diktat.
    private var committed = ""
    private var partial = ""
    /// Zählt die Erkennungen, damit späte Meldungen einer alten Erkennung ignoriert werden.
    private var taskID = 0
    /// Erkennungen ohne jeden Text hintereinander. Bricht nach einigen ab, statt endlos neu zu starten.
    private var emptyRestarts = 0
    private var onText: ((String) -> Void)?
    /// Läuft, wenn die Erkennung den letzten Text geliefert hat.
    var onFinish: (() -> Void)?

    func start(onText: @escaping (String) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async { [weak self] in
                guard status == .authorized else { return }
                self?.begin(onText: onText)
            }
        }
    }

    private func begin(onText: @escaping (String) -> Void) {
        guard let recognizer, recognizer.isAvailable else { return }
        task?.cancel()
        cleanUp()
        listening = true
        committed = ""
        partial = ""
        emptyRestarts = 0
        self.onText = onText

        let input = engine.inputNode
        // Ein Tap aus einer früheren Aufnahme würde installTap mit einer Ausnahme abbrechen, die Swift nicht fangen kann.
        input.removeTap(onBus: 0)
        let format = input.outputFormat(forBus: 0)
        // Ohne nutzbares Eingabeformat (kein Mikrofon, kein Zugriff) gar nicht erst aufnehmen.
        guard format.sampleRate > 0, format.channelCount > 0 else {
            listening = false
            cleanUp()
            return
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.request?.append(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            listening = false
            cleanUp()
            return
        }
        startTask()
    }

    /// Startet eine Erkennung, die den Audiostrom aus der laufenden Aufnahme weiterverarbeitet.
    private func startTask() {
        guard let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // Setzt Satzzeichen selbst, auch nach Pausen. Ein Diktat ist kein Suchbegriff.
        request.addsPunctuation = true
        request.taskHint = .dictation
        self.request = request

        taskID += 1
        let id = taskID
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, id == self.taskID else { return }
                self.handle(result: result, error: error, recognizer: recognizer)
            }
        }
    }

    private func handle(result: SFSpeechRecognitionResult?, error: Error?, recognizer: SFSpeechRecognizer) {
        if let result {
            partial = result.bestTranscription.formattedString
            emptyRestarts = 0
            onText?(join(committed, partial))
        }
        guard result?.isFinal == true || error != nil else { return }

        if listening && recognizer.isAvailable && emptyRestarts < 3 {
            // Lief die Aufnahme noch, geht es nahtlos in einer neuen Erkennung weiter.
            if partial.isEmpty { emptyRestarts += 1 }
            committed = join(committed, partial)
            partial = ""
            startTask()
        } else {
            finish()
        }
    }

    func stop() {
        guard listening else { return }
        listening = false
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
    }

    private func finish() {
        listening = false
        // Der Tap wird auch entfernt, wenn die Engine schon nicht mehr läuft, sonst bleibt er hängen.
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        cleanUp()
        onFinish?()
    }

    private func join(_ first: String, _ second: String) -> String {
        [first, second].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func cleanUp() {
        task = nil
        request = nil
    }
}

/// Hintergrund des ganzen Fensters: oben fast schwarz, unten ein dunkles Nachtblau.
final class GradientBackdrop: NSView {
    private let gradient = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        gradient.colors = [
            NSColor(red: 0.02, green: 0.025, blue: 0.05, alpha: 1).cgColor,
            NSColor(red: 0.06, green: 0.08, blue: 0.2, alpha: 1).cgColor
        ]
        gradient.startPoint = CGPoint(x: 0.5, y: 1)
        gradient.endPoint = CGPoint(x: 0.5, y: 0)
        layer?.addSublayer(gradient)
    }

    required init?(coder: NSCoder) { fatalError("nicht über Storyboard") }

    override func layout() {
        super.layout()
        gradient.frame = bounds
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private let tabs = TabsViewController()
    /// Kleine Anzeige in der Menüleiste neben der Notch: rote und blaue Punkte mit Anzahl.
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusClicked)
        tabs.onCountsChanged = { [weak self] working, attention in self?.showCounts(working: working, attention: attention) }
        showCounts(working: 0, attention: 0)
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        win.titleVisibility = .hidden
        win.appearance = NSAppearance(named: .darkAqua)
        win.titlebarAppearsTransparent = true
        // Schmal genug für zwei Apps nebeneinander, auch für ein Drittel des Bildschirms.
        win.contentMinSize = NSSize(width: 500, height: 520)
        // Der Verlauf liegt über das ganze Fenster, die Ampel bleibt oben links. Der Inhalt beginnt unter der Titelleiste.
        let backdrop = GradientBackdrop()
        win.contentView = backdrop
        tabs.view.wantsLayer = true
        tabs.view.layer?.backgroundColor = NSColor.clear.cgColor
        tabs.view.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(tabs.view)
        NSLayoutConstraint.activate([
            tabs.view.topAnchor.constraint(equalTo: backdrop.safeAreaLayoutGuide.topAnchor),
            tabs.view.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
            tabs.view.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            tabs.view.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor)
        ])
        win.center()
        win.makeKeyAndOrderFront(nil)
        window = win
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in
            if let screen = win.screen ?? NSScreen.main {
                win.setFrame(screen.visibleFrame, display: true)
            }
            self?.tabs.currentSession?.focusComposer()
        }
    }

    /// Schreibt die Zahlen für andere Apps (Pocket schaltet damit das Wachbleiben um). Wird jede Sekunde neu geschrieben.
    private func writeStatus(working: Int, attention: Int) {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClaudeCockpit")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let status: [String: Any] = ["working": working, "attention": attention,
                                     "updated": Date().timeIntervalSince1970]
        if let data = try? JSONSerialization.data(withJSONObject: status) {
            try? data.write(to: folder.appendingPathComponent("status.json"), options: .atomic)
        }
    }

    /// Rot: Claude arbeitet. Blau: du bist dran. Ohne beides nur ein grauer Punkt.
    private func showCounts(working: Int, attention: Int) {
        writeStatus(working: working, attention: attention)
        let title = NSMutableAttributedString()
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        if working == 0 && attention == 0 {
            title.append(NSAttributedString(string: "●", attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]))
        }
        if working > 0 {
            title.append(NSAttributedString(string: "● \(working)", attributes: [.font: font, .foregroundColor: NSColor.systemRed]))
        }
        if attention > 0 {
            if title.length > 0 { title.append(NSAttributedString(string: "  ")) }
            title.append(NSAttributedString(string: "● \(attention)", attributes: [.font: font, .foregroundColor: cockpitAccent]))
        }
        statusItem.button?.attributedTitle = title
        statusItem.button?.toolTip = "\(working) arbeiten, \(attention) brauchen dich"
    }

    @objc private func statusClicked() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc func newTab() {
        tabs.addSession()
    }

    @objc func closeTab() {
        tabs.closeCurrentSession()
    }

    @objc func selectAllInComposer() {
        tabs.currentSession?.selectAllInComposer()
    }

    @objc func toggleSearch() {
        tabs.currentSession?.toggleSearch()
    }

    @objc func showSettings() {
        SettingsWindow.show()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Fragt nur nach, wenn Claude in einem Tab noch arbeitet.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let working = tabs.workingTabTitles()
        guard !working.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = working.count == 1 ? "Claude arbeitet noch in „\(working[0])“" : "Claude arbeitet noch in \(working.count) Tabs"
        alert.informativeText = working.count == 1 ? "Beim Beenden wird die laufende Aufgabe abgebrochen." : "Beim Beenden werden die laufenden Aufgaben abgebrochen: " + working.map { "„\($0)“" }.joined(separator: ", ") + "."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Weiterarbeiten lassen")
        alert.addButton(withTitle: "Trotzdem beenden")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate

let menu = NSMenu()
let appItem = NSMenuItem()
menu.addItem(appItem)
let appMenu = NSMenu()
let settingsItem = NSMenuItem(title: "Einstellungen …", action: #selector(AppDelegate.showSettings), keyEquivalent: ",")
settingsItem.target = delegate
appMenu.addItem(settingsItem)
appMenu.addItem(.separator())
appMenu.addItem(withTitle: "Beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
appItem.submenu = appMenu
let fileItem = NSMenuItem()
menu.addItem(fileItem)
let fileMenu = NSMenu(title: "Ablage")
let newTabItem = NSMenuItem(title: "Neuer Tab", action: #selector(AppDelegate.newTab), keyEquivalent: "t")
newTabItem.target = delegate
fileMenu.addItem(newTabItem)
let closeTabItem = NSMenuItem(title: "Tab schließen", action: #selector(AppDelegate.closeTab), keyEquivalent: "w")
closeTabItem.target = delegate
fileMenu.addItem(closeTabItem)
fileItem.submenu = fileMenu
let editItem = NSMenuItem()
menu.addItem(editItem)
let editMenu = NSMenu(title: "Bearbeiten")
editMenu.addItem(withTitle: "Ausschneiden", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
editMenu.addItem(withTitle: "Kopieren", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
editMenu.addItem(withTitle: "Einfügen", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
let selectAllItem = NSMenuItem(title: "Alles markieren", action: #selector(AppDelegate.selectAllInComposer), keyEquivalent: "a")
selectAllItem.target = delegate
editMenu.addItem(selectAllItem)
let findItem = NSMenuItem(title: "Im Verlauf suchen", action: #selector(AppDelegate.toggleSearch), keyEquivalent: "f")
findItem.target = delegate
editMenu.addItem(findItem)
editMenu.addItem(withTitle: "Rückgängig", action: Selector(("undo:")), keyEquivalent: "z")
editMenu.addItem(withTitle: "Wiederholen", action: Selector(("redo:")), keyEquivalent: "Z")
editItem.submenu = editMenu
app.mainMenu = menu

app.run()
