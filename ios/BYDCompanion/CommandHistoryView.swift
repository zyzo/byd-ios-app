import SwiftUI

/// Every command sent to the car lately, from the server's log: when, what, from where and
/// whether the car confirmed it. A command whose source is "Not this app" reached the server
/// without the app's labels, so something else holding the server's token sent it.
struct CommandHistorySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [CommandLogEntry] = []
    @State private var loading = true
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                } else if !loading, entries.isEmpty {
                    Text("No commands yet").foregroundStyle(.secondary)
                }
                ForEach(entries) { entry in
                    CommandHistoryRow(entry: entry)
                }
            }
            .overlay { if loading, entries.isEmpty { ProgressView() } }
            .navigationTitle("Command history")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .refreshable { await load() }
            .task { await load() }
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        await BluetoothCommandLog.upload()
        do {
            entries = try await CarAPI().commandHistory()
            errorMessage = nil
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct CommandHistoryRow: View {
    let entry: CommandLogEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.label).fontWeight(.semibold)
                Spacer()
                Text(entry.at, format: .dateTime.day().month(.abbreviated).hour().minute().second())
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Image(systemName: entry.channel == "bluetooth" ? "dot.radiowaves.left.and.right" : "cloud")
                Text(sourceText)
                if let phone = entry.phoneName, !phone.isEmpty { Text("· \(phone)") }
            }
            .font(.footnote)
            .foregroundStyle(isForeign ? .red : .secondary)
            HStack(spacing: 6) {
                Text(resultText)
                if let detail = entry.detail { Text("· \(detail)").lineLimit(2) }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            if isForeign {
                Text([entry.ip, entry.userAgent].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var isForeign: Bool { CommandSource(rawValue: entry.source) == nil }

    private var sourceText: String {
        switch CommandSource(rawValue: entry.source) {
        case .app: "App"
        case .widget: "Widget"
        case .handoff: "Widget, through the app"
        case .notification: "Notification"
        case .autolock: "Auto-lock"
        case .autounlock: "Auto-unlock"
        case nil: entry.source.hasPrefix("other:") ? "Not this app (\(entry.source.dropFirst(6)))" : "Not this app"
        }
    }

    private var resultText: String {
        switch entry.result {
        case "confirmed": "Car confirmed"
        case "not_confirmed": "Car didn't confirm"
        case "accepted": "Handed to the server"
        case "failed": "Failed\(entry.status.map { " (\($0))" } ?? "")"
        case "unknown_command": "Unknown command"
        case nil: "No answer recorded"
        case let other?: other
        }
    }
}
