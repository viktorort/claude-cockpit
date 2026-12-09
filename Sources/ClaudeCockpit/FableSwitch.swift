import AppKit
import QuartzCore

extension ModelChoice {
    /// Fable steht nicht in `all`: Es hat einen eigenen, gesicherten Schalter (`FableSwitch`), damit es niemand aus Versehen wählt.
    /// Claude Code 2.1.325 kennt für Fable 5.2 keinen `effort_cost_index`, darum zeigt der Aufwand unter Fable „–“.
    static let fable = ModelChoice(name: "Fable", version: "5.2", command: "fable", strength: 4, strengthText: "stärkstes Modell",
                                   input: "8", output: "40", priceNote: nil, defaultEffort: "medium", effortCost: [:])

    /// Ende der Testzeit („Included until November 16“), danach kostet Fable Credits.
    /// Mitternacht deutscher Zeit, dann ist in den USA noch der 16.
    static let fableTrialEnd = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(identifier: "Europe/Berlin"),
                                              year: 2026, month: 11, day: 17).date!

    private static var fableCheck: (at: Date, included: Bool)?

    /// Fable ist nur in der Testzeit im Abo enthalten. Neben dem Datum zählt das Abzeichen im Modellkatalog von Claude Code:
    /// Steht dort kein „Included“ mehr, ist die Testzeit vorbei, auch wenn das Datum noch nicht erreicht ist.
    static var fableIncluded: Bool {
        if Date() >= fableTrialEnd { return false }
        if let check = fableCheck, Date().timeIntervalSince(check.at) < 60 { return check.included }
        let included = catalogSaysFableIncluded() ?? true
        fableCheck = (Date(), included)
        return included
    }

    /// nil, wenn der Katalog fehlt oder unlesbar ist. Dann gilt nur das Datum.
    static func catalogSaysFableIncluded(folder: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/cache/model-catalog")) -> Bool? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func modified(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        }
        guard let newest = files.filter({ $0.lastPathComponent.hasSuffix("-cc.json") }).max(by: { modified($0) < modified($1) }),
              let data = try? Data(contentsOf: newest),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let catalog = json["catalog"] as? [String: Any],
              let config = catalog["config"] as? [String: Any],
              let models = config["models"] as? [[String: Any]] else { return nil }
        guard let entry = models.first(where: { $0["id"] as? String == "claude-fable-5-2" }) else { return false }
        let badge = (entry["badge"] as? [String: Any])?["message"] as? String ?? ""
        return badge.contains("Included")
    }
}

/// Gesicherter Schalter für Fable, wie der Startknopf unter der roten Klappe im Sportwagen oder der Feuerknopf im Jet.
/// Erst die Klappe anheben (Klick), dann den Knopf darunter gedrückt halten, bis der Ring voll ist. Die Klappe fällt nach ein paar Sekunden von selbst zu.
final class FableSwitch: NSView {
    enum Phase { case closed, armed, charging, launching }

    /// Schickt `/model fable`. Liefert false, wenn der Tab gerade nichts annimmt.
    var onLaunch: (() -> Bool)?
    /// Fable läuft im aktuellen Tab. Kommt aus der Statusline, nicht vom Klick.
    var isActive = false {
        didSet { if isActive != oldValue { updateLook() } }
    }
    /// Nach der Testzeit bleibt die Klappe zu.
    var isLocked = false {
        didSet {
            guard isLocked != oldValue else { return }
            if isLocked, phase == .armed || phase == .charging { close() }
            updateLook()
        }
    }
    private(set) var phase = Phase.closed

    static var holdTime: TimeInterval = 1.5
    static var autoCloseTime: TimeInterval = 6
    static let openAngle: CGFloat = -125 * .pi / 180
    static let peekAngle: CGFloat = -16 * .pi / 180

    private let stage = CALayer()
    private let plate = CALayer()
    private let button = CALayer()
    private let heat = CAGradientLayer()
    private let track = CAShapeLayer()
    private let ring = CAShapeLayer()
    private let cover = CATransformLayer()
    private let coverFront = CALayer()
    private let coverBack = CALayer()
    private let hinge = CAGradientLayer()
    private var chargeTimer: Timer?
    private var closeTimer: Timer?
    private var hovered = false
    private var drawnSize = CGSize.zero
    private var drawnScale: CGFloat = 0
    private var drawnVariant = -1

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.shadowOffset = .zero
        layer?.shadowRadius = 8
        layer?.shadowOpacity = 0
        // Perspektive, damit die Klappe beim Öffnen räumlich aus der Leiste herausklappt.
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / 150
        stage.sublayerTransform = perspective
        coverFront.isDoubleSided = false
        coverBack.isDoubleSided = false
        coverBack.transform = CATransform3DMakeRotation(.pi, 1, 0, 0)
        cover.addSublayer(coverFront)
        cover.addSublayer(coverBack)
        cover.anchorPoint = CGPoint(x: 0.5, y: 1)
        heat.type = .radial
        heat.colors = [NSColor.white.cgColor, rgb(1, 0.9, 0.5).cgColor, rgb(1, 0.5, 0.1, 0).cgColor]
        heat.locations = [0, 0.45, 1]
        heat.startPoint = CGPoint(x: 0.5, y: 0.5)
        heat.endPoint = CGPoint(x: 1, y: 1)
        heat.opacity = 0
        button.shadowColor = rgb(1, 0.45, 0.1).cgColor
        button.shadowOffset = .zero
        button.shadowRadius = 7
        button.shadowOpacity = 0
        track.fillColor = nil
        track.strokeColor = NSColor.white.withAlphaComponent(0.1).cgColor
        track.lineWidth = 2
        ring.fillColor = nil
        ring.strokeColor = rgb(1, 0.72, 0.18).cgColor
        ring.lineWidth = 2.5
        ring.lineCap = .round
        ring.strokeEnd = 0
        ring.shadowColor = rgb(1, 0.5, 0.1).cgColor
        ring.shadowOffset = .zero
        ring.shadowRadius = 4
        ring.shadowOpacity = 1
        hinge.colors = [rgb(0.85, 0.87, 0.9).cgColor, rgb(0.49, 0.51, 0.56).cgColor, rgb(0.23, 0.24, 0.27).cgColor]
        hinge.startPoint = CGPoint(x: 0.5, y: 1)
        hinge.endPoint = CGPoint(x: 0.5, y: 0)
        hinge.cornerRadius = 2.5
        for sub in [plate, track, ring, button, heat, cover, hinge] { stage.addSublayer(sub) }
        layer?.addSublayer(stage)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        updateLook()
    }

    required init?(coder: NSCoder) { fatalError("nicht unterstützt") }

    // MARK: Bedienung

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        press(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        release()
    }

    /// Klick oder Druck an einer Stelle des Schalters, in eigenen Koordinaten.
    func press(at point: CGPoint) {
        switch phase {
        case .closed:
            isLocked ? rattle() : open()
        case .armed:
            if button.frame.insetBy(dx: -6, dy: -6).contains(point) { startCharge() } else { close() }
        case .charging, .launching:
            break
        }
    }

    func release() {
        if phase == .charging { abortCharge() }
    }

    override func accessibilityPerformPress() -> Bool {
        switch phase {
        case .closed: press(at: .zero)
        // VoiceOver kann nicht gedrückt halten: Das zweite Drücken bei offener Klappe zündet.
        case .armed: launch()
        case .charging, .launching: break
        }
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        // Die Klappe hebt sich ein Stück, als würde ein Finger darunter greifen.
        if phase == .closed, !isLocked { swing(to: Self.peekAngle, style: .ease) }
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        if phase == .closed { swing(to: 0, style: .ease) }
    }

    func open() {
        phase = .armed
        swing(to: Self.openAngle, style: .spring)
        play("Pop")
        let pulse = CABasicAnimation(keyPath: "shadowOpacity")
        pulse.fromValue = 0.2
        pulse.toValue = 1
        pulse.duration = 0.55
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        button.add(pulse, forKey: "pulse")
        scheduleAutoClose()
        updateAccessibility()
    }

    func close() {
        chargeTimer?.invalidate()
        closeTimer?.invalidate()
        let wasOpen = phase != .closed
        phase = .closed
        resetCharge()
        button.removeAnimation(forKey: "pulse")
        if wasOpen {
            swing(to: hovered && !isLocked ? Self.peekAngle : 0, style: .drop)
            play("Tink", volume: 0.4)
        }
        updateAccessibility()
    }

    private func scheduleAutoClose() {
        closeTimer?.invalidate()
        closeTimer = Timer.scheduledTimer(withTimeInterval: Self.autoCloseTime, repeats: false) { [weak self] _ in self?.close() }
    }

    private func startCharge() {
        phase = .charging
        closeTimer?.invalidate()
        quietly {
            ring.strokeEnd = 1
            heat.opacity = 1
        }
        let fill = CABasicAnimation(keyPath: "strokeEnd")
        fill.fromValue = 0
        fill.toValue = 1
        fill.duration = Self.holdTime
        ring.add(fill, forKey: "charge")
        let glow = CABasicAnimation(keyPath: "opacity")
        glow.fromValue = 0
        glow.toValue = 1
        glow.duration = Self.holdTime
        glow.timingFunction = CAMediaTimingFunction(name: .easeIn)
        heat.add(glow, forKey: "charge")
        stage.add(Self.tremble(duration: Self.holdTime), forKey: "tremble")
        chargeTimer = Timer.scheduledTimer(withTimeInterval: Self.holdTime, repeats: false) { [weak self] _ in self?.launch() }
        updateAccessibility()
    }

    private func abortCharge() {
        chargeTimer?.invalidate()
        phase = .armed
        resetCharge()
        scheduleAutoClose()
        updateAccessibility()
    }

    /// Ring und Glut laufen von ihrem aktuellen Stand zurück auf null.
    private func resetCharge() {
        stage.removeAnimation(forKey: "tremble")
        let ringNow = ring.presentation()?.strokeEnd ?? ring.strokeEnd
        let heatNow = heat.presentation()?.opacity ?? heat.opacity
        ring.removeAnimation(forKey: "charge")
        heat.removeAnimation(forKey: "charge")
        quietly {
            ring.strokeEnd = 0
            heat.opacity = 0
        }
        guard ringNow > 0 || heatNow > 0 else { return }
        let drain = CABasicAnimation(keyPath: "strokeEnd")
        drain.fromValue = ringNow
        drain.toValue = 0
        drain.duration = 0.25
        ring.add(drain, forKey: "drain")
        let cool = CABasicAnimation(keyPath: "opacity")
        cool.fromValue = heatNow
        cool.toValue = 0
        cool.duration = 0.35
        heat.add(cool, forKey: "drain")
    }

    private func launch() {
        chargeTimer?.invalidate()
        closeTimer?.invalidate()
        phase = .launching
        stage.removeAnimation(forKey: "tremble")
        let started = onLaunch?() ?? false
        if started {
            play("Hero")
            LaunchFX.play(from: self)
        }
        // Nach der Zündung fällt die Klappe zu. Ob Fable läuft, zeigt danach die Statusline.
        DispatchQueue.main.asyncAfter(deadline: .now() + (started ? 0.8 : 0.1)) { [weak self] in self?.close() }
    }

    /// Gesperrte Klappe: Sie ruckelt, geht aber nicht auf.
    private func rattle() {
        let shake = CAKeyframeAnimation(keyPath: "transform.rotation.x")
        shake.values = [0, -0.22, 0, -0.12, 0, -0.05, 0]
        shake.duration = 0.4
        cover.add(shake, forKey: "rattle")
        play("Basso", volume: 0.5)
    }

    // MARK: Bewegung

    enum SwingStyle { case spring, drop, ease }

    /// Winkel der Klappe, wie er gerade zu sehen ist.
    var presentedAngle: CGFloat {
        let transform = (cover.presentation() ?? cover).transform
        return atan2(transform.m23, transform.m22)
    }

    private func swing(to target: CGFloat, style: SwingStyle) {
        let start = presentedAngle
        quietly { cover.transform = CATransform3DMakeRotation(target, 1, 0, 0) }
        let animation: CAAnimation
        switch style {
        case .spring:
            let spring = CASpringAnimation(keyPath: "transform.rotation.x")
            spring.fromValue = start
            spring.toValue = target
            spring.damping = 16
            spring.stiffness = 170
            spring.duration = spring.settlingDuration
            animation = spring
        case .drop:
            // Fällt wie unter Schwerkraft und federt kurz nach.
            let drop = CAKeyframeAnimation(keyPath: "transform.rotation.x")
            drop.values = [start, target, target - 0.1, target]
            drop.keyTimes = [0, 0.62, 0.8, 1]
            drop.timingFunctions = [CAMediaTimingFunction(name: .easeIn), CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeIn)]
            drop.duration = 0.34
            animation = drop
        case .ease:
            let ease = CABasicAnimation(keyPath: "transform.rotation.x")
            ease.fromValue = start
            ease.toValue = target
            ease.duration = 0.18
            ease.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animation = ease
        }
        cover.add(animation, forKey: "swing")
    }

    /// Das Gehäuse zittert immer stärker, je länger der Knopf gehalten wird.
    private static func tremble(duration: TimeInterval) -> CAAnimation {
        let steps = 36
        func values(_ seed: Int) -> [CGFloat] {
            (0...steps).map { step in
                let strength = pow(CGFloat(step) / CGFloat(steps), 1.6) * 1.6
                return step == steps ? 0 : (step + seed).isMultiple(of: 2) ? strength : -strength
            }
        }
        let x = CAKeyframeAnimation(keyPath: "transform.translation.x")
        x.values = values(0)
        let y = CAKeyframeAnimation(keyPath: "transform.translation.y")
        y.values = values(1).map { $0 * 0.5 }
        let group = CAAnimationGroup()
        group.animations = [x, y]
        group.duration = duration
        return group
    }

    // MARK: Aussehen

    override func layout() {
        super.layout()
        let well = wellRect
        // Der Ring um den Knopf bleibt innerhalb der Warnstreifen.
        let size = min(20, well.height - 14, well.width - 14)
        let center = CGPoint(x: well.midX, y: well.midY)
        quietly {
            stage.frame = bounds
            plate.frame = bounds
            button.frame = CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
            button.shadowPath = CGPath(ellipseIn: button.bounds, transform: nil)
            heat.frame = button.frame
            heat.cornerRadius = size / 2
            let path = CGMutablePath()
            path.addArc(center: center, radius: size / 2 + 3.5, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
            for shape in [track, ring] {
                shape.frame = bounds
                shape.path = path
            }
            // Die Klappe hängt oben am Scharnier und deckt die Mulde ganz ab.
            cover.bounds = CGRect(origin: .zero, size: well.size)
            cover.position = CGPoint(x: well.midX, y: well.maxY)
            coverFront.frame = cover.bounds
            coverBack.bounds = cover.bounds
            coverBack.position = CGPoint(x: cover.bounds.midX, y: cover.bounds.midY)
            hinge.frame = CGRect(x: well.minX + 3, y: well.maxY - 1.5, width: well.width - 6, height: 5)
        }
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 8, cornerHeight: 8, transform: nil)
        redrawIfNeeded()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        redrawIfNeeded()
    }

    /// Mulde unter der Klappe, gleich groß wie die Klappe.
    private var wellRect: CGRect {
        CGRect(x: 5, y: 4, width: max(0, bounds.width - 10), height: max(0, bounds.height - 12))
    }

    private var variant: Int { isLocked ? 2 : isActive ? 1 : 0 }

    private func redrawIfNeeded() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        guard bounds.width > 20, bounds.height > 20,
              bounds.size != drawnSize || scale != drawnScale || variant != drawnVariant else { return }
        drawnSize = bounds.size
        drawnScale = scale
        drawnVariant = variant
        let well = wellRect
        let look = variant
        quietly {
            for sub in [plate, button, coverFront, coverBack] { sub.contentsScale = scale }
            plate.contents = Art.image(bounds.size, scale: scale) { Art.plate($0, well: well) }
            button.contents = Art.image(button.bounds.size, scale: scale, draw: Art.button)
            coverFront.contents = Art.image(well.size, scale: scale) { Art.coverFront($0, variant: look) }
            coverBack.contents = Art.image(well.size, scale: scale, draw: Art.coverBack)
        }
    }

    private func updateLook() {
        redrawIfNeeded()
        if let layer {
            layer.removeAnimation(forKey: "glow")
            layer.shadowOpacity = 0
            if isActive {
                // Fable läuft: Das Gehäuse glüht. Nach der Testzeit blinkt es rot, dann bitte zurück auf Opus.
                layer.shadowColor = (isLocked ? NSColor.systemRed : rgb(1, 0.5, 0.1)).cgColor
                layer.shadowOpacity = 0.6
                let pulse = CABasicAnimation(keyPath: "shadowOpacity")
                pulse.fromValue = 0.25
                pulse.toValue = 1
                pulse.duration = isLocked ? 0.35 : 1.4
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer.add(pulse, forKey: "glow")
            }
        }
        if isLocked {
            toolTip = isActive
                ? "Testzeit vorbei, Fable läuft aber noch und kostet Credits. Bitte auf Opus zurückstellen."
                : "Testzeit vorbei: Fable kostet jetzt Credits. Die Klappe bleibt zu."
        } else if isActive {
            toolTip = "Fable 5.2 läuft in diesem Tab. Zurück mit Haiku, Sonnet oder Opus."
        } else {
            let model = ModelChoice.fable
            toolTip = "Fable 5.2, das stärkste Modell. Bis 16.11. im Abo enthalten, höchstens für 50 % deiner Limits, "
                + "und es verbraucht sie viel schneller als Opus. $\(model.input) Eingabe, $\(model.output) Ausgabe pro 1 Mio. Tokens.\n"
                + "Klappe anheben, dann den Knopf gedrückt halten, bis der Ring voll ist."
        }
        updateAccessibility()
    }

    private func updateAccessibility() {
        setAccessibilityLabel(isActive ? "Fable, läuft" : "Fable einschalten")
        let state: String
        switch phase {
        case .closed: state = isLocked ? "Gesperrt, Testzeit vorbei" : "Klappe zu. Drücken öffnet die Klappe."
        case .armed: state = "Klappe offen. Noch einmal drücken schaltet auf Fable."
        case .charging, .launching: state = "Zündet"
        }
        setAccessibilityValue(state)
    }

    private func quietly(_ changes: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        changes()
        CATransaction.commit()
    }

    private func play(_ name: String, volume: Float = 0.8) {
        guard let sound = NSSound(named: name)?.copy() as? NSSound else { return }
        sound.volume = volume
        sound.play()
    }
}

private func rgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
}

/// Zeichnungen des Schalters. Alles in Punkt, y = 0 unten.
private enum Art {
    static let yellow = rgb(1, 0.78, 0.05)

    static func image(_ size: CGSize, scale: CGFloat, draw: @escaping (CGRect) -> Void) -> Any? {
        guard size.width > 0, size.height > 0 else { return nil }
        let image = NSImage(size: size, flipped: false) { rect in
            draw(rect)
            return true
        }
        return image.layerContents(forContentsScale: scale)
    }

    /// Gelb-schwarze Warnstreifen schräg über das ganze Rechteck. Der Aufrufer begrenzt die Fläche.
    static func hazard(_ rect: CGRect, stripe: CGFloat = 3, yellow: NSColor = Art.yellow) {
        NSColor(white: 0.06, alpha: 1).setFill()
        rect.fill()
        yellow.setFill()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            let band = NSBezierPath()
            band.move(to: CGPoint(x: x, y: rect.minY))
            band.line(to: CGPoint(x: x + stripe, y: rect.minY))
            band.line(to: CGPoint(x: x + stripe + rect.height, y: rect.maxY))
            band.line(to: CGPoint(x: x + rect.height, y: rect.maxY))
            band.close()
            band.fill()
            x += stripe * 2
        }
    }

    /// Gehäuse aus dunklem Metall mit der Mulde: Warnstreifen am Rand, innen tief schwarz.
    static func plate(_ rect: CGRect, well: CGRect) {
        let body = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        NSGradient(starting: rgb(0.17, 0.19, 0.23), ending: rgb(0.07, 0.08, 0.1))?.draw(in: body, angle: -90)
        NSColor.white.withAlphaComponent(0.09).setStroke()
        body.lineWidth = 1
        body.stroke()
        // Zwei Nieten unten, links und rechts.
        for x in [rect.minX + 2.6, rect.maxX - 2.6] {
            let rivet = NSBezierPath(ovalIn: CGRect(x: x - 1.1, y: rect.minY + 1.6, width: 2.2, height: 2.2))
            NSGradient(starting: rgb(0.7, 0.72, 0.76), ending: rgb(0.25, 0.26, 0.3))?.draw(in: rivet, angle: -90)
        }
        let mould = NSBezierPath(roundedRect: well, xRadius: 6, yRadius: 6)
        NSGraphicsContext.saveGraphicsState()
        mould.addClip()
        hazard(well)
        let inner = NSBezierPath(roundedRect: well.insetBy(dx: 2.5, dy: 2.5), xRadius: 4, yRadius: 4)
        NSGradient(starting: rgb(0.01, 0.01, 0.02), ending: rgb(0.09, 0.09, 0.11))?.draw(in: inner, angle: -90)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.black.withAlphaComponent(0.6).setStroke()
        mould.lineWidth = 1
        mould.stroke()
    }

    /// Der rote Startknopf mit Flamme.
    static func button(_ rect: CGRect) {
        let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
        NSGradient(colors: [rgb(1, 0.8, 0.45), rgb(0.96, 0.32, 0.1), rgb(0.48, 0.04, 0.02)],
                   atLocations: [0, 0.55, 1], colorSpace: .sRGB)?
            .draw(in: circle, relativeCenterPosition: NSPoint(x: -0.2, y: 0.35))
        NSColor.black.withAlphaComponent(0.55).setStroke()
        circle.lineWidth = 1
        circle.stroke()
        let shine = NSBezierPath(ovalIn: CGRect(x: rect.width * 0.27, y: rect.height * 0.56, width: rect.width * 0.46, height: rect.height * 0.3))
        NSGradient(starting: NSColor.white.withAlphaComponent(0.55), ending: NSColor.white.withAlphaComponent(0))?.draw(in: shine, angle: -90)
        symbol("flame.fill", size: rect.width * 0.42, color: NSColor.white.withAlphaComponent(0.95), center: CGPoint(x: rect.midX, y: rect.midY - 0.5))
    }

    /// Oberseite der Klappe: Rot lackiert, unten der Griff mit Warnstreifen. 0 normal, 1 Fable läuft, 2 gesperrt.
    static func coverFront(_ rect: CGRect, variant: Int) {
        let body = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        let colors = variant == 2
            ? [rgb(0.42, 0.44, 0.48), rgb(0.24, 0.25, 0.28), rgb(0.13, 0.13, 0.15)]
            : [rgb(1, 0.33, 0.25), rgb(0.78, 0.1, 0.06), rgb(0.45, 0.03, 0.02)]
        NSGradient(colors: colors, atLocations: [0, 0.55, 1], colorSpace: .sRGB)?.draw(in: body, angle: -90)
        NSGraphicsContext.saveGraphicsState()
        body.addClip()
        let grip = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 6)
        hazard(grip, yellow: variant == 2 ? rgb(0.55, 0.47, 0.15) : yellow)
        NSColor.black.withAlphaComponent(0.35).setFill()
        CGRect(x: rect.minX, y: grip.maxY, width: rect.width, height: 0.8).fill()
        let glare = NSBezierPath(roundedRect: CGRect(x: rect.minX + 2, y: rect.maxY * 0.58, width: rect.width - 4, height: rect.maxY * 0.4),
                                 xRadius: 4, yRadius: 4)
        NSGradient(starting: NSColor.white.withAlphaComponent(0.3), ending: NSColor.white.withAlphaComponent(0))?.draw(in: glare, angle: -90)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.black.withAlphaComponent(0.5).setStroke()
        body.lineWidth = 1
        body.stroke()
        let middle = (grip.maxY + rect.maxY) / 2
        let glow = variant == 1 ? rgb(1, 0.6, 0.1) : nil
        let ink = variant == 1 ? rgb(1, 0.95, 0.75) : NSColor.white.withAlphaComponent(variant == 2 ? 0.6 : 0.93)
        symbol(variant == 2 ? "lock.fill" : "flame.fill", size: 8.5, color: ink, center: CGPoint(x: rect.midX, y: middle + 5), glow: glow)
        label("FABLE", size: 7.5, color: ink, kern: 0.9, center: CGPoint(x: rect.midX, y: middle - 5), glow: glow)
    }

    /// Unterseite der Klappe, sichtbar wenn sie offen steht. Oben liegt die freie Kante, unten das Scharnier.
    static func coverBack(_ rect: CGRect) {
        let body = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSGradient(starting: rgb(0.32, 0.05, 0.03), ending: rgb(0.14, 0.02, 0.01))?.draw(in: body, angle: -90)
        NSGraphicsContext.saveGraphicsState()
        body.addClip()
        NSColor.white.withAlphaComponent(0.05).setFill()
        var y = rect.minY + 2
        while y < rect.maxY - 6 {
            CGRect(x: rect.minX, y: y, width: rect.width, height: 0.7).fill()
            y += 2.5
        }
        hazard(CGRect(x: rect.minX, y: rect.maxY - 5, width: rect.width, height: 5))
        NSGraphicsContext.restoreGraphicsState()
        NSColor.black.withAlphaComponent(0.5).setStroke()
        body.lineWidth = 1
        body.stroke()
        let middle = (rect.maxY - 5) / 2
        label("HALTEN", size: 7.5, color: yellow, kern: 0.6, center: CGPoint(x: rect.midX, y: middle + 3.5))
        symbol("chevron.down", size: 6.5, color: yellow, center: CGPoint(x: rect.midX, y: middle - 5))
    }

    static func symbol(_ name: String, size: CGFloat, color: NSColor, center: CGPoint, glow: NSColor? = nil) {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .bold).applying(.init(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        NSGraphicsContext.saveGraphicsState()
        if let glow { shadow(glow).set() }
        let size = image.size
        image.draw(in: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height))
        NSGraphicsContext.restoreGraphicsState()
    }

    static func label(_ text: String, size: CGFloat, color: NSColor, kern: CGFloat, center: CGPoint, glow: NSColor? = nil) {
        let string = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .heavy),
            .foregroundColor: color,
            .kern: kern
        ])
        // Kein Abstand hinter dem letzten Buchstaben, sonst sitzt das Wort schief.
        string.addAttribute(.kern, value: 0, range: NSRange(location: string.length - 1, length: 1))
        if let glow { string.addAttribute(.shadow, value: shadow(glow), range: NSRange(location: 0, length: string.length)) }
        let size = string.size()
        string.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
    }

    static func shadow(_ color: NSColor) -> NSShadow {
        let shadow = NSShadow()
        shadow.shadowColor = color
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = .zero
        return shadow
    }
}

/// Zündung: Lichtblitz, zwei Druckwellen, Funkenregen und der Schriftzug über das ganze Fenster, dazu ein kurzes Beben.
/// Liegt auf einer eigenen Ebene ganz oben, die keine Klicks annimmt, und verschwindet nach knapp drei Sekunden.
enum LaunchFX {
    static func play(from source: NSView) {
        guard let host = source.window?.contentView else { return }
        let overlay = play(in: host) { overlay in
            source.convert(CGPoint(x: source.bounds.midX, y: source.bounds.midY), to: overlay)
        }
        shake(host)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { overlay.removeFromSuperview() }
    }

    /// Baut die Effekte auf. Der Ursprung wird erst gerechnet, wenn die Ebene im Fenster liegt.
    @discardableResult
    static func play(in host: NSView, origin: (NSView) -> CGPoint) -> NSView {
        let overlay = PassThroughView(frame: host.bounds)
        overlay.wantsLayer = true
        overlay.autoresizingMask = [.width, .height]
        host.addSubview(overlay)
        guard let root = overlay.layer else { return overlay }
        let point = origin(overlay)
        let bounds = root.bounds
        let reach = hypot(max(point.x, bounds.width - point.x), max(point.y, bounds.height - point.y))
        let scale = host.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let now = CACurrentMediaTime()

        let flash = CAGradientLayer()
        flash.frame = bounds
        flash.type = .radial
        flash.colors = [rgb(1, 0.97, 0.9, 0.95).cgColor, rgb(1, 0.55, 0.15, 0.55).cgColor, rgb(1, 0.4, 0.1, 0).cgColor]
        flash.locations = [0, 0.22, 1]
        let start = CGPoint(x: point.x / max(1, bounds.width), y: point.y / max(1, bounds.height))
        flash.startPoint = start
        flash.endPoint = CGPoint(x: start.x + reach * 0.8 / max(1, bounds.width), y: start.y + reach * 0.8 / max(1, bounds.height))
        flash.opacity = 0
        let blink = CAKeyframeAnimation(keyPath: "opacity")
        blink.values = [0, 0.9, 0]
        blink.keyTimes = [0, 0.1, 1]
        blink.duration = 0.75
        flash.add(blink, forKey: "flash")
        root.addSublayer(flash)

        for (index, wave) in [(rgb(1, 0.6, 0.15), 7.0), (rgb(1, 0.95, 0.85), 2.5)].enumerated() {
            let shape = CAShapeLayer()
            shape.frame = bounds
            shape.fillColor = nil
            shape.strokeColor = wave.0.cgColor
            shape.lineWidth = 0.5
            shape.opacity = 0
            let grow = CABasicAnimation(keyPath: "path")
            grow.fromValue = CGPath(ellipseIn: CGRect(x: point.x - 10, y: point.y - 10, width: 20, height: 20), transform: nil)
            grow.toValue = CGPath(ellipseIn: CGRect(x: point.x - reach, y: point.y - reach, width: reach * 2, height: reach * 2), transform: nil)
            grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.15, 0.7, 0.3, 1)
            let thin = CABasicAnimation(keyPath: "lineWidth")
            thin.fromValue = wave.1
            thin.toValue = 0.5
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            let group = CAAnimationGroup()
            group.animations = [grow, thin, fade]
            group.duration = 0.95
            group.beginTime = now + Double(index) * 0.12
            group.fillMode = .backwards
            shape.add(group, forKey: "wave")
            root.addSublayer(shape)
        }

        let emitter = CAEmitterLayer()
        emitter.frame = bounds
        emitter.emitterPosition = point
        emitter.emitterShape = .circle
        emitter.emitterSize = CGSize(width: 26, height: 26)
        emitter.renderMode = .additive
        emitter.beginTime = now
        emitter.emitterCells = particles()
        root.addSublayer(emitter)
        // Nur ein kurzer Stoß, danach fliegen die Funken aus.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { emitter.birthRate = 0 }

        let hud = CALayer()
        hud.frame = bounds
        hud.opacity = 0
        let title = textLayer("FABLE", size: 58, weight: .black, kern: 18, color: .white, scale: scale)
        title.shadowColor = rgb(1, 0.5, 0.1).cgColor
        title.shadowRadius = 18
        title.shadowOpacity = 1
        title.shadowOffset = .zero
        title.position = CGPoint(x: bounds.midX, y: bounds.midY + 14)
        let subtitle = textLayer("5.2  ·  GEZÜNDET", size: 13, weight: .bold, kern: 6, color: rgb(1, 0.75, 0.3), scale: scale)
        subtitle.position = CGPoint(x: bounds.midX, y: bounds.midY - 30)
        hud.addSublayer(title)
        hud.addSublayer(subtitle)
        let appear = CAKeyframeAnimation(keyPath: "opacity")
        appear.values = [0, 1, 1, 0]
        appear.keyTimes = [0, 0.12, 0.68, 1]
        let zoom = CAKeyframeAnimation(keyPath: "transform.scale")
        zoom.values = [1.45, 1, 1.02, 1.08]
        zoom.keyTimes = [0, 0.14, 0.68, 1]
        zoom.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeIn)]
        let showUp = CAAnimationGroup()
        showUp.animations = [appear, zoom]
        showUp.duration = 1.8
        showUp.beginTime = now + 0.08
        showUp.fillMode = .backwards
        hud.add(showUp, forKey: "hud")
        root.addSublayer(hud)
        return overlay
    }

    private static func shake(_ host: NSView) {
        let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
        shake.values = [0, -7, 6, -5, 4, -2.5, 1.5, 0]
        shake.duration = 0.45
        shake.isAdditive = true
        host.layer?.add(shake, forKey: "launchShake")
    }

    private static func textLayer(_ text: String, size: CGFloat, weight: NSFont.Weight, kern: CGFloat, color: NSColor, scale: CGFloat) -> CATextLayer {
        let string = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
            .kern: kern
        ])
        string.addAttribute(.kern, value: 0, range: NSRange(location: string.length - 1, length: 1))
        let layer = CATextLayer()
        layer.string = string
        layer.alignmentMode = .center
        layer.contentsScale = scale
        let size = string.size()
        layer.bounds = CGRect(x: 0, y: 0, width: ceil(size.width) + 4, height: ceil(size.height) + 2)
        return layer
    }

    private static func particles() -> [CAEmitterCell] {
        let dot = softDot()
        // In AppKit zeigt y nach oben, der Winkel π/2 also nach oben aus der Leiste heraus.
        let spark = CAEmitterCell()
        spark.contents = dot
        spark.birthRate = 900
        spark.lifetime = 1.3
        spark.lifetimeRange = 0.6
        spark.velocity = 680
        spark.velocityRange = 320
        spark.emissionLongitude = .pi / 2
        spark.emissionRange = .pi * 0.42
        spark.yAcceleration = -650
        spark.scale = 0.22
        spark.scaleRange = 0.1
        spark.color = rgb(1, 0.8, 0.4).cgColor
        spark.greenRange = 0.2
        spark.alphaSpeed = -0.6

        let ember = CAEmitterCell()
        ember.contents = dot
        ember.birthRate = 160
        ember.lifetime = 2.2
        ember.lifetimeRange = 0.8
        ember.velocity = 300
        ember.velocityRange = 120
        ember.emissionLongitude = .pi / 2
        ember.emissionRange = .pi * 0.6
        ember.yAcceleration = -120
        ember.scale = 0.42
        ember.scaleRange = 0.18
        ember.scaleSpeed = -0.12
        ember.color = rgb(1, 0.42, 0.1).cgColor
        ember.alphaSpeed = -0.4

        let flame = CAEmitterCell()
        flame.contents = dot
        flame.birthRate = 120
        flame.lifetime = 0.55
        flame.lifetimeRange = 0.2
        flame.velocity = 420
        flame.velocityRange = 140
        flame.emissionLongitude = .pi / 2
        flame.emissionRange = .pi * 0.18
        flame.scale = 1.7
        flame.scaleRange = 0.5
        flame.scaleSpeed = -1.6
        flame.color = rgb(1, 0.55, 0.15, 0.7).cgColor
        flame.alphaSpeed = -1.4
        return [flame, ember, spark]
    }

    /// Weicher, runder Lichtpunkt als Vorlage für alle Funken.
    private static func softDot() -> CGImage? {
        let size = 32
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let colors = [CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0)] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1]) else { return nil }
        let center = CGPoint(x: CGFloat(size) / 2, y: CGFloat(size) / 2)
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: CGFloat(size) / 2, options: [])
        return context.makeImage()
    }
}

/// Ebene für Effekte, Klicks gehen durch sie hindurch.
private final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
