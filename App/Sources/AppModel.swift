import AppKit
import Foundation
import ProtokollKern

/// Woher eine Vorlage stammt.
enum Vorlagenquelle: String {
    case lokal = "Nur auf diesem Mac"
    case eingebaut = "Eingebaut"
}

@MainActor
final class AppModel: ObservableObject {
    @Published var einstellungen: Einstellungen { didSet { speichereEinstellungen() } }
    @Published var reihen: [Sitzungsreihe] { didSet { speichereReihen() } }
    @Published private(set) var sitzungen: [Sitzung] = []
    @Published var auswahl: Sitzung.ID?
    /// Laufende Arbeitsschritte je Sitzung (z. B. „Transkription läuft …“).
    @Published private(set) var taetigkeit: [UUID: String] = [:]
    @Published var fehlermeldung: String?

    let aufnahme = AufnahmeController()
    let transkription = TranskriptionsDienst()

    init() {
        einstellungen = (try? Ablage.decoder.decode(Einstellungen.self, from: Data(contentsOf: Ablage.einstellungen))) ?? Einstellungen()
        reihen = (try? Ablage.decoder.decode([Sitzungsreihe].self, from: Data(contentsOf: Ablage.reihen))) ?? Sitzungsreihe.standard
        ladeSitzungen()
        alteSitzungenLoeschen()
        spracherkennungVorbereiten()
    }

    /// Lädt die Spracherkennung im Hintergrund, wenn das Modell schon heruntergeladen ist,
    /// damit die nächste Transkription ohne Wartezeit beginnt.
    func spracherkennungVorbereiten() {
        guard TranskriptionsDienst.modellVorhanden else { return }
        let modell = einstellungen.whisperModell
        let dienst = transkription
        Task(priority: .utility) { await dienst.vorbereiten(modell: modell) }
    }

    // MARK: Speichern und Laden

    private func speichereEinstellungen() {
        try? Ablage.encoder.encode(einstellungen).write(to: Ablage.einstellungen, options: .atomic)
    }

    private func speichereReihen() {
        try? Ablage.encoder.encode(reihen).write(to: Ablage.reihen, options: .atomic)
    }

    private func ladeSitzungen() {
        let fm = FileManager.default
        let ordner = (try? fm.contentsOfDirectory(at: Ablage.sitzungen, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        sitzungen = ordner.compactMap { url in
            try? Ablage.decoder.decode(Sitzung.self, from: Data(contentsOf: url.appendingPathComponent("sitzung.json")))
        }
        sortiere()
    }

    private func sortiere() {
        sitzungen.sort { $0.datum > $1.datum }
    }

    private func schreibe(_ sitzung: Sitzung) {
        let url = Ablage.ordner(fuer: sitzung.id).appendingPathComponent("sitzung.json")
        do {
            try Ablage.encoder.encode(sitzung).write(to: url, options: .atomic)
        } catch {
            fehlermeldung = "Sitzung konnte nicht gespeichert werden: \(error.localizedDescription)"
        }
    }

    func sitzung(_ id: UUID) -> Sitzung? {
        sitzungen.first { $0.id == id }
    }

    func aktualisiere(_ sitzung: Sitzung) {
        guard let index = sitzungen.firstIndex(where: { $0.id == sitzung.id }) else { return }
        guard sitzungen[index] != sitzung else { return }
        let datumGeaendert = sitzungen[index].datum != sitzung.datum
        sitzungen[index] = sitzung
        schreibe(sitzung)
        if datumGeaendert { sortiere() }
    }

    private func aendere(_ id: UUID, _ aenderung: (inout Sitzung) -> Void) {
        guard var s = sitzung(id) else { return }
        aenderung(&s)
        aktualisiere(s)
    }

    func reihe(fuer sitzung: Sitzung) -> Sitzungsreihe? {
        reihen.first { $0.id == sitzung.reiheID }
    }

    @discardableResult
    func neueSitzung(reihe: Sitzungsreihe?, titel: String, datum: Date, online: Bool) -> Sitzung {
        var s = Sitzung(titel: titel, reiheID: reihe?.id, datum: datum, online: online)
        if let reihe, reihe.protokollsprache == "Englisch" { s.sprache = "en" }
        if let reihe, reihe.protokollsprache == "Japanisch" { s.sprache = "ja" }
        sitzungen.append(s)
        sortiere()
        schreibe(s)
        auswahl = s.id
        return s
    }

    /// Löscht eine Sitzung vollständig: Aufnahme(n), Transkript, Entwurf und Einstellungen der
    /// Sitzung liegen alle in ihrem eigenen Ordner, der als Ganzes entfernt wird. Danach wird
    /// geprüft, dass der Ordner wirklich weg ist. Enthält die Zwischenablage noch den für
    /// AskAlma kopierten Text dieser Sitzung, wird sie geleert.
    @discardableResult
    func loesche(_ id: UUID) -> Bool {
        guard aufnahme.laufendeSitzung != id else {
            fehlermeldung = "Die Sitzung wird gerade aufgenommen. Bitte zuerst die Aufnahme beenden."
            return false
        }
        guard taetigkeit[id] == nil else {
            fehlermeldung = "Für diese Sitzung läuft gerade eine Transkription oder Zusammenfassung. Bitte warten, bis sie fertig ist."
            return false
        }
        let ordner = Ablage.sitzungen.appendingPathComponent(id.uuidString, isDirectory: true)
        let fm = FileManager.default
        if fm.fileExists(atPath: ordner.path) {
            do {
                try fm.removeItem(at: ordner)
            } catch {
                fehlermeldung = "Die Sitzung konnte nicht vollständig gelöscht werden: \(error.localizedDescription)\nOrdner: \(ordner.path)"
                return false
            }
        }
        guard !fm.fileExists(atPath: ordner.path) else {
            fehlermeldung = "Die Sitzung konnte nicht vollständig gelöscht werden. Ordner: \(ordner.path)"
            return false
        }
        if let kopie = zwischenablage, kopie.sitzung == id, NSPasteboard.general.changeCount == kopie.zaehler {
            NSPasteboard.general.clearContents()
            zwischenablage = nil
        }
        sitzungen.removeAll { $0.id == id }
        if auswahl == id { auswahl = nil }
        return true
    }

    /// Welche Sitzung zuletzt für AskAlma in die Zwischenablage kopiert wurde (und deren Stand).
    private var zwischenablage: (sitzung: UUID, zaehler: Int)?

    /// Löscht Sitzungen, die älter sind als in den Einstellungen festgelegt (beim Start der App).
    func alteSitzungenLoeschen() {
        let tage = einstellungen.autoLoeschenTage
        guard tage > 0, !aufnahme.laeuft else { return }
        let grenze = Date().addingTimeInterval(-Double(tage) * 86_400)
        let alte = sitzungen.filter { $0.datum < grenze && taetigkeit[$0.id] == nil }
        for s in alte { loesche(s.id) }
    }

    // MARK: Aufnahme

    func starteAufnahme(_ id: UUID) async {
        guard let s = sitzung(id) else { return }
        do {
            try await aufnahme.starte(sitzung: id, online: s.online, tonquelle: einstellungen.tonquelle)
            aendere(id) {
                $0.mikrofonDatei = nil
                $0.systemDatei = nil
                $0.transkript = nil
            }
        } catch {
            fehlermeldung = error.localizedDescription
        }
    }

    func stoppeAufnahme() async {
        guard let id = aufnahme.laufendeSitzung, let ergebnis = await aufnahme.stoppe() else { return }
        aendere(id) {
            $0.mikrofonDatei = ergebnis.mikrofonDatei
            $0.systemDatei = ergebnis.systemDatei
            $0.versatzMikrofon = ergebnis.versatzMikrofon
            $0.versatzSystem = ergebnis.versatzSystem
            $0.aufnahmeDauer = ergebnis.dauer
            $0.status = .aufgenommen
        }
        if ergebnis.mikrofonDatei == nil && ergebnis.systemDatei == nil {
            fehlermeldung = "Es wurde kein Ton aufgenommen. Bitte Mikrofon und Berechtigungen prüfen."
        }
    }

    /// Übernimmt eine vorhandene Aufnahme (z. B. vom Handy) in die Sitzung.
    func importiereAudio(_ id: UUID, von quelle: URL) {
        let ordner = Ablage.ordner(fuer: id)
        let endung = quelle.pathExtension.isEmpty ? "m4a" : quelle.pathExtension.lowercased()
        let ziel = ordner.appendingPathComponent("import.\(endung)")
        do {
            try? FileManager.default.removeItem(at: ziel)
            try FileManager.default.copyItem(at: quelle, to: ziel)
            aendere(id) {
                $0.mikrofonDatei = ziel.lastPathComponent
                $0.systemDatei = nil
                $0.versatzMikrofon = 0
                $0.versatzSystem = 0
                $0.transkript = nil
                $0.status = .aufgenommen
            }
        } catch {
            fehlermeldung = "Die Datei konnte nicht übernommen werden: \(error.localizedDescription)"
        }
    }

    func audioURL(_ sitzung: Sitzung, _ datei: String?) -> URL? {
        datei.map { Ablage.ordner(fuer: sitzung.id).appendingPathComponent($0) }
    }

    // MARK: Transkription

    func transkribiere(_ id: UUID) async {
        guard let s = sitzung(id), taetigkeit[id] == nil else { return }
        let modell = einstellungen.whisperModell
        let woerterbuch = einstellungen.woerterbuchEintraege
        let zweiSpuren = s.mikrofonDatei != nil && s.systemDatei != nil
        taetigkeit[id] = "Spracherkennung wird vorbereitet …"
        if !(await transkription.istBereit) {
            taetigkeit[id] = "Spracherkennung wird geladen … Beim ersten Mal wird das Modell heruntergeladen (ca. 1,5 GB) und für diesen Mac optimiert; das kann 5–10 Minuten dauern."
        }
        defer { taetigkeit[id] = nil }

        /// Zeigt „Abschnitt x von y“ an, solange die Transkription läuft.
        func fortschritt(_ titel: String) -> TranskriptionsDienst.Fortschritt {
            { [weak self] fertig, gesamt in
                Task { @MainActor in
                    guard let self, self.taetigkeit[id] != nil else { return }
                    self.taetigkeit[id] = "\(titel) (Abschnitt \(min(fertig + 1, gesamt)) von \(gesamt))"
                }
            }
        }

        do {
            var spuren: [Spur] = []
            if let url = audioURL(s, s.mikrofonDatei) {
                let titel = zweiSpuren ? "Eigene Spur (Mikrofon) wird abgeschrieben …" : "Aufnahme wird abgeschrieben …"
                let segmente = try await transkription.transkribiere(
                    datei: url, sprache: s.sprache, modell: modell, woerterbuch: woerterbuch, fortschritt: fortschritt(titel))
                let name = einstellungen.eigenerName.isEmpty ? "Ich" : einstellungen.eigenerName
                spuren.append(Spur(sprecher: zweiSpuren ? name : nil, versatz: s.versatzMikrofon, segmente: segmente))
            }
            if let url = audioURL(s, s.systemDatei) {
                let titel = "Online-Teilnehmende (Browser-Ton) werden abgeschrieben …"
                let segmente = try await transkription.transkribiere(
                    datei: url, sprache: s.sprache, modell: modell, woerterbuch: woerterbuch, fortschritt: fortschritt(titel))
                spuren.append(Spur(sprecher: zweiSpuren ? "Online-Teilnehmende" : nil, versatz: s.versatzSystem, segmente: segmente))
            }
            let echo: Int? = (zweiSpuren && einstellungen.echoFilter) ? 0 : nil
            let text = Transkript.text(Transkript.zusammenfuehren(spuren, echoSpur: echo, woerterbuch: woerterbuch))
            aendere(id) {
                $0.transkript = text
                if $0.status == .aufgenommen || $0.status == .neu { $0.status = .transkribiert }
            }
            if text.isEmpty { fehlermeldung = "In der Aufnahme wurde keine Sprache erkannt." }
        } catch {
            fehlermeldung = "Transkription fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    // MARK: Vorlagen

    /// Sucht eine Vorlage: zuerst lokal (eigene oder importierte), dann eingebaut.
    func vorlage(_ schluessel: String) -> (text: String, quelle: Vorlagenquelle) {
        if let text = try? String(contentsOf: Ablage.vorlagen.appendingPathComponent("\(schluessel).md"), encoding: .utf8) {
            return (text, .lokal)
        }
        return (Vorlagen.eingebaut[schluessel] ?? Vorlagen.eingebaut[Vorlagen.allgemein]!, .eingebaut)
    }

    /// Alle bekannten Vorlagen (eingebaut und lokal).
    func vorlagenSchluessel() -> [String] {
        var schluessel = Set(Vorlagen.eingebaut.keys)
        let dateien = (try? FileManager.default.contentsOfDirectory(at: Ablage.vorlagen, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for d in dateien where d.pathExtension.lowercased() == "md" {
            schluessel.insert(d.deletingPathExtension().lastPathComponent)
        }
        return schluessel.sorted { Vorlagen.anzeigename($0).localizedCompare(Vorlagen.anzeigename($1)) == .orderedAscending }
    }

    /// Speichert eine Vorlage lokal (eingebaute Vorlagen werden dabei lokal überschrieben).
    func speichereVorlage(_ schluessel: String, text: String) throws {
        try text.write(to: Ablage.vorlagen.appendingPathComponent("\(Dateinamen.bereinigt(schluessel)).md"), atomically: true, encoding: .utf8)
        objectWillChange.send()
    }

    // MARK: Reihen und Vorlagen weitergeben

    /// Inhalt einer Export-Datei: Sitzungsreihen und alle Vorlagen, damit Kolleg:innen
    /// dieselben Reihen und Vorlagen nutzen können. Enthält keine Sitzungsdaten.
    struct Paket: Codable {
        var format = "sitzungsprotokoll-vorlagen"
        var version = 1
        var reihen: [Sitzungsreihe]
        var vorlagen: [String: String]
    }

    func exportiereReihenUndVorlagen(nach ziel: URL) throws {
        var vorlagen: [String: String] = [:]
        for schluessel in vorlagenSchluessel() { vorlagen[schluessel] = vorlage(schluessel).text }
        let paket = Paket(reihen: reihen, vorlagen: vorlagen)
        try Ablage.encoder.encode(paket).write(to: ziel, options: .atomic)
    }

    /// Übernimmt Reihen und Vorlagen aus einer Export-Datei. Gleichnamige Reihen und
    /// Vorlagen werden ersetzt, alle anderen bleiben erhalten.
    func importiereReihenUndVorlagen(von quelle: URL) throws -> (reihen: Int, vorlagen: Int) {
        let paket = try Ablage.decoder.decode(Paket.self, from: Data(contentsOf: quelle))
        guard paket.format == "sitzungsprotokoll-vorlagen" else { throw ImportFehler.falschesFormat }
        for (schluessel, text) in paket.vorlagen { try speichereVorlage(schluessel, text: text) }
        var neu = reihen
        for reihe in paket.reihen {
            if let i = neu.firstIndex(where: { $0.id == reihe.id || $0.name == reihe.name }) {
                let alteID = neu[i].id
                neu[i] = reihe
                neu[i].id = alteID
            } else {
                neu.append(reihe)
            }
        }
        reihen = neu
        return (paket.reihen.count, paket.vorlagen.count)
    }

    enum ImportFehler: LocalizedError {
        case falschesFormat
        var errorDescription: String? { "Die Datei enthält keine Reihen und Vorlagen der App Sitzungsprotokoll." }
    }

    // MARK: Protokoll

    func auftrag(fuer s: Sitzung) -> ProtokollAuftrag {
        let reihe = self.reihe(fuer: s)
        let vorlagenText = vorlage(reihe?.vorlage ?? Vorlagen.allgemein).text
        let ausgefuellt = Vorlagen.ausfuellen(vorlagenText, werte: [
            "reihe": reihe?.name ?? "Sitzung",
            "titel": s.titel,
            "datum": Dateinamen.deutschesDatum(s.datum),
            "teilnehmende": s.teilnehmende,
            "protokoll": einstellungen.eigenerName,
        ])
        return ProtokollAuftrag(
            vorlage: ausgefuellt,
            transkript: s.transkript ?? "",
            sprache: reihe?.protokollsprache ?? "Deutsch",
            reihe: reihe?.name ?? s.titel,
            woerterbuch: einstellungen.woerterbuchEintraege)
    }

    /// Erstellt den Protokollentwurf mit dem lokalen Sprachmodell (Ollama).
    func zusammenfassenLokal(_ id: UUID) async {
        guard let s = sitzung(id), taetigkeit[id] == nil else { return }
        guard einstellungen.ollamaIstLokal else {
            fehlermeldung = "Die Ollama-Adresse zeigt nicht auf diesen Mac. Aus Datenschutzgründen fasst die App nur lokal zusammen."
            return
        }
        let client = OllamaClient(adresse: einstellungen.ollamaAdresse, modell: einstellungen.ollamaModell, kontext: einstellungen.ollamaKontext)
        let auftrag = self.auftrag(fuer: s)
        // Etwa 3,5 Zeichen pro Token; Platz für Vorlage und Antwort lassen.
        let maxZeichen = max(8_000, Int(Double(einstellungen.ollamaKontext) * 3.5 * 0.55))
        taetigkeit[id] = "Protokoll wird vorbereitet …"
        defer { taetigkeit[id] = nil }

        // Spracherkennung freigeben, damit genug Arbeitsspeicher für das Sprachmodell bleibt.
        await transkription.entlade()
        do {
            let ergebnis: String
            if auftrag.transkript.count <= maxZeichen {
                taetigkeit[id] = "Protokoll wird lokal erstellt (\(einstellungen.ollamaModell)) …"
                ergebnis = try await client.chat(system: auftrag.systemText, nutzer: auftrag.nutzerText)
            } else {
                let teile = ProtokollAuftrag.abschnitte(auftrag.transkript, maxZeichen: maxZeichen)
                var notizen: [String] = []
                for (i, teil) in teile.enumerated() {
                    taetigkeit[id] = "Abschnitt \(i + 1) von \(teile.count) wird zusammengefasst …"
                    let a = auftrag.teilauftrag(abschnitt: teil, nummer: i + 1, von: teile.count)
                    notizen.append(try await client.chat(system: a.system, nutzer: a.nutzer))
                }
                taetigkeit[id] = "Protokoll wird zusammengeführt …"
                let z = auftrag.zusammenfuehrung(notizen: notizen)
                ergebnis = try await client.chat(system: z.system, nutzer: z.nutzer)
            }
            aendere(id) {
                $0.entwurf = ergebnis
                if $0.status != .uebergeben { $0.status = .entwurf }
            }
        } catch {
            fehlermeldung = "Zusammenfassung fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    /// Kopiert Anweisungen, Vorlage und Transkript für AskAlma in die Zwischenablage.
    func kopiereFuerAskAlma(_ id: UUID) -> Int {
        guard let s = sitzung(id) else { return 0 }
        let text = auftrag(fuer: s).askAlmaText
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        zwischenablage = (id, NSPasteboard.general.changeCount)
        aendere(id) {
            $0.status = .uebergeben
            $0.uebergebenAm = Date()
        }
        if let url = URL(string: einstellungen.askAlmaAdresse.trimmingCharacters(in: .whitespaces)), url.scheme?.hasPrefix("http") == true {
            NSWorkspace.shared.open(url)
        }
        return text.count
    }

    /// Vorgeschlagener Dateiname für das Protokoll, z. B. „2026-11-10 Geschäftsführung“.
    func protokollDateiname(_ s: Sitzung) -> String {
        Dateinamen.protokoll(datum: s.datum, reihe: reihe(fuer: s)?.name ?? s.titel)
    }

    /// Speichert den (lokal erstellten) Entwurf als Word-Datei an einem frei gewählten Ort.
    func speichereAlsWord(_ id: UUID, nach ziel: URL) throws {
        guard let s = sitzung(id) else { return }
        try WordExport.daten(markdown: s.entwurf, titel: s.titel).write(to: ziel, options: .atomic)
    }
}
