import AppIntents
import WidgetKit

/// Runs one car command from a widget button, through the server (BYD's cloud),
/// without leaving the Home Screen. A widget extension can't use the app's Bluetooth
/// session; when that session is up the keys are links that open the app instead.
struct CarCommandIntent: AppIntent {
    static let title: LocalizedStringResource = "Send a car command"
    static let isDiscoverable = false

    @Parameter(title: "Command")
    var command: String

    init() {}

    init(_ command: CarCommand) {
        self.command = command.rawValue
    }

    func perform() async throws -> some IntentResult {
        guard let command = CarCommand(rawValue: command) else { return .result() }
        // iOS keeps the extension awake only while perform() runs, so wait here until the
        // server has the command; it then sends it to the car whatever happens to us.
        // WidgetKit redraws once this returns, showing the state the command should give.
        do {
            try await CarAPI().dispatch(command, from: .widget)
            RecentCommands.record(command)
            RecentCommands.tapResult = .sent
        } catch {
            RecentCommands.tapResult = .failed
        }
        return .result()
    }
}
