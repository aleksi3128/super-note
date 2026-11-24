import AppKit
import Foundation
import Observation

/// Réglages fixes : le projet, l'app et l'iPad visés.
enum Config {
    /// Chemin du projet, passé par l'agent de lancement (`--project`).
    static let projectPath: String = {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--project"), args.indices.contains(index + 1) {
            return args[index + 1]
        }
        return "/Users/aleksi/Documents/Super Note/Super Note.xcodeproj"
    }()
    static let scheme = "Super Note"
    static let bundleID = "com.aleksiiiiiii.supernote"
    /// L'iPad visé en priorité ; sinon le premier iPad réel appairé.
    static let preferredUDID = "00008122-001A191A1133801C"

    static let pollInterval: Duration = .seconds(60)
    /// Profil plus vieux que ça : la mise à jour du jour en force un neuf
    /// (7 jours d'Apple), pour que l'expiration recule en continu.
    static let renewProfileAfter: TimeInterval = 20 * 3600
    /// Expiration plus proche que ça : affichée en orange dans le menu.
    static let profileWarning: TimeInterval = 2 * 24 * 3600
    static let retryAfterFailure: TimeInterval = 30 * 60

    static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/SuperNoteDeployer", directoryHint: .isDirectory)
    }
    static var derivedData: URL { supportDirectory.appending(path: "DerivedData", directoryHint: .isDirectory) }
    static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/SuperNoteDeployer.log")
    }
    static var builtApp: URL {
        derivedData.appending(path: "Build/Products/Debug-iphoneos/Super Note.app", directoryHint: .isDirectory)
    }
}

/// L'iPad tel que le voit CoreDevice.
struct DeviceInfo: Equatable {
    var name: String
    var udid: String
    /// "wired" (câble), "localNetwork" (Wi-Fi) ou nil (hors de portée).
    var transport: String?
    var tunnelState: String?

    var isWired: Bool { transport == "wired" }
    var isReachable: Bool { transport != nil && tunnelState != "unavailable" }
}

@MainActor
@Observable
final class Deployer {
    enum Phase: Equatable {
        case idle
        case building
        case installing
    }

    private(set) var device: DeviceInfo?
    private(set) var phase: Phase = .idle
    private(set) var lastSuccess: Date? {
        didSet { defaults.set(lastSuccess, forKey: "lastSuccess") }
    }
    private(set) var lastFailure: Date? {
        didSet { defaults.set(lastFailure, forKey: "lastFailure") }
    }
    private(set) var lastError: String? {
        didSet { defaults.set(lastError, forKey: "lastError") }
    }
    /// Mettre à jour aussi quand l'iPad n'est joignable qu'en Wi-Fi.
    var allowsWiFi: Bool {
        didSet { defaults.set(allowsWiFi, forKey: "allowsWiFi") }
    }
    private(set) var lastCheck: Date?
    /// Expiration du profil de la dernière version compilée (compte gratuit : 7 jours).
    private(set) var profileExpiry: Date?

    private let defaults = UserDefaults.standard
    private var loop: Task<Void, Never>?

    init() {
        lastSuccess = defaults.object(forKey: "lastSuccess") as? Date
        lastFailure = defaults.object(forKey: "lastFailure") as? Date
        lastError = defaults.string(forKey: "lastError")
        allowsWiFi = defaults.bool(forKey: "allowsWiFi")
        profileExpiry = Profiles.expiry(ofApp: Config.builtApp)
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: Config.pollInterval)
            }
        }
        // Au réveil du Mac, on regarde tout de suite.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
    }

    // MARK: - État affiché

    var isBusy: Bool { phase != .idle }

    /// L'iPad est branché (ou joignable en Wi-Fi si c'est autorisé).
    var isDeviceUsable: Bool {
        guard let device, device.isReachable else { return false }
        return device.isWired || allowsWiFi
    }

    var updatedToday: Bool {
        lastSuccess.map(Calendar.current.isDateInToday) ?? false
    }

    var menuBarSymbol: String {
        if isBusy { return "arrow.down.circle" }
        if lastError != nil, !updatedToday { return "exclamationmark.triangle" }
        return device?.isReachable == true ? "ipad.landscape" : "ipad"
    }

    // MARK: - Boucle

    func tick() async {
        await refreshDevice()
        guard shouldAutoDeploy else { return }
        await deploy()
    }

    /// Une fois par jour au plus ; après un échec, on attend avant de réessayer.
    private var shouldAutoDeploy: Bool {
        guard !isBusy, isDeviceUsable, !updatedToday else { return false }
        if let lastFailure, Date().timeIntervalSince(lastFailure) < Config.retryAfterFailure { return false }
        return true
    }

    func refreshDevice() async {
        let json = FileManager.default.temporaryDirectory.appending(path: "supernote-devices-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: json) }
        _ = await Shell.run("/usr/bin/xcrun", ["devicectl", "list", "devices", "--json-output", json.path], log: nil)
        lastCheck = Date()
        guard let data = try? Data(contentsOf: json) else { device = nil; return }
        device = Self.parseDevices(data)
    }

    /// Le premier iPad réel appairé, de préférence celui de `Config.preferredUDID`.
    nonisolated static func parseDevices(_ data: Data) -> DeviceInfo? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let devices = result["devices"] as? [[String: Any]] else { return nil }
        let iPads: [DeviceInfo] = devices.compactMap { entry in
            let hardware = entry["hardwareProperties"] as? [String: Any] ?? [:]
            let properties = entry["deviceProperties"] as? [String: Any] ?? [:]
            let connection = entry["connectionProperties"] as? [String: Any] ?? [:]
            guard hardware["reality"] as? String == "physical",
                  hardware["deviceType"] as? String == "iPad",
                  connection["pairingState"] as? String == "paired",
                  let udid = hardware["udid"] as? String else { return nil }
            return DeviceInfo(
                name: properties["name"] as? String ?? "iPad",
                udid: udid,
                transport: connection["transportType"] as? String,
                tunnelState: connection["tunnelState"] as? String
            )
        }
        return iPads.first { $0.udid == Config.preferredUDID } ?? iPads.first
    }

    // MARK: - Mise à jour

    /// Compile la version actuelle du projet puis l'installe (sans l'ouvrir :
    /// l'installation marche même iPad verrouillé).
    func deploy() async {
        guard !isBusy, let device, device.isReachable else { return }
        let log = Shell.openLog()
        defer { try? log?.close() }
        Shell.write("\n===== \(Date().formatted(date: .abbreviated, time: .standard)) — mise à jour vers \(device.name) =====\n", to: log)

        // Profil gratuit de plus de 20 h : on retire celui en cache, Xcode en
        // obtient alors un neuf, valable 7 jours à partir de maintenant. Avec
        // une mise à jour par jour, l'expiration recule donc chaque jour.
        if let created = Profiles.creation(ofApp: Config.builtApp),
           Date().timeIntervalSince(created) > Config.renewProfileAfter {
            let removed = Profiles.removeCached(for: Config.bundleID)
            Shell.write("Profil créé le \(created.formatted()) : \(removed) profil(s) en cache retiré(s) pour le renouveler.\n", to: log)
        }

        phase = .building
        let build = await Shell.run("/usr/bin/xcodebuild", [
            "-project", Config.projectPath,
            "-scheme", Config.scheme,
            "-configuration", "Debug",
            "-destination", "generic/platform=iOS",
            "-derivedDataPath", Config.derivedData.path,
            "-allowProvisioningUpdates",
            "build",
        ], log: log)
        guard build.status == 0 else {
            fail("La compilation a échoué.", detail: build.lastLines)
            return
        }

        phase = .installing
        let install = await Shell.run("/usr/bin/xcrun", [
            "devicectl", "device", "install", "app", "--device", device.udid, Config.builtApp.path,
        ], log: log)
        guard install.status == 0 else {
            // 4016 : l'iPad s'est mis en veille ou a été débranché pendant la compilation.
            let lostDevice = install.lastLines.contains("4016") || install.lastLines.contains("could not be, unlocked")
                || install.lastLines.contains("not able to fulfill")
            fail(lostDevice
                 ? "L'iPad n'était plus joignable (veille ou câble retiré). Nouvel essai dans 30 min."
                 : "L'installation sur l'iPad a échoué.", detail: install.lastLines)
            return
        }

        phase = .idle
        profileExpiry = Profiles.expiry(ofApp: Config.builtApp)
        if let profileExpiry {
            Shell.write("Profil valable jusqu'au \(profileExpiry.formatted()).\n", to: log)
        }
        lastSuccess = Date()
        lastFailure = nil
        lastError = nil
        Shell.write("Mise à jour réussie.\n", to: log)
    }

    private func fail(_ message: String, detail: String) {
        phase = .idle
        lastFailure = Date()
        lastError = message
        Shell.write("ÉCHEC : \(message)\n\(detail)\n", to: Shell.openLog())
    }
}

/// Lancement des outils en ligne de commande, hors du fil principal.
enum Shell {
    struct Result: Sendable {
        var status: Int32
        var lastLines: String
    }

    static func run(_ executable: String, _ arguments: [String], log: FileHandle?) async -> Result {
        await Task.detached {
            // Sortie dans un fichier temporaire : pas de tampon de pipe à vider.
            let output = FileManager.default.temporaryDirectory.appending(path: "supernote-\(UUID().uuidString).log")
            FileManager.default.createFile(atPath: output.path, contents: nil)
            defer { try? FileManager.default.removeItem(at: output) }
            guard let handle = try? FileHandle(forWritingTo: output) else {
                return Result(status: -1, lastLines: "Impossible de créer le fichier de sortie.")
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            var environment = ProcessInfo.processInfo.environment
            // Lancé par launchd : PATH minimal.
            environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin"
            process.environment = environment
            process.standardOutput = handle
            process.standardError = handle
            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                try? handle.close()
                return Result(status: -1, lastLines: error.localizedDescription)
            }
            try? handle.close()
            let data = (try? Data(contentsOf: output)) ?? Data()
            log?.write(data)
            let lines = String(decoding: data.suffix(8_000), as: UTF8.self)
                .split(separator: "\n").suffix(15).joined(separator: "\n")
            return Result(status: process.terminationStatus, lastLines: lines)
        }.value
    }

    /// Journal en ajout ; remis à zéro au-delà de 5 Mo.
    static func openLog() -> FileHandle? {
        let url = Config.logURL
        let manager = FileManager.default
        if let size = (try? manager.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 5_000_000 {
            try? manager.removeItem(at: url)
        }
        if !manager.fileExists(atPath: url.path) {
            manager.createFile(atPath: url.path, contents: nil)
        }
        let handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
        return handle
    }

    static func write(_ text: String, to handle: FileHandle?) {
        handle?.write(Data(text.utf8))
    }
}

/// Profils d'approvisionnement (compte développeur gratuit).
enum Profiles {
    /// Date d'expiration du profil intégré à une app compilée.
    static func expiry(ofApp app: URL) -> Date? {
        decode(app.appending(path: "embedded.mobileprovision"))?["ExpirationDate"] as? Date
    }

    static func creation(ofApp app: URL) -> Date? {
        decode(app.appending(path: "embedded.mobileprovision"))?["CreationDate"] as? Date
    }

    /// Supprime les profils en cache de cette app, pour forcer leur renouvellement.
    static func removeCached(for bundleID: String) -> Int {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let folders = [
            home.appending(path: "Library/Developer/Xcode/UserData/Provisioning Profiles"),
            home.appending(path: "Library/MobileDevice/Provisioning Profiles"),
        ]
        var removed = 0
        for folder in folders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "mobileprovision" {
                let entitlements = decode(file)?["Entitlements"] as? [String: Any]
                guard let identifier = entitlements?["application-identifier"] as? String,
                      identifier.hasSuffix("." + bundleID) else { continue }
                if (try? FileManager.default.removeItem(at: file)) != nil { removed += 1 }
            }
        }
        return removed
    }

    /// Un .mobileprovision est un plist signé (CMS) : `security cms -D` le décode.
    private static func decode(_ url: URL) -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["cms", "-D", "-i", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }
}
