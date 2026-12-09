# Scheduled job: realtime chart -> Naver daily search -> (sample fallback) -> page dataset,
# then the weekly history (Hanteo weekly chart + Naver weekly search) for the analysis tool.
. (Join-Path $PSScriptRoot 'common.ps1')
& (Join-Path $PSScriptRoot 'collect-chart.ps1') -NoBuild
& (Join-Path $PSScriptRoot 'collect-naver.ps1')
# sample rows only while no real search data exists
& (Join-Path $PSScriptRoot 'sample-trends.ps1')
# Apple 30s preview for the LP player (#1 song); must never break the page update
try { & (Join-Path $PSScriptRoot 'collect-preview.ps1') } catch { Write-Log "ERROR collect-preview.ps1 : $($_.Exception.Message)" }
& (Join-Path $PSScriptRoot 'build-data.ps1')

# Weekly history: failures here must never break the page update above
foreach ($s in 'collect-weekly.ps1', 'collect-naver-weekly.ps1', 'build-weekly.ps1', 'analyze.ps1') {
    try { & (Join-Path $PSScriptRoot $s) } catch { Write-Log "ERROR $s : $($_.Exception.Message)" }
}
