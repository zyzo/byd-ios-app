import SwiftUI

struct HomeView: View {
    @State private var model = CarViewModel()
    @State private var showingBluetooth = false
    @State private var showingTrips = false
    @State private var showingHistory = false
    @State private var confirming: Confirmation?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                // Until the server answers, show the last known car (or a placeholder) dimmed and
                // untouchable; the chip under the range says it's being read.
                content(model.status ?? .sample)
                    .redacted(reason: model.status == nil ? .placeholder : [])
                    .disabled(model.stale)
                    .animation(.easeInOut(duration: 0.25), value: model.stale)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .scrollIndicators(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .refreshable { await model.load(refresh: true) }
        .safeAreaInset(edge: .bottom) { errorBanner }
        .onOpenURL { model.runHandoff($0) }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                model.ble.connect()
                // Phones that switched these on earlier only have the quiet permission.
                if model.autoLock.isOn || model.autoUnlock.isOn { CarNotifications.requestAlertPermission() }
                Task { await model.loadOnOpen() }
                Task { await BluetoothCommandLog.upload() }
            }
        }
        .confirmationDialog(
            confirming?.title ?? "",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible,
            presenting: confirming
        ) { confirmation in
            Button(confirmation.button, role: confirmation == .honk ? .destructive : nil) {
                switch confirmation {
                case .openTrunk, .closeTrunk: model.toggleTrunk()
                case .openWindows, .closeWindows: model.toggleWindows()
                case .honk: model.honk()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in
            Text(confirmation.message)
        }
        .sheet(isPresented: $showingHistory) {
            CommandHistorySheet()
        }
        .sheet(isPresented: $showingTrips) {
            TripsSheet(store: model.trips, logger: model.tripLogger)
        }
        .sheet(isPresented: $showingBluetooth) {
            BluetoothSheet(link: model.ble, autoUnlock: model.autoUnlock, autoLock: model.autoLock, importing: model.importingKey) {
                Task { await model.importBleKey() }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(carName)
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(1.4)
                    .foregroundStyle(Theme.muted)
                Text(headline)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(Theme.text)
                BluetoothChip(link: model.ble, importing: model.importingKey) {
                    showingBluetooth = true
                }
                .padding(.top, 4)
            }
            Spacer()
            Button { showingHistory = true } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Command history")
        }
    }

    @ViewBuilder
    private func content(_ s: CarStatus) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Battery").font(.system(size: 13)).foregroundStyle(Theme.muted)
                    (Text("\(Int((s.batteryPercent ?? 0).rounded()))")
                        .font(.system(size: 64, weight: .bold))
                        .foregroundColor(Theme.text)
                        + Text("%").font(.system(size: 28, weight: .bold)).foregroundColor(Theme.muted))
                }
                .opacity(dim)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Total range").font(.system(size: 13)).foregroundStyle(Theme.muted)
                    (Text("\(Int((s.rangeTotalKm ?? 0).rounded())) ")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundColor(Theme.text)
                        + Text("km").font(.system(size: 15)).foregroundColor(Theme.muted))
                }
                .opacity(dim)
                statusPill(s)
            }
            Spacer(minLength: 8)
            CarTopView(
                locked: s.locked,
                trunkOpen: s.trunkOpen ?? false,
                windowsOpen: s.windowsOpen ?? false,
                acOn: s.acOn ?? false
            )
            .opacity(dim)
        }

        Group {
            RangeBar(electricKm: s.rangeElectricKm ?? 0, fuelKm: s.rangeFuelKm ?? 0)

            LockButton(locked: s.locked ?? true, busy: model.pending.contains(.lock),
                       bluetooth: overBluetooth(.lock), action: model.toggleLock)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ControlTile(
                    title: "Trunk",
                    systemImage: "car.side.rear.open",
                    detail: s.trunkOpen == true ? "Open" : nil,
                    active: s.trunkOpen == true,
                    busy: model.pending.contains(.trunk),
                    bluetooth: overBluetooth(s.trunkOpen == true ? .trunkClose : .trunkOpen),
                    action: { confirming = s.trunkOpen == true ? .closeTrunk : .openTrunk }
                )
                ControlTile(
                    title: "Windows",
                    systemImage: "car.window.left",
                    detail: s.windowsOpen == true ? "Vent 10%" : nil,
                    active: s.windowsOpen == true,
                    busy: model.pending.contains(.windows),
                    action: { confirming = s.windowsOpen == true ? .closeWindows : .openWindows }
                )
                ControlTile(
                    title: "A/C",
                    systemImage: "snowflake",
                    detail: s.acOn == true ? "On · 21°" : nil,
                    active: s.acOn == true,
                    busy: model.pending.contains(.ac),
                    action: model.toggleAC
                )
                ControlTile(
                    title: "Honk",
                    systemImage: "speaker.wave.3.fill",
                    detail: model.pending.contains(.honk) ? "Horn & lights…" : nil,
                    active: model.pending.contains(.honk),
                    bluetooth: overBluetooth(.honk),
                    action: { confirming = .honk }
                )
            }

            TripsCard(store: model.trips, drivingSince: model.tripLogger.drivingSince) { showingTrips = true }

            TyreCard(tyres: s.tyresBar, odometerKm: s.odometerKm)
        }
        .opacity(dim)
    }

    /// Last-known information is faded until the server confirms it.
    private var dim: Double { model.stale ? 0.45 : 1 }

    /// Whether a key's next command will go over the Bluetooth key rather than the cloud.
    private func overBluetooth(_ command: CarCommand) -> Bool {
        model.ble.state == .ready && command.worksOverBluetooth
    }

    @ViewBuilder
    private func statusPill(_ s: CarStatus) -> some View {
        if model.isRefreshing && (model.stale || model.readingCar) {
            chip {
                ProgressView().controlSize(.mini).tint(Theme.text)
                Text("Reading your car…")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(hex: 0xC9D1D9))
            }
            .unredacted()
        } else {
            lockPill(s)
        }
    }

    private func lockPill(_ s: CarStatus) -> some View {
        var open: [String] = []
        if s.locked == false { open.append("Unlocked") }
        if s.trunkOpen == true { open.append("Trunk open") }
        if s.windowsOpen == true { open.append("Windows open") }
        let secure = open.isEmpty && s.locked == true
        let text = secure ? "Locked" : (open.isEmpty ? "Lock state unknown" : open.joined(separator: " · "))
        let time = s.updatedAt.map { " · " + $0.formatted(date: .omitted, time: .shortened) } ?? ""

        return chip {
            Circle().fill(secure ? Theme.accent : Theme.warning).frame(width: 8, height: 8)
            Text(text + time)
                .font(.system(size: 12))
                .foregroundStyle(Color(hex: 0xC9D1D9))
                .lineLimit(2)
        }
    }

    private func chip<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6, content: content)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Theme.card))
            .overlay(Capsule().strokeBorder(Theme.cardBorder))
    }

    @ViewBuilder
    private var errorBanner: some View {
        if let message = model.errorMessage {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                Text(message).font(.system(size: 14)).foregroundStyle(Theme.text)
                Spacer(minLength: 0)
                Button {
                    model.dismissError()
                    if model.stale { Task { await model.load() } }
                } label: {
                    Text(model.stale ? "Retry" : "OK").font(.system(size: 14, weight: .semibold))
                }
                .tint(Theme.accent)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.warning.opacity(0.6)))
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
    }

    private var carName: String {
        let name = model.status?.model ?? "BYD"
        guard let plate = model.status?.plate, !plate.isEmpty else { return name.uppercased() }
        return "\(name.uppercased()) · \(plate)"
    }

    private var headline: String {
        guard let s = model.status, !model.stale else { return "Connecting…" }
        if s.acOn == true { return "A/C on" }
        if s.charging == true { return "Charging" }
        return "Parked"
    }
}

private enum Confirmation {
    case openTrunk, closeTrunk, openWindows, closeWindows, honk

    var title: String {
        switch self {
        case .openTrunk: "Open the trunk?"
        case .closeTrunk: "Close the trunk?"
        case .openWindows: "Open the windows?"
        case .closeWindows: "Close the windows?"
        case .honk: "Honk the horn?"
        }
    }

    var button: String {
        switch self {
        case .openTrunk: "Open trunk"
        case .closeTrunk: "Close trunk"
        case .openWindows: "Open windows"
        case .closeWindows: "Close windows"
        case .honk: "Honk"
        }
    }

    var message: String {
        switch self {
        case .openTrunk: "The trunk will open."
        case .closeTrunk: "The trunk will close."
        case .openWindows: "The windows will open to vent the car."
        case .closeWindows: "The windows will close."
        case .honk: "The horn will sound and the lights will flash."
        }
    }
}
