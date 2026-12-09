# Claude Cockpit

Mac-App, die mehrere Claude-Code-Sitzungen in Tabs bündelt und Limits, Kontext und Nutzung auf einen Blick zeigt.

## Was es macht

- Jede Sitzung läuft als eigener Tab mit eingebettetem Terminal (SwiftTerm).
- Eine Projektliste mit Gruppen zeigt alle Ordner unter `~/Claude Projects` und welche davon einen offenen Tab haben.
- Die untere Leiste zeigt die Auslastung des 5-Stunden- und des 7-Tage-Limits, den Kontext der aktiven Sitzung sowie Modell und Aufwand.
- Nutzungsdiagramme zeigen den Verlauf der Limits und des Kontexts. Eine Warnung meldet sich bei 80 % und 95 % des Limits.
- Ein eigenes Eingabefeld mit Spracheingabe (Apple Speech), Schreibhilfen für paarweise Klammern und Anführungszeichen und Schnellbefehlen.
- Optionales lokales Vorlesen der Antworten mit Piper.

## Wie es funktioniert

```mermaid
flowchart LR
    CC[Claude Code im Tab] -- Statuszeile, JSON --> SL[cockpit-statusline.sh]
    SL -- tabs/ID.json --> AS[(Application Support)]
    AS --> APP[Claude Cockpit]
    APP --> UI[Tabs, Limits, Diagramme]
    APP -- usage-history.jsonl --> AS
```

Beim Start eines Tabs setzt die App die Umgebungsvariable `COCKPIT_TAB` und übergibt Claude Code eine Statuszeile (`cockpit-statusline.sh`). Das Skript zeigt nichts an, es legt nur die JSON-Daten je Tab unter `~/Library/Application Support/ClaudeCockpit/` ab. Die App liest diese Dateien und zeichnet daraus Anzeige und Diagramme. Jeder Tab hat eine eigene Datei, damit sich parallele Sitzungen nicht überschreiben.

## Technik

- Swift 5.9, AppKit, Swift Package Manager, macOS 14 oder neuer
- Abhängigkeit: [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)
- Quellcode in `Sources/ClaudeCockpit/` (Hauptfenster, Leistensteuerung, Diagramme, Limit-Warnung, Schreibhilfen)
- Claude Code muss installiert sein (erwartet unter `~/.local/bin/claude`)

## Datenschutz und Sicherheit

- Alles läuft lokal. Die App sendet nichts an Dritte.
- Gespeichert werden nur Layout, Gruppen und Nutzungsverlauf unter `~/Library/Application Support/ClaudeCockpit/`.
- Mikrofon und Spracherkennung werden nur nach deiner Freigabe genutzt.

## Tests

Es gibt keine automatisierten Tests. Die CI (`.github/workflows/build.yml`) prüft, dass das Paket auf macOS mit `swift build -c release` baut. Die Oberfläche habe ich von Hand geprüft.

## Starten

```bash
swift build -c release        # bauen
swift run                     # direkt starten
./build-app.sh                # ClaudeCockpit.app erzeugen
INSTALL=1 SIGN_ID="<Zertifikat>" ./build-app.sh   # signieren und nach /Applications kopieren
```

Die Signatur ist optional. Sie sorgt nur dafür, dass macOS die Mikrofon-Freigabe über Neubauten behält.

## Status

Persönliches Werkzeug im täglichen Einsatz. Der Schalter für das Modell „Fable“ ist zeitabhängig und an den Modellkatalog von Claude Code gebunden.
