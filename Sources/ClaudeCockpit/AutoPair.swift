import AppKit

/// Regeln für das Eingabefeld: Anführungszeichen und Klammern paarweise, Listen fortsetzen. Reine Logik ohne Oberfläche.
enum AutoPair {
    enum Action: Equatable {
        /// Das Zeichen wird normal eingefügt.
        case plain
        /// Das schließende Zeichen steht schon da, der Cursor springt darüber.
        case skip
        /// Zeichen plus Gegenstück, der Cursor steht dazwischen.
        case pair(Character)
        /// Die Markierung wird eingeschlossen und bleibt markiert.
        case wrap(Character)
    }

    enum LineBreak: Equatable {
        case plain
        /// Neue Zeile, die mit diesem Text beginnt.
        case continueWith(String)
        /// Der leere Listenpunkt verschwindet, die Liste ist zu Ende.
        case endList
    }

    static let enabledKey = "composerAutoPair"

    /// Standard ist an, abschaltbar in den Einstellungen.
    static var enabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// Öffnendes Zeichen und sein Gegenstück.
    static let closers: [Character: Character] = [
        "\"": "\"", "'": "'", "`": "`",
        "(": ")", "[": "]", "{": "}",
        "„": "“", "“": "”", "‚": "‘", "‘": "’"
    ]

    private static let brackets: Set<Character> = ["(", "[", "{"]
    private static let closing = Set(closers.values)
    /// Davor darf ein Paar entstehen, ohne dass es ein vorhandenes Wort auseinanderreißt.
    private static let punctuation: Set<Character> = [",", ".", ";", ":", "!", "?", ">"]

    static func isClosing(_ character: Character) -> Bool {
        closing.contains(character)
    }

    static func action(typed: Character, previous: Character?, next: Character?, hasSelection: Bool) -> Action {
        guard let closer = closers[typed] else {
            return !hasSelection && next == typed && isClosing(typed) ? .skip : .plain
        }
        if hasSelection { return .wrap(closer) }
        if next == typed && isClosing(typed) { return .skip }
        // Direkt vor einem Wort entsteht kein Paar, so lässt sich ein vorhandenes Wort von Hand einfassen.
        if let next, !next.isWhitespace, !isClosing(next), !punctuation.contains(next) { return .plain }
        // Nach einem Wort ist es ein Apostroph, ein Zollzeichen oder ein schließendes Zeichen. Gleiches Zeichen davor: ``` oder """.
        if !brackets.contains(typed), let previous, previous.isLetter || previous.isNumber || previous == typed {
            return .plain
        }
        return .pair(closer)
    }

    private static let listItem = try! NSRegularExpression(pattern: #"^([ \t]*)([-*+]|(\d{1,3})([.)]))( \[[ xX]\])? (.*)$"#)

    /// Was Enter tut. `before` ist die Zeile bis zum Cursor, `after` der Rest der Zeile.
    static func lineBreak(before: String, after: String) -> LineBreak {
        let text = before as NSString
        guard let match = listItem.firstMatch(in: before, range: NSRange(location: 0, length: text.length)) else {
            let indent = String(before.prefix { $0 == " " || $0 == "\t" })
            return indent.isEmpty || indent == before ? .plain : .continueWith(indent)
        }
        func group(_ index: Int) -> String? {
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : text.substring(with: range)
        }
        let content = group(6) ?? ""
        if content.trimmingCharacters(in: .whitespaces).isEmpty && after.isEmpty { return .endList }
        var marker = group(2) ?? "-"
        if let number = group(3).flatMap({ Int($0) }), let separator = group(4) {
            marker = "\(number + 1)\(separator)"
        }
        // Ein abgehakter Punkt wird nicht übernommen, der neue ist immer offen.
        let checkbox = group(5) == nil ? "" : " [ ]"
        return .continueWith("\(group(1) ?? "")\(marker)\(checkbox) ")
    }
}

/// Textfeld mit den Schreibhilfen aus `AutoPair`. Greift nur bei einzelnen getippten Zeichen, Einfügen und Diktat bleiben unberührt.
class PairingTextView: NSTextView {
    private func character(at index: Int) -> Character? {
        let text = string as NSString
        guard index >= 0, index < text.length, let scalar = Unicode.Scalar(text.character(at: index)) else { return nil }
        return Character(scalar)
    }

    override func insertText(_ text: Any, replacementRange: NSRange) {
        let input = (text as? String) ?? (text as? NSAttributedString)?.string ?? ""
        guard AutoPair.enabled, input.utf16.count == 1, let typed = input.first else {
            super.insertText(text, replacementRange: replacementRange)
            return
        }
        // Bei einer Tottaste wie dem Backtick steht das Zeichen schon vorläufig im Text und wird jetzt ersetzt.
        let marked = hasMarkedText()
        let target = marked ? markedRange() : (replacementRange.location == NSNotFound ? selectedRange() : replacementRange)
        let action = AutoPair.action(typed: typed, previous: character(at: target.location - 1),
                                     next: character(at: NSMaxRange(target)), hasSelection: target.length > 0 && !marked)
        switch action {
        case .plain:
            super.insertText(text, replacementRange: replacementRange)
        case .skip:
            if marked { super.insertText("", replacementRange: replacementRange) }
            setSelectedRange(NSRange(location: target.location + 1, length: 0))
        case .pair(let closer):
            super.insertText("\(typed)\(closer)", replacementRange: replacementRange)
            setSelectedRange(NSRange(location: target.location + 1, length: 0))
        case .wrap(let closer):
            let inner = (string as NSString).substring(with: target)
            super.insertText("\(typed)\(inner)\(closer)", replacementRange: target)
            setSelectedRange(NSRange(location: target.location + 1, length: target.length))
        }
    }

    /// Rücktaste in einem leeren Paar entfernt beide Zeichen.
    override func deleteBackward(_ sender: Any?) {
        let range = selectedRange()
        if AutoPair.enabled, range.length == 0, !hasMarkedText(),
           let before = character(at: range.location - 1), let after = character(at: range.location),
           AutoPair.closers[before] == after {
            setSelectedRange(NSRange(location: range.location - 1, length: 2))
        }
        super.deleteBackward(sender)
    }

    /// Tab springt hinter das schließende Zeichen, das spart Umschalt+2.
    override func insertTab(_ sender: Any?) {
        let range = selectedRange()
        if AutoPair.enabled, range.length == 0, let next = character(at: range.location), AutoPair.isClosing(next) {
            setSelectedRange(NSRange(location: range.location + 1, length: 0))
        } else {
            super.insertTab(sender)
        }
    }

    /// Enter setzt Listen und Einrückung fort, auf einem leeren Listenpunkt beendet es die Liste.
    override func insertNewline(_ sender: Any?) {
        let range = selectedRange()
        guard AutoPair.enabled, range.length == 0, !hasMarkedText() else {
            super.insertNewline(sender)
            return
        }
        let text = string as NSString
        let line = text.lineRange(for: NSRange(location: range.location, length: 0))
        let before = NSRange(location: line.location, length: range.location - line.location)
        let after = text.substring(with: NSRange(location: range.location, length: NSMaxRange(line) - range.location))
        switch AutoPair.lineBreak(before: text.substring(with: before), after: after.trimmingCharacters(in: .newlines)) {
        case .plain:
            super.insertNewline(sender)
        case .continueWith(let start):
            insertText("\n\(start)", replacementRange: range)
        case .endList:
            insertText("", replacementRange: before)
        }
    }
}
