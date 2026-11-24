import AppKit
import ProtokollKern
import SwiftUI
import UniformTypeIdentifiers

struct SitzungView: View {
    let id: UUID
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var aufnahme: AufnahmeController

    @State private var kopiertHinweis: String?
    @State private var importieren = false
    @State private var neuAufnehmenFragen = false
    @State private var entwurfErsetzenFragen = false
    @State private var askAlmaHinweis: String?

    private var s: Sitzung { model.sitzung(id) ?? Sitzung(titel: "", reiheID: nil) }
    private var nimmtAuf: Bool { aufnahme.laufendeSitzung == id }
    private var andereAufnahmeLaeuft: Bool { aufnahme.laeuft && !nimmtAuf }
    private var beschaeftigt: Bool { model.taetigkeit[id] != nil }

    private func binding<T>(_ pfad: WritableKeyPath<Sitzung, T>) -> Binding<T> {
        Binding(
            get: { s[keyPath: pfad] },
            set: { wert in
                var neu = s
                neu[keyPath: pfad] = wert
                model.aktualisiere(neu)
            })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                kopf
                if let t = model.taetigkeit[id] {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(t)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
                aufnahmeBereich
                transkriptBereich
                protokollBereich
            }
            .padding(20)
            .frame(maxWidth: 900, alignment: .leading)
        }
        .navigationTitle(s.titel)
        .fileImporter(isPresented: $importieren, allowedContentTypes: [.audio, .movie]) { ergebnis in
            if case .success(let url) = ergebnis {
                let zugriff = url.startAccessingSecurityScopedResource()
                model.importiereAudio(id, von: url)
                if zugriff { url.stopAccessingSecurityScopedResource() }
            }
        }
    }

    // MARK: Kopf

    private var kopf: some View {
        GroupBox {
            Form {
                TextField("Titel", text: binding(\.titel))
                Picker("Sitzungsreihe", selection: binding(\.reiheID)) {
                    Text("Ohne Reihe").tag(UUID?.none)
                    ForEach(model.reihen) { r in Text(r.name).tag(UUID?.some(r.id)) }
                }
                DatePicker("Datum", selection: binding(\.datum))
                TextField("Teilnehmende", text: binding(\.teilnehmende), prompt: Text("z. B. Namen oder Gremium"), axis: .vertical)
                    .lineLimit(1...4)
                Picker("Ort", selection: binding(\.online)) {
                    Text("Vor Ort").tag(false)
                    Text("Online").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(nimmtAuf)
                Picker("Gesprochene Sprache", selection: binding(\.sprache)) {
                    ForEach(Einstellungen.sprachen) { Text($0.name).tag($0.id) }
                }
            }
            .padding(6)
        } label: {
            Label(s.status.anzeige, systemImage: s.status.symbol)
        }
    }

    // MARK: Aufnahme

    private var aufnahmeBereich: some View {
        GroupBox("1 · Aufnahme") {
            VStack(alignment: .leading, spacing: 12) {
                if nimmtAuf {
                    HStack(spacing: 16) {
                        Image(systemName: "record.circle.fill").foregroundStyle(.red).font(.title)
                        Text(Transkript.zeitstempel(aufnahme.dauer)).font(.title2.monospacedDigit())
                        VStack(alignment: .leading, spacing: 4) {
                            pegel("Mikrofon", aufnahme.pegelMikrofon)
                            if s.online { pegel("Browser-Ton", aufnahme.pegelSystem) }
                        }
                        Spacer()
                        Button {
                            Task { await model.stoppeAufnahme() }
                        } label: {
                            Label("Aufnahme beenden", systemImage: "stop.fill")
                        }
                        .controlSize(.large)
                        .keyboardShortcut(".", modifiers: .command)
                    }
                    if let f = aufnahme.fehler {
                        Text(f).foregroundStyle(.red).font(.callout)
                    }
                } else {
                    if s.hatAufnahme {
                        HStack {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            Text("Aufnahme vorhanden: \(Transkript.zeitstempel(s.aufnahmeDauer))"
                                 + (s.systemDatei != nil ? " · zwei Spuren (Mikrofon und Browser-Ton)" : ""))
                            Spacer()
                            Button("Im Finder zeigen") {
                                NSWorkspace.shared.activateFileViewerSelecting(
                                    [s.mikrofonDatei, s.systemDatei].compactMap { model.audioURL(s, $0) })
                            }
                        }
                    }

                    Toggle(isOn: binding(\.einwilligung)) {
                        Text("Alle Teilnehmenden wurden informiert und sind mit der Aufnahme einverstanden.")
                    }
                    HStack {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(model.einstellungen.einwilligungsText, forType: .string)
                            kopiertHinweis = "Hinweistext kopiert. Bei Online-Sitzungen in den Chat einfügen."
                        } label: {
                            Label("Hinweistext kopieren", systemImage: "doc.on.doc")
                        }
                        if let kopiertHinweis { Text(kopiertHinweis).font(.caption).foregroundStyle(.secondary) }
                    }
                    if s.online {
                        Text("Online: Aufgenommen werden dein Mikrofon und der Ton von \(tonquelleName). Mit Kopfhörern wird es am saubersten.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button {
                            if s.hatAufnahme { neuAufnehmenFragen = true } else { Task { await model.starteAufnahme(id) } }
                        } label: {
                            Label(s.hatAufnahme ? "Neu aufnehmen" : "Aufnahme starten", systemImage: "record.circle")
                        }
                        .controlSize(.large)
                        .disabled(!s.einwilligung || andereAufnahmeLaeuft || beschaeftigt)

                        Button("Audiodatei importieren …") { importieren = true }
                            .disabled(beschaeftigt)
                        if andereAufnahmeLaeuft {
                            Text("Es läuft bereits eine andere Aufnahme.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
        .confirmationDialog("Neu aufnehmen?", isPresented: $neuAufnehmenFragen) {
            Button("Vorhandene Aufnahme ersetzen", role: .destructive) { Task { await model.starteAufnahme(id) } }
        } message: {
            Text("Die bisherige Aufnahme und das Transkript dieser Sitzung werden ersetzt.")
        }
    }

    private var tonquelleName: String {
        let q = model.einstellungen.tonquelle
        return q.isEmpty ? "allen Programmen" : (Einstellungen.tonquellen.first { $0.id == q }?.name ?? q)
    }

    private func pegel(_ name: String, _ wert: Float) -> some View {
        HStack(spacing: 6) {
            Text(name).font(.caption).frame(width: 80, alignment: .leading)
            ProgressView(value: Double(wert)).frame(width: 140)
        }
    }

    // MARK: Transkript

    private var transkriptBereich: some View {
        GroupBox("2 · Transkript") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Button {
                        Task { await model.transkribiere(id) }
                    } label: {
                        Label(s.transkript == nil ? "Transkribieren" : "Erneut transkribieren", systemImage: "text.bubble")
                    }
                    .disabled(!s.hatAufnahme || nimmtAuf || beschaeftigt)
                    Text("läuft vollständig auf diesem Mac").font(.caption).foregroundStyle(.secondary)
                }
                if s.transkript != nil {
                    TextEditor(text: Binding(get: { s.transkript ?? "" }, set: { neu in
                        var n = s
                        n.transkript = neu
                        model.aktualisiere(n)
                    }))
                    .font(.system(.body, design: .default))
                    .frame(minHeight: 180, maxHeight: 320)
                    .border(.quaternary)
                    Text("Du kannst Hörfehler hier direkt korrigieren, bevor das Protokoll erstellt wird.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    // MARK: Protokoll

    private var protokollBereich: some View {
        GroupBox("3 · Protokoll") {
            VStack(alignment: .leading, spacing: 12) {
                let hatTranskript = !(s.transkript ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Button {
                        let zeichen = model.kopiereFuerAskAlma(id)
                        kopiertHinweis = nil
                        askAlmaHinweis = "In die Zwischenablage kopiert (\(zeichen.formatted()) Zeichen). In AskAlma einfügen, das Protokoll dort als Word-Datei herunterladen und bearbeiten."
                    } label: {
                        Label("Für AskAlma kopieren", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!hatTranskript || beschaeftigt)
                    if let am = s.uebergebenAm {
                        Text("Zuletzt kopiert: \(am.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let askAlmaHinweis {
                    Label(askAlmaHinweis, systemImage: "checkmark.circle.fill")
                        .font(.callout).foregroundStyle(.green)
                }
                Text("Kopiert werden die Anweisungen, die Vorlage der Sitzungsreihe, das Wörterbuch und das Transkript. Das fertige Protokoll lädst du selbst in die Nextcloud hoch.")
                    .font(.caption).foregroundStyle(.secondary)

                DisclosureGroup("Alternative: lokal zusammenfassen (Ollama)", isExpanded: $lokalOffen) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Button {
                                if s.entwurf.isEmpty { Task { await model.zusammenfassenLokal(id) } }
                                else { entwurfErsetzenFragen = true }
                            } label: {
                                Label(s.entwurf.isEmpty ? "Lokal zusammenfassen" : "Neu zusammenfassen", systemImage: "cpu")
                            }
                            .help("Mit dem lokalen Sprachmodell über Ollama (\(model.einstellungen.ollamaModell))")
                            .disabled(!hatTranskript || beschaeftigt)
                            Button {
                                speichereWord()
                            } label: {
                                Label("Als Word speichern …", systemImage: "square.and.arrow.down")
                            }
                            .disabled(s.entwurf.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || beschaeftigt)
                        }
                        if !s.entwurf.isEmpty {
                            Text("Entwurf (Markdown, frei bearbeitbar)").font(.caption).foregroundStyle(.secondary)
                            TextEditor(text: binding(\.entwurf))
                                .font(.system(.body, design: .monospaced))
                                .frame(minHeight: 280, maxHeight: 560)
                                .border(.quaternary)
                        }
                    }
                    .padding(.top, 6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
        .onAppear { lokalOffen = !s.entwurf.isEmpty }
        .confirmationDialog("Entwurf ersetzen?", isPresented: $entwurfErsetzenFragen) {
            Button("Neuen Entwurf erstellen", role: .destructive) {
                Task { await model.zusammenfassenLokal(id) }
            }
        } message: {
            Text("Der vorhandene Entwurf mit deinen Änderungen wird überschrieben.")
        }
    }

    @State private var lokalOffen = false

    private func speichereWord() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "docx") ?? .data]
        panel.nameFieldStringValue = model.protokollDateiname(s) + ".docx"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let ziel = panel.url else { return }
        do {
            try model.speichereAlsWord(id, nach: ziel)
        } catch {
            model.fehlermeldung = "Die Word-Datei konnte nicht gespeichert werden: \(error.localizedDescription)"
        }
    }
}
