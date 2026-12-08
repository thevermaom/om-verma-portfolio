# =====================================================================================================
# simulate-upload.ps1 - act like a USER: upload PDFs from this laptop through the ALB endpoint,
# then prove they landed in S3, and prove the security rules hold.
#
#   .\simulate-upload.ps1                      # dev, 3 uploads
#   .\simulate-upload.ps1 -Env prod -Count 10  # prod
#
# Needs: kubectl pointed at om-eks, AWS CLI ($env:AWS_PROFILE = "terraform"), curl.exe (built into Windows).
# =====================================================================================================
param(
    [ValidateSet("dev", "prod")][string]$Env = "dev",   # = namespace
    [int]$Count = 3,
    [string]$Ingress = "student-app-pdf-uploader"       # <release>-pdf-uploader (templates/pdf-uploader.yaml)
)
$ErrorActionPreference = "Stop"

# 1. the ALB address, from the Ingress status
$alb = kubectl get ingress -n $Env $Ingress -o jsonpath="{.status.loadBalancer.ingress[0].hostname}"
if (-not $alb) { throw "Ingress $Env/$Ingress has no ALB address yet - wait 1-3 min" }
$url = "http://$alb"
Write-Host "Endpoint: $url" -ForegroundColor Cyan

# 2. which AWS identity does the APP have? (must be assumed-role/om-eks-pdf-uploader-<env>)
$who = curl.exe -s "$url/whoami" | ConvertFrom-Json
Write-Host "App runs as: $($who.arn)"

# 3. make a small valid PDF locally (ask the app's /simulate? no - here the CLIENT sends a real file)
$tmp = Join-Path $env:TEMP "pdf-upload-sim"
New-Item -ItemType Directory -Force $tmp | Out-Null
function New-SamplePdf([string]$path, [string]$text) {
    $stream = "BT /F1 18 Tf 72 720 Td ($text) Tj ET"
    $objs = @(
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
        "<< /Length $($stream.Length) >>`nstream`n$stream`nendstream",
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
    )
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("%PDF-1.4`n")
    $offsets = @()
    for ($i = 0; $i -lt $objs.Count; $i++) {
        $offsets += $sb.Length
        [void]$sb.Append("$($i + 1) 0 obj`n$($objs[$i])`nendobj`n")
    }
    $xref = $sb.Length
    [void]$sb.Append("xref`n0 $($objs.Count + 1)`n0000000000 65535 f `n")
    foreach ($o in $offsets) { [void]$sb.Append(("{0:D10} 00000 n `n" -f $o)) }
    [void]$sb.Append("trailer`n<< /Size $($objs.Count + 1) /Root 1 0 R >>`nstartxref`n$xref`n%%EOF`n")
    [System.IO.File]::WriteAllText($path, $sb.ToString(), [System.Text.Encoding]::ASCII)
}

# 4. upload them through the load balancer, like a browser form would (multipart/form-data, field "file")
$keys = @()
for ($n = 1; $n -le $Count; $n++) {
    $file = Join-Path $tmp "invoice-$n.pdf"
    New-SamplePdf $file "Invoice $n of $Count - $(Get-Date -Format s)"
    $res = curl.exe -s -F "file=@$file;type=application/pdf" "$url/upload" | ConvertFrom-Json
    if (-not $res.key) { throw "upload $n failed: $($res | ConvertTo-Json -Compress)" }
    Write-Host ("  uploaded {0}  ->  {1}" -f (Split-Path $file -Leaf), $res.uri) -ForegroundColor Green
    $keys += $res.key
}

# 5. check in S3 directly (with MY credentials, not the app's)
$bucket = $who.bucket
Write-Host "`nIn S3 (aws s3api head-object):"
foreach ($k in $keys) {
    $h = aws s3api head-object --bucket $bucket --key $k --query "{type:ContentType,size:ContentLength,sse:ServerSideEncryption,source:Metadata.source}" --output json | ConvertFrom-Json
    Write-Host ("  {0}  {1} B  {2}  {3}  source={4}" -f $k, $h.size, $h.type, $h.sse, $h.source)
}

# 6. negative tests - these MUST fail
Write-Host "`nNegative tests (expected: rejected):"
$txt = Join-Path $tmp "not-a-pdf.pdf"
Set-Content -Path $txt -Value "hello, I am text" -Encoding ascii
$code = curl.exe -s -o NUL -w "%{http_code}" -F "file=@$txt" "$url/upload"
Write-Host "  text file renamed to .pdf -> HTTP $code (want 415)"
$code = curl.exe -s -o NUL -w "%{http_code}" "$url/download?key=../secret.txt"
Write-Host "  download outside uploads/  -> HTTP $code (want 400)"

Remove-Item -Recurse -Force $tmp
Write-Host "`nDone. Web page: $url" -ForegroundColor Cyan
