# Logging: pod logs → Loki → Grafana (om-eks)

Every container log line in the cluster goes to **Loki** and is searchable in **Grafana** for 7 days. Grafana also has a ready-made dashboard
for the [PDF uploader](../pdf-uploader/README.md), which shows that the pod can reach its S3 bucket.

```
 every node (DaemonSet)                      namespace logging
┌──────────────────────────────┐     push    ┌──────────────┐   LogQL   ┌──────────────────────────┐
│ /var/log/pods/*/*.log ─► Alloy├────────────►│ loki-0       │◄──────────┤ Grafana                  │◄── kubectl port-forward
│ (same files kubectl logs reads)│            │ 10 GiB gp3   │           │ datasource + dashboard   │    localhost:3000
└──────────────────────────────┘             │ 7-day retention          │ provisioned from git     │
                                             └──────────────┘           └──────────────────────────┘
```

| Part | Chart (version) | Values | What it does |
|---|---|---|---|
| Loki | `grafana-community/loki` 21.6.6 (Loki 3.7) | [loki-values.yaml](loki-values.yaml) | One "Monolithic" pod, files on its own EBS disk, logs deleted after 7 days |
| Alloy | `grafana/alloy` 1.16.0 | [alloy-values.yaml](alloy-values.yaml) | One pod per node: finds the node's pods, adds labels, tails their log files, drops health-check lines, pushes to Loki |
| Grafana | `grafana-community/grafana` 14.7.1 (Grafana 13) | [grafana-values.yaml](grafana-values.yaml) | UI. Loki datasource and dashboards come from git, so Grafana has no disk |
| Dashboard | ConfigMap `dashboard-pdf-uploader` | [dashboards/pdf-uploader.json](dashboards/pdf-uploader.json) | Loaded by Grafana's sidecar (label `grafana_dashboard=1`) |

Promtail is not used because it is end-of-life. Alloy replaces it.
The Loki and Grafana OSS charts moved from `grafana/…` to `grafana-community/…`. `grafana/loki` is now the Enterprise Logs chart.

## Install / update / remove

```powershell
cd A:\Resume\kubernates\logging
.\install.ps1              # safe to re-run (helm upgrade --install + kubectl apply)
.\install.ps1 -Uninstall   # removes the releases, the Loki disk (logs are lost), the namespace, the PriorityClass
```

Cost: the 10 GiB gp3 disk (about $0.9/month) plus about 0.3 vCPU and 0.7 GiB of requests on the existing nodes. There is no load balancer.

## Open Grafana

```powershell
kubectl port-forward -n logging svc/grafana 3000:80
# password for user admin (random, made by the chart, never in git):
[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((kubectl get secret -n logging grafana -o jsonpath="{.data.admin-password}")))
```

→ http://localhost:3000 → **Dashboards → om-eks → PDF uploader – S3 access & logs**

| Panel | Query idea |
|---|---|
| S3 access check OK / FAILED | count of the app's startup self-check lines (2 per pod start: one per gunicorn worker) |
| PDFs uploaded to S3 / by source | `uploaded s3://…` lines, `regexp` → `source` = upload / simulate |
| AWS call errors | `AWS call failed` (boto3 error → HTTP 502) |
| HTTP requests by status | gunicorn access log parsed by `regexp` |
| Uploaded files | table: time, source, S3 key, bytes, pod |
| All logs | free-text filter (`$search`) |

Any other app: **Explore** (or **Drilldown → Logs**) → Loki, for example:

```logql
{namespace="dev", container="pdf-uploader"}                       # one container
{namespace="prod", app="student-app", component="web"} |= "error"  # the prod web pods, lines containing "error"
{namespace="dev", container="pdf-uploader"} |~ "S3 access check"   # the S3 proof
```

Labels on every stream: `cluster, namespace, pod, container, node, app, component, service_name, stream (stdout/stderr), filename`.

## Verifying S3 access from the logs

The uploader ([app.py](../pdf-uploader/app.py), image `pdf-uploader:1.1`) runs a self-check when it starts. Using its IRSA role it lists `uploads/`, puts
`uploads/_selfcheck/<pod>.txt`, then heads that object, and logs the result:

```
INFO [pid 8] S3 access check OK: identity=arn:aws:sts::430013478045:assumed-role/om-eks-pdf-uploader-dev/botocore-session-… bucket=omverma-pdf-uploads-dev-430013478045 list=ok put=ok head=ok key=uploads/_selfcheck/student-app-pdf-uploader-….txt sse=AES256
INFO [pid 7] uploaded s3://omverma-pdf-uploads-dev-430013478045/uploads/2026/12/08/2bd6b612-invoice-1.pdf (611 bytes, upload)
```

On failure the line is `ERROR … S3 access check FAILED at s3:PutObject: … AccessDenied …`, which names the step that failed. The app keeps running.

```powershell
kubectl logs -n dev deploy/student-app-pdf-uploader | Select-String "S3 access check|uploaded s3://|AWS call failed"
```

### Result on 8 Dec 2026

| Check | Result |
|---|---|
| `kubectl logs`: S3 access check (both workers) | `OK … assumed-role/om-eks-pdf-uploader-dev … list=ok put=ok head=ok sse=AES256` ✅ |
| `simulate-upload.ps1 -Count 3` + `/simulate?count=2` | 5 × `uploaded s3://…`, objects confirmed with `head-object` ✅ |
| Same lines in Loki (`/loki/api/v1/query_range`) | all present, labels `namespace=dev container=pdf-uploader component=pdf-uploader` ✅ |
| `/healthz` lines stored in Loki | none (dropped by Alloy) ✅ |
| Grafana → Loki datasource health | "Data source successfully connected" ✅ |
| Dashboard panel "S3 access check OK" through Grafana | 2 ✅ |

## Grafana Cloud: every PDF upload → Prometheus + Loki

The same Alloy DaemonSet also sends data to the Grafana Cloud stack **https://orangeelephant1089.grafana.net**:

```
 pdf-uploader pod                                  Alloy (on the pod's node)                Grafana Cloud
 ┌───────────────────────────────┐  scrape 30 s   ┌──────────────────────────┐  remote_write  ┌────────────┐
 │ GET /metrics                  ├───────────────►│ prometheus.scrape        ├───────────────►│ Prometheus │
 │   pdf_uploads_total{…} +1     │                │                          │                └────────────┘
 │ stdout: "uploaded s3://… "    ├───────────────►│ loki.process (pdf-uploader only) ──────────►│ Loki       │
 └───────────────────────────────┘  /var/log/pods └──────────────────────────┘     push       └────────────┘
```

* **Metrics:** pods with the annotation `prometheus.io/scrape: "true"` (set in the chart's [pdf-uploader.yaml](../helm/student-app/templates/pdf-uploader.yaml)) are scraped by the Alloy on their node. The metrics are listed in [pdf-uploader/README.md](../pdf-uploader/README.md#metrics-metrics).
* **Logs:** only the `pdf-uploader` container goes to Grafana Cloud, which keeps the free tier safe. Local Loki still gets every pod. To send every pod, delete the `stage.match` in `loki.process "grafana_cloud"`.
* Every series and stream has the label `cluster="om-eks"`. The older kind setup ([monitoring/11-grafana-cloud.yaml](../monitoring/11-grafana-cloud.yaml)) used `kind-learn`.

### Setup (one time)

1. On grafana.com, open **My Account → stack orangeelephant1089**:
   * **Prometheus → Details**: copy the *Remote Write Endpoint* and the *Username / Instance ID*.
   * **Loki → Details**: copy the *URL* (add `/loki/api/v1/push`) and the *User*.
   * **Access Policies**: create a policy with scopes `metrics:write` and `logs:write`, then add a token (`glc_…`).
2. Put them in the shell and run the installer. It creates Secret `logging/grafana-cloud` (not in git) and restarts Alloy:

   ```powershell
   $env:GC_PROM_URL  = "https://prometheus-prod-XX-prod-ap-south-1.grafana.net/api/prom/push"
   $env:GC_PROM_USER = "<instance id>"
   $env:GC_LOKI_URL  = "https://logs-prod-XXX.grafana.net/loki/api/v1/push"
   $env:GC_LOKI_USER = "<user id>"
   $env:GC_TOKEN     = "glc_…"
   cd A:\Resume\kubernates\logging; .\install.ps1
   ```
3. Push the app to `develop`. The pipeline builds the new image with `/metrics`, and the chart adds the scrape annotations.
4. Dashboard: in Grafana Cloud, create a **service account** (role Editor) and a token (`glsa_…`), then run:

   ```powershell
   $env:GRAFANA_SA_TOKEN = "glsa_…"
   A:\Resume\kubernates\grafana-cloud\push-dashboards.ps1
   ```
   You can also import [grafana-cloud/pdf-uploader-dashboard.json](../grafana-cloud/pdf-uploader-dashboard.json) by hand under **Dashboards → New → Import**.

### Check it

```powershell
A:\Resume\kubernates\pdf-uploader\simulate-upload.ps1 -Count 3
```

Grafana Cloud → **Dashboards → om-eks → PDF uploader – uploads (Prometheus + Loki)**: *PDFs uploaded* goes up by 3 within about 30 s, three green
markers appear on the graphs, and the *Uploaded files* table lists the keys. In **Explore**:

```promql
sum by (source, result) (increase(pdf_uploads_total{cluster="om-eks"}[15m]))
```
```logql
{cluster="om-eks", container="pdf-uploader"} |= "uploaded s3://"
```

| Problem | Fix |
|---|---|
| Alloy pods `CreateContainerConfigError` | Secret `logging/grafana-cloud` is missing. Set the `GC_*` variables and run `.\install.ps1` |
| `401` / `403` in `kubectl logs -n logging ds/alloy -c alloy` | wrong user ID or token, or the token is missing `metrics:write` / `logs:write`. Set new values and re-run `.\install.ps1` |
| No `pdf_uploads_total` but logs arrive | the uploader pod is still on an image without `/metrics`, or it has no `prometheus.io/*` annotations. Check `kubectl get pod -n dev -l app.kubernetes.io/component=pdf-uploader -o yaml` |

## Notes / troubleshooting

| What I see | Why / fix |
|---|---|
| An Alloy pod stays `Pending` with "Too many pods" | t3.medium allows 17 pods per node. Alloy has PriorityClass `log-agent` (first in the queue, `preemptionPolicy: Never`, so it never evicts anything) and gets the next free slot. To free one by hand, delete a replica of a multi-replica Deployment on that node (on 8 Dec: one `om/web` pod) |
| No logs from one node | `kubectl logs -n logging ds/alloy -c alloy` or the Alloy UI: `kubectl port-forward -n logging <alloy-pod> 12345` |
| Health checks wanted after all | remove the `stage.drop` block in alloy-values.yaml → `.\install.ps1` |
| Grafana edits disappear | intended. Change `dashboards/*.json` and re-run `.\install.ps1` |
| Loki disk full | `kubectl exec -n logging loki-0 -c loki -- df -h /var/loki`. Lower `retention_period` or raise `singleBinary.persistence.size` |
