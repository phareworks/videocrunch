import AppKit
import os
import UserNotifications

/// Progress on the Dock icon while an encode runs, so a glance is enough.
@MainActor
enum DockProgress {
    private static var view: DockProgressView?
    private static var shownPercent: Int?

    /// `fraction` 0…1 draws the bar; nil restores the plain icon.
    static func show(_ fraction: Double?) {
        // No application object, no Dock tile (the logic tests run without one).
        guard let tile = NSApp?.dockTile else { return }
        guard let fraction else {
            view = nil
            shownPercent = nil
            tile.contentView = nil
            tile.display()
            return
        }
        // Redrawing the tile on every output line is wasted work.
        let percent = Int((min(1, max(0, fraction)) * 100).rounded())
        guard percent != shownPercent else { return }
        shownPercent = percent
        if view == nil {
            let progressView = DockProgressView(frame: NSRect(origin: .zero, size: tile.size))
            view = progressView
            tile.contentView = progressView
        }
        view?.fraction = Double(percent) / 100
        tile.display()
    }
}

@MainActor
final class DockProgressView: NSView {
    var fraction: Double = 0

    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage?.draw(in: bounds)
        // Inside the icon's tile (the icon grid leaves a ~10 % margin), white on
        // a dark track so it reads on the blue tile at Dock size.
        let track = NSRect(x: bounds.width * 0.2, y: bounds.height * 0.17,
                           width: bounds.width * 0.6, height: bounds.height * 0.09)
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: track, xRadius: track.height / 2, yRadius: track.height / 2).fill()
        let inner = track.insetBy(dx: track.height * 0.2, dy: track.height * 0.2)
        var bar = inner
        bar.size.width = max(inner.height, inner.width * fraction)
        NSColor.white.setFill()
        NSBezierPath(roundedRect: bar, xRadius: bar.height / 2, yRadius: bar.height / 2).fill()
    }
}

/// macOS notifications for a finished run, with "Im Finder zeigen".
enum Notifier {
    static let category = "videocrunch.done"
    static let revealAction = "reveal"
    private static let enabledLock = OSAllocatedUnfairLock(initialState: true)

    static var isEnabled: Bool {
        get { enabledLock.withLock { $0 } }
        set { enabledLock.withLock { $0 = newValue } }
    }

    static func register(delegate: UNUserNotificationCenterDelegate) {
        let center = UNUserNotificationCenter.current()
        center.delegate = delegate
        let reveal = UNNotificationAction(identifier: revealAction, title: L("action.reveal_in_finder"))
        center.setNotificationCategories([
            UNNotificationCategory(identifier: category, actions: [reveal], intentIdentifiers: [])
        ])
    }

    /// Only when the app is in the background: in front, the Fertig page
    /// already says it.
    @MainActor
    static func notify(title: String, body: String) {
        guard isEnabled, !NSApp.isActive else { return }
        let center = UNUserNotificationCenter.current()
        let deliver: @Sendable () -> Void = {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.categoryIdentifier = category
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            ) { _ in }
        }
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                deliver()
            case .notDetermined:
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    if granted { deliver() }
                }
            case .denied:
                break
            @unknown default:
                break
            }
        }
    }

}

/// "ca. 3 Min", "unter 1 Min", "ca. 1 Std 10 Min".
func formatDuration(_ seconds: Double) -> String {
    let minutes = Int((seconds / 60).rounded())
    if minutes < 1 { return L("duration.under_min") }
    if minutes < 60 { return L("duration.minutes_fmt", minutes) }
    let rest = minutes % 60
    return rest == 0 ? L("duration.hours_fmt", minutes / 60) : L("duration.hours_minutes_fmt", minutes / 60, rest)
}
