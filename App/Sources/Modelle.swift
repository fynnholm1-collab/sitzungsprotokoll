import Foundation
import ProtokollKern

/// Eine aufgezeichnete Sitzung mit Aufnahme, Transkript und Protokollentwurf.
/// Alles liegt nur lokal unter ~/Library/Application Support/Sitzungsprotokoll.
struct Sitzung: Codable, Identifiable, Equatable {
    enum Status: String, Codable {
        case neu, aufgenommen, transkribiert, entwurf, uebergeben

        var anzeige: String {
            switch self {
            case .neu: return "Neu"
            case .aufgenommen: return "Aufgenommen"
            case .transkribiert: return "Transkribiert"
            case .entwurf: return "Entwurf"
            case .uebergeben: return "An AskAlma übergeben"
            }
        }

        var symbol: String {
            switch self {
            case .neu: return "circle"
            case .aufgenommen: return "waveform"
            case .transkribiert: return "text.alignleft"
            case .entwurf: return "doc.text"
            case .uebergeben: return "checkmark.circle.fill"
            }
        }
    }

    var id: UUID = UUID()
    var titel: String
    var reiheID: UUID?
    var datum: Date = Date()
    var teilnehmende: String = ""
    var online: Bool = false
    /// Sprachcode für Whisper ("de", "en", "ja") oder leer für automatische Erkennung.
    var sprache: String = "de"
    var status: Status = .neu
    var einwilligung: Bool = false
    var mikrofonDatei: String?
    var systemDatei: String?
    var versatzMikrofon: Double = 0
    var versatzSystem: Double = 0
    var aufnahmeDauer: Double = 0
    var transkript: String?
    var entwurf: String = ""
    /// Zeitpunkt, zu dem der Text für AskAlma zuletzt kopiert wurde.
    var uebergebenAm: Date?

    init(titel: String, reiheID: UUID?, datum: Date = Date(), online: Bool = false) {
        self.titel = titel
        self.reiheID = reiheID
        self.datum = datum
        self.online = online
    }

    enum CodingKeys: String, CodingKey {
        case id, titel, reiheID, datum, teilnehmende, online, sprache, status, einwilligung
        case mikrofonDatei, systemDatei, versatzMikrofon, versatzSystem, aufnahmeDauer
        case transkript, entwurf, uebergebenAm
    }

    /// Felder älterer Versionen (Nextcloud-Freigabe), werden nur gelesen.
    private enum AlteKeys: String, CodingKey { case freigegebenAm }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        titel = try c.decodeIfPresent(String.self, forKey: .titel) ?? "Sitzung"
        reiheID = try c.decodeIfPresent(UUID.self, forKey: .reiheID)
        datum = try c.decodeIfPresent(Date.self, forKey: .datum) ?? Date()
        teilnehmende = try c.decodeIfPresent(String.self, forKey: .teilnehmende) ?? ""
        online = try c.decodeIfPresent(Bool.self, forKey: .online) ?? false
        sprache = try c.decodeIfPresent(String.self, forKey: .sprache) ?? "de"
        // „freigegeben“ stammt aus älteren Versionen mit Nextcloud-Freigabe.
        let statusText = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        status = Status(rawValue: statusText) ?? (statusText == "freigegeben" ? .uebergeben : .neu)
        einwilligung = try c.decodeIfPresent(Bool.self, forKey: .einwilligung) ?? false
        mikrofonDatei = try c.decodeIfPresent(String.self, forKey: .mikrofonDatei)
        systemDatei = try c.decodeIfPresent(String.self, forKey: .systemDatei)
        versatzMikrofon = try c.decodeIfPresent(Double.self, forKey: .versatzMikrofon) ?? 0
        versatzSystem = try c.decodeIfPresent(Double.self, forKey: .versatzSystem) ?? 0
        aufnahmeDauer = try c.decodeIfPresent(Double.self, forKey: .aufnahmeDauer) ?? 0
        transkript = try c.decodeIfPresent(String.self, forKey: .transkript)
        entwurf = try c.decodeIfPresent(String.self, forKey: .entwurf) ?? ""
        uebergebenAm = try c.decodeIfPresent(Date.self, forKey: .uebergebenAm)
            ?? decoder.container(keyedBy: AlteKeys.self).decodeIfPresent(Date.self, forKey: .freigegebenAm)
    }

    var hatAufnahme: Bool { mikrofonDatei != nil || systemDatei != nil }
}

/// Einstellungen der App. Werden lokal gespeichert.
struct Einstellungen: Codable, Equatable {
    /// Name im Protokollkopf und für die eigene Spur bei Online-Sitzungen.
    var eigenerName: String = NSFullUserName()
    /// Sitzungen (Aufnahme, Transkript, Entwurf) nach so vielen Tagen automatisch löschen; 0 = nie.
    var autoLoeschenTage: Int = 14
    /// WhisperKit-Modell; leer bedeutet: für diesen Mac empfohlenes Modell.
    var whisperModell: String = ""
    var ollamaAdresse: String = "http://127.0.0.1:11434"
    var ollamaModell: String = "qwen3:8b"
    var ollamaKontext: Int = 16384
    var askAlmaAdresse: String = ""
    /// Bundle-ID des Programms, dessen Ton bei Online-Sitzungen aufgenommen wird; leer = alle Programme.
    var tonquelle: String = ""
    var echoFilter: Bool = true
    var einwilligungsText: String = Einstellungen.standardEinwilligung
    /// Namen und Fachbegriffe, eine Zeile pro Eintrag (für Spracherkennung und Protokoll).
    var woerterbuch: String = Woerterbuch.standardText

    var woerterbuchEintraege: [String] { Woerterbuch.eintraege(woerterbuch) }

    static let standardEinwilligung = """
    Hinweis: Diese Sitzung wird zur Erstellung des Protokolls aufgezeichnet. Aufnahme und Transkript werden ausschließlich lokal auf meinem Rechner verarbeitet und nach Fertigstellung des Protokolls gelöscht. Wenn Sie nicht einverstanden sind, sagen Sie es bitte jetzt; dann wird nicht aufgezeichnet.
    """

    init() {}

    enum CodingKeys: String, CodingKey {
        case eigenerName, autoLoeschenTage, whisperModell
        case ollamaAdresse, ollamaModell, ollamaKontext, askAlmaAdresse, tonquelle, echoFilter, einwilligungsText, woerterbuch
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let s = Einstellungen()
        eigenerName = try c.decodeIfPresent(String.self, forKey: .eigenerName) ?? s.eigenerName
        autoLoeschenTage = try c.decodeIfPresent(Int.self, forKey: .autoLoeschenTage) ?? s.autoLoeschenTage
        whisperModell = try c.decodeIfPresent(String.self, forKey: .whisperModell) ?? s.whisperModell
        ollamaAdresse = try c.decodeIfPresent(String.self, forKey: .ollamaAdresse) ?? s.ollamaAdresse
        ollamaModell = try c.decodeIfPresent(String.self, forKey: .ollamaModell) ?? s.ollamaModell
        ollamaKontext = try c.decodeIfPresent(Int.self, forKey: .ollamaKontext) ?? s.ollamaKontext
        askAlmaAdresse = try c.decodeIfPresent(String.self, forKey: .askAlmaAdresse) ?? s.askAlmaAdresse
        tonquelle = try c.decodeIfPresent(String.self, forKey: .tonquelle) ?? s.tonquelle
        echoFilter = try c.decodeIfPresent(Bool.self, forKey: .echoFilter) ?? s.echoFilter
        einwilligungsText = try c.decodeIfPresent(String.self, forKey: .einwilligungsText) ?? s.einwilligungsText
        woerterbuch = try c.decodeIfPresent(String.self, forKey: .woerterbuch) ?? s.woerterbuch
    }

    /// Ob die Ollama-Adresse auf diesen Rechner zeigt.
    var ollamaIstLokal: Bool {
        guard let host = URL(string: ollamaAdresse)?.host?.lowercased() else { return false }
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
    }

    static let sprachen: [Auswahl] = [
        Auswahl("de", "Deutsch"), Auswahl("en", "Englisch"), Auswahl("ja", "Japanisch"), Auswahl("", "Automatisch erkennen"),
    ]

    static let tonquellen: [Auswahl] = [
        Auswahl("", "Alle Programme"),
        Auswahl("com.apple.Safari", "Safari"),
        Auswahl("com.google.Chrome", "Google Chrome"),
        Auswahl("org.mozilla.firefox", "Firefox"),
        Auswahl("com.microsoft.edgemac", "Microsoft Edge"),
        Auswahl("us.zoom.xos", "Zoom"),
        Auswahl("com.microsoft.teams2", "Microsoft Teams"),
    ]

    static let protokollsprachen = ["Deutsch", "Englisch", "Japanisch"]

    static let autoLoeschenOptionen: [Auswahl] = [
        Auswahl("0", "Nie"), Auswahl("7", "nach 7 Tagen"), Auswahl("14", "nach 14 Tagen"), Auswahl("30", "nach 30 Tagen"),
    ]
}

/// Ein Eintrag für Auswahllisten.
struct Auswahl: Identifiable, Hashable {
    let id: String
    let name: String
    init(_ id: String, _ name: String) {
        self.id = id
        self.name = name
    }
}

/// Ablageorte der App.
enum Ablage {
    static var basis: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sitzungsprotokoll", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Aufnahmen, Transkripte und Entwürfe. Vom Time-Machine-Backup ausgenommen, damit
    /// gelöschte Sitzungen nicht in Backups weiterleben.
    static var sitzungen: URL {
        var url = unterordner("Sitzungen")
        var werte = URLResourceValues()
        werte.isExcludedFromBackup = true
        try? url.setResourceValues(werte)
        return url
    }
    static var vorlagen: URL { unterordner("Vorlagen") }
    static var modelle: URL { unterordner("Modelle") }
    static var einstellungen: URL { basis.appendingPathComponent("einstellungen.json") }
    static var reihen: URL { basis.appendingPathComponent("reihen.json") }

    static func ordner(fuer sitzung: UUID) -> URL {
        let url = sitzungen.appendingPathComponent(sitzung.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func unterordner(_ name: String) -> URL {
        let url = basis.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
