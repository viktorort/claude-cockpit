import AppKit
import UserNotifications

/// Warnt einmal je Schwelle, wenn das 5-Stunden-Limit steigt. Die Mitteilung nennt das Projekt mit dem größten Anteil.
enum LimitWarning {
    /// Stufen in Prozent des Limits. Jede Stufe meldet sich nur einmal pro Zeitraum.
    static let levels: [Double] = [80, 95]
    private static let levelKey = "limitWarnLevel"
    private static let resetKey = "limitWarnReset"

    static func check(_ limit: UsageLimits.Window?, shares: [String: Double]) {
        guard let limit, !limit.isOver else { return }
        let defaults = UserDefaults.standard
        let reset = limit.resetsAt.timeIntervalSince1970
        // Neuer Zeitraum: die Stufen fangen wieder bei null an.
        var warned = defaults.double(forKey: levelKey)
        if defaults.double(forKey: resetKey) != reset { warned = 0 }
        guard let level = levels.last(where: { limit.percent >= $0 && $0 > warned }) else { return }
        defaults.set(level, forKey: levelKey)
        defaults.set(reset, forKey: resetKey)
        notify(percent: limit.percent, shares: shares)
    }

    private static func notify(percent: Double, shares: [String: Double]) {
        let content = UNMutableNotificationContent()
        content.title = "5-Stunden-Limit bei \(Int(percent.rounded())) %"
        if let top = shares.max(by: { $0.value < $1.value }), top.value > 0 {
            content.body = "Größter Anteil: \(top.key), \(Int(top.value.rounded())) % des Limits."
        } else {
            content.body = "Die Projektaufteilung ist noch leer."
        }
        content.sound = .default
        let request = UNNotificationRequest(identifier: "limit-\(Int(Date().timeIntervalSince1970))", content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            center.add(request)
        }
    }
}
