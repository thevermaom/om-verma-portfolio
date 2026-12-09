# =====================================================================================================
# push-dashboards.ps1 – create / update the PDF uploader dashboard in Grafana Cloud (HTTP API, idempotent)
#
#   $env:GRAFANA_SA_TOKEN = "glsa_…"   # orangeelephant1089.grafana.net → Administration → Users and access →
#                                      # Service accounts → Add (role Editor) → Add token. NOT the Alloy token.
#   cd A:\Resume\kubernates\grafana-cloud
#   .\push-dashboards.ps1
#
# Puts it in folder "om-eks". Re-run after editing the JSON (overwrite = true).
# =====================================================================================================
param(
    [string]$Stack = "https://orangeelephant1089.grafana.net",
    [string[]]$Files = @("pdf-uploader-dashboard.json"),
    [string]$Folder = "om-eks"
)
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
if (-not $env:GRAFANA_SA_TOKEN) { throw "Set `$env:GRAFANA_SA_TOKEN first (see the top of this file)." }
$h = @{ Authorization = "Bearer $env:GRAFANA_SA_TOKEN"; "Content-Type" = "application/json" }

# the dashboard picks its datasources by name: grafanacloud-<stack>-prom / grafanacloud-<stack>-logs
$ds = Invoke-RestMethod "$Stack/api/datasources" -Headers $h
$ds | Where-Object { $_.name -match '^grafanacloud-.*-(prom|logs)$' } | Format-Table name, type, uid
if (-not ($ds | Where-Object { $_.name -match '^grafanacloud-.*-prom$' })) { Write-Warning "no grafanacloud-*-prom datasource: pick Prometheus by hand in the dashboard" }
if (-not ($ds | Where-Object { $_.name -match '^grafanacloud-.*-logs$' })) { Write-Warning "no grafanacloud-*-logs datasource: pick Loki by hand in the dashboard" }

# folder (made once, found by title afterwards)
$f = Invoke-RestMethod "$Stack/api/folders" -Headers $h | Where-Object { $_.title -eq $Folder } | Select-Object -First 1
if (-not $f) { $f = Invoke-RestMethod "$Stack/api/folders" -Method Post -Headers $h -Body (@{ title = $Folder } | ConvertTo-Json) }

foreach ($file in $Files) {
    $dash = Get-Content $file -Raw -Encoding UTF8 | ConvertFrom-Json
    $dash.PSObject.Properties.Remove("id")          # Grafana matches on uid
    $body = @{ dashboard = $dash; folderUid = $f.uid; overwrite = $true; message = "push-dashboards.ps1" } | ConvertTo-Json -Depth 50
    $r = Invoke-RestMethod "$Stack/api/dashboards/db" -Method Post -Headers $h -Body ([Text.Encoding]::UTF8.GetBytes($body))
    Write-Host "$($dash.title) -> $Stack$($r.url)  (version $($r.version))" -ForegroundColor Green
}
