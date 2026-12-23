@echo off
rem Startet die lokale Spielebibliothek (Webserver nur auf diesem PC) und oeffnet den Browser.
rem Das Serverfenster laeuft minimiert; Beenden ueber den Button auf der Seite oder Fenster schliessen.
start "Spielebibliothek (Server)" /min powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0_Startseite\server.ps1"