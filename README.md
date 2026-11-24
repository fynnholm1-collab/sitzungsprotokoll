# Sitzungsprotokoll

Eine Mac-App, die Sitzungen aufnimmt, sie **lokal** abschreibt und den Text für ein Kurzprotokoll in AskAlma vorbereitet. Gedacht für Geschäftsführungs-, AG- und Gremiensitzungen der Abteilung Japanologie in Tübingen.

**Datenschutz:** Aufnahme, Transkript und ein etwaiger Entwurf bleiben auf dem eigenen Mac. Es gibt keinen Server und keine Cloud. Die Spracherkennung (Whisper) läuft lokal. Nur was du selbst in AskAlma einfügst, verlässt den Mac. Sitzungen lassen sich einzeln löschen und werden auf Wunsch nach 7, 14 oder 30 Tagen automatisch gelöscht. Der Ordner mit den Sitzungen ist von Time-Machine-Backups ausgenommen.

## Ablauf

1. **Neue Sitzung** anlegen (⌘N), Sitzungsreihe wählen, z. B. „Geschäftsführung“ oder „AG Sprachunterricht“.
2. **Einwilligung** einholen und bestätigen. Für Online-Sitzungen gibt es einen Hinweistext zum Einfügen in den Chat.
3. **Aufnehmen.** Vor Ort über das Mikrofon. Online oder hybrid (z. B. BigBlueButton in Moodle) zusätzlich den Ton der anderen Programme, damit auch die Online-Teilnehmenden gut zu verstehen sind.
4. **Transkribieren** (lokal, Deutsch, Englisch oder Japanisch). Hörfehler kannst du direkt im Transkript korrigieren.
5. **Für AskAlma kopieren:** Anweisungen, Vorlage der Sitzungsreihe, Wörterbuch und Transkript landen in der Zwischenablage. In AskAlma einfügen, das Protokoll dort als Word-Datei herunterladen, bearbeiten und selbst in die Nextcloud hochladen.
6. **Sitzung löschen** (Rechtsklick in der Liste), sobald das Protokoll fertig ist. Gelöscht wird der ganze Ordner der Sitzung mit Aufnahme, Transkript und Entwurf; liegt der AskAlma-Text noch in der Zwischenablage, wird sie geleert.

Alternativ kann die App das Protokoll mit einem lokalen Sprachmodell (Ollama) entwerfen und als Word-Datei speichern.

## Installation

Voraussetzungen: Mac mit Apple-Chip (M1 oder neuer), macOS 14.4 oder neuer. Für die lokale Zusammenfassung 16 GB Arbeitsspeicher; wer nur den AskAlma-Weg nutzt, kommt mit 8 GB aus.

1. `Sitzungsprotokoll.dmg` öffnen und *Sitzungsprotokoll* in den Ordner *Programme* ziehen.
2. Beim ersten Öffnen meldet macOS, dass die App nicht überprüft werden kann, weil sie nicht über ein kostenpflichtiges Apple-Entwicklerkonto signiert ist. Die Meldung mit *Fertig* schließen, dann unter *Systemeinstellungen → Datenschutz & Sicherheit* ganz unten bei „Sitzungsprotokoll wurde blockiert“ auf **Dennoch öffnen** klicken. Das ist nur einmal nötig.
3. Beim ersten Aufnehmen fragt macOS nach dem **Mikrofon**. Bei der ersten Online-Aufnahme fragt es nach **Systemaudioaufnahme** (zu finden unter *Datenschutz & Sicherheit → Bildschirm- & Systemaudioaufnahme → Nur Systemaudioaufnahme*). Bild wird nicht aufgenommen.

**Wenn die Online-Aufnahme trotz Freigabe nicht geht:** macOS bindet Freigaben an die Signatur der App. Ist die App nur „ad hoc“ signiert, ändert sich die Signatur mit jedem Update, und die alte Freigabe passt nicht mehr. Dann die App in der Liste mit „–“ entfernen und neu erlauben, oder (dauerhaft) die App mit einem eigenen Zertifikat signieren, siehe *Entwicklung*.

### Lokale Zusammenfassung mit Ollama (optional)

1. [Ollama](https://ollama.com) installieren und starten.
2. Im Terminal einmalig das Modell laden: `ollama pull qwen3:8b` (ca. 5 GB).
3. In der App unter *Einstellungen → Transkription & KI* auf *Verbindung prüfen* klicken.

## Vorlagen und Sitzungsreihen teilen

Vorlagen sind Markdown-Dateien mit Platzhaltern: `{{titel}}`, `{{reihe}}`, `{{datum}}`, `{{teilnehmende}}`, `{{protokoll}}`. Eingebaut sind Vorlagen für AG-Sitzungen, Geschäftsführung, Dienstbesprechung, Finanzplansitzung und Mitgliederversammlung (Verein). Unter *Einstellungen → Sitzungsreihen* lassen sich alle Reihen und Vorlagen in eine Datei **exportieren**; Kolleg:innen **importieren** sie dort. Sitzungsdaten sind in dieser Datei nicht enthalten.

## Rechtliches

Vor jeder Aufnahme müssen alle Teilnehmenden einverstanden sein (§ 201 StGB, DSGVO). Für Gremiensitzungen empfiehlt sich eine kurze Abstimmung mit der/dem Datenschutzbeauftragten der Universität. Die App erleichtert das mit einem Hinweistext und verlangt vor jeder Aufnahme eine Bestätigung.

## Entwicklung

- `Packages/ProtokollKern`: Kernlogik ohne Oberfläche (Vorlagen, Wörterbuch, Markdown → Word, Transkript-Zusammenführung) mit Tests: `swift test --package-path Packages/ProtokollKern`
- `App/Sources`: SwiftUI-App, Aufnahme (AVAudioEngine fürs Mikrofon, Core-Audio-Prozess-Tap für den Ton anderer Programme), Transkription ([WhisperKit](https://github.com/argmaxinc/WhisperKit)), Ollama.
- Bauen: `scripts/build.sh` erzeugt das Xcode-Projekt (XcodeGen), baut, signiert und legt `build/Sitzungsprotokoll.dmg` an. Gibt es im Schlüsselbund ein Code-Signing-Zertifikat „Sitzungsprotokoll Signatur“ (selbst erstellt mit der Schlüsselbundverwaltung: *Zertifikatsassistent → Zertifikat erstellen*, Typ „Code-Signing“), wird damit signiert, und die Freigaben überstehen Updates.
- Jeder Push baut die App über GitHub Actions (`.github/workflows/build.yml`). Ein Tag `v…` veröffentlicht ein Release mit der `.dmg`.
