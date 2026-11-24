import AppKit
import SwiftUI

@main
struct SuperNoteDeployerApp: App {
    @State private var deployer = Deployer()

    var body: some Scene {
        MenuBarExtra {
            StatusView(deployer: deployer)
        } label: {
            Image(systemName: deployer.menuBarSymbol)
                .accessibilityLabel("Super Note sur iPad")
        }
        .menuBarExtraStyle(.window)
    }
}

/// Fenêtre ouverte depuis l'icône de la barre des menus.
struct StatusView: View {
    @Bindable var deployer: Deployer

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "ipad")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Super Note sur iPad").font(.headline)
                        Text(deployer.device?.name ?? "Aucun iPad appairé")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()

                row("iPad") {
                    HStack(spacing: 6) {
                        Circle().fill(connectionColor).frame(width: 8, height: 8)
                        Text(connectionText)
                    }
                }
                row("Dernière mise à jour") {
                    Text(lastUpdateText(now: context.date))
                        .foregroundStyle(deployer.updatedToday ? Color.primary : Color.orange)
                }
                row("Profil valable jusqu'au") {
                    Text(profileText(now: context.date))
                        .foregroundStyle(profileIsShort(now: context.date) ? Color.orange : Color.primary)
                }
                row("Prochaine") {
                    Text(nextUpdateText)
                        .foregroundStyle(.secondary)
                }

                if deployer.isBusy {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(deployer.phase == .building ? "Compilation de Super Note…" : "Installation sur l'iPad…")
                    }
                } else if let error = deployer.lastError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .font(.callout)
                }

                Toggle("Aussi quand l'iPad est en Wi-Fi", isOn: $deployer.allowsWiFi)
                    .toggleStyle(.checkbox)
                    .font(.callout)

                Divider()

                HStack {
                    Button("Mettre à jour maintenant") {
                        Task { await deployer.deploy() }
                    }
                    .disabled(deployer.isBusy || deployer.device?.isReachable != true)
                    .keyboardShortcut(.defaultAction)

                    Spacer()

                    Button("Journal") {
                        NSWorkspace.shared.open(Config.logURL)
                    }
                    Button("Quitter") {
                        NSApplication.shared.terminate(nil)
                    }
                }
            }
            .padding(16)
            .frame(width: 340)
        }
        .task { await deployer.refreshDevice() }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            content()
        }
        .font(.callout)
    }

    private var connectionText: String {
        guard let device = deployer.device, device.isReachable else { return "Non connecté" }
        return device.isWired ? "Branché (câble)" : "Connecté en Wi-Fi"
    }

    private var connectionColor: Color {
        guard let device = deployer.device, device.isReachable else { return .secondary }
        return deployer.isDeviceUsable ? .green : .yellow
    }

    private func lastUpdateText(now: Date) -> String {
        guard let date = deployer.lastSuccess else { return "Jamais" }
        if now.timeIntervalSince(date) < 60 { return "À l'instant" }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now)
    }

    private func profileText(now: Date) -> String {
        guard let expiry = deployer.profileExpiry else { return "Inconnu" }
        if expiry < now { return "Expiré" }
        return expiry.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()
            .locale(Locale(identifier: "fr_FR")))
    }

    private func profileIsShort(now: Date) -> Bool {
        guard let expiry = deployer.profileExpiry else { return false }
        return expiry.timeIntervalSince(now) < Config.profileWarning
    }

    private var nextUpdateText: String {
        if deployer.isBusy { return "En cours" }
        if deployer.updatedToday { return "Demain, iPad branché" }
        return deployer.allowsWiFi ? "Dès que l'iPad est joignable" : "Dès que l'iPad est branché"
    }
}
