<#
  Spielebibliothek – lokaler Webserver (nur localhost).
  Start über "Spielebibliothek starten.bat" im Hauptverzeichnis (Laufwerksbuchstabe beliebig). Beenden über den Button auf der Seite oder Fenster schließen.
  Einstellungen: config.json neben diesem Skript (Vorlage: config.example.json).

  Parameter (haben Vorrang vor config.json):
    -Port 8765
    -LibraryRoot D:\Spiele                         (Hauptverzeichnis der Sammlung; Standard: Ordner über der App)
    -ForceExtractor auto|installed|portable|tar   (welches Werkzeug zum Entpacken benutzt wird)
    -NoBrowser                                     (Browser nicht automatisch öffnen)
#>
param(
    [int]$Port = 0,
    [string]$LibraryRoot = '',
    [ValidateSet('auto', 'installed', 'portable', 'tar')][string]$ForceExtractor = 'auto',
    [switch]$NoBrowser
)

$ErrorActionPreference = 'Stop'
$script:LibraryRootOverride = $LibraryRoot
. (Join-Path $PSScriptRoot 'lib.ps1')
if ($Port -le 0) { $Port = $script:DefaultPort }
$Host.UI.RawUI.WindowTitle = 'Spielebibliothek (Server) – Fenster schließen zum Beenden'

$WebDir   = Join-Path $PSScriptRoot 'web'
$CoverDir = Join-Path $PSScriptRoot 'covers'
$BaseUrl  = "http://localhost:$Port/"
$Token    = [guid]::NewGuid().ToString('N')
$script:Running = $true
$script:Cache = $null
$script:Jobs = New-Object System.Collections.Generic.List[object]
$Utf8 = New-Object System.Text.UTF8Encoding($false)

# ---------------------------------------------------------------- Hilfsfunktionen

function Write-Log([string]$msg) { Write-Host ("[{0:HH:mm:ss}] {1}" -f (Get-Date), $msg) }

function Update-Cache {
    Write-Log 'Scanne Spielesammlung ...'
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $games = Get-Library
    $root = Get-RootInfo
    $script:Cache = [ordered]@{
        games     = $games
        tools     = $root.tools
        readme    = $root.readme
        rootDir   = $script:RootDir
        scannedAt = (Get-Date).ToString('dd.MM.yyyy HH:mm')
        extractor = (Get-Extractor).name
        version   = $script:AppVersion
        defaultExtractBase = $script:DefaultExtractBase
    }
    Write-Log ("{0} Spiele gefunden ({1:N1} s)" -f $games.Count, ($sw.ElapsedMilliseconds / 1000))
}

function Get-Extractor {
    $installed = $null
    foreach ($key in 'HKLM:\SOFTWARE\7-Zip', 'HKCU:\SOFTWARE\7-Zip', 'HKLM:\SOFTWARE\WOW6432Node\7-Zip') {
        try {
            $k = Get-ItemProperty -Path $key -ErrorAction Stop
            foreach ($v in $k.Path64, $k.Path) {
                if ($v -and (Test-Path -LiteralPath (Join-Path $v '7zG.exe'))) { $installed = Join-Path $v '7zG.exe'; break }
            }
        } catch { }
        if ($installed) { break }
    }
    if (-not $installed) {
        foreach ($p in "$env:ProgramFiles\7-Zip\7zG.exe", "${env:ProgramFiles(x86)}\7-Zip\7zG.exe") {
            if ($p -and (Test-Path -LiteralPath $p)) { $installed = $p; break }
        }
    }
    $portable = Join-Path $PSScriptRoot 'tools\7-Zip\7zG.exe'
    if (-not (Test-Path -LiteralPath $portable)) { $portable = $null }
    $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
    if (-not (Test-Path -LiteralPath $tar)) { $tar = $null }

    $order = switch ($ForceExtractor) {
        'installed' { @('installed') }
        'portable'  { @('portable') }
        'tar'       { @('tar') }
        default     { @('installed', 'portable', 'tar') }
    }
    foreach ($o in $order) {
        if ($o -eq 'installed' -and $installed) { return @{ type = 'installed'; path = $installed; name = '7-Zip (installiert)' } }
        if ($o -eq 'portable' -and $portable) { return @{ type = 'portable'; path = $portable; name = '7-Zip (mitgeliefert, portabel)' } }
        if ($o -eq 'tar' -and $tar) { return @{ type = 'tar'; path = $tar; name = 'Windows tar (ohne Fortschrittsanzeige)' } }
    }
    return @{ type = 'none'; path = $null; name = 'kein Entpack-Werkzeug gefunden' }
}

function Send-Bytes($ctx, [int]$status, [byte[]]$bytes, [string]$contentType) {
    $res = $ctx.Response
    $res.StatusCode = $status
    $res.ContentType = $contentType
    $res.Headers['Cache-Control'] = 'no-store'
    $res.Headers['X-Content-Type-Options'] = 'nosniff'
    # Kein Einbetten in fremde Seiten (Clickjacking), keine fremden/Inline-Skripte, keine Verbindungen nach außen
    $res.Headers['X-Frame-Options'] = 'DENY'
    $res.Headers['Content-Security-Policy'] = "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'"
    $res.Headers['Referrer-Policy'] = 'no-referrer'
    $res.Headers['Cross-Origin-Resource-Policy'] = 'same-origin'
    $res.ContentLength64 = $bytes.Length
    try { $res.OutputStream.Write($bytes, 0, $bytes.Length) } finally { $res.OutputStream.Close() }
}

function Send-Json($ctx, [int]$status, $obj) {
    $json = ConvertTo-Json -InputObject $obj -Depth 10 -Compress
    Send-Bytes $ctx $status $Utf8.GetBytes($json) 'application/json; charset=utf-8'
}

function Send-Error($ctx, [int]$status, [string]$msg) { Send-Json $ctx $status @{ ok = $false; error = $msg } }

$MaxBody = 64KB   # Anfragen der Seite sind wenige hundert Byte groß
function Read-Body($ctx) {
    if ($ctx.Request.ContentLength64 -gt $MaxBody) { throw 'Anfrage zu groß.' }
    $reader = New-Object IO.StreamReader($ctx.Request.InputStream, $Utf8)
    $buf = New-Object char[] ($MaxBody + 1)
    $n = 0
    while ($n -le $MaxBody) { $r = $reader.Read($buf, $n, $buf.Length - $n); if ($r -le 0) { break }; $n += $r }
    $reader.Close()
    if ($n -gt $MaxBody) { throw 'Anfrage zu groß.' }
    $raw = New-Object string($buf, 0, $n)
    if ([string]::IsNullOrWhiteSpace($raw)) { return [pscustomobject]@{} }
    return $raw | ConvertFrom-Json
}

function Resolve-FileId([string]$fileId) {
    if (-not $fileId -or -not $script:FileMap.ContainsKey($fileId)) { return $null }
    $p = $script:FileMap[$fileId]
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    return $p
}

$MimeTypes = @{
    '.html' = 'text/html; charset=utf-8'; '.css' = 'text/css; charset=utf-8'; '.js' = 'text/javascript; charset=utf-8'
    '.json' = 'application/json; charset=utf-8'; '.jpg' = 'image/jpeg'; '.jpeg' = 'image/jpeg'; '.png' = 'image/png'
    '.webp' = 'image/webp'; '.svg' = 'image/svg+xml'; '.ico' = 'image/x-icon'
}

function Send-Static($ctx, [string]$urlPath) {
    $full = Resolve-StaticPath $WebDir $CoverDir $urlPath
    if (-not $full) { Send-Error $ctx 404 'Nicht gefunden'; return }
    $ext = [IO.Path]::GetExtension($full).ToLowerInvariant()
    $type = $MimeTypes[$ext]; if (-not $type) { $type = 'application/octet-stream' }
    if ($ext -eq '.html') {
        $html = [IO.File]::ReadAllText($full, $Utf8).Replace('__TOKEN__', $Token)
        Send-Bytes $ctx 200 $Utf8.GetBytes($html) $type
    } else {
        Send-Bytes $ctx 200 ([IO.File]::ReadAllBytes($full)) $type
    }
}

# ---------------------------------------------------------------- Aktionen

function Start-Extract([string]$archive, [string]$target, [string]$label, [bool]$admin = $false) {
    $tool = Get-Extractor
    if ($tool.type -eq 'none') { throw 'Kein Entpack-Werkzeug gefunden. Bitte 7-Zip installieren (https://www.7-zip.org).' }
    if (-not $target -or -not [IO.Path]::IsPathRooted($target) -or $target.IndexOfAny([IO.Path]::GetInvalidPathChars()) -ge 0 -or $target -match '"') {
        throw 'Ungültiger Zielordner.'
    }
    $target = [IO.Path]::GetFullPath($target.TrimEnd('\'))
    if ($target.Length -le 3) { throw 'Bitte einen Ordner wählen, nicht ein ganzes Laufwerk.' }
    $drive = [IO.Path]::GetPathRoot($target)
    if (-not (Test-Path -LiteralPath $drive)) { throw "Das Laufwerk $drive ist nicht vorhanden." }
    # Schreibgeschützter Ziel- bzw. übergeordneter Ordner (z. B. C:\Program Files) -> mit Administratorrechten entpacken
    if (-not $admin -and -not (Test-DirWritable $target)) { $admin = $true }
    # Ohne Adminrechte Ordner schon hier anlegen; mit Adminrechten legt ihn das Werkzeug an (7-Zip: -o, tar: mkdir)
    if (-not $admin) { New-Item -ItemType Directory -Force -Path $target | Out-Null }
    $runAs = @{}
    if ($admin) { $runAs.Verb = 'RunAs' }

    if ($tool.type -eq 'tar') {
        # Läuft über cmd.exe: Steuerzeichen der Eingabeaufforderung dürfen in keinem Wert vorkommen
        # (Archivpfad steht immer in Anführungszeichen, dort sind nur % und " gefährlich; Ziel und Titel stehen teils ohne)
        $cmdMeta = '[&|<>^%!"]'
        if ($target -match $cmdMeta -or $archive -match '[%"]') {
            throw 'Zielordner oder Archivpfad enthält Sonderzeichen (& | < > ^ % !), die Windows-tar nicht verarbeiten kann. Bitte 7-Zip verwenden oder den Pfad ändern.'
        }
        $safeLabel = ($label -replace $cmdMeta, '').Trim()
        $cmd = "/c `"title Entpacke $safeLabel & (if not exist `"$target\`" mkdir `"$target`") & echo Entpacke nach $target ... & echo. & `"$($tool.path)`" -xvf `"$archive`" -C `"$target`" & if errorlevel 1 (echo. & echo FEHLER beim Entpacken. & pause & exit 1) else (exit 0)`""
        try { $proc = Start-Process -FilePath "$env:SystemRoot\System32\cmd.exe" -ArgumentList $cmd -PassThru @runAs }
        catch { if ($admin) { throw 'Entpacken abgebrochen: Für diesen Ordner werden Administratorrechte benötigt.' } else { throw } }
    } else {
        try { $proc = Start-Process -FilePath $tool.path -ArgumentList @('x', "`"$archive`"", "`"-o$target`"") -PassThru @runAs }
        catch { if ($admin) { throw 'Entpacken abgebrochen: Für diesen Ordner werden Administratorrechte benötigt.' } else { throw } }
    }
    $null = $proc.Handle  # Handle festhalten, damit ExitCode später lesbar ist
    $job = [ordered]@{
        id = [guid]::NewGuid().ToString('N').Substring(0, 8); label = $label; target = $target
        tool = $tool.name + $(if ($admin) { ', als Administrator' }); status = 'läuft'; started = (Get-Date).ToString('HH:mm'); proc = $proc
    }
    $script:Jobs.Add($job)
    Write-Log "Entpacke '$archive' nach '$target' mit $($job.tool)"
    return $job
}

function Update-Jobs {
    foreach ($j in $script:Jobs) {
        if ($j.status -ne 'läuft') { continue }
        # Bei Admin-Prozessen kann Windows den Zugriff auf den Status verweigern -> dann als beendet/ok werten
        try { if (-not $j.proc.HasExited) { continue } } catch { $j.status = 'gestartet (Status unbekannt)'; continue }
        try { $code = $j.proc.ExitCode } catch { $code = 0 }
        if ($code -eq 0 -or $code -eq 1) {
            # 7-Zip: 0 = OK, 1 = Warnung (z. B. übersprungene Dateien)
            $j.status = 'fertig'
            Start-Process explorer.exe -ArgumentList "`"$($j.target)`""
        } elseif ($code -eq 255) {
            $j.status = 'abgebrochen'
        } else {
            $j.status = "Fehler (Code $code)"
        }
        Write-Log "Entpacken '$($j.label)': $($j.status)"
    }
}

function Get-JobList {
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($j in $script:Jobs) { $list.Add([ordered]@{ id = $j.id; label = $j.label; target = $j.target; tool = $j.tool; status = $j.status; started = $j.started }) }
    return ,$list
}

function Mount-Iso([string]$iso) {
    $drive = Get-IsoDrive $iso
    if (-not $drive) {
        try {
            Mount-DiskImage -ImagePath $iso -StorageType ISO -ErrorAction Stop | Out-Null
        } catch {
            # Fallback: Explorer bindet ISOs beim Öffnen selbst ein
            Invoke-Item -LiteralPath $iso
            return $null
        }
        for ($i = 0; $i -lt 20 -and -not $drive; $i++) { Start-Sleep -Milliseconds 300; $drive = Get-IsoDrive $iso }
    }
    if ($drive -and $drive -ne '?') { Start-Process explorer.exe -ArgumentList "$drive\" }
    return $drive
}

# ---------------------------------------------------------------- Fix-Dateien in den Installationsordner kopieren

# Entpackt ein Fix-Archiv synchron in einen Temp-Ordner (kleine Archive, daher ohne Job)
function Expand-FixArchive([string]$archive) {
    $tmp = Join-Path $env:TEMP ('Spielebibliothek-Fix-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $tool = Get-Extractor
    if ($tool.type -in 'installed', 'portable') {
        $cli = Join-Path (Split-Path $tool.path -Parent) '7z.exe'
        $p = Start-Process -FilePath $cli -ArgumentList @('x', '-y', "`"$archive`"", "`"-o$tmp`"") -WindowStyle Hidden -Wait -PassThru
        if ($p.ExitCode -gt 1) { throw "Entpacken des Fix-Archivs fehlgeschlagen (7-Zip Code $($p.ExitCode))." }
    } elseif ($tool.type -eq 'tar') {
        $p = Start-Process -FilePath $tool.path -ArgumentList @('-xf', "`"$archive`"", '-C', "`"$tmp`"") -WindowStyle Hidden -Wait -PassThru
        if ($p.ExitCode -ne 0) { throw 'Entpacken des Fix-Archivs mit Windows-tar fehlgeschlagen. Bitte 7-Zip verwenden.' }
    } else {
        throw 'Kein Entpack-Werkzeug gefunden. Bitte 7-Zip installieren (https://www.7-zip.org).'
    }
    return $tmp
}

# Get-FixRoot und Get-FixPlan stehen in lib.ps1 (dort per Pester testbar)

# Kopierskript (läuft im Server oder – bei Schreibschutz, z. B. C:\Program Files – in einem Admin-Prozess)
$FixCopyScript = @'
param([string]$PlanJson)
$ErrorActionPreference = 'Stop'
$pairs = $PlanJson | ConvertFrom-Json
foreach ($p in $pairs) {
    $dir = Split-Path $p.dst -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    # Original nur sichern, wenn es noch keine Sicherung gibt und die Datei nicht schon die Fix-Datei ist (erneutes Kopieren)
    if ((Test-Path -LiteralPath $p.dst) -and -not (Test-Path -LiteralPath ($p.dst + '.orig')) -and
        (Get-FileHash -LiteralPath $p.dst).Hash -ne (Get-FileHash -LiteralPath $p.src).Hash) {
        Copy-Item -LiteralPath $p.dst -Destination ($p.dst + '.orig') -Force
    }
    Copy-Item -LiteralPath $p.src -Destination $p.dst -Force
}
'@

function Test-DirWritable([string]$dir) {
    while ($dir -and -not (Test-Path -LiteralPath $dir)) { $dir = Split-Path $dir -Parent }
    if (-not $dir) { return $false }   # nicht einmal das Laufwerk existiert
    $probe = Join-Path $dir ('.schreibtest-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    try { [IO.File]::WriteAllText($probe, 'x'); Remove-Item -LiteralPath $probe -Force; return $true } catch { return $false }
}

function Invoke-FixCopy($body) {
    $src = Resolve-FileId $body.fileId
    if (-not $src) { throw 'Fix-Dateien nicht gefunden. Bitte die Liste aktualisieren.' }
    $target = if ($body.PSObject.Properties['target']) { ([string]$body.target).Trim() } else { '' }
    if (-not $target -or -not [IO.Path]::IsPathRooted($target) -or $target.IndexOfAny([IO.Path]::GetInvalidPathChars()) -ge 0) { throw 'Ungültiger Zielordner.' }
    $target = [IO.Path]::GetFullPath($target.TrimEnd('\') + '\').TrimEnd('\')
    if (-not (Test-Path -LiteralPath $target -PathType Container)) { throw "Der Ordner '$target' existiert nicht. Bitte zuerst das Spiel installieren und dann dessen Installationsordner wählen." }
    if ($target.Length -le 3) { throw 'Bitte den Installationsordner des Spiels wählen, nicht ein ganzes Laufwerk.' }
    $gameDir = Split-Path $src -Parent   # Ordner des Spiels in der Sammlung (Fix-Ordner bzw. -Archiv liegt darin)
    if (($target + '\').StartsWith($gameDir + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Das Ziel liegt in der Spielesammlung selbst. Bitte den Ordner wählen, in den das Spiel installiert wurde.' }

    $tmp = $null
    try {
        $root = $src
        if (-not (Test-Path -LiteralPath $src -PathType Container)) { $tmp = Expand-FixArchive $src; $root = $tmp }
        $root = Get-FixRoot $root
        $plan = Get-FixPlan $root $target
        $force = $body.PSObject.Properties['force'] -and $body.force
        if (-not $plan.found -and -not $force) {
            return @{ ok = $true; needConfirm = $true; anchor = $plan.anchor; target = $target
                message = "'$($plan.anchor)' wurde im gewählten Ordner (inkl. Unterordnern) nicht gefunden." }
        }

        $planJson = ConvertTo-Json -InputObject $plan.pairs -Depth 3 -Compress
        $elevated = $false
        if (Test-DirWritable $plan.base) {
            & ([scriptblock]::Create($FixCopyScript)) -PlanJson $planJson
        } else {
            # Schreibgeschützt (z. B. C:\Program Files): Windows fragt nach Administratorrechten.
            # Skript und Plan stecken zusammen in EINER Datei mit Zufallsnamen in einem neuen Zufallsordner
            # (kein fester, vorhersagbarer Name, den ein anderes Programm vorab präparieren könnte); danach wird alles gelöscht.
            $elevated = $true
            $runDir = Join-Path $env:TEMP ('Spielebibliothek-' + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $runDir | Out-Null
            try {
                $b64 = [Convert]::ToBase64String($Utf8.GetBytes($planJson))
                $scriptFile = Join-Path $runDir ('FixCopy-' + [guid]::NewGuid().ToString('N').Substring(0, 12) + '.ps1')
                $content = "& {`r`n$FixCopyScript`r`n} -PlanJson ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$b64')))`r`n"
                [IO.File]::WriteAllText($scriptFile, $content, (New-Object Text.UTF8Encoding($true)))
                try {
                    $p = Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ArgumentList @(
                        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$scriptFile`"")
                } catch { throw 'Kopieren abgebrochen: Für diesen Ordner werden Administratorrechte benötigt.' }
                if ($p.ExitCode -ne 0) { throw "Kopieren mit Administratorrechten fehlgeschlagen (Code $($p.ExitCode))." }
            } finally { Remove-Item -LiteralPath $runDir -Recurse -Force -ErrorAction SilentlyContinue }
        }

        $missing = @($plan.pairs | Where-Object { -not (Test-Path -LiteralPath $_.dst) })
        if ($missing.Count) { throw "Nicht alle Dateien wurden kopiert (fehlt: $(Split-Path $missing[0].dst -Leaf))." }
        $backups = @($plan.pairs | Where-Object { Test-Path -LiteralPath ($_.dst + '.orig') } | ForEach-Object { (Split-Path $_.dst -Leaf) + '.orig' })
        Write-Log "Fix-Dateien kopiert: $src -> $($plan.base) ($($plan.pairs.Count) Dateien$(if ($elevated) { ', als Admin' }))"
        Start-Process explorer.exe -ArgumentList "/select,`"$($plan.anchorDst)`""
        $msg = "$($plan.pairs.Count) Datei(en) nach '$($plan.base)' kopiert."
        if ($backups.Count) { $msg += ' Originale gesichert als .orig.' }
        return @{ ok = $true; message = $msg; base = $plan.base; backups = $backups }
    } finally {
        if ($tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# Öffnet den Windows-Ordnerdialog (der Server läuft lokal beim selben Benutzer)
# Windows verbietet Hintergrundprozessen (wie diesem Server), Fenster nach vorne zu holen ("Foreground Lock").
# Umgehung: an den Eingabe-Thread des Vordergrundfensters (Browser) koppeln, notfalls kurzer Alt-Tastendruck.
if (-not ('ForegroundHelper' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class ForegroundHelper {
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumThreadWindows(uint tid, EnumProc cb, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder sb, int n);

    // Sichtbares Dialogfenster (Klasse #32770) dieses Threads suchen
    public static IntPtr FindDialog() {
        IntPtr found = IntPtr.Zero;
        EnumThreadWindows(GetCurrentThreadId(), delegate (IntPtr h, IntPtr l) {
            StringBuilder sb = new StringBuilder(64);
            GetClassName(h, sb, sb.Capacity);
            if (sb.ToString() == "#32770" && IsWindowVisible(h)) { found = h; return false; }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    public static bool Force(IntPtr h, bool useAlt) {
        IntPtr fg = GetForegroundWindow();
        if (fg == h) return true;
        uint me = GetCurrentThreadId();
        uint other = GetWindowThreadProcessId(fg, IntPtr.Zero);
        bool attached = other != 0 && other != me && AttachThreadInput(me, other, true);
        try {
            if (useAlt) keybd_event(0x12, 0, 0, UIntPtr.Zero);       // Alt drücken: hebt die Sperre auf
            ShowWindow(h, 5);
            BringWindowToTop(h);
            SetForegroundWindow(h);
            if (useAlt) keybd_event(0x12, 0, 2, UIntPtr.Zero);       // Alt loslassen (landet im Dialog, harmlos)
        } finally {
            if (attached) AttachThreadInput(me, other, false);
        }
        return GetForegroundWindow() == h;
    }
}
'@
}

function Show-FolderPicker([string]$initial, [string]$purpose = '') {
    Add-Type -AssemblyName System.Windows.Forms
    $owner = New-Object System.Windows.Forms.Form
    $owner.TopMost = $true; $owner.ShowInTaskbar = $false; $owner.StartPosition = 'Manual'
    $owner.Location = New-Object System.Drawing.Point(-2000, -2000); $owner.Size = New-Object System.Drawing.Size(1, 1)
    # Timer läuft auch während des modalen Dialogs: Dialog suchen und in den Vordergrund holen
    $state = @{ tries = 0 }
    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 50
    $timer.add_Tick({
        $state.tries++
        $h = [ForegroundHelper]::FindDialog()
        if ($h -ne [IntPtr]::Zero) {
            # Erst sanft (Thread-Kopplung), ab dem 3. Versuch mit Alt-Trick
            if ([ForegroundHelper]::Force($h, ($state.tries -gt 3))) { $timer.Stop() }
        }
        if ($state.tries -gt 60) { $timer.Stop() }
    }.GetNewClosure())
    try {
        $owner.Show()
        [void][ForegroundHelper]::Force($owner.Handle, $false)
        $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
        if ($purpose -eq 'extract') {
            $dlg.Description = 'Ordner zum Entpacken wählen – ein Unterordner mit dem Spielnamen wird automatisch angehängt'
            $dlg.ShowNewFolderButton = $true
        } elseif ($purpose -eq 'extract-extra') {
            $dlg.Description = 'Installationsordner des Spiels wählen – das Extra (Patch, DLC, Mod) wird direkt dorthin entpackt'
            $dlg.ShowNewFolderButton = $true
        } else {
            $dlg.Description = 'Installationsordner des Spiels wählen (dort, wo die Exe des Spiels liegt)'
            $dlg.ShowNewFolderButton = $false
        }
        while ($initial -and -not (Test-Path -LiteralPath $initial -PathType Container)) { $initial = Split-Path $initial -Parent }
        if ($initial) { $dlg.SelectedPath = $initial }
        $timer.Start()
        if ($dlg.ShowDialog($owner) -eq [System.Windows.Forms.DialogResult]::OK) { return $dlg.SelectedPath }
        return $null
    } finally { $timer.Stop(); $timer.Dispose(); $owner.Dispose() }
}

function Invoke-Launch($body) {
    $path = Resolve-FileId $body.fileId
    if (-not $path) { throw 'Datei nicht gefunden. Bitte die Liste aktualisieren.' }
    $ext = [IO.Path]::GetExtension($path).ToLowerInvariant()
    $label = [IO.Path]::GetFileNameWithoutExtension($path)
    if ($body.PSObject.Properties['label'] -and $body.label) { $label = [string]$body.label }

    switch ($ext) {
        '.exe' {
            $sp = @{ FilePath = $path; WorkingDirectory = (Split-Path $path -Parent) }
            if ($body.PSObject.Properties['admin'] -and $body.admin) { $sp.Verb = 'RunAs' }
            try { Start-Process @sp } catch { throw "Start fehlgeschlagen: $($_.Exception.Message)" }
            Write-Log "Gestartet: $path"
            return @{ ok = $true; message = "'$label' wurde gestartet." }
        }
        '.msi' {
            Start-Process msiexec.exe -ArgumentList "/i `"$path`"" -WorkingDirectory (Split-Path $path -Parent)
            Write-Log "MSI gestartet: $path"
            return @{ ok = $true; message = "Installer '$label' wurde gestartet." }
        }
        '.iso' {
            $drive = Mount-Iso $path
            Write-Log "ISO eingebunden: $path -> $drive"
            if ($drive) { return @{ ok = $true; drive = $drive; message = "ISO als Laufwerk $drive eingebunden. Dort die Setup-Datei starten." } }
            return @{ ok = $true; message = 'ISO wurde an den Windows-Explorer übergeben.' }
        }
        '.pdf' {
            # Handbuch / Komplettlösung mit dem Standard-PDF-Programm öffnen
            Invoke-Item -LiteralPath $path
            return @{ ok = $true; message = "'$label' wird geöffnet." }
        }
        '.cue' {
            Start-Process explorer.exe -ArgumentList "/select,`"$path`""
            return @{ ok = $true; message = 'cue/bin-Abbilder kann Windows nicht selbst einbinden. Bitte mit einem Tool wie WinCDEmu öffnen (Rechtsklick auf die .cue-Datei).' }
        }
        { $_ -in '.7z', '.zip', '.rar' } {
            $target = if ($body.PSObject.Properties['target']) { [string]$body.target } else { '' }
            $admin = [bool]($body.PSObject.Properties['admin'] -and $body.admin)
            $job = Start-Extract $path $target $label $admin
            return @{ ok = $true; job = $job.id; message = "Entpacken gestartet ($($job.tool))." }
        }
        default { throw "Dateityp $ext wird nicht unterstützt." }
    }
}

# ---------------------------------------------------------------- Request-Routing

function Test-Request($ctx) {
    $req = $ctx.Request
    $hostHeader = $req.Headers['Host']
    if ($hostHeader -ne "localhost:$Port") { return $false }
    $origin = $req.Headers['Origin']
    if ($origin -and $origin -ne "http://localhost:$Port") { return $false }
    if ($req.Url.AbsolutePath.StartsWith('/api/') -and $req.Headers['X-Token'] -ne $Token) { return $false }
    return $true
}

function Invoke-Request($ctx) {
    $req = $ctx.Request
    $path = $req.Url.AbsolutePath
    $method = $req.HttpMethod

    # Nur Anfragen von diesem PC (Loopback) annehmen – auch wenn jemand im Netzwerk "Host: localhost" vortäuscht
    if (-not $req.RemoteEndPoint -or -not [Net.IPAddress]::IsLoopback($req.RemoteEndPoint.Address)) {
        Send-Error $ctx 403 'Nur lokal erreichbar.'; return
    }

    if (-not $path.StartsWith('/api/')) {
        if ($req.Headers['Host'] -ne "localhost:$Port") { Send-Error $ctx 403 'Verboten'; return }
        Send-Static $ctx $path; return
    }
    if (-not (Test-Request $ctx)) { Send-Error $ctx 403 'Zugriff verweigert (Token/Origin ungültig).'; return }

    if ($method -eq 'GET') {
        switch ($path) {
            '/api/library' { Send-Json $ctx 200 $script:Cache; return }
            '/api/jobs'    { Update-Jobs; Send-Json $ctx 200 @{ jobs = (Get-JobList) }; return }
            '/api/isostatus' {
                $p = Resolve-FileId $req.QueryString['fileId']
                if (-not $p) { Send-Error $ctx 404 'Unbekannte Datei'; return }
                Send-Json $ctx 200 @{ ok = $true; drive = (Get-IsoDrive $p) }; return
            }
            '/api/ping' { Send-Json $ctx 200 @{ ok = $true }; return }
        }
        Send-Error $ctx 404 'Unbekannter Endpunkt'; return
    }

    if ($method -ne 'POST') { Send-Error $ctx 405 'Methode nicht erlaubt'; return }
    try {
        $body = Read-Body $ctx
        switch ($path) {
            '/api/launch' { Send-Json $ctx 200 (Invoke-Launch $body); return }
            '/api/copyfix' { Send-Json $ctx 200 (Invoke-FixCopy $body); return }
            '/api/pickfolder' {
                $init = if ($body.PSObject.Properties['initial']) { [string]$body.initial } else { '' }
                $purpose = if ($body.PSObject.Properties['purpose']) { [string]$body.purpose } else { '' }
                Send-Json $ctx 200 @{ ok = $true; path = (Show-FolderPicker $init $purpose) }; return
            }
            '/api/reveal' {
                $p = Resolve-FileId $body.fileId
                if (-not $p) { throw 'Datei nicht gefunden.' }
                if (Test-Path -LiteralPath $p -PathType Container) { Start-Process explorer.exe -ArgumentList "`"$p`"" }
                else { Start-Process explorer.exe -ArgumentList "/select,`"$p`"" }
                Send-Json $ctx 200 @{ ok = $true; message = 'Im Explorer geöffnet.' }; return
            }
            '/api/unmount' {
                $p = Resolve-FileId $body.fileId
                if (-not $p) { throw 'Datei nicht gefunden.' }
                Dismount-DiskImage -ImagePath $p | Out-Null
                Write-Log "ISO ausgeworfen: $p"
                Send-Json $ctx 200 @{ ok = $true; message = 'ISO wurde ausgeworfen.' }; return
            }
            '/api/refresh'  { Update-Cache; Send-Json $ctx 200 $script:Cache; return }
            '/api/shutdown' { $script:Running = $false; Send-Json $ctx 200 @{ ok = $true; message = 'Server wird beendet.' }; return }
        }
        Send-Error $ctx 404 'Unbekannter Endpunkt'
    } catch {
        Write-Log "Fehler: $($_.Exception.Message)"
        Send-Error $ctx 400 $_.Exception.Message
    }
}

# ---------------------------------------------------------------- Start

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add($BaseUrl)
try {
    $listener.Start()
} catch {
    # Port belegt: läuft die Bibliothek schon? Dann nur den Browser öffnen.
    Write-Host "Port $Port ist bereits belegt – öffne die laufende Spielebibliothek."
    if (-not $NoBrowser) { Start-Process $BaseUrl }
    Start-Sleep -Seconds 2
    exit
}

Write-Host ''
Write-Host '  Spielebibliothek läuft unter' $BaseUrl -ForegroundColor Cyan
Write-Host '  Zum Beenden: Button "Server beenden" auf der Seite oder dieses Fenster schließen.'
Write-Host ''
Update-Cache
if (-not $NoBrowser) { Start-Process $BaseUrl }

try {
    while ($script:Running) {
        $async = $listener.BeginGetContext($null, $null)
        while (-not $async.AsyncWaitHandle.WaitOne(500)) {
            Update-Jobs
        }
        $ctx = $listener.EndGetContext($async)
        try { Invoke-Request $ctx }
        catch {
            Write-Log "Interner Fehler: $($_.Exception.Message)"
            try { Send-Error $ctx 500 $_.Exception.Message } catch { }
        }
    }
} finally {
    $listener.Stop()
    $listener.Close()
    Write-Log 'Server beendet.'
}
