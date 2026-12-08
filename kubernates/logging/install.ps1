# =====================================================================================================
# install.ps1 – install / update the logging stack on om-eks:  Loki (store) + Alloy (ship) + Grafana (view)
# Safe to run again: every step is "upgrade --install" / "apply".
#
#   cd A:\Resume\kubernates\logging
#   .\install.ps1
#
# Needs: kubectl pointed at om-eks, helm.  Remove everything: .\install.ps1 -Uninstall
# =====================================================================================================
param([switch]$Uninstall)
$ErrorActionPreference = "Stop"
$ns = "logging"
Set-Location $PSScriptRoot

if ($Uninstall) {
    helm uninstall grafana alloy loki -n $ns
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

# 2. Alloy – one pod per node, tails /var/log/pods
helm upgrade --install alloy grafana/alloy --version 1.16.0 -n $ns -f alloy-values.yaml --wait --timeout 5m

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
