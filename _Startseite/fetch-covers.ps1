<#
  Lädt einmalig Cover-Bilder (und Basis-Infos als Fallback) von Steam herunter.
  Bereits vorhandene Cover werden übersprungen, es werden also nur fehlende geladen.

  Aufruf:  powershell -ExecutionPolicy Bypass -File fetch-covers.ps1 [-Force] [-Only <id>]
#>
param(
    [switch]$Force,
    [string]$Only
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib.ps1')
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$ProgressPreference = 'SilentlyContinue'

$coverDir = Join-Path $PSScriptRoot 'covers'
New-Item -ItemType Directory -Force $coverDir | Out-Null
$infoPath = Join-Path $PSScriptRoot 'steam-info.json'

$infoTable = [ordered]@{}
$existing = Read-JsonFile $infoPath
if ($existing) { foreach ($p in $existing.PSObject.Properties) { $infoTable[$p.Name] = $p.Value } }

$meta = Get-Metadata
$library = Get-Library
$ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) GameLibrary/1.0'

function Invoke-Json([string]$url) {
    for ($i = 0; $i -lt 5; $i++) {
        try { return Invoke-RestMethod -Uri $url -UserAgent $ua -TimeoutSec 30 }
        catch { Start-Sleep -Seconds (5 * [Math]::Pow(2, $i)) }   # bei Drosselung (HTTP 429) länger warten
    }
    return $null
}

function Save-Image([string]$url, [string]$target) {
    # Erst in eine Temp-Datei laden: ein fehlgeschlagener Download (z. B. mit -Force) darf das vorhandene Cover nicht löschen
    $tmp = $target + '.download'
    try {
        Invoke-WebRequest -Uri $url -UserAgent $ua -TimeoutSec 60 -UseBasicParsing -OutFile $tmp | Out-Null
        if ((Get-Item -LiteralPath $tmp).Length -gt 5000) { Move-Item -LiteralPath $tmp -Destination $target -Force; return $true }
    } catch { }
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
    return $false
}

$StopWords = @('the', 'of', 'a', 'and', 'edition', 'goty', 'game', 'year', 'definitive', 'enhanced', 'remastered',
    'gold', 'deluxe', 'ultimate', 'complete', 'collection', 'directors', 'director', 's', 'cut', 'special', 'hd',
    'classic', 'version', 'international', 'history', 'german', 'die', 'der', 'das', 'tm')
$Roman = @{ 'ii' = '2'; 'iii' = '3'; 'iv' = '4'; 'v' = '5'; 'vi' = '6' }

function Get-NameTokens([string]$s) {
    $s = $s -replace '\([^)]*re-?release[^)]*\)', ''
    $s = $s.Normalize([Text.NormalizationForm]::FormD) -replace '\p{Mn}', ''   # Brütal -> Brutal
    $s = $s.ToLowerInvariant() -replace '[™®©]', '' -replace '&', ' and ' -replace "['’]", ''
    $tokens = ($s -replace '[^a-z0-9äöüß]+', ' ').Split(' ', [StringSplitOptions]::RemoveEmptyEntries)
    return @($tokens | ForEach-Object { if ($Roman.ContainsKey($_)) { $Roman[$_] } else { $_ } } | Where-Object { $StopWords -notcontains $_ } | Select-Object -Unique)
}

# Ähnlichkeit 0..1 zwischen Spielname und Steam-Name. Beide Richtungen müssen übereinstimmen, Zahlen exakt.
# Der Steam-Name zählt auch ohne Untertitel ("FTL: Faster Than Light" -> "FTL").
function Get-NameScore([string]$wanted, [string]$found) {
    $best = 0.0
    $variants = @($found, ($found -split '\s*[:–]\s*|\s+-\s+', 2)[0]) | Select-Object -Unique
    foreach ($f in $variants) {
        $a = Get-NameTokens $wanted; $b = Get-NameTokens $f
        if ($a.Count -eq 0 -or $b.Count -eq 0) { continue }
        $numsA = @($a | Where-Object { $_ -match '^\d+$' }); $numsB = @($b | Where-Object { $_ -match '^\d+$' })
        if (@($numsA | Where-Object { $numsB -notcontains $_ }).Count -or @($numsB | Where-Object { $numsA -notcontains $_ }).Count) { continue }
        $common = @($a | Where-Object { $b -contains $_ }).Count
        $score = [Math]::Min([double]$common / $a.Count, [double]$common / $b.Count)
        if ($f -ne $found) { $score -= 0.01 }   # exakter Name gewinnt bei Gleichstand
        if ($score -gt $best) { $best = $score }
    }
    # Zubehör statt Spiel (Soundtrack, Demo, DLC ...) abwerten
    if ($found -match '(?i)\b(soundtrack|ost|demo|dlc|artbook|guide|supporter|season pass|wallpaper|pack)\b' -and
        $wanted -notmatch '(?i)\b(soundtrack|demo|pack)\b') { $best -= 0.5 }
    return $best
}

# Suchbegriffe vom genauesten zum gröbsten: Steam findet bei Zusätzen wie "Gold Edition" oft gar nichts
function Get-SearchTerms([string]$term) {
    $t = $term.Replace([string][char]0x2019, "'") -replace '\bGotY\b', '' -replace '\(\d{4}\)', ''
    $t = ($t -replace '\s+', ' ').Trim()
    $terms = New-Object System.Collections.Generic.List[string]
    $terms.Add($t)
    $noEd = ($t -replace "(?i)\b[\w']+ Edition\b|\bDirector'?s Cut\b|\bComplete Collection\b|\bRemastered\b", '' -replace '\s+', ' ').Trim(' ', '-', ':', '–')
    if ($noEd) { $terms.Add($noEd) }
    $beforeDash = ($noEd -split '\s+[-–]\s+|:\s*', 2)[0].Trim()
    if ($beforeDash) { $terms.Add($beforeDash) }
    $words = $beforeDash.Split(' ')
    if ($words.Count -gt 2) { $terms.Add(($words[0..($words.Count - 2)] -join ' ')) }
    return @($terms | Where-Object { $_.Length -ge 3 } | Select-Object -Unique)
}

# Liefert @{ hit; candidates } – hit nur bei plausiblem Namensabgleich
function Find-SteamApp([string]$term) {
    $all = New-Object System.Collections.Generic.List[object]
    foreach ($q in (Get-SearchTerms $term)) {
        foreach ($cc in 'DE', 'US') {
            $r = Invoke-Json ("https://store.steampowered.com/api/storesearch/?term={0}&l=german&cc={1}" -f [uri]::EscapeDataString($q), $cc)
            Start-Sleep -Milliseconds 700
            if (-not $r -or $r.total -eq 0) { continue }
            foreach ($it in $r.items) { $all.Add($it) }
            $scored = $r.items | ForEach-Object { [pscustomobject]@{ item = $_; score = (Get-NameScore $term $_.name); len = $_.name.Length } } |
                Sort-Object @{ Expression = 'score'; Descending = $true }, @{ Expression = 'len'; Descending = $false } | Select-Object -First 1
            if ($scored -and $scored.score -ge 0.75) { return @{ hit = $scored.item; candidates = $all } }
            break   # in DE gefunden, aber nicht passend: US bringt meist dasselbe
        }
    }
    return @{ hit = $null; candidates = $all }
}

$stats = @{ ok = 0; skip = 0; fail = 0 }
foreach ($g in $library) {
    if ($Only -and $g.id -ne $Only) { continue }
    $gm = Get-Prop $meta $g.id
    if (Get-Prop $gm 'noSteam') { Write-Host ("{0,-50} (kein Steam-Eintrag, Platzhalter)" -f $g.id); continue }

    $target = Join-Path $coverDir "$($g.id).jpg"
    # Jedes vorhandene Cover respektieren – auch selbst abgelegte .png/.webp nicht durch ein Steam-.jpg überdecken
    $existing = @('.jpg', '.png', '.webp' | Where-Object { Test-Path -LiteralPath (Join-Path $coverDir "$($g.id)$_") })
    if ($existing.Count -and -not $Force) { $stats.skip++; continue }

    $appId = Get-Prop $gm 'steamAppId'
    $found = ''
    if (-not $appId) {
        $prev = $infoTable[$g.id]
        if ($prev -and (Get-Prop $prev 'appId')) { $appId = Get-Prop $prev 'appId' }
        else {
            $res = Find-SteamApp $g.title
            if ($res.hit) { $appId = $res.hit.id; $found = " (Suche: '$($res.hit.name)')" }
            else {
                $cand = (($res.candidates | Select-Object -First 4 | ForEach-Object { "$($_.id)=$($_.name)" }) -join ' | ')
                Write-Host ("{0,-50} PRÜFEN – kein passender Treffer. Kandidaten: {1}" -f $g.id, $cand) -ForegroundColor Yellow
                $stats.fail++; continue
            }
        }
    }

    $details = Invoke-Json "https://store.steampowered.com/api/appdetails?appids=$appId&l=german"
    $data = $null
    if ($details) { $entry = Get-Prop $details "$appId"; if ($entry -and $entry.success) { $data = $entry.data } }

    $year = $null
    if ($data -and $data.release_date.date -match '(\d{4})') { $year = [int]$Matches[1] }
    $infoTable[$g.id] = [ordered]@{
        appId       = [int]$appId
        steamName   = if ($data) { $data.name } else { $null }
        year        = $year
        developer   = if ($data -and $data.developers) { ($data.developers -join ', ') } else { $null }
        genre       = if ($data -and $data.genres) { (($data.genres | ForEach-Object { $_.description }) -join ', ') } else { $null }
        description = if ($data) { [Net.WebUtility]::HtmlDecode(($data.short_description -replace '<[^>]+>', '')) } else { $null }
    }

    $urls = @(
        "https://shared.cloudflare.steamstatic.com/store_item_assets/steam/apps/$appId/library_600x900.jpg",
        "https://cdn.cloudflare.steamstatic.com/steam/apps/$appId/library_600x900.jpg",
        "https://shared.cloudflare.steamstatic.com/store_item_assets/steam/apps/$appId/header.jpg"
    )
    if ($data -and $data.header_image) { $urls += $data.header_image }
    $saved = $false
    foreach ($u in $urls) { if (Save-Image $u $target) { $saved = $true; break } }

    $name = if ($data) { $data.name } else { '?' }
    if ($saved) { $stats.ok++; Write-Host ("{0,-50} {1,-8} {2}{3}" -f $g.id, $appId, $name, $found) }
    else { $stats.fail++; Write-Host ("{0,-50} {1,-8} {2}{3}  -> COVER FEHLT" -f $g.id, $appId, $name, $found) -ForegroundColor Yellow }
    # Zwischenstand sichern und Steam nicht überlasten (appdetails: ca. 200 Abfragen / 5 Minuten)
    [IO.File]::WriteAllText($infoPath, ($infoTable | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))
    Start-Sleep -Milliseconds 1500
}

$json = $infoTable | ConvertTo-Json -Depth 5
[IO.File]::WriteAllText($infoPath, $json, (New-Object Text.UTF8Encoding($false)))
Write-Host ""
Write-Host "Fertig: $($stats.ok) geladen, $($stats.skip) schon vorhanden, $($stats.fail) ohne Cover."
