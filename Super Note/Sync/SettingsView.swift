import SwiftUI

/// Réglages de l'app : compte Nextcloud (URL, utilisateur, mot de passe
/// d'application) et synchronisation.
struct SettingsView: View {
    @Environment(SyncEngine.self) private var sync
    @Environment(\.dismiss) private var dismiss

    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var remoteFolder = "Super Note"
    @State private var isSaving = false
    @State private var message: Message?
    @State private var isConfirmingDisconnect = false
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system

    private enum Message: Equatable {
        case success(String)
        case error(String)
    }

    private var hasChanges: Bool {
        guard let config = sync.config else { return true }
        return NextcloudConfig.normalizedServer(server) != config.serverURL
            || username.trimmingCharacters(in: .whitespaces) != config.username
            || NextcloudConfig.normalizedFolder(remoteFolder) != config.remoteFolder
            || !password.isEmpty
    }

    private var canSave: Bool {
        !server.trimmingCharacters(in: .whitespaces).isEmpty
            && !username.trimmingCharacters(in: .whitespaces).isEmpty
            && (sync.isConfigured || !password.isEmpty)
            && hasChanges
            && !isSaving
    }

    var body: some View {
        @Bindable var sync = sync

        NavigationStack {
            Form {
                Section {
                    Picker("Thème", selection: $appearance) {
                        ForEach(AppAppearance.allCases) { option in
                            Label(option.title, systemImage: option.symbol).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                } header: {
                    Text("Apparence")
                } footer: {
                    Text("Automatique suit le réglage de l'iPad. La feuille reste toujours blanche.")
                }

                Section {
                    LabeledContent("URL du serveur") {
                        TextField("https://cloud.exemple.fr", text: $server)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Nom d'utilisateur") {
                        TextField("utilisateur", text: $username)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Mot de passe") {
                        SecureField(sync.isConfigured ? "Enregistré" : "Mot de passe d'application", text: $password)
                            .textContentType(.password)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Dossier distant") {
                        TextField("Super Note", text: $remoteFolder)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                } header: {
                    Text("Nextcloud")
                } footer: {
                    Text("Utilisez un mot de passe d'application : dans Nextcloud, Paramètres personnels → Sécurité → Appareils et sessions → « Créer un nouveau mot de passe d'application ». Le dossier distant est créé s'il n'existe pas.")
                }

                Section {
                    Button {
                        save()
                    } label: {
                        HStack {
                            Text(sync.isConfigured ? "Enregistrer et se reconnecter" : "Se connecter et synchroniser")
                            Spacer()
                            if isSaving { ProgressView() }
                        }
                    }
                    .disabled(!canSave)
                } footer: {
                    switch message {
                    case .success(let text):
                        Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .error(let text):
                        Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    case nil:
                        EmptyView()
                    }
                }

                if sync.isConfigured {
                    Section {
                        // Le message d'erreur peut être long : il passe sous le
                        // libellé au lieu d'être écrasé sur une ligne.
                        VStack(alignment: .leading, spacing: 4) {
                            Text("État")
                            SyncStatusLabel(isMultiline: true)
                                .font(.subheadline)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 2)
                        .accessibilityElement(children: .combine)
                        Toggle("Synchronisation automatique", isOn: $sync.isAutoSyncEnabled)
                        Button {
                            Task { await sync.syncNow() }
                        } label: {
                            Label("Synchroniser maintenant", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(sync.status == .syncing)
                    } header: {
                        Text("Synchronisation")
                    } footer: {
                        Text(Self.syncFooter)
                    }

                    Section {
                        Button("Se déconnecter de Nextcloud", role: .destructive) {
                            isConfirmingDisconnect = true
                        }
                    } footer: {
                        Text("Vos notes restent sur l'iPad et sur Nextcloud.")
                    }
                }
            }
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
            .confirmationDialog("Se déconnecter de Nextcloud ?", isPresented: $isConfirmingDisconnect, titleVisibility: .visible) {
                Button("Se déconnecter", role: .destructive) {
                    sync.disconnect()
                    password = ""
                    message = nil
                }
            }
            .onAppear(perform: loadConfig)
        }
    }

    /// Comportement réel de `SyncEngine` : passage toutes les 15 s tant que
    /// l'app est au premier plan, 2 s après un changement dans la
    /// bibliothèque, à la fermeture d'une note et au passage en arrière-plan ;
    /// une note ouverte est laissée de côté jusqu'à sa fermeture.
    static let syncFooter = "Avec la synchronisation automatique, les notes sont synchronisées toutes les 15 secondes tant que Super Note est ouverte, quelques secondes après chaque changement dans la bibliothèque et quand vous quittez l'app. Une note en cours de modification est envoyée quand vous la fermez. Si une note a été modifiée des deux côtés, la version de cet appareil est conservée sous le nom « … (conflit) »."

    private func loadConfig() {
        guard let config = sync.config else { return }
        server = config.serverURL
        username = config.username
        remoteFolder = config.remoteFolder
    }

    private func save() {
        isSaving = true
        message = nil
        Task {
            do {
                try await sync.connect(server: server, username: username, password: password, remoteFolder: remoteFolder)
                password = ""
                loadConfig()
                message = .success("Connecté à Nextcloud.")
            } catch {
                message = .error(LibraryError.describe(error))
            }
            isSaving = false
        }
    }
}

/// Icône + texte décrivant l'état de la synchronisation.
struct SyncStatusLabel: View {
    @Environment(SyncEngine.self) private var sync
    /// Dans les réglages, le message d'erreur s'affiche en entier.
    var isMultiline = false

    var body: some View {
        switch sync.status {
        case .notConfigured:
            Label("Non configuré", systemImage: "server.rack")
                .foregroundStyle(.secondary)
        case .syncing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Synchronisation…")
            }
            .foregroundStyle(.secondary)
        case .idle:
            Label(lastSyncText, systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        case .failed(let message):
            Label(message, systemImage: Self.failureSymbol(for: message))
                .foregroundStyle(.red)
                .lineLimit(isMultiline ? nil : 2)
        }
    }

    /// Hors ligne : Wi-Fi barré ; autre échec : triangle d'alerte.
    static func failureSymbol(for message: String) -> String {
        message.contains("connexion Internet") ? "wifi.slash" : "exclamationmark.triangle"
    }

    private var lastSyncText: String {
        guard let date = sync.lastSyncDate else { return "Prêt" }
        if Date.now.timeIntervalSince(date) < 60 { return "Synchronisé à l'instant" }
        return "Synchronisé " + date.formatted(.relative(presentation: .named).locale(Locale(identifier: "fr_FR")))
    }
}

/// Bandeau en bas de la barre latérale (Nextcloud configuré) : état, dernière
/// synchronisation ou erreur. Le toucher ouvre les réglages.
struct SyncStatusBar: View {
    @Environment(SyncEngine.self) private var sync
    var onOpenSettings: () -> Void

    private var symbol: String {
        switch sync.status {
        case .failed(let message): SyncStatusLabel.failureSymbol(for: message)
        default: "arrow.triangle.2.circlepath"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onOpenSettings) {
                HStack(spacing: 10) {
                    // Deux vues distinctes : une rotation interrompue laissait
                    // le triangle d'erreur penché.
                    Group {
                        if sync.status == .syncing {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .symbolEffect(.rotate, isActive: true)
                        } else {
                            Image(systemName: symbol)
                        }
                    }
                    .font(.title3)
                    .foregroundStyle(isFailed ? Color.red : Color.secondary)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Nextcloud").font(.subheadline.weight(.semibold))
                        SyncStatusLabel()
                            .font(.caption)
                            .labelStyle(.titleOnly)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Ouvre les réglages de synchronisation.")

            Button {
                Task { await sync.syncNow() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.body.weight(.medium))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.borderless)
            .disabled(sync.status == .syncing)
            .accessibilityLabel("Synchroniser maintenant")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var isFailed: Bool {
        if case .failed = sync.status { return true }
        return false
    }
}

/// Invitation (affichée une seule fois) à synchroniser avec Nextcloud.
struct SyncSetupPrompt: View {
    var onConfigure: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "server.rack")
                .font(.title3)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text("Synchroniser avec Nextcloud ?")
                    .font(.subheadline.weight(.semibold))
                Text("Retrouvez vos notes sur vos autres appareils.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Configurer", action: onConfigure)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderless)
                    .hoverEffect(.highlight)
            }
            Spacer(minLength: 0)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityLabel("Ne plus proposer")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}
