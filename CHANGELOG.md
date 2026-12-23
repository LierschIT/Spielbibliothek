# Changelog

## 1.0.0

Erste öffentliche Version. Entwickelt mit Unterstützung von Claude (Anthropic) als KI-Assistent.

- Lokale Startseite für eine Spielesammlung auf Festplatte oder USB-Laufwerk (PowerShell 5.1, ohne Installation)
- Erkennt Installer (.exe/.msi), Archive (.7z/.zip/.rar), ISO- und cue/bin-Abbilder, Extras (DLCs, Patches, Mods, Redist), PDF-Handbücher und Hinweistexte
- Entpacken mit 7-Zip (installiert oder portabel) bzw. Windows-tar, auf Wunsch mit Administratorrechten
- ISO einbinden und auswerfen
- Fix-Dateien per Dialog in den Installationsordner kopieren, Originale werden als `.orig` gesichert
- Cover und Basisinfos einmalig von Steam laden (`fetch-covers.ps1`)
- Einstellungen über `config.json`, Spielinfos über `metadata.json`
- Sicherheit: nur localhost, Token, Origin-/Host-Prüfung, Content-Security-Policy
