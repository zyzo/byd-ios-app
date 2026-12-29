import WidgetKit

struct CarEntry: TimelineEntry {
    var date: Date
    var status: CarStatus?
    /// Set when the server couldn't be reached: the numbers shown are old.
    var offline = false
    /// The app is connected to the car over Bluetooth: its keys open the app to send that way.
    var bluetooth = false
    /// The key just tapped got no answer from the server.
    var commandFailed = false
}

/// Reads the car from the server for each timeline refresh. Commands sent from
/// the widget (CarWidgetIntents.swift) note what they changed in `RecentCommands`
/// so the next refresh shows the expected state even if BYD's cache lags.
struct CarProvider: TimelineProvider {
    private let api = CarAPI()

    func placeholder(in context: Context) -> CarEntry {
        CarEntry(date: .now, status: .sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (CarEntry) -> Void) {
        if context.isPreview {
            completion(CarEntry(date: .now, status: .sample))
            return
        }
        Task { completion(await entry()) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CarEntry>) -> Void) {
        if let timeline = afterTap() {
            completion(timeline)
            return
        }
        Task {
            let entry = await entry()
            var next = Calendar.current.date(byAdding: .minute, value: entry.offline ? 5 : 15, to: .now)!
            if let overlayEnd = RecentCommands.overlayEnd {
                // The keys show what a command should have done, unconfirmed: look again once
                // that guess lapses, so a command the car didn't carry out doesn't linger.
                next = min(next, overlayEnd.addingTimeInterval(5))
            }
            completion(Timeline(entries: [entry], policy: .after(next)))
        }
    }

    /// The redraw right after a key's intent, from what is already known. iOS ignores every tap on
    /// the widget, even the one that opens the app, until this redraw is done: no network here.
    private func afterTap() -> Timeline<CarEntry>? {
        guard let result = RecentCommands.takeTapResult(), var status = RecentCommands.lastKnown else { return nil }
        RecentCommands.overlay(on: &status)
        let bluetooth = CarLinkState.ready && CarLinkState.widgetShowsBluetooth == true
        let entry = CarEntry(date: .now, status: status, bluetooth: bluetooth)
        switch result {
        case .sent:
            let next = (RecentCommands.overlayEnd ?? .now).addingTimeInterval(5)
            return Timeline(entries: [entry], policy: .after(next))
        case .failed:
            // The command may still have reached the car, so read it again soon. The second entry
            // clears the message even if iOS puts that read off.
            var failed = entry
            failed.commandFailed = true
            var cleared = entry
            cleared.date = .now.addingTimeInterval(60)
            return Timeline(entries: [failed, cleared], policy: .after(.now.addingTimeInterval(30)))
        }
    }

    private func entry() async -> CarEntry {
        let bluetooth = await Self.bluetoothReady()
        CarLinkState.widgetShowsBluetooth = bluetooth
        do {
            var status = try await api.status(timeout: 10)
            RecentCommands.overlay(on: &status)
            return CarEntry(date: .now, status: status, bluetooth: bluetooth)
        } catch {
            var status = RecentCommands.lastKnown
            if var s = status {
                RecentCommands.overlay(on: &s)
                status = s
            }
            return CarEntry(date: .now, status: status, offline: true, bluetooth: bluetooth)
        }
    }

    /// The app says its Bluetooth session is up, and iOS confirms the car is still connected.
    static func bluetoothReady() async -> Bool {
        guard CarLinkState.ready else { return false }
        return await BleProbe.carConnected()
    }
}

/// What the widget last sent and last saw, kept in the extension's own defaults.
enum RecentCommands {
    private static let defaults = UserDefaults.standard
    private static let commandKey = "widget.lastCommand"
    private static let commandDateKey = "widget.lastCommandDate"
    private static let statusKey = "widget.lastStatus"
    private static let tapResultKey = "widget.tapResult"
    private static let tapResultDateKey = "widget.tapResultDate"
    /// BYD's cached status can lag a command by a while.
    private static let overlayWindow: TimeInterval = 90

    enum TapResult: String {
        case sent, failed
    }

    /// How the key tap that is about to redraw the widget went.
    static var tapResult: TapResult? {
        get { defaults.string(forKey: tapResultKey).flatMap(TapResult.init) }
        set {
            defaults.set(newValue?.rawValue, forKey: tapResultKey)
            defaults.set(Date.now.timeIntervalSinceReferenceDate, forKey: tapResultDateKey)
        }
    }

    /// The result of a tap that just finished, once: later refreshes read the server again.
    static func takeTapResult() -> TapResult? {
        guard let result = tapResult else { return nil }
        let at = Date(timeIntervalSinceReferenceDate: defaults.double(forKey: tapResultDateKey))
        tapResult = nil
        return Date.now.timeIntervalSince(at) < 5 ? result : nil
    }

    /// When the last command stops being shown over the server's status, if it still is.
    static var overlayEnd: Date? {
        guard defaults.string(forKey: commandKey) != nil else { return nil }
        let end = Date(timeIntervalSinceReferenceDate: defaults.double(forKey: commandDateKey)).addingTimeInterval(overlayWindow)
        return end > .now ? end : nil
    }

    static func record(_ command: CarCommand) {
        defaults.set(command.rawValue, forKey: commandKey)
        defaults.set(Date.now.timeIntervalSinceReferenceDate, forKey: commandDateKey)
    }

    /// Applies the last command on top of `status` if it was sent recently, and remembers the result.
    static func overlay(on status: inout CarStatus) {
        if let raw = defaults.string(forKey: commandKey), let command = CarCommand(rawValue: raw) {
            let sent = Date(timeIntervalSinceReferenceDate: defaults.double(forKey: commandDateKey))
            if Date.now.timeIntervalSince(sent) < overlayWindow {
                status.apply(command)
            }
        }
        if let data = try? encoder.encode(status) {
            defaults.set(data, forKey: statusKey)
        }
    }

    static var lastKnown: CarStatus? {
        guard let data = defaults.data(forKey: statusKey) else { return nil }
        return try? decoder.decode(CarStatus.self, from: data)
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static var decoder: JSONDecoder { CarStatus.decoder }
}
