import AppKit

/// Ein Modell der unteren Leiste. Fable steht nicht in `all`, es hat einen eigenen gesicherten Schalter (`FableSwitch`).
struct ModelChoice: Equatable {
    let name: String
    let version: String
    /// Kurzname für `/model`.
    let command: String
    /// Drei Balken beim stärksten Modell, einer beim schwächsten.
    let strength: Int
    let strengthText: String
    /// Preise in USD pro 1 Mio. Tokens, Stand Oktober 2026.
    let input: String
    let output: String
    let priceNote: String?
    /// Bezugsstufe der Faktoren. Claude Code rechnet genauso: Kosten der Stufe geteilt durch Kosten der Standardstufe.
    let defaultEffort: String
    /// `effort_cost_index` aus dem Modellkatalog von Claude Code 2.1.319.
    let effortCost: [String: Double]

    static let effortLevels = ["low", "medium", "high", "xhigh", "max"]

    static let all = [
        ModelChoice(name: "Haiku", version: "5.5", command: "haiku", strength: 1, strengthText: "schwächstes Modell",
                    input: "0,10", output: "0,50", priceNote: "Ab 100k Tokens $0,50 / $2,50.", defaultEffort: "medium",
                    effortCost: ["low": 0.38, "medium": 0.52, "high": 1, "xhigh": 2.03, "max": 4.34]),
        ModelChoice(name: "Sonnet", version: "5.5", command: "sonnet", strength: 2, strengthText: "mittleres Modell",
                    input: "2", output: "10", priceNote: nil, defaultEffort: "medium",
                    effortCost: ["low": 0.49, "medium": 0.54, "high": 1, "xhigh": 1.87, "max": 5.5]),
        ModelChoice(name: "Opus", version: "5.5", command: "opus", strength: 3, strengthText: "stärkstes Modell",
                    input: "4", output: "20", priceNote: nil, defaultEffort: "medium",
                    effortCost: ["low": 0.48, "medium": 0.66, "high": 1, "xhigh": 1.66, "max": 3.44])
    ]

    /// Findet das Modell zum Namen aus der Statusline, etwa „Opus 5.5“.
    static func matching(_ displayName: String) -> ModelChoice? {
        (all + [fable]).first { displayName.contains($0.name) }
    }

    /// Kosten einer Stufe relativ zur Standardstufe, etwa „2.5x“.
    func factor(_ level: String) -> String? {
        guard let cost = effortCost[level], let base = effortCost[defaultEffort] else { return nil }
        return String(format: "%.1fx", (cost / base * 10).rounded() / 10)
    }
}

/// Knopf der Karte Modell und Aufwand: ein Modellname mit Stärke-Balken oder ein Kostenfaktor. Der gewählte Knopf trägt den Verlauf der Leiste.
final class ChoicePill: NSView {
    var onClick: (() -> Void)?
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            needsDisplay = true
            layer?.shadowOpacity = isSelected ? 0.5 : 0
        }
    }

    private static let radius: CGFloat = 7
    private static let selectedFill = NSGradient(
        starting: cockpitIndigo,
        ending: cockpitAccent.blended(withFraction: 0.25, of: cockpitIndigo) ?? cockpitAccent
    )!
    private var title: String
    /// Name der Aufwandsstufe, der Knopf selbst zeigt nur den Faktor.
    private let level: String?
    private var strength: Int?
    private var hovered = false

    fileprivate init(title: String, level: String?, strength: Int?, tip: String) {
        self.title = title
        self.level = level
        self.strength = strength
        super.init(frame: .zero)
        wantsLayer = true
        layer?.shadowColor = cockpitAccent.cgColor
        layer?.shadowOffset = .zero
        layer?.shadowRadius = 5
        layer?.shadowOpacity = 0
        toolTip = tip
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(clicked)))
    }

    required init?(coder: NSCoder) { fatalError("nicht unterstützt") }

    convenience init(model: ModelChoice) {
        let note = model.priceNote.map { " \($0)" } ?? ""
        self.init(
            title: model.name,
            level: nil,
            strength: model.strength,
            tip: "\(model.name) \(model.version), \(model.strengthText). $\(model.input) Eingabe, $\(model.output) Ausgabe pro 1 Mio. Tokens.\(note)"
        )
    }

    convenience init(effort level: String) {
        self.init(title: "–", level: level, strength: nil, tip: level)
        setAccessibilityLabel(level)
    }

    /// Der Faktor hängt vom Modell ab, darum wird er bei jedem Wechsel neu gesetzt.
    func show(factor: String?, base: String) {
        guard let level else { return }
        toolTip = factor.map { "Aufwand \(level): etwa \($0) Kosten gegenüber der Standardstufe \(base)." } ?? level
        let text = factor ?? "–"
        guard text != title else { return }
        title = text
        needsDisplay = true
    }

    @objc private func clicked() {
        onClick?()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        // Der Schein folgt der Form des Knopfs.
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius, yRadius: Self.radius)
        if isSelected {
            Self.selectedFill.draw(in: shape, angle: 0)
            if hovered {
                NSColor.white.withAlphaComponent(0.08).setFill()
                shape.fill()
            }
        } else {
            cockpitAccent.withAlphaComponent(hovered ? 0.16 : 0.07).setFill()
            shape.fill()
            cockpitAccent.withAlphaComponent(0.14).setStroke()
            shape.stroke()
        }
        drawTitle()
    }

    private func drawTitle() {
        let text = NSAttributedString(string: title, attributes: [
            .font: level == nil
                ? NSFont.systemFont(ofSize: 11, weight: isSelected ? .bold : .semibold)
                : NSFont.monospacedDigitSystemFont(ofSize: 11, weight: isSelected ? .bold : .semibold),
            .foregroundColor: isSelected ? NSColor.white : cockpitText
        ])
        let size = text.size()
        let barsWidth: CGFloat = strength == nil ? 0 : 16
        let x = ((bounds.width - size.width - barsWidth) / 2).rounded()
        let y = ((bounds.height - size.height) / 2).rounded()
        text.draw(at: NSPoint(x: x, y: y))
        if let strength {
            drawStrength(strength, x: x + size.width + 4, y: y + 3)
        }
    }

    /// Drei Balken wie bei der Empfangsstärke: je mehr gefüllt, desto stärker das Modell.
    private func drawStrength(_ strength: Int, x: CGFloat, y: CGFloat) {
        for step in 0..<3 {
            let height = 4 + CGFloat(step) * 2.5
            let bar = NSRect(x: x + CGFloat(step) * 4.5, y: y, width: 3, height: height)
            let color = isSelected ? NSColor.white : cockpitAccent
            color.withAlphaComponent(step < strength ? 1 : 0.22).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 1, yRadius: 1).fill()
        }
    }


}

/// Eine Karte im Stil der Limit-Anzeigen für Modell und Aufwand: oben die drei Modelle, darunter die fünf Aufwandsstufen mit ihrem Kostenfaktor.
/// Keine Überschriften, alle Knöpfe stehen direkt auf der Karte. Rechts sitzt der gesicherte Schalter für Fable.
final class ChoiceCard: NSView {
    static let width: CGFloat = 290

    let modelPills: [ChoicePill]
    let effortPills: [ChoicePill]
    let fableSwitch = FableSwitch()
    /// Klick auf ein Modell, das noch nicht gewählt ist.
    var onPickModel: ((Int) -> Void)?
    /// Klick auf eine Aufwandsstufe, die noch nicht gewählt ist.
    var onPickEffort: ((Int) -> Void)?

    init(models: [ChoicePill], efforts: [ChoicePill]) {
        modelPills = models
        effortPills = efforts
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        // Runde Ecken schalten das Beschneiden ein. Die offene Fable-Klappe ragt aber über die Karte hinaus.
        clipsToBounds = false
        layer?.borderWidth = 1
        layer?.borderColor = cockpitAccent.withAlphaComponent(0.14).cgColor
        for (index, pill) in models.enumerated() {
            pill.onClick = { [weak self, weak pill] in
                if pill?.isSelected == false { self?.onPickModel?(index) }
            }
        }
        for (index, pill) in efforts.enumerated() {
            pill.onClick = { [weak self, weak pill] in
                if pill?.isSelected == false { self?.onPickEffort?(index) }
            }
        }
        let modelRow = Self.row(models)
        let effortRow = Self.row(efforts)
        let column = NSStackView(views: [modelRow, effortRow])
        column.orientation = .vertical
        column.distribution = .fillEqually
        column.spacing = 4
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        addSubview(fableSwitch)
        // Die Breite gibt nach, wenn die Leiste in zwei Reihen die ganze Breite füllt.
        let width = widthAnchor.constraint(equalToConstant: Self.width)
        width.priority = NSLayoutConstraint.Priority(750)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            column.trailingAnchor.constraint(equalTo: fableSwitch.leadingAnchor, constant: -6),
            column.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            fableSwitch.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            fableSwitch.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            fableSwitch.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            fableSwitch.widthAnchor.constraint(equalToConstant: 46),
            width
        ])
    }

    required init?(coder: NSCoder) { fatalError("nicht unterstützt") }

    private static func row(_ pills: [ChoicePill]) -> NSStackView {
        let row = NSStackView(views: pills)
        row.orientation = .horizontal
        row.distribution = .fillEqually
        row.spacing = 4
        return row
    }

    func select(model index: Int?) {
        for (position, pill) in modelPills.enumerated() { pill.isSelected = position == index }
    }

    func select(effort index: Int?) {
        for (position, pill) in effortPills.enumerated() { pill.isSelected = position == index }
    }
}
