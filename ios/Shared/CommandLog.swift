import Foundation

/// One command from the server's log (GET /commands).
struct CommandLogEntry: Decodable, Identifiable {
    let id: String
    let at: Date
    let command: String
    /// "cloud" (through the server) or "bluetooth" (straight to the car, reported by the app).
    let channel: String
    /// A CommandSource raw value, "unknown" when the request didn't say, or "other:…".
    let source: String
    let phoneName: String?
    let ip: String?
    let userAgent: String?
    let status: Int?
    let result: String?
    let detail: String?

    var label: String { CarCommand(rawValue: command)?.label ?? command }
}

struct CommandHistoryResponse: Decodable {
    let commands: [CommandLogEntry]
}

/// A command the app sent over Bluetooth, waiting to be reported to the server.
struct BluetoothCommandReport: Codable {
    let id: String
    let command: String
    let source: String
    let at: Date
    let result: String
    var detail: String?
}

struct BluetoothCommandsBody: Encodable {
    let phoneId: String
    let phoneName: String
    let entries: [BluetoothCommandReport]
}

/// Bluetooth commands go straight to the car, so the server's log only has them once the app
/// reports them. Reports wait in the App Group's defaults until an upload succeeds; auto-lock
/// and auto-unlock run in the background, where the upload often can't finish.
@MainActor
enum BluetoothCommandLog {
    private static let key = "commands.bluetoothPending"
    private static let limit = 200
    private static let defaults = UserDefaults(suiteName: AppConfig.appGroup) ?? .standard
    private static var uploading = false

    static func record(_ command: CarCommand, from source: CommandSource, result: String, detail: String? = nil) {
        guard !AppConfig.demo else { return }
        var entries = pending
        entries.append(BluetoothCommandReport(
            id: UUID().uuidString, command: command.rawValue, source: source.rawValue,
            at: .now, result: result, detail: detail
        ))
        pending = Array(entries.suffix(limit))
        Task { await upload() }
    }

    /// Sends what is waiting; the server stores each report once, so a retry is harmless.
    static func upload() async {
        let entries = pending
        guard !entries.isEmpty, !uploading else { return }
        uploading = true
        defer { uploading = false }
        do {
            try await CarAPI().reportBluetoothCommands(entries)
            let sent = Set(entries.map(\.id))
            pending = pending.filter { !sent.contains($0.id) }
        } catch {
            // Kept for the next try: the app's next launch or next Bluetooth command.
        }
    }

    private static var pending: [BluetoothCommandReport] {
        get {
            guard let data = defaults.data(forKey: key) else { return [] }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return (try? decoder.decode([BluetoothCommandReport].self, from: data)) ?? []
        }
        set {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            defaults.set(try? encoder.encode(newValue), forKey: key)
        }
    }
}
