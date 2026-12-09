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
$ds = @($ds | ForEach-Object { $_ })               # unroll the array (PowerShell 5.1, see the folder note below)
$ds | Where-Object { $_.name -match '^grafanacloud-.*-(prom|logs)$' } | Format-Table name, type, uid | Out-Host
if (-not ($ds | Where-Object { $_.name -match '^grafanacloud-.*-prom$' })) { Write-Warning "no grafanacloud-*-prom datasource: pick Prometheus by hand in the dashboard" }
if (-not ($ds | Where-Object { $_.name -match '^grafanacloud-.*-logs$' })) { Write-Warning "no grafanacloud-*-logs datasource: pick Loki by hand in the dashboard" }

# folder (made once, found by title afterwards)
# (store the list first: in PowerShell 5.1 Invoke-RestMethod sends a JSON array down the pipe as ONE object)
$folders = Invoke-RestMethod "$Stack/api/folders" -Headers $h
$f = $folders | Where-Object { $_.title -eq $Folder } | Select-Object -First 1
if (-not $f) { $f = Invoke-RestMethod "$Stack/api/folders" -Method Post -Headers $h -Body (@{ title = $Folder } | ConvertTo-Json) }

foreach ($file in $Files) {
    # send the file's text AS IS: PowerShell 5.1's ConvertFrom-Json → ConvertTo-Json round trip mangles it ("bad request data")
    $raw = Get-Content $file -Raw -Encoding UTF8
    $dash = $raw | ConvertFrom-Json                  # only to read the title; Grafana matches the dashboard on its uid
    $body = '{"dashboard":' + $raw + ',"folderUid":"' + $f.uid + '","overwrite":true,"message":"push-dashboards.ps1"}'
    try {
        $r = Invoke-RestMethod "$Stack/api/dashboards/db" -Method Post -Headers $h -Body ([Text.Encoding]::UTF8.GetBytes($body))
    } catch {
        # PowerShell 5.1 hides Grafana's answer → read it, it says WHY (e.g. "folder not found")
        $resp = $_.Exception.Response
        if ($resp) { $msg = (New-Object IO.StreamReader($resp.GetResponseStream())).ReadToEnd() } else { $msg = $_.Exception.Message }
        throw "Grafana refused $file : $msg"
    }
    Write-Host "$($dash.title) -> $Stack$($r.url)  (version $($r.version))" -ForegroundColor Green
}
