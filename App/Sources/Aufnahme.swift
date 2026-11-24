import AVFoundation
import AppKit
import Foundation
import CoreAudio

enum AufnahmeFehler: LocalizedError {
    case keinMikrofonZugriff
    case keinBildschirm
    case programmNichtGeoeffnet(String)
    case systemton(String, OSStatus)

    var errorDescription: String? {
        switch self {
        case .keinMikrofonZugriff:
            return "Die App darf das Mikrofon nicht verwenden. Bitte unter Systemeinstellungen → Datenschutz & Sicherheit → Mikrofon erlauben."
        case .keinBildschirm:
            return "Es wurde kein Bildschirm gefunden, über den der Systemton aufgenommen werden kann."
        case .programmNichtGeoeffnet(let name):
            return "\(name) ist nicht geöffnet. Öffne zuerst die Online-Sitzung im Browser oder wähle in den Einstellungen „Alle Programme“."
        case .systemton(let schritt, let status):
            return "Der Ton anderer Programme kann nicht aufgenommen werden (\(schritt), Fehler \(status)). Bitte unter Systemeinstellungen → Datenschutz & Sicherheit → Bildschirm- & Systemaudioaufnahme bei „Nur Systemaudioaufnahme“ die App „Sitzungsprotokoll“ erlauben und die Aufnahme erneut starten."
        }
    }
}

/// Hilfsfunktionen zum Schreiben von Audiodateien.
enum Audiodatei {
    /// Legt eine komprimierte AAC-Datei (.m4a) an. Klappt das für das Format nicht,
    /// wird stattdessen eine unkomprimierte .caf-Datei geschrieben.
    static func erstelle(basis: URL, format: AVAudioFormat) throws -> AVAudioFile {
        let aac: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let m4a = basis.appendingPathExtension("m4a")
        if format.channelCount <= 2,
           let datei = try? AVAudioFile(forWriting: m4a, settings: aac, commonFormat: .pcmFormatFloat32, interleaved: format.isInterleaved),
           datei.processingFormat.sampleRate == format.sampleRate,
           datei.processingFormat.channelCount == format.channelCount {
            return datei
        }
        try? FileManager.default.removeItem(at: m4a)
        return try AVAudioFile(forWriting: basis.appendingPathExtension("caf"), settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: format.isInterleaved)
    }

    static func pegel(_ puffer: AVAudioPCMBuffer) -> Float {
        guard let daten = puffer.floatChannelData, puffer.frameLength > 0 else { return 0 }
        let n = Int(puffer.frameLength)
        var summe: Float = 0
        let kanal = daten[0]
        for i in 0..<n { summe += kanal[i] * kanal[i] }
        let rms = sqrt(summe / Float(n))
        // grob auf 0…1 abbilden (−50 dB … 0 dB)
        let db = 20 * log10(max(rms, 0.000_01))
        return max(0, min(1, (db + 50) / 50))
    }
}

/// Nimmt das Mikrofon auf.
final class MikrofonRecorder {
    private let engine = AVAudioEngine()
    private var datei: AVAudioFile?
    private let sperre = NSLock()
    private(set) var ersterPuffer: Date?
    private(set) var dateiURL: URL?
    var beiPegel: ((Float) -> Void)?

    func starte(basis: URL) throws {
        let eingang = engine.inputNode
        let format = eingang.outputFormat(forBus: 0)
        let neueDatei = try Audiodatei.erstelle(basis: basis, format: format)
        datei = neueDatei
        dateiURL = neueDatei.url
        eingang.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] puffer, _ in
            guard let self else { return }
            self.sperre.lock()
            if self.ersterPuffer == nil { self.ersterPuffer = Date() }
            try? self.datei?.write(from: puffer)
            self.sperre.unlock()
            self.beiPegel?(Audiodatei.pegel(puffer))
        }
        engine.prepare()
        try engine.start()
    }

    func stoppe() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        sperre.lock()
        datei = nil   // schließt die Datei
        sperre.unlock()
    }
}

/// Nimmt den Ton anderer Programme auf (z. B. BigBlueButton im Browser) über einen
/// Core-Audio-Prozess-Tap (macOS 14.4+). Dafür braucht die App nur die Erlaubnis
/// „Systemaudioaufnahme“, keine Bildschirmaufnahme; es wird kein Bild erfasst.
final class SystemtonRecorder {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var geraetID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var datei: AVAudioFile?
    private var format: AVAudioFormat?
    private let warteschlange = DispatchQueue(label: "sitzungsprotokoll.systemton", qos: .userInitiated)
    private let sperre = NSLock()
    private(set) var ersterPuffer: Date?
    private(set) var dateiURL: URL?
    var beiPegel: ((Float) -> Void)?
    var beiFehler: ((Error) -> Void)?

    func starte(basis: URL, bundleID: String) throws {
        // 1. Tap beschreiben: alle Programme außer dieser App, oder nur das gewählte Programm.
        let beschreibung: CATapDescription
        if bundleID.isEmpty {
            let eigene = CoreAudioHilfe.prozessObjekt(pid: getpid()).map { [$0] } ?? []
            beschreibung = CATapDescription(stereoGlobalTapButExcludeProcesses: eigene)
        } else {
            let prozesse = CoreAudioHilfe.prozessObjekte(bundleIDPraefix: bundleID)
            guard !prozesse.isEmpty else {
                let name = Einstellungen.tonquellen.first { $0.id == bundleID }?.name ?? bundleID
                throw AufnahmeFehler.programmNichtGeoeffnet(name)
            }
            beschreibung = CATapDescription(stereoMixdownOfProcesses: prozesse)
        }
        beschreibung.uuid = UUID()
        beschreibung.name = "Sitzungsprotokoll"
        beschreibung.isPrivate = true
        beschreibung.muteBehavior = .unmuted

        var status = AudioHardwareCreateProcessTap(beschreibung, &tapID)
        guard status == noErr else { throw AufnahmeFehler.systemton("Tap", status) }

        // 2. Format des Taps lesen.
        var asbd = AudioStreamBasicDescription()
        var groesse = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var adresse = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        status = AudioObjectGetPropertyData(tapID, &adresse, 0, nil, &groesse, &asbd)
        guard status == noErr, let tapFormat = AVAudioFormat(streamDescription: &asbd) else {
            stoppe()
            throw AufnahmeFehler.systemton("Format", status)
        }
        format = tapFormat

        // 3. Privates Aggregat-Gerät mit dem Tap anlegen.
        let ausgabeUID = CoreAudioHilfe.standardAusgabeUID() ?? ""
        var geraet: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Sitzungsprotokoll Systemton",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: beschreibung.uuid.uuidString,
            ]],
        ]
        if !ausgabeUID.isEmpty {
            geraet[kAudioAggregateDeviceMainSubDeviceKey] = ausgabeUID
            geraet[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: ausgabeUID]]
        }
        status = AudioHardwareCreateAggregateDevice(geraet as CFDictionary, &geraetID)
        guard status == noErr else {
            stoppe()
            throw AufnahmeFehler.systemton("Aggregat-Gerät", status)
        }

        // 4. Datei anlegen und Ton in die Datei schreiben.
        let neueDatei = try Audiodatei.erstelle(basis: basis, format: tapFormat)
        datei = neueDatei
        dateiURL = neueDatei.url
        status = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, geraetID, warteschlange) { [weak self] _, eingang, _, _, _ in
            self?.verarbeite(eingang)
        }
        guard status == noErr else {
            stoppe()
            throw AufnahmeFehler.systemton("Aufnahme", status)
        }
        status = AudioDeviceStart(geraetID, ioProcID)
        guard status == noErr else {
            stoppe()
            throw AufnahmeFehler.systemton("Start", status)
        }
    }

    private func verarbeite(_ eingang: UnsafePointer<AudioBufferList>) {
        guard let format,
              let puffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: eingang, deallocator: nil),
              puffer.frameLength > 0 else { return }
        sperre.lock()
        if ersterPuffer == nil { ersterPuffer = Date() }
        try? datei?.write(from: puffer)
        sperre.unlock()
        beiPegel?(Audiodatei.pegel(puffer))
    }

    func stoppe() {
        if geraetID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(geraetID, ioProcID)
                AudioDeviceDestroyIOProcID(geraetID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(geraetID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        ioProcID = nil
        geraetID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        warteschlange.sync {}
        sperre.lock()
        datei = nil   // schließt die Datei
        sperre.unlock()
    }
}

/// Kleine Hilfsfunktionen für Core Audio.
enum CoreAudioHilfe {
    static func eigenschaft(_ objekt: AudioObjectID, _ selektor: AudioObjectPropertySelector, _ standard: AudioObjectID) -> AudioObjectID {
        var adresse = AudioObjectPropertyAddress(mSelector: selektor, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var wert = standard
        var groesse = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(objekt, &adresse, 0, nil, &groesse, &wert)
        return status == noErr ? wert : standard
    }

    static func zeichenkette(_ objekt: AudioObjectID, _ selektor: AudioObjectPropertySelector) -> String {
        var adresse = AudioObjectPropertyAddress(mSelector: selektor, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var wert: Unmanaged<CFString>?
        var groesse = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(objekt, &adresse, 0, nil, &groesse, &wert)
        guard status == noErr, let wert else { return "" }
        return wert.takeRetainedValue() as String
    }

    static func prozessObjekt(pid: pid_t) -> AudioObjectID? {
        var adresse = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var eingabe = pid
        var objekt = AudioObjectID(kAudioObjectUnknown)
        var groesse = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &adresse, UInt32(MemoryLayout<pid_t>.size), &eingabe, &groesse, &objekt)
        return status == noErr && objekt != kAudioObjectUnknown ? objekt : nil
    }

    /// Audio-Prozesse, deren Bundle-ID mit dem Präfix beginnt (z. B. Chrome und seine Hilfsprozesse).
    static func prozessObjekte(bundleIDPraefix: String) -> [AudioObjectID] {
        var adresse = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var groesse: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &adresse, 0, nil, &groesse) == noErr else { return [] }
        var liste = [AudioObjectID](repeating: 0, count: Int(groesse) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &adresse, 0, nil, &groesse, &liste) == noErr else { return [] }
        return liste.filter { objekt in
            let id = zeichenkette(objekt, kAudioProcessPropertyBundleID)
            return id == bundleIDPraefix || id.hasPrefix(bundleIDPraefix + ".")
        }
    }

    static func standardAusgabeUID() -> String? {
        let geraet = eigenschaft(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultSystemOutputDevice, AudioObjectID(kAudioObjectUnknown))
        guard geraet != kAudioObjectUnknown else { return nil }
        let uid = zeichenkette(geraet, kAudioDevicePropertyDeviceUID)
        return uid.isEmpty ? nil : uid
    }
}

/// Ergebnis einer Aufnahme.
struct AufnahmeErgebnis {
    var mikrofonDatei: String?
    var systemDatei: String?
    var versatzMikrofon: Double
    var versatzSystem: Double
    var dauer: Double
}

/// Steuert die Aufnahme einer Sitzung (Mikrofon, bei Online-Sitzungen zusätzlich Systemton).
@MainActor
final class AufnahmeController: ObservableObject {
    @Published private(set) var laufendeSitzung: UUID?
    @Published private(set) var dauer: TimeInterval = 0
    @Published private(set) var pegelMikrofon: Float = 0
    @Published private(set) var pegelSystem: Float = 0
    @Published var fehler: String?

    private var mikrofon: MikrofonRecorder?
    private var systemton: SystemtonRecorder?
    private var beginn: Date?
    private var timer: Timer?
    private var aktivitaet: NSObjectProtocol?

    var laeuft: Bool { laufendeSitzung != nil }

    func starte(sitzung: UUID, online: Bool, tonquelle: String) async throws {
        guard laufendeSitzung == nil else { return }

        let erlaubt = await AVCaptureDevice.requestAccess(for: .audio)
        guard erlaubt else { throw AufnahmeFehler.keinMikrofonZugriff }

        let ordner = Ablage.ordner(fuer: sitzung)
        for name in ["mikrofon.m4a", "mikrofon.caf", "system.m4a", "system.caf"] {
            try? FileManager.default.removeItem(at: ordner.appendingPathComponent(name))
        }

        beginn = Date()
        if online {
            let s = SystemtonRecorder()
            s.beiPegel = { [weak self] p in Task { @MainActor in self?.pegelSystem = p } }
            s.beiFehler = { [weak self] e in Task { @MainActor in self?.fehler = "Systemton-Aufnahme unterbrochen: \(e.localizedDescription)" } }
            try s.starte(basis: ordner.appendingPathComponent("system"), bundleID: tonquelle)
            systemton = s
        }

        let m = MikrofonRecorder()
        m.beiPegel = { [weak self] p in Task { @MainActor in self?.pegelMikrofon = p } }
        do {
            try m.starte(basis: ordner.appendingPathComponent("mikrofon"))
        } catch {
            systemton?.stoppe()
            systemton = nil
            throw error
        }
        mikrofon = m

        laufendeSitzung = sitzung
        dauer = 0
        aktivitaet = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .userInitiated],
            reason: "Sitzung wird aufgenommen")
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let beginn = self.beginn else { return }
                self.dauer = Date().timeIntervalSince(beginn)
            }
        }
    }

    func stoppe() async -> AufnahmeErgebnis? {
        guard laufendeSitzung != nil, let beginn else { return nil }
        timer?.invalidate()
        timer = nil
        mikrofon?.stoppe()
        systemton?.stoppe()
        if let aktivitaet { ProcessInfo.processInfo.endActivity(aktivitaet) }
        aktivitaet = nil

        let ergebnis = AufnahmeErgebnis(
            mikrofonDatei: mikrofon?.ersterPuffer != nil ? mikrofon?.dateiURL?.lastPathComponent : nil,
            systemDatei: systemton?.ersterPuffer != nil ? systemton?.dateiURL?.lastPathComponent : nil,
            versatzMikrofon: mikrofon?.ersterPuffer.map { $0.timeIntervalSince(beginn) } ?? 0,
            versatzSystem: systemton?.ersterPuffer.map { $0.timeIntervalSince(beginn) } ?? 0,
            dauer: Date().timeIntervalSince(beginn))
        mikrofon = nil
        systemton = nil
        self.beginn = nil
        laufendeSitzung = nil
        pegelMikrofon = 0
        pegelSystem = 0
        return ergebnis
    }

    static func oeffneDatenschutzEinstellungen(_ bereich: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(bereich)") {
            NSWorkspace.shared.open(url)
        }
    }
}
