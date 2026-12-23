# Gemeinsame Funktionen der Spielebibliothek (Scan, Metadaten, Hilfsfunktionen)
# Wird von server.ps1 und fetch-covers.ps1 per Dot-Sourcing geladen.
# Einstellungen: config.json neben diesem Skript (optional, Vorlage: config.example.json).

$script:AppVersion = '1.0.0'
$script:AppDir     = $PSScriptRoot
$script:LaunchExt  = @('.exe', '.msi', '.7z', '.zip', '.rar', '.iso', '.cue')
$script:NoteExt    = @('.txt', '.nfo')
$script:DocExt     = @('.pdf')
$script:FileMap    = @{}

function Get-Slug([string]$s) {
    $s = $s.ToLowerInvariant()
    $s = $s.Replace('ä', 'ae').Replace('ö', 'oe').Replace('ü', 'ue').Replace('ß', 'ss')
    $s = $s -replace "['’`]", ''
    $s = $s -replace '[^a-z0-9]+', '-'
    return $s.Trim('-')
}

function Get-FileId([string]$path) {
    $md5 = [System.Security.Cryptography.MD5]::Create()
    $bytes = $md5.ComputeHash([Text.Encoding]::UTF8.GetBytes($path.ToLowerInvariant()))
    return ([BitConverter]::ToString($bytes) -replace '-', '').Substring(0, 16).ToLowerInvariant()
}

function Read-TextAuto([string]$path) {
    $bytes = [IO.File]::ReadAllBytes($path)
    if ($bytes.Length -gt 200000) {
        # Nicht mitten in einem UTF-8-Zeichen abschneiden (sonst würde der ganze Text als ANSI gelesen)
        $n = 200000
        while ($n -gt 0 -and ($bytes[$n] -band 0xC0) -eq 0x80) { $n-- }
        $bytes = [byte[]]$bytes[0..($n - 1)]
    }
    if ([IO.Path]::GetExtension($path) -eq '.nfo') {
        # NFO-Dateien sind klassisch im DOS-Zeichensatz (CP437) mit ASCII-Art
        return [Text.Encoding]::GetEncoding(437).GetString($bytes)
    }
    try {
        $utf8 = New-Object System.Text.UTF8Encoding($false, $true)
        $text = $utf8.GetString($bytes)
    } catch {
        $text = [Text.Encoding]::GetEncoding(1252).GetString($bytes)
    }
    return $text.TrimStart([char]0xFEFF)
}

function Read-JsonFile([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $raw = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    return $raw | ConvertFrom-Json
}

function Get-Prop($obj, [string]$name) {
    if ($null -eq $obj) { return $null }
    $p = $obj.PSObject.Properties[$name]
    if ($p) { return $p.Value }
    return $null
}

# ---------------------------------------------------------------- Konfiguration (config.json, alles optional)
function Get-AppConfig {
    $path = Join-Path $script:AppDir 'config.json'
    try { return Read-JsonFile $path }
    catch { Write-Warning "config.json ist kein gültiges JSON und wird ignoriert: $($_.Exception.Message)"; return $null }
}

# Regex aus config.json; ungültige Ausdrücke würden sonst jeden Scan abbrechen -> Warnung und Standardwert
function Get-RegexSetting($cfg, [string]$name, [string]$default) {
    $v = [string](Get-Prop $cfg $name)
    if (-not $v) { return $default }
    try { [void][regex]::new($v); return $v }
    catch { Write-Warning "config.json: '$name' ist kein gültiger regulärer Ausdruck, Standard wird verwendet."; return $default }
}

function Initialize-AppConfig {
    $cfg = Get-AppConfig
    $script:Config = $cfg

    # Hauptverzeichnis der Sammlung: Parameter -LibraryRoot > config.json "libraryRoot" > Ordner über der App
    $root = $null
    if ($script:LibraryRootOverride) { $root = $script:LibraryRootOverride }
    elseif (Get-Prop $cfg 'libraryRoot') { $root = [string](Get-Prop $cfg 'libraryRoot') }
    if ($root) {
        if (-not [IO.Path]::IsPathRooted($root)) { $root = Join-Path $script:AppDir $root }
        $root = [IO.Path]::GetFullPath($root)
    } else {
        $root = Split-Path $script:AppDir -Parent
    }
    $script:RootDir = $root

    # Nicht $script:Port nennen: das wäre derselbe Script-Scope wie der -Port-Parameter von server.ps1
    $cfgPort = (Get-Prop $cfg 'port') -as [int]
    $script:DefaultPort = if ($cfgPort -ge 1 -and $cfgPort -le 65535) { $cfgPort } else { 8765 }

    $base = Get-Prop $cfg 'defaultExtractBase'
    $script:DefaultExtractBase = if ($base) { [string]$base } else { 'C:\Games' }

    # Werkzeug-Ordner im Hauptverzeichnis (keine Spiele-Kategorie): Ordnername = Setup-Datei darin, erscheint oben als Werkzeug-Button
    $script:ToolDirs = [ordered]@{}
    $td = Get-Prop $cfg 'toolDirs'
    if ($td) { foreach ($p in $td.PSObject.Properties) { $script:ToolDirs[$p.Name] = [string]$p.Value } }

    # Fix-Ordner bzw. -Archive (z. B. "Fix", "Fixed"): werden nicht gestartet, sondern in den Installationsordner des Spiels kopiert
    $script:FixDirPattern = Get-RegexSetting $cfg 'fixDirPattern' '(?i)^(fix(ed)?|patch-?files)$'
    $script:FixFilePattern = Get-RegexSetting $cfg 'fixFilePattern' '(?i)^fix(ed)?([ _.-]|$)'

    # Nie als Kategorie behandeln: die App selbst, System- und Git-Ordner
    $script:SkipDirs = @((Split-Path $script:AppDir -Leaf), 'System Volume Information', '$RECYCLE.BIN', '.git', '.github')
    # Läuft die App direkt aus einem Git-Klon, gehören auch dessen Ordner nicht zur Sammlung
    if (Test-Path -LiteralPath (Join-Path $script:RootDir '.git')) { $script:SkipDirs += 'docs', 'tests' }
}
Initialize-AppConfig

$script:TextInfo = (Get-Culture).TextInfo
function ConvertTo-TitleCase([string]$s) {
    $s = $script:TextInfo.ToTitleCase($s)
    $s = $s -replace '\bDlc\b', 'DLC'
    $s = [regex]::Replace($s, '(?<=\S )(Of|The|And|For|In|On|A|An|To)\b', { param($m) $m.Value.ToLowerInvariant() })
    return $s
}

# Entfernt den Spielnamen vorne aus einer DLC-Beschriftung ("Prey Mooncrash" -> "Mooncrash")
function Remove-GamePrefix([string]$label, [string]$gameName) {
    if (-not $gameName) { return $label }
    $a = ($label -replace '[^A-Za-z0-9]', '').ToLowerInvariant()
    $g = ($gameName -replace '[^A-Za-z0-9]', '').ToLowerInvariant()
    if ($g.Length -lt 3 -or -not $a.StartsWith($g) -or $a.Length -le $g.Length) { return $label }
    # Zeichen im Original abzählen, bis $g.Length alphanumerische Zeichen verbraucht sind
    $count = 0; $i = 0
    while ($i -lt $label.Length -and $count -lt $g.Length) { if ($label[$i] -match '[A-Za-z0-9]') { $count++ }; $i++ }
    $rest = $label.Substring($i).Trim(' ', '.', '-', ':')
    if ($rest) { return $rest } else { return $label }
}

# Zerlegt GOG-Dateinamen wie setup_metro_exodus_-_sams_story_1.0.8.39_(64bit)_(62346).exe
function Split-NameVersion([string]$rest) {
    # Zerlegt "transport_fever_3_40425.0" in Name- und Versions-Teil (GOG-Schreibweise mit Unterstrichen)
    $tokens = $rest -split '_' | Where-Object { $_ -ne '' -and $_ -ne 'gog' }
    $nameTokens = New-Object System.Collections.Generic.List[string]
    $verTokens = New-Object System.Collections.Generic.List[string]
    $inVersion = $false
    $tokens = @($tokens)
    for ($i = 0; $i -lt $tokens.Count; $i++) {
        $t = $tokens[$i]
        # "industry_giant_4.0_1.0.1": "4.0" gehört zum Namen, wenn direkt danach noch eine Versionsnummer folgt
        $partOfName = $t -match '^\d+\.0$' -and $i + 1 -lt $tokens.Count -and $tokens[$i + 1] -match '^\d+\.\d'
        if (-not $inVersion -and -not $partOfName -and ($t -match '^\d+\.\d' -or $t -match '^\d{6,}' -or $t -match '^gog-\d')) { $inVersion = $true }
        if ($inVersion) { $verTokens.Add(($t -replace '^gog-', '')) } else { $nameTokens.Add($t) }
    }
    return @{ name = ($nameTokens -join ' ').Trim(); version = ($verTokens -join ' ').Trim() }
}

# Macht Versionsangaben lesbarer: "1.0 hotfix3" -> "1.0 Hotfix3", "35924.0" -> "Build 35924", "5" -> "Rev. 5"
function Format-Version([string]$v) {
    if (-not $v) { return $v }
    $v = $v.Trim().TrimEnd('.').Trim()
    if ($v -match '^\d{1,2}$') { return "Rev. $v" }                       # GOG-Revision (gog-5)
    if ($v -match '^(\d{3,})(\.0)?$') { return "Build $($Matches[1])" }  # reine Build-Nummer
    $v = [regex]::Replace($v, '(?<![\w.])([a-z]{3,}\d*)\b', { param($m) $script:TextInfo.ToTitleCase($m.Value) })
    $v = $v -replace '\bDll\b', 'DLL' -replace '\bJpfix\b', 'JP-Fix' -replace '\bDdrawfix\b', 'DDraw-Fix' -replace '\bLaunchfix\b', 'Launch-Fix'
    return $v
}

function Get-FileInfoFromName([string]$fileName) {
    $base = [IO.Path]::GetFileNameWithoutExtension($fileName)
    $info = [ordered]@{ label = $base; version = $null; german = $false; bit64 = $false; gog = $false; patch = $false; episode = $null }

    if ($base -match '(?i)german') { $info.german = $true }
    if ($base -match '64bit') { $info.bit64 = $true }
    $info.gog = ($base -match '_\(\d{4,}\)$')

    if ($base -like 'patch_*') {
        # GOG-Patch: patch_<spiel>_<von>_(build)_to_<nach>_(build)
        $info.patch = $true
        $rest = ($base.Substring(6) -replace '_?\([^)]*\)', '')
        $parts = $rest -split '_to_', 2
        if ($parts.Count -eq 2) {
            $from = (Split-NameVersion $parts[0]).version
            $to = ($parts[1] -replace '_', ' ').Trim()
            if ($from) { $info.label = "Patch $from → $to"; $info.version = $to }
            else { $info.label = 'Patch → ' + $to }
        } else {
            # patch_the_guild2_pirates_2.0.1.5 -> "Patch auf 2.0.1.5"
            $nv = Split-NameVersion $rest
            if ($nv.version) { $info.label = "Patch auf $($nv.version)"; $info.version = $nv.version }
            else { $info.label = 'Patch: ' + (ConvertTo-TitleCase ($rest -replace '_', ' ')) }
        }
    } elseif ($base -like 'setup_*') {
        $rest = ($base.Substring(6) -replace '_?\([^)]*\)', '')
        $nv = Split-NameVersion $rest
        $label = $nv.name
        if ($label -match ' - (.+)$') { $label = $Matches[1] }
        $info.label = ConvertTo-TitleCase $label
        if ($nv.version) { $info.version = $nv.version }
    } elseif ($base -match '^(.*?) V(?:[.,]|(?=\d))(.+)$') {
        # "Spiel V.1.2_(12345)", "Spiel V1.0_...", "Spiel V,1.0_...", "Spiel V.german_2.0"
        $info.label = $Matches[1].Trim()
        $v = $Matches[2]
        $v = $v -replace '_?\((german|64bit|german_64bit)\)', '' -replace '_\(\d{4,}\)$', '' -replace '^german_', '' -replace '^gog-', ''
        $info.version = ($v -replace '_', ' ').Trim().TrimEnd('.')
    } elseif ($base -match '^[A-Za-z]+[1-9]0([1-9])(?:_|$)') {
        # Telltale-Episoden: WallaceGromit101_..., BackToTheFuture104_full_nodrm
        $info.episode = [int]$Matches[1]
        $info.label = "Episode $($info.episode)"
    } elseif ($base -match '(?i)_Ep(?:isode|iosde|isdoe|s)?_?(\d{1,2})(?:_|$)') {
        # TalesOfMonkeyIsland_Epiosde2_setup (auch mit Tippfehler im Dateinamen)
        $info.episode = [int]$Matches[1]
        $info.label = "Episode $($info.episode)"
    }
    $info.version = Format-Version $info.version
    return $info
}

function Get-FileKind([string]$ext) {
    switch ($ext.ToLowerInvariant()) {
        '.exe' { 'installer' }
        '.msi' { 'msi' }
        '.iso' { 'iso' }
        '.cue' { 'disc' }
        default { 'archive' }
    }
}

function New-FileEntry([IO.FileInfo]$file, [string]$label, [string]$gameName) {
    $id = Get-FileId $file.FullName
    $script:FileMap[$id] = $file.FullName
    $parsed = Get-FileInfoFromName $file.Name
    if (-not $label) {
        $label = Remove-GamePrefix $parsed.label $gameName
        # Rohe Dateinamen lesbar machen ("_fixer" -> "Fixer", "BadDayLA_Patch_En" -> "BadDayLA Patch En"),
        # Redistributables (vcredist_x64, dotNetFx40_Full_setup …) bleiben unverändert, die kennt man so
        if ($label -match '_' -and $label -notmatch '(?i)redist|dotnet|directx|xna|physx') {
            $label = ($label -replace '_+', ' ').Trim(' ', '-')
            if ($label) { $label = $label.Substring(0, 1).ToUpper() + $label.Substring(1) }
        }
        if (-not $label) { $label = [IO.Path]::GetFileNameWithoutExtension($file.Name) }
    }
    return [ordered]@{
        id      = $id
        name    = $file.Name
        label   = $label
        path    = $file.FullName
        kind    = Get-FileKind $file.Extension
        ext     = $file.Extension.ToLowerInvariant()
        size    = $file.Length
        version = $parsed.version
    }
}

function New-FolderEntry([string]$path, [string]$label) {
    $id = Get-FileId ($path + '\')
    $script:FileMap[$id] = $path
    return [ordered]@{ id = $id; name = (Split-Path $path -Leaf); label = $label; path = $path; kind = 'folder'; ext = ''; size = 0; version = $null }
}

# Fix-Eintrag: Quelle ist ein Ordner oder ein Archiv; "files" listet die Dateien, die in den Installationsordner kopiert werden
function New-FixEntry([string]$path, [string]$label) {
    $id = Get-FileId ($path + '|fix')
    $script:FileMap[$id] = $path
    $files = New-Object System.Collections.Generic.List[string]
    $size = 0
    if (Test-Path -LiteralPath $path -PathType Container) {
        foreach ($f in (Get-ChildItem -LiteralPath $path -Recurse -File -Force | Where-Object { $script:NoteExt -notcontains $_.Extension.ToLowerInvariant() } | Sort-Object FullName)) {
            $files.Add($f.FullName.Substring($path.Length + 1)); $size += $f.Length
        }
    } else {
        $size = (Get-Item -LiteralPath $path).Length
    }
    $item = Get-Item -LiteralPath $path
    return [ordered]@{ id = $id; name = $item.Name; label = $label; path = $path; kind = 'fix'; ext = $(if ($item.PSIsContainer) { '' } else { $item.Extension.ToLowerInvariant() }); size = $size; version = $null; files = $files }
}

function Test-FixArchive([IO.FileInfo]$f) {
    return $f.BaseName -match $script:FixFilePattern -and $f.Extension.ToLowerInvariant() -in '.7z', '.zip', '.rar'
}

# Überspringt Hüll-Ordner (z. B. "Release\Game\Binaries\Win32"), die nur einen Unterordner und Infodateien enthalten
function Get-FixRoot([string]$dir) {
    while ($true) {
        $files = @(Get-ChildItem -LiteralPath $dir -File -Force | Where-Object { $script:NoteExt -notcontains $_.Extension.ToLowerInvariant() })
        $dirs = @(Get-ChildItem -LiteralPath $dir -Directory -Force)
        if ($files.Count -eq 0 -and $dirs.Count -eq 1) { $dir = $dirs[0].FullName } else { return $dir }
    }
}

# Plant das Kopieren: sucht die größte Exe der Fix-Dateien gleichen Namens im Zielordner (auch in Unterordnern wie Binaries\Win32)
function Get-FixPlan([string]$srcRoot, [string]$target) {
    $files = @(Get-ChildItem -LiteralPath $srcRoot -Recurse -File -Force | Where-Object { $script:NoteExt -notcontains $_.Extension.ToLowerInvariant() })
    if ($files.Count -eq 0) { throw 'Die Fix-Dateien sind leer.' }
    $anchor = $files | Where-Object { $_.Extension -ieq '.exe' } | Sort-Object Length -Descending | Select-Object -First 1
    if (-not $anchor) { $anchor = $files | Sort-Object Length -Descending | Select-Object -First 1 }
    $rel = $anchor.FullName.Substring($srcRoot.Length + 1)
    $relDir = Split-Path $rel -Parent
    $depth = if ($relDir) { $relDir.Split('\').Count } else { 0 }

    $base = $target; $found = $false
    if (Test-Path -LiteralPath (Join-Path $target $rel) -PathType Leaf) {
        $found = $true
    } else {
        # Nur Treffer, deren Ordnerstruktur zur Fix-Quelle passt (z. B. ...\Binaries\Win32\game.exe) –
        # sonst würde das Hochgehen um $depth Ebenen aus dem gewählten Ordner herausführen
        $hits = Get-ChildItem -LiteralPath $target -Recurse -Depth 6 -File -Force -Filter $anchor.Name -ErrorAction SilentlyContinue |
            Sort-Object { $_.FullName.Split('\').Count }
        foreach ($hit in $hits) {
            if ($relDir -and -not $hit.DirectoryName.EndsWith('\' + $relDir, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $b = $hit.DirectoryName
            for ($i = 0; $i -lt $depth; $i++) { $b = Split-Path $b -Parent }
            if (-not ($b + '\').StartsWith($target.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { continue }
            $base = $b; $found = $true; break
        }
    }
    $pairs = @(foreach ($f in $files) { [ordered]@{ src = $f.FullName; dst = (Join-Path $base $f.FullName.Substring($srcRoot.Length + 1)) } })
    return @{ base = $base; found = $found; anchor = $anchor.Name; anchorDst = (Join-Path $base $rel); pairs = $pairs }
}

# Prüft einen URL-Pfad für statische Dateien und liefert den vollen Dateipfad (oder $null).
# Erlaubt nur einfache Namen (index.html, covers\spiel-id.jpg …): kein "..", kein ":" (Laufwerk/Datenstrom), kein "~" (Kurznamen).
function Resolve-StaticPath([string]$webDir, [string]$coverDir, [string]$urlPath) {
    if ($urlPath -eq '/' -or $urlPath -eq '') { $urlPath = '/index.html' }
    $rel = [Uri]::UnescapeDataString($urlPath).TrimStart('/').Replace('/', '\')
    if ($rel -notmatch '^[A-Za-z0-9_\-. \\]+$' -or $rel.Contains('..') -or $rel.StartsWith('\')) { return $null }
    if ($rel.StartsWith('covers\')) { $base = $coverDir; $rel = $rel.Substring(7) } else { $base = $webDir }
    $full = [IO.Path]::GetFullPath((Join-Path $base $rel))
    if (-not $full.StartsWith($base.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { return $null }
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { return $null }
    return $full
}

function Get-ExtraGroupLabel([string]$folderName) {
    switch -Regex ($folderName) {
        '^DLCs?$'      { return 'DLC' }
        '^Patch(es)?$' { return 'Patches & Mods' }
        '(?i)^(DE|German|Deutsch)[ _-]?Patch$' { return 'Deutsch-Patch' }
        '^_?Redist$'   { return 'Laufzeitbibliotheken (Redist)' }
        { $_ -match $script:FixDirPattern } { return 'Fix-Dateien' }
        default        { return $folderName.TrimStart('_') }
    }
}

function Test-Launchable([IO.FileInfo]$f) { return $script:LaunchExt -contains $f.Extension.ToLowerInvariant() }
function Test-Document([IO.FileInfo]$f) { return $script:DocExt -contains $f.Extension.ToLowerInvariant() }

# Dokument (Handbuch, Komplettlösung, Referenzkarte): wird mit dem Standardprogramm geöffnet
function New-DocEntry([IO.FileInfo]$file, [string]$label, [string]$gameName) {
    $e = New-FileEntry $file $label $gameName
    $e.kind = 'doc'
    if (-not $label) {
        $l = Remove-GamePrefix ([IO.Path]::GetFileNameWithoutExtension($file.Name) -replace '_', ' ') $gameName
        $e.label = $l.Trim(' ', '-', '–')
    }
    $e.version = $null
    return $e
}

function Get-Metadata {
    $m = Read-JsonFile (Join-Path $script:AppDir 'metadata.json')
    $games = Get-Prop $m 'games'
    return $games
}

function Get-SteamInfo {
    return Read-JsonFile (Join-Path $script:AppDir 'steam-info.json')
}

# Ordner, die keine Spiele-Kategorie sind: ein Git-Repo oder eine (weitere) Kopie dieser App mit server.ps1 und lib.ps1
function Test-AppCopyDir([string]$dir) {
    if (Test-Path -LiteralPath (Join-Path $dir '.git')) { return $true }
    foreach ($sub in @(Get-ChildItem -LiteralPath $dir -Directory -Force -ErrorAction SilentlyContinue)) {
        if ((Test-Path -LiteralPath (Join-Path $sub.FullName 'server.ps1')) -and (Test-Path -LiteralPath (Join-Path $sub.FullName 'lib.ps1'))) { return $true }
    }
    return $false
}

# Liefert die Spiel-Liste als Array von geordneten Hashtables.
function Get-Library {
    $script:FileMap = @{}
    $meta = Get-Metadata
    $steam = Get-SteamInfo
    $games = New-Object System.Collections.Generic.List[object]

    $categories = Get-ChildItem -LiteralPath $script:RootDir -Directory -Force |
        Where-Object { $script:SkipDirs -notcontains $_.Name -and -not $script:ToolDirs.Contains($_.Name) -and -not ($_.Attributes -band [IO.FileAttributes]::Hidden) -and -not (Test-AppCopyDir $_.FullName) } |
        Sort-Object Name

    foreach ($cat in $categories) {
        foreach ($item in (Get-ChildItem -LiteralPath $cat.FullName -Force | Sort-Object Name)) {
            $game = $null
            if ($item.PSIsContainer) {
                $game = Get-FolderGame $item $meta
            } elseif (Test-Launchable $item) {
                $game = Get-FileGame $item $meta
            }
            if ($null -eq $game) { continue }
            $game.category = $cat.Name
            Merge-GameInfo $game $meta $steam
            $games.Add($game)
        }
    }
    return ,$games
}

function Get-FileGame([IO.FileInfo]$file, $meta) {
    $parsed = Get-FileInfoFromName $file.Name
    $name = $parsed.label
    $main = New-FileEntry $file $name
    $badges = New-Object System.Collections.Generic.List[string]
    if ($parsed.gog) { $badges.Add('GOG') }
    if ($parsed.german) { $badges.Add('Deutsch') }
    if ($parsed.bit64) { $badges.Add('64-Bit') }
    return [ordered]@{
        id         = Get-Slug $name
        name       = $name
        path       = $file.FullName
        isFolder   = $false
        size       = $file.Length
        version    = $parsed.version
        badges     = $badges
        main       = $main
        additional = New-Object System.Collections.Generic.List[object]
        extras     = New-Object System.Collections.Generic.List[object]
        notes      = New-Object System.Collections.Generic.List[object]
    }
}

function Get-FolderGame([IO.DirectoryInfo]$dir, $meta) {
    $id = Get-Slug $dir.Name
    $gm = Get-Prop $meta $id
    $allFiles = @(Get-ChildItem -LiteralPath $dir.FullName -Recurse -File -Force)
    $size = ($allFiles | Measure-Object -Property Length -Sum).Sum
    if ($null -eq $size) { $size = 0 }

    $rootFiles = @(Get-ChildItem -LiteralPath $dir.FullName -File -Force)
    $candidates = @($rootFiles | Where-Object { (Test-Launchable $_) -and -not (Test-FixArchive $_) })
    $fixFiles = @($rootFiles | Where-Object { Test-FixArchive $_ } | Sort-Object Name)
    if ($candidates.Count -eq 0 -and $allFiles.Count -eq 0) { return $null }

    # Haupt-Datei bestimmen: Override aus metadata.json > GOG setup_*.exe > Disc-Image (CD 1 zuerst)
    # > erste Episode > Datei mit "setup" im Namen > größte Datei
    $byName = @($candidates | Sort-Object Name)
    $primary = $null
    $override = Get-Prop $gm 'primary'
    if ($override) { $primary = $candidates | Where-Object { $_.Name -like "*$override*" } | Select-Object -First 1 }
    if (-not $primary) { $primary = $candidates | Where-Object { $_.Name -like 'setup_*.exe' } | Sort-Object Length -Descending | Select-Object -First 1 }
    if (-not $primary) { $primary = $byName | Where-Object { $_.Extension -in '.iso', '.cue' } | Select-Object -First 1 }
    if (-not $primary) { $primary = $byName | Where-Object { (Get-FileInfoFromName $_.Name).episode } | Select-Object -First 1 }
    if (-not $primary) { $primary = $candidates | Where-Object { $_.Extension -eq '.exe' -and $_.Name -match '(?i)setup' } | Sort-Object Length -Descending | Select-Object -First 1 }
    if (-not $primary) { $primary = $candidates | Sort-Object Length -Descending | Select-Object -First 1 }

    $labels = Get-Prop $gm 'labels'
    $main = $null
    $parsed = $null
    if ($primary) {
        $main = New-FileEntry $primary $dir.Name
        $parsed = Get-FileInfoFromName $primary.Name
    }

    $discCount = @($candidates | Where-Object { $_.Extension -in '.iso', '.cue' }).Count
    $additional = New-Object System.Collections.Generic.List[object]
    foreach ($c in ($byName | Where-Object { -not $primary -or $_.FullName -ne $primary.FullName })) {
        $label = Get-Prop $labels $c.Name
        if (-not $label -and $discCount -gt 1 -and $c.Extension -in '.iso', '.cue' -and $c.BaseName -match '(\d+)$') { $label = "CD $($Matches[1])" }
        $additional.Add((New-FileEntry $c $label $dir.Name))
    }
    foreach ($c in $fixFiles) {
        $label = Get-Prop $labels $c.Name
        $additional.Add((New-FixEntry $c.FullName $(if ($label) { $label } else { 'Fix-Dateien (' + $c.Extension.TrimStart('.') + ')' })))
    }
    foreach ($c in ($rootFiles | Where-Object { Test-Document $_ } | Sort-Object Name)) {
        $additional.Add((New-DocEntry $c (Get-Prop $labels $c.Name) $dir.Name))
    }
    # Gleiche Beschriftungen (z. B. mehrere Versionen desselben Spiels) um Version bzw. Dateinamen ergänzen
    $seen = @{}
    foreach ($a in $additional) { $k = $a.label.ToLowerInvariant(); $seen[$k] = 1 + [int]$seen[$k] }
    foreach ($a in $additional) {
        if ($seen[$a.label.ToLowerInvariant()] -gt 1) {
            $a.label = if ($a.version) { "$($a.label) ($($a.version))" } else { "$($a.label) ($([IO.Path]::GetFileNameWithoutExtension($a.name)))" }
        }
    }

    $notes = New-Object System.Collections.Generic.List[object]
    $extras = New-Object System.Collections.Generic.List[object]
    foreach ($sub in (Get-ChildItem -LiteralPath $dir.FullName -Directory -Force | Sort-Object Name)) {
        $items = New-Object System.Collections.Generic.List[object]
        $subFiles = @(Get-ChildItem -LiteralPath $sub.FullName -Recurse -File -Force)
        $launch = @($subFiles | Where-Object { Test-Launchable $_ } | Sort-Object FullName)
        $isFix = $sub.Name -match $script:FixDirPattern
        if ($isFix) {
            # Fix-Ordner: Inhalt wird als Ganzes in den Installationsordner kopiert, nicht gestartet
            $items.Add((New-FixEntry $sub.FullName 'Fix-Dateien'))
            $launch = @()
        }
        foreach ($f in $launch) {
            $items.Add((New-FileEntry $f (Get-Prop $labels $f.Name) $dir.Name))
        }
        # Handbücher / Komplettlösungen (PDF) im Unterordner
        if (-not $isFix) {
            foreach ($f in ($subFiles | Where-Object { Test-Document $_ } | Sort-Object FullName)) { $items.Add((New-DocEntry $f (Get-Prop $labels $f.Name) $dir.Name)) }
        }
        if ($isFix) {
            # Fix-Ordner: bereits als ein Eintrag erfasst
        } elseif ($launch.Count -eq 0) {
            # Reiner Datei-Ordner (z. B. Patch zum Kopieren): ein einziger "Ordner öffnen"-Eintrag
            $items.Add((New-FolderEntry $sub.FullName ("Ordner: " + $sub.Name)))
        } else {
            # Zusätzliche Unterordner ohne startbare Dateien einzeln anbieten
            foreach ($pd in @(Get-ChildItem -LiteralPath $sub.FullName -Directory -Force)) {
                $pdLaunch = @(Get-ChildItem -LiteralPath $pd.FullName -Recurse -File -Force | Where-Object { Test-Launchable $_ })
                if ($pdLaunch.Count -eq 0) { $items.Add((New-FolderEntry $pd.FullName ("Ordner: " + $pd.Name))) }
            }
        }
        # Text-/NFO-Dateien direkt im Unterordner als (eingeklappte) Hinweise
        foreach ($t in (Get-ChildItem -LiteralPath $sub.FullName -File -Force | Where-Object { $script:NoteExt -contains $_.Extension.ToLowerInvariant() })) {
            $notes.Add([ordered]@{ name = "$($sub.Name)\$($t.Name)"; text = (Read-TextAuto $t.FullName).TrimEnd(); collapsed = $true })
        }
        $subSize = ($subFiles | Measure-Object -Property Length -Sum).Sum
        $extras.Add([ordered]@{
            group  = Get-ExtraGroupLabel $sub.Name
            folder = $sub.Name
            path   = $sub.FullName
            size   = if ($subSize) { $subSize } else { 0 }
            items  = $items
        })
    }

    $rootNotes = New-Object System.Collections.Generic.List[object]
    foreach ($t in ($rootFiles | Where-Object { $script:NoteExt -contains $_.Extension.ToLowerInvariant() })) {
        $rootNotes.Add([ordered]@{ name = $t.Name; text = (Read-TextAuto $t.FullName).Trim(); collapsed = $false })
    }
    foreach ($n in $notes) { $rootNotes.Add($n) }
    $notes = $rootNotes

    $badges = New-Object System.Collections.Generic.List[string]
    if ($parsed -and $parsed.gog) { $badges.Add('GOG') }
    if ($parsed -and $parsed.german) { $badges.Add('Deutsch') }
    if ($parsed -and $parsed.bit64) { $badges.Add('64-Bit') }

    return [ordered]@{
        id         = $id
        name       = $dir.Name
        path       = $dir.FullName
        isFolder   = $true
        size       = $size
        version    = if ($parsed) { $parsed.version } else { $null }
        badges     = $badges
        main       = $main
        additional = $additional
        extras     = $extras
        notes      = $notes
    }
}

function Merge-GameInfo($game, $meta, $steam) {
    $gm = Get-Prop $meta $game.id
    $si = Get-Prop $steam $game.id
    $game.title       = Get-Prop $gm 'title'
    if (-not $game.title) { $game.title = $game.name }
    foreach ($f in 'year', 'developer', 'genre', 'description') {
        $v = Get-Prop $gm $f
        if (-not $v) { $v = Get-Prop $si $f }
        $game[$f] = $v
    }
    $game.tip = Get-Prop $gm 'tip'
    $ov = Get-Prop $gm 'version'   # feste Versionsangabe statt der aus dem Dateinamen gelesenen
    if ($ov) { $game.version = $ov }
    $game.runAsAdmin = [bool](Get-Prop $gm 'runAsAdmin')
    $game.steamAppId = Get-Prop $gm 'steamAppId'
    if (-not $game.steamAppId) { $game.steamAppId = Get-Prop $si 'appId' }
    # Gibt es mehrere Cover (z. B. Steam-.jpg und eigenes .png), gewinnt die zuletzt geänderte Datei
    $cover = $null; $newest = [datetime]::MinValue
    foreach ($ext in '.jpg', '.png', '.webp') {
        $f = Join-Path $script:AppDir "covers\$($game.id)$ext"
        if (Test-Path -LiteralPath $f) {
            $t = (Get-Item -LiteralPath $f).LastWriteTime
            if ($t -gt $newest) { $newest = $t; $cover = "/covers/$($game.id)$ext" }
        }
    }
    $game.cover = $cover
}

# Laufwerksbuchstabe einer eingebundenen ISO (oder $null). Langsam (~1-3 s), daher nur bei Bedarf.
function Get-IsoDrive([string]$isoPath) {
    try {
        $img = Get-DiskImage -ImagePath $isoPath -ErrorAction Stop
        if (-not $img.Attached) { return $null }
        $vol = $img | Get-Volume -ErrorAction SilentlyContinue
        if ($vol -and $vol.DriveLetter) { return "$($vol.DriveLetter):" }
        return '?'
    } catch { return $null }
}

function Get-RootInfo {
    $tools = New-Object System.Collections.Generic.List[object]
    foreach ($f in (Get-ChildItem -LiteralPath $script:RootDir -File -Force | Where-Object { Test-Launchable $_ } | Sort-Object Name)) {
        $tools.Add((New-FileEntry $f ([IO.Path]::GetFileNameWithoutExtension($f.Name))))
    }
    foreach ($dirName in $script:ToolDirs.Keys) {
        $setup = Join-Path (Join-Path $script:RootDir $dirName) $script:ToolDirs[$dirName]
        if (Test-Path -LiteralPath $setup -PathType Leaf) { $tools.Add((New-FileEntry (Get-Item -LiteralPath $setup) $dirName)) }
    }
    $readme = $null
    $rp = Join-Path $script:RootDir 'README.txt'
    if (Test-Path -LiteralPath $rp) { $readme = (Read-TextAuto $rp).Trim() }
    return [ordered]@{ tools = $tools; readme = $readme }
}
