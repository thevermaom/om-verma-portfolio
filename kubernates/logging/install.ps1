# =====================================================================================================
# install.ps1 – install / update the logging stack on om-eks:  Loki (store) + Alloy (ship) + Grafana (view)
# Safe to run again: every step is "upgrade --install" / "apply".
#
#   cd A:\Resume\kubernates\logging
#   .\install.ps1
#
# Needs: kubectl pointed at om-eks, helm.  Remove everything: .\install.ps1 -Uninstall
#
# Grafana Cloud (Alloy also ships the PDF uploader's logs + metrics there): the FIRST time, or to change the
# token, set these 5 variables in the shell before running – they become Secret logging/grafana-cloud:
#   $env:GC_PROM_URL  = "https://prometheus-prod-XX-prod-ap-south-1.grafana.net/api/prom/push"
#   $env:GC_PROM_USER = "1234567"       # grafana.com → stack → Prometheus → Details → Username / Instance ID
#   $env:GC_LOKI_URL  = "https://logs-prod-XXX.grafana.net/loki/api/v1/push"
#   $env:GC_LOKI_USER = "1234567"       # grafana.com → stack → Loki → Details → User
#   $env:GC_TOKEN     = "glc_…"         # Access Policy token with scopes metrics:write + logs:write
# Later runs reuse the Secret already in the cluster.
# =====================================================================================================
param([switch]$Uninstall)
$ErrorActionPreference = "Stop"
$ns = "logging"
Set-Location $PSScriptRoot

if ($Uninstall) {
    helm uninstall grafana alloy loki -n $ns          # the namespace delete below also removes Secret grafana-cloud
    kubectl delete pvc -n $ns -l app.kubernetes.io/name=loki     # the 10 GiB EBS disk (logs are lost)
    kubectl delete namespace $ns
    kubectl delete priorityclass log-agent
    return
}

# chart repos (Loki + Grafana OSS charts moved to grafana-community; Alloy is still in grafana)
helm repo add grafana https://grafana.github.io/helm-charts --force-update | Out-Null
helm repo add grafana-community https://grafana-community.github.io/helm-charts --force-update | Out-Null
helm repo update grafana grafana-community

kubectl create namespace $ns --dry-run=client -o yaml | kubectl apply -f -

# high scheduling priority for the Alloy DaemonSet, but NEVER evicts other pods (see alloy-values.yaml)
@"
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata:
  name: log-agent
value: 1000000
preemptionPolicy: Never
globalDefault: false
description: "Log shipper DaemonSet: scheduled first, but never preempts running pods"
"@ | kubectl apply -f -

# 1. Loki – first, so Alloy has somewhere to push
helm upgrade --install loki grafana-community/loki --version 21.6.6 -n $ns -f loki-values.yaml --wait --timeout 10m

# 2a. Secret grafana-cloud for Alloy (from the GC_* variables, see the top of this file)
$gcVars = "GC_PROM_URL", "GC_PROM_USER", "GC_LOKI_URL", "GC_LOKI_USER", "GC_TOKEN"
$gcSet = @($gcVars | Where-Object { [Environment]::GetEnvironmentVariable($_) })
$secretUpdated = $false
if ($gcSet.Count -eq $gcVars.Count) {
    kubectl create secret generic grafana-cloud -n $ns `
        --from-literal=prom-url="$env:GC_PROM_URL" --from-literal=prom-user="$env:GC_PROM_USER" `
        --from-literal=loki-url="$env:GC_LOKI_URL" --from-literal=loki-user="$env:GC_LOKI_USER" `
        --from-literal=token="$env:GC_TOKEN" --dry-run=client -o yaml | kubectl apply -f -
    $secretUpdated = $true
} elseif ($gcSet.Count -gt 0) {
    throw "Only some Grafana Cloud variables are set ($($gcSet -join ', ')). Set all of: $($gcVars -join ', ')"
} else {
    if (-not (kubectl get secret grafana-cloud -n $ns -o name --ignore-not-found)) {
        throw "Secret $ns/grafana-cloud is missing and the GC_* variables are not set. See the top of install.ps1."
    }
}

# 2b. Alloy – one pod per node, tails /var/log/pods, scrapes /metrics, ships to Loki + Grafana Cloud
helm upgrade --install alloy grafana/alloy --version 1.16.0 -n $ns -f alloy-values.yaml --wait --timeout 5m
if ($secretUpdated) {
    # env variables from a Secret are read only when a pod STARTS → restart so a new token is used
    kubectl rollout restart daemonset/alloy -n $ns
    kubectl rollout status daemonset/alloy -n $ns --timeout 5m
}

# 3. dashboards: every dashboards/*.json → ConfigMap with label grafana_dashboard=1 (Grafana's sidecar loads it)
Get-ChildItem dashboards\*.json | ForEach-Object {
    $name = "dashboard-" + $_.BaseName
    kubectl create configmap $name -n $ns --from-file="$($_.Name)=$($_.FullName)" --dry-run=client -o yaml |
        kubectl label --local -f - grafana_dashboard=1 -o yaml |
        kubectl annotate --local -f - grafana_folder=om-eks -o yaml |
        kubectl apply -f -
}

# 4. Grafana
helm upgrade --install grafana grafana-community/grafana --version 14.7.1 -n $ns -f grafana-values.yaml --wait --timeout 5m

kubectl get pods -n $ns -o wide
Write-Host "`nGrafana:  kubectl port-forward -n $ns svc/grafana 3000:80   ->  http://localhost:3000  (user admin)" -ForegroundColor Cyan
Write-Host "Password: kubectl get secret -n $ns grafana -o jsonpath='{.data.admin-password}'  (base64-decode it)" -ForegroundColor Cyan
