import Foundation

/// What the app tells the widget about its Bluetooth link to the car, through the
/// App Group's shared defaults, and the command a widget key hands to the app.
enum CarLinkState {
    static let serviceUUID = "42594420-4155-544F-E0A9-E50E24DCCA9E"

    private static let defaults = UserDefaults(suiteName: AppConfig.appGroup)
    private static let readyKey = "link.ready"
    private static let handoffScheme = "byd-companion-widget"
    private static let widgetShowsKey = "link.widgetShows"

    /// True while the app holds an authenticated Bluetooth session with the car.
    /// Written by the app; the widget confirms it against the live Bluetooth connection.
    static var ready: Bool {
        get { defaults?.bool(forKey: readyKey) ?? false }
        set { defaults?.set(newValue, forKey: readyKey) }
    }

    /// Whether the widget last drew its keys with the Bluetooth badge. Written by the widget,
    /// so the app can ask for a redraw when iOS dropped one or the widget looked too early.
    static var widgetShowsBluetooth: Bool? {
        get { defaults?.object(forKey: widgetShowsKey) as? Bool }
        set { defaults?.set(newValue, forKey: widgetShowsKey) }
    }

    /// The link behind a widget key while the car is reachable over Bluetooth: opens the app,
    /// which sends the command. The scheme is deliberately not registered in Info.plist. iOS
    /// gives a widget's links to its own app regardless, and no web page or other app can
    /// then use one to unlock the car.
    static func handoffURL(_ command: CarCommand) -> URL {
        URL(string: "\(handoffScheme)://command/\(command.rawValue)")!
    }

    static func handoffCommand(from url: URL) -> CarCommand? {
        guard url.scheme == handoffScheme, url.host() == "command" else { return nil }
        return CarCommand(rawValue: url.lastPathComponent)
    }
}
