import Foundation

/// Erreur présentée à l'utilisateur : un titre qui dit ce qui a échoué
/// (« Impossible de supprimer le dossier ») et un message compréhensible.
struct LibraryError: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var message: String

    init(title: String, message: String = "") {
        self.title = title
        self.message = message
    }

    /// Titre selon l'action, message traduit à partir de l'erreur système.
    init(title: String, error: Error) {
        self.title = title
        message = Self.describe(error)
    }

    /// Ancien format « Titre.\nDétail » : la première ligne devient le titre.
    init(legacyMessage text: String) {
        let lines = text.split(separator: "\n", maxSplits: 1).map(String.init)
        var title = lines.first ?? text
        if title.hasSuffix(".") { title.removeLast() }
        self.init(title: title, message: lines.count > 1 ? lines[1] : "")
    }

    /// Explication en français simple des erreurs courantes ; le détail
    /// technique reste en dernière ligne pour les cas inconnus.
    static func describe(_ error: Error) -> String {
        known(error) ?? "Une erreur inattendue s'est produite. Réessayez.\n(\(error.localizedDescription))"
    }

    /// Message des erreurs reconnues, nil sinon.
    static func known(_ error: Error) -> String? {
        if let error = error as? WebDAVError {
            switch error {
            case .unauthorized:
                return "Nextcloud a refusé la connexion : vérifiez le nom d'utilisateur et le mot de passe d'application."
            case .invalidURL:
                return "L'adresse du serveur n'est pas valide. Elle ressemble à « https://cloud.exemple.fr »."
            case .http(let code, _) where code == 401 || code == 403:
                return "Nextcloud a refusé l'accès : vérifiez le nom d'utilisateur et le mot de passe d'application."
            case .http(let code, _) where code == 404:
                return "Le dossier n'existe pas sur le serveur."
            case .http(let code, _) where code == 507:
                return "Il n'y a plus assez d'espace sur votre compte Nextcloud."
            case .http(let code, _) where code >= 500:
                return "Le serveur Nextcloud rencontre un problème (erreur \(code)). Réessayez plus tard."
            default:
                return error.errorDescription
            }
        }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
                return "Pas de connexion Internet."
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return "Serveur introuvable. Vérifiez l'adresse."
            case .timedOut:
                return "Le serveur ne répond pas. Réessayez plus tard."
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                return "Connexion sécurisée impossible : le certificat HTTPS du serveur n'est pas valide."
            case .userAuthenticationRequired:
                return "Nextcloud a refusé la connexion : vérifiez le nom d'utilisateur et le mot de passe d'application."
            default:
                break
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch CocoaError.Code(rawValue: nsError.code) {
            case .fileWriteOutOfSpace:
                return "Il n'y a plus assez d'espace de stockage sur l'appareil."
            case .fileWriteFileExists:
                return "Un élément portant ce nom existe déjà à cet emplacement."
            case .fileNoSuchFile, .fileReadNoSuchFile:
                return "L'élément est introuvable : il a peut-être été déplacé ou supprimé."
            case .fileReadNoPermission, .fileWriteNoPermission:
                return "Super Note n'a pas l'autorisation d'accéder à cet élément."
            case .fileReadCorruptFile, .propertyListReadCorrupt:
                return "Le fichier est endommagé ou illisible."
            case .fileWriteVolumeReadOnly:
                return "Cet emplacement est en lecture seule."
            case .fileWriteInvalidFileName:
                return "Ce nom n'est pas valide."
            default:
                break
            }
        }
        if nsError.domain == NSPOSIXErrorDomain {
            switch Int32(nsError.code) {
            case ENOSPC: return "Il n'y a plus assez d'espace de stockage sur l'appareil."
            case EEXIST: return "Un élément portant ce nom existe déjà à cet emplacement."
            case ENOENT: return "L'élément est introuvable : il a peut-être été déplacé ou supprimé."
            case EACCES, EPERM: return "Super Note n'a pas l'autorisation d'accéder à cet élément."
            default: break
            }
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return known(underlying)
        }
        return nil
    }
}
