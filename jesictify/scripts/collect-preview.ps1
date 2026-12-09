# Finds a 30-second Apple preview (iTunes Search API, no key) for the top songs of the
# latest chart, so the page's LP player can play the current #1.
#   - Search uses the default (US) storefront: the iTunes Store has no Korean storefront
#     (country=KR returns nothing), but it indexes Korean names, e.g. "IVE" for the Korean name.
#   - Results are cached in data/previews.csv; a found song is looked up only once
#     (songs with no match are retried on every run).
#   - Wrong match? Add a row to config/preview-overrides.csv: artist,title,track_id
#     (track_id = the number at the end of the Apple Music song link).
#   - Apple requires previews to be shown with a link to the song (track_view_url is stored).
# Never fails the pipeline: every network problem is logged and skipped.
param([int]$Top = 5)

. (Join-Path $PSScriptRoot 'common.ps1')
$ErrorActionPreference = 'Continue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$PreviewCsv  = Join-Path $DataDir 'previews.csv'
$OverrideCsv = Join-Path $Root 'config\preview-overrides.csv'

# The search API is flaky: it sometimes answers 502 or an empty result for a query that
# works a moment later, so up to 4 tries; an empty answer after 4 tries counts as "no match".
function Get-Itunes([string]$Url) {
    $last = $null
    for ($try = 1; $try -le 4; $try++) {
        try {
            $resp = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 25 -UserAgent 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Jesictify/1.0'
            $bytes = New-Object byte[] $resp.RawContentStream.Length
            $resp.RawContentStream.Position = 0
            [void]$resp.RawContentStream.Read($bytes, 0, $bytes.Length)
            $last = [System.Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
            if ($last.resultCount -gt 0) { return $last }
        } catch {
            if ($try -eq 4) { Write-Log "WARN preview: request failed ($($_.Exception.Message))"; return $null }
        }
        Start-Sleep -Seconds (3 * $try)
    }
    return $last
}

function Norm([string]$s) { ([regex]::Replace((Clean-Keyword $s).ToLower(), '[^\p{L}\p{N}]', '')) }

function To-Row($e, $t, [string]$match) {
    [pscustomobject]@{
        artist = $e.artist; title = $e.title; match = $match
        track_id = $(if ($t) { [string]$t.trackId } else { '' })
        track_name = $(if ($t) { $t.trackName } else { '' })
        artist_name = $(if ($t) { $t.artistName } else { '' })
        preview_url = $(if ($t) { $t.previewUrl } else { '' })
        artwork_url = $(if ($t -and $t.artworkUrl100) { $t.artworkUrl100 -replace '100x100bb', '600x600bb' } else { '' })
        track_view_url = $(if ($t) { $t.trackViewUrl } else { '' })
        checked_at = (Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz')
    }
}

# --- latest chart, top N songs ---
$chart = @(Read-CsvSafe $ChartCsv)
if (-not $chart.Count) { Write-Log 'SKIP preview: no chart data'; return }
$latestTime = ($chart | Sort-Object chart_time -Descending | Select-Object -First 1).chart_time
$songs = @($chart | Where-Object { $_.chart_time -eq $latestTime } | Sort-Object { [int]$_.rank } | Select-Object -First $Top)

$cache = @{}
foreach ($r in @(Read-CsvSafe $PreviewCsv)) { $cache["$($r.artist)|$($r.title)"] = $r }
$overrides = @{}
foreach ($o in @(Read-CsvSafe $OverrideCsv)) { if ($o.track_id) { $overrides["$($o.artist)|$($o.title)"] = $o.track_id.Trim() } }

$changed = 0
foreach ($e in $songs) {
    $k = "$($e.artist)|$($e.title)"
    $old = $cache[$k]

    # manual override wins (looked up again only when the override changes)
    if ($overrides.ContainsKey($k)) {
        if ($old -and $old.match -eq 'manual' -and $old.track_id -eq $overrides[$k]) { continue }
        $res = Get-Itunes ("https://itunes.apple.com/lookup?entity=song&id=" + $overrides[$k])
        $t = $null; if ($res) { $t = @($res.results | Where-Object { $_.kind -eq 'song' })[0] }
        if ($t) { $cache[$k] = To-Row $e $t 'manual'; $changed++ }
        continue
    }
    # found songs are never looked up again; "none" is retried on every run
    # (the search API often answers empty for a song it finds a minute later)
    if ($old -and $old.match -ne 'none') { continue }

    $artist = Clean-Keyword $e.artist
    $title  = Clean-Keyword $e.title
    $res = Get-Itunes ("https://itunes.apple.com/search?entity=song&limit=10&term=" + [Uri]::EscapeDataString("$artist $title"))
    Start-Sleep -Milliseconds 1500   # Apple allows ~20 calls/min
    if (-not $res) { continue }      # network problem: try again next run
    $cands = @($res.results | Where-Object { $_.previewUrl })
    # prefer a result whose title or artist matches the chart text (works for Latin names);
    # otherwise trust Apple's relevance order, which maps Korean names to English ones
    $nt = Norm $title; $na = Norm $artist
    $pick = $cands | Where-Object { (Norm $_.trackName) -eq $nt -and (Norm $_.artistName).Contains($na) } | Select-Object -First 1
    $match = 'exact'
    if (-not $pick) { $pick = $cands | Where-Object { (Norm $_.trackName) -eq $nt } | Select-Object -First 1; $match = 'title' }
    if (-not $pick) { $pick = $cands | Select-Object -First 1; $match = 'auto' }
    if (-not $pick) { $match = 'none' }
    $cache[$k] = To-Row $e $pick $match
    $changed++
}

if ($changed) {
    Write-CsvUtf8 @($cache.Values | Sort-Object artist, title) $PreviewCsv
}
$top1 = $songs[0]; $p = $cache["$($top1.artist)|$($top1.title)"]
Write-Log ("OK preview: {0} lookup(s); #1 '{1}' -> {2}" -f $changed, $top1.title, $(if ($p -and $p.preview_url) { "$($p.artist_name) - $($p.track_name) [$($p.match)]" } else { 'no preview' }))
