#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# Tests für lib.ps1 (Pester 5). Aufruf im Repo-Hauptordner:  Invoke-Pester -Path tests

BeforeAll {
    # Sammlung im Test-Laufwerk statt dem Ordner über der App
    $script:LibraryRootOverride = Join-Path $TestDrive 'sammlung'
    New-Item -ItemType Directory -Force $script:LibraryRootOverride | Out-Null
    . (Join-Path $PSScriptRoot '..\_Startseite\lib.ps1')
    # Standardmuster erzwingen, unabhängig von einer lokalen config.json
    $script:FixDirPattern = '(?i)^(fix(ed)?|patch-?files)$'
    $script:FixFilePattern = '(?i)^fix(ed)?([ _.-]|$)'
    $script:ToolDirs = [ordered]@{}

    function New-TestFile([string]$path, [string]$content = 'x') {
        New-Item -ItemType Directory -Force (Split-Path $path -Parent) | Out-Null
        [IO.File]::WriteAllText($path, $content)
    }
}

Describe 'Get-Slug' {
    It 'macht aus <name> die ID <id>' -TestCases @(
        @{ name = 'Die Gilde 2'; id = 'die-gilde-2' }
        @{ name = 'Brütal Legend'; id = 'bruetal-legend' }
        @{ name = "Sid Meier$([char]0x2019)s Civilization IV"; id = 'sid-meiers-civilization-iv' }
    ) {
        Get-Slug $name | Should -Be $id
    }
}

Describe 'Split-NameVersion' {
    It 'behält "4.0" im Namen, wenn danach noch eine Version folgt' {
        $r = Split-NameVersion 'industry_giant_4.0_1.0.1'
        $r.name | Should -Be 'industry giant 4.0'
        $r.version | Should -Be '1.0.1'
    }
    It 'erkennt Build-Nummern' {
        $r = Split-NameVersion 'transport_fever_3_40425.0'
        $r.name | Should -Be 'transport fever 3'
        $r.version | Should -Be '40425.0'
    }
}

Describe 'Format-Version' {
    It 'formatiert <in> als <out>' -TestCases @(
        @{ in = '5'; out = 'Rev. 5' }
        @{ in = '35924.0'; out = 'Build 35924' }
        @{ in = '1.0 hotfix3'; out = '1.0 Hotfix3' }
    ) {
        Format-Version $in | Should -Be $out
    }
}

Describe 'Get-FileInfoFromName' {
    It 'liest GOG-Installer mit Untertitel, Version und 64-Bit' {
        $i = Get-FileInfoFromName 'setup_metro_exodus_-_sams_story_1.0.8.39_(64bit)_(62346).exe'
        $i.label | Should -Be 'Sams Story'
        $i.version | Should -Be '1.0.8.39'
        $i.gog | Should -BeTrue
        $i.bit64 | Should -BeTrue
    }
    It 'liest die Schreibweise "Name V.Version"' {
        $i = Get-FileInfoFromName 'Spiel B V.2.0.7z'
        $i.label | Should -Be 'Spiel B'
        $i.version | Should -Be '2.0'
    }
    It 'beschriftet GOG-Patches' {
        $i = Get-FileInfoFromName 'patch_the_guild2_pirates_2.0.1.5.exe'
        $i.patch | Should -BeTrue
        $i.label | Should -Be 'Patch auf 2.0.1.5'
    }
    It 'erkennt Episoden auch mit Tippfehler im Dateinamen' {
        (Get-FileInfoFromName 'TalesOfMonkeyIsland_Epiosde2_setup.exe').episode | Should -Be 2
    }
}

Describe 'Resolve-StaticPath' {
    BeforeAll {
        $web = Join-Path $TestDrive 'web'; $cov = Join-Path $TestDrive 'covers'
        New-TestFile (Join-Path $web 'index.html')
        New-TestFile (Join-Path $cov 'spiel.jpg')
        New-TestFile (Join-Path $TestDrive 'geheim.txt')
    }
    It 'liefert erlaubte Dateien' {
        Resolve-StaticPath $web $cov '/' | Should -Be (Join-Path $web 'index.html')
        Resolve-StaticPath $web $cov '/covers/spiel.jpg' | Should -Be (Join-Path $cov 'spiel.jpg')
    }
    It 'weist <url> ab' -TestCases @(
        @{ url = '/..%2fgeheim.txt' }
        @{ url = '/covers/..%5c..%5cgeheim.txt' }
        @{ url = '/%2e%2e/geheim.txt' }
        @{ url = '/C:%5cWindows%5cwin.ini' }
        @{ url = '/index.html::$DATA' }
        @{ url = '/INDEX~1.HTM' }
        @{ url = '/gibtsnicht.html' }
    ) {
        Resolve-StaticPath $web $cov $url | Should -BeNullOrEmpty
    }
}

Describe 'Get-FixPlan' {
    BeforeAll {
        $src = Join-Path $TestDrive 'fix-src'
        New-TestFile (Join-Path $src 'Bin\game.exe') 'NEU'
        New-TestFile (Join-Path $src 'Bin\info.txt') 'Hinweis'
    }
    It 'findet die Exe des Spiels in Unterordnern und plant relativ dazu' {
        $target = Join-Path $TestDrive 'installiert'
        New-TestFile (Join-Path $target 'Spiel\Bin\game.exe') 'ALT'
        $plan = Get-FixPlan $src $target
        $plan.found | Should -BeTrue
        $plan.base | Should -Be (Join-Path $target 'Spiel')
        @($plan.pairs).Count | Should -Be 1      # Textdateien werden nicht kopiert
        $plan.pairs[0].dst | Should -Be (Join-Path $target 'Spiel\Bin\game.exe')
    }
    It 'meldet, wenn die Exe im Ziel fehlt' {
        $target = Join-Path $TestDrive 'leer'
        New-Item -ItemType Directory -Force $target | Out-Null
        (Get-FixPlan $src $target).found | Should -BeFalse
    }
    It 'verlässt nie den gewählten Ordner, wenn die Ordnerstruktur nicht passt' {
        $target = Join-Path $TestDrive 'flach\Spiel'
        New-TestFile (Join-Path $target 'game.exe') 'ALT'     # Exe liegt direkt im Ziel, Fix erwartet Bin\game.exe
        $plan = Get-FixPlan $src $target
        $plan.found | Should -BeFalse
        $plan.base | Should -Be $target
    }
    It 'überspringt Hüll-Ordner' {
        $wrap = Join-Path $TestDrive 'huelle'
        New-TestFile (Join-Path $wrap 'Release\Inhalt\game.exe')
        New-TestFile (Join-Path $wrap 'liesmich.nfo')
        Get-FixRoot $wrap | Should -Be (Join-Path $wrap 'Release\Inhalt')
    }
}

Describe 'Get-Library' {
    BeforeAll {
        $root = $script:RootDir
        New-TestFile (Join-Path $root 'Spiele\Spiel A\setup_spiel_a_1.0_(12345).exe')
        New-TestFile (Join-Path $root 'Spiele\Spiel A\DLC\setup_spiel_a_bonus_1.0_(12346).exe')
        New-TestFile (Join-Path $root 'Spiele\Spiel A\Fix\game.exe')
        New-TestFile (Join-Path $root 'Spiele\Spiel A\Handbuch.pdf')
        New-TestFile (Join-Path $root 'Spiele\Spiel A\Installation.txt') 'Erst Setup starten.'
        New-TestFile (Join-Path $root 'Spiele\Spiel B V.2.0.7z')
        New-TestFile (Join-Path $root 'Klone\_Startseite\server.ps1')   # weitere Kopie der App: keine Kategorie
        New-TestFile (Join-Path $root 'Klone\_Startseite\lib.ps1')
        $script:games = @(Get-Library | ForEach-Object { $_ })
    }
    It 'findet genau die beiden Spiele' {
        $script:games.Count | Should -Be 2
        ($script:games | ForEach-Object { $_.id }) | Should -Be @('spiel-a', 'spiel-b')
    }
    It 'erkennt Hauptinstaller, Extras, Fix-Ordner, Dokument und Hinweis' {
        $a = $script:games[0]
        $a.main.name | Should -Be 'setup_spiel_a_1.0_(12345).exe'
        $a.badges | Should -Contain 'GOG'
        ($a.extras | ForEach-Object { $_.group }) | Should -Be @('DLC', 'Fix-Dateien')
        ($a.extras | Where-Object { $_.group -eq 'Fix-Dateien' }).items[0].kind | Should -Be 'fix'
        ($a.additional | Where-Object { $_.kind -eq 'doc' }).name | Should -Be 'Handbuch.pdf'
        $a.notes[0].text | Should -Be 'Erst Setup starten.'
    }
    It 'liest Version aus einem Archivnamen' {
        $b = $script:games[1]
        $b.main.kind | Should -Be 'archive'
        $b.version | Should -Be '2.0'
    }
    It 'macht jede Datei über ihre ID auffindbar' {
        foreach ($k in @($script:FileMap.Keys)) { Test-Path -LiteralPath $script:FileMap[$k] | Should -BeTrue }
    }
}
