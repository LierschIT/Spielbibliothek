# Spielebibliothek

Eine lokale Startseite für die eigene Spielesammlung auf Festplatte oder USB-Laufwerk.
Sie listet alle Spiele mit Cover, Infos und Extras auf und startet Installer, entpackt Archive
oder bindet ISO-Abbilder ein, direkt aus dem Browser.

Läuft mit dem Windows-eigenen PowerShell 5.1, ohne Installation und ohne Internetverbindung
(nur der optionale Cover-Download braucht Internet).

![Übersicht](docs/screenshot.png)

<details>
<summary>Detailansicht</summary>

![Detailansicht eines Spiels](docs/screenshot-detail.png)

</details>

## Funktionen

- **Automatische Erkennung** von Installern (`.exe`, `.msi`), Archiven (`.7z`, `.zip`, `.rar`),
  ISO- und cue/bin-Abbildern, GOG-Dateinamen (Version, Sprache, 64-Bit), Episoden und Patches
- **Extras** aus Unterordnern: DLCs, Patches, Mods, Laufzeitbibliotheken, PDF-Handbücher
- **Hinweise** aus `.txt`/`.nfo`-Dateien im Spielordner
- **Entpacken** in einen wählbaren Ordner mit 7-Zip (installiert oder portabel) oder Windows-tar,
  bei geschützten Ordnern automatisch mit Administratorrechten
- **ISO einbinden** und wieder auswerfen
- **Fix-Dateien kopieren**: Inhalt eines `Fix`-Ordners in den Installationsordner eines Spiels
  kopieren, ersetzte Dateien werden als `.orig` gesichert
- **Cover und Basisinfos** einmalig von Steam laden
- Suche, Filter nach Kategorie, Typ und Extras, Sortierung
- Funktioniert mit wechselnden Laufwerksbuchstaben (USB-Laufwerk an anderem PC)

## Voraussetzungen

- Windows 10 oder 11 mit Windows PowerShell 5.1 (vorinstalliert)
- Ein aktueller Browser (Edge, Chrome, Firefox)
- Optional: [7-Zip](https://www.7-zip.org) zum Entpacken. Ohne 7-Zip wird das Windows-eigene
  `tar.exe` benutzt (langsamer, ohne Fortschrittsanzeige).

## Installation

Die fertige ZIP gibt es unter [Releases](https://github.com/LierschIT/Spielbibliothek/releases).

> **Vor dem Entpacken:** Windows markiert Dateien aus heruntergeladenen ZIPs als „aus dem Internet“.
> Dann kann beim Start eine SmartScreen-Warnung erscheinen oder PowerShell das Skript blockieren.
> Abhilfe: Rechtsklick auf die ZIP → *Eigenschaften* → unten *Zulassen* anhaken → *OK*, danach entpacken.
> Alternativ nach dem Entpacken in PowerShell:
> `Get-ChildItem -Recurse 'E:\Spielebibliothek-1.0.0' | Unblock-File`

1. Den Ordner `_Startseite` und die Datei `Spielebibliothek starten.bat` in das
   **Hauptverzeichnis der Sammlung** kopieren, also dorthin, wo die Kategorie-Ordner liegen:

   ```
   E:\
   ├── Spielebibliothek starten.bat
   ├── _Startseite\
   ├── Klassiker\          ← Kategorie
   │   ├── Ein Spiel\      ← Spiel als Ordner
   │   └── Noch ein Spiel V.1.2.7z
   └── Neu\                ← Kategorie
   ```

2. `Spielebibliothek starten.bat` doppelklicken. Der Browser öffnet `http://localhost:8765`.
3. Optional: Cover laden mit Rechtsklick auf `_Startseite\fetch-covers.ps1` →
   *Mit PowerShell ausführen*.

Beenden über *Server beenden* oben rechts oder durch Schließen des minimierten Serverfensters.

## So wird die Sammlung gelesen

| Im Hauptverzeichnis | Bedeutung |
|---|---|
| Ordner | Kategorie (z. B. `Klassiker`, `Neu`) |
| `README.txt` | wird oben auf der Seite als „Hinweise zur Sammlung“ angezeigt |
| Werkzeug-Ordner aus `toolDirs` | erscheint als Button statt als Kategorie |

| In einer Kategorie | Bedeutung |
|---|---|
| einzelne Datei (`.exe`, `.msi`, `.7z`, `.zip`, `.rar`, `.iso` …) | ein Spiel |
| Ordner | ein Spiel; Haupt-Datei ist die GOG-`setup_*.exe`, sonst das Disc-Abbild (CD 1), die erste Episode, eine Datei mit „setup“ im Namen oder die größte Datei |

| Im Spielordner | Bedeutung |
|---|---|
| weitere startbare Dateien | „Weitere Dateien“ |
| Unterordner (`DLC`, `Patches`, `Mods`, `_Redist` …) | „Extras“, gruppiert nach Ordnername |
| Unterordner `Fix` (Muster einstellbar) | Fix-Dateien zum Kopieren in den Installationsordner |
| `.pdf` | Dokument mit „Öffnen“-Button |
| `.txt`, `.nfo` | Hinweise |

Neue Spiele einfach ablegen und auf der Seite *Aktualisieren* klicken.

## Einstellungen: `config.json`

Optional. `_Startseite\config.example.json` als `config.json` kopieren und anpassen:

| Schlüssel | Standard | Bedeutung |
|---|---|---|
| `libraryRoot` | Ordner über `_Startseite` | Hauptverzeichnis der Sammlung (absolut oder relativ zu `_Startseite`) |
| `port` | `8765` | Port des lokalen Servers |
| `defaultExtractBase` | `C:\Games` | vorgeschlagener Zielordner beim Entpacken |
| `toolDirs` | – | Werkzeug-Ordner, z. B. `{ "DirectX": "DXSETUP.exe" }` |
| `fixDirPattern` | `(?i)^(fix(ed)?\|patch-?files)$` | Regex für Fix-Ordnernamen |
| `fixFilePattern` | `(?i)^fix(ed)?([ _.-]\|$)` | Regex für Fix-Archive im Spielordner |

`server.ps1` kennt außerdem die Parameter `-Port`, `-LibraryRoot`, `-NoBrowser` und
`-ForceExtractor auto|installed|portable|tar`.

## Spielinfos: `metadata.json`

Optional. Vorlage: `_Startseite\metadata.example.json`. Der Schlüssel ist die ID des Spiels:
Ordner- bzw. Dateiname ohne Version, in Kleinbuchstaben, Sonderzeichen durch `-` ersetzt
(die ID steht nach dem Öffnen eines Spiels hinter dem `#` in der Adresszeile).

```json
{
  "games": {
    "beispielspiel": {
      "title": "Beispielspiel: Die Rückkehr",
      "year": 2004,
      "developer": "Beispiel Studios",
      "genre": "Abenteuer",
      "description": "Kurzbeschreibung",
      "tip": "Hervorgehobener Hinweis",
      "version": "1.2",
      "steamAppId": 12345,
      "primary": "Teil des Dateinamens der Haupt-Datei",
      "labels": { "datei.exe": "Beschriftung" },
      "runAsAdmin": false,
      "noSteam": false
    }
  }
}
```

## Cover

`fetch-covers.ps1` sucht jedes Spiel ohne Cover im Steam-Store und lädt das Hochformat-Cover
nach `_Startseite\covers\<id>.jpg`, dazu Jahr, Entwickler, Genre und Kurzbeschreibung als Ersatz
für fehlende Angaben (`steam-info.json`). An Steam gehen dabei nur Spielnamen bzw. AppIDs.
Mit `"steamAppId"` lässt sich die Zuordnung festlegen, mit `"noSteam": true` abschalten.
Eigene Bilder (`.jpg`, `.png`, `.webp`, ideal 600×900) einfach in `covers\` ablegen; sie werden
nicht überschrieben.

Die geladenen Bilder und Texte gehören den jeweiligen Rechteinhabern. Sie sind nur für den
privaten Gebrauch gedacht und deshalb nicht Teil dieses Repos.

## Sicherheit

Der Server ist nur auf dem ausführenden PC erreichbar und startet nur Dateien, die er selbst in der
Sammlung gefunden hat:

- lauscht nur auf `localhost`, Anfragen aus dem Netzwerk werden abgewiesen
- zufälliges Token pro Start, Prüfung von `Origin` und `Host` (Schutz vor fremden Webseiten
  und DNS-Rebinding)
- Dateien werden nur über IDs aus dem Scan angesprochen, nie über freie Pfade
- Content-Security-Policy, `X-Frame-Options: DENY`, Begrenzung der Anfragegröße
- Kopieren mit Administratorrechten über ein Einmal-Skript mit Zufallsnamen, das danach
  gelöscht wird

## Entwicklung

```powershell
# Tests (Pester 5) und statische Analyse
Install-Module Pester -MinimumVersion 5.5 -Scope CurrentUser
Install-Module PSScriptAnalyzer -Scope CurrentUser
Invoke-Pester -Path tests
Invoke-ScriptAnalyzer -Path _Startseite -Recurse -Settings PSScriptAnalyzerSettings.psd1
```

PowerShell-Dateien müssen als **UTF-8 mit BOM** gespeichert werden, sonst liest
Windows PowerShell 5.1 die Umlaute falsch (siehe `.editorconfig`). Die CI prüft das.

Für Screenshots blendet `?xmas=0` die Weihnachtsdekoration aus, `?xmas=1` zeigt sie außerhalb
des Dezembers.

## English summary

*Spielebibliothek* ("game library") is a local start page for a personal game collection on a
hard drive or USB stick. A small PowerShell 5.1 web server (no installation, localhost only)
scans the collection folders and shows every game with cover art and details. From the browser
you can launch installers, extract `.7z`/`.zip`/`.rar` archives (7-Zip or Windows tar, elevated
if needed), mount ISO images and copy fix files into a game's install folder (originals are
kept as `.orig`). Covers and basic info can be fetched once from the public Steam store API.
The UI is in German. Download the ZIP from Releases, unblock it first (right-click →
*Properties* → *Unblock*), then copy `_Startseite` and `Spielebibliothek starten.bat` into the root
of your collection and double-click the batch file. See `config.example.json` and
`metadata.example.json` for options.

## Entstehung

Entwickelt von LierschIT mit Unterstützung von Claude (Anthropic) als KI-Assistent.

*Developed by LierschIT with assistance from Claude (Anthropic) as an AI assistant.*

## Lizenz

[MIT](LICENSE)
