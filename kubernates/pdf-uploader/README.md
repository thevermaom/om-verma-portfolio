# PDF uploader: ALB endpoint → pod → S3 in DEV, using IRSA (IAM role made by Terraform)

Part of the **student-app Helm chart** ([templates/pdf-uploader.yaml](../helm/student-app/templates/pdf-uploader.yaml)).
It's switched on in [dev.yaml](../helm/student-app/dev.yaml) only; [prod.yaml](../helm/student-app/prod.yaml) has
`pdfUploader.enabled: false`. It's deployed by the normal pipeline ([student-app-helm.yml](../../.github/workflows/student-app-helm.yml)) on pushes to `develop`.

```
                     ┌─ namespace dev ───────────────────────────────┐
my IP ──► ALB om-eks-pdf-dev ──► pods (SA student-app-pdf-uploader) ──┼─IRSA─► role om-eks-pdf-uploader-dev ─► S3 omverma-pdf-uploads-dev-430013478045
                     └───────────────────────────────────────────────┘
```

There are **no AWS keys** anywhere. The role trusts **only** `system:serviceaccount:dev:student-app-pdf-uploader`
and may only list, put and get under `uploads/` in its bucket.

| | dev |
|---|---|
| Branch | `develop` |
| Uploader pods | 1 |
| ALB | `om-eks-pdf-dev` |
| IAM role | `om-eks-pdf-uploader-dev` |
| S3 bucket | `omverma-pdf-uploads-dev-430013478045` |

> **Adding prod later:** in `terraform/eks-s3-upload/variables.tf` set `environments = ["dev", "prod"]` and run `terraform apply`.
> That creates `om-eks-pdf-uploader-prod` plus its own bucket, trusting only the `prod` namespace. Then, in prod.yaml, set
> `pdfUploader.enabled: true` with the prod role ARN, bucket and ALB name `om-eks-pdf-prod`. This was tested on 8 Dec:
> dev pods could not write to the prod bucket or use the prod role (AccessDenied).

| Part | Where | Made by |
|---|---|---|
| S3 bucket (private, SSE-S3, HTTPS-only, uploads expire after 30 days) | [terraform/eks-s3-upload/s3.tf](../../terraform/eks-s3-upload/s3.tf) | Terraform (`for_each` over `var.environments` = dev) |
| IAM role: trust policy + S3 policy | [terraform/eks-s3-upload/iam.tf](../../terraform/eks-s3-upload/iam.tf) | Terraform (`for_each` over `var.environments` = dev) |
| ECR repository `pdf-uploader` (shared) | [terraform/eks-s3-upload/ecr.tf](../../terraform/eks-s3-upload/ecr.tf) | Terraform |
| Flask app + Dockerfile | `kubernates/pdf-uploader/` (this folder) | pipeline (`pdf-uploader:helm-<sha7>`) |
| ServiceAccount (role annotation), Deployment, Service, Ingress (ALB) | [student-app/templates/pdf-uploader.yaml](../helm/student-app/templates/pdf-uploader.yaml) | Helm |
| Role ARN + bucket | `pdfUploader:` in dev.yaml | me (from `terraform output`) |
| Pipeline may push to the `pdf-uploader` repo | [cicd/iam/ecr-push-policy.json](../cicd/iam/ecr-push-policy.json) | `aws iam put-role-policy` |

## The IRSA chain

1. **eksctl** created the cluster's OIDC provider (`iam.withOIDC: true` in [eks/cluster.yaml](../eks/cluster.yaml)). Terraform only *looks it up*.
2. **Terraform** creates the role. The trust policy only accepts a token when **all three** match:
   `iss` = om-eks's issuer, `sub` = `system:serviceaccount:dev:student-app-pdf-uploader`, and `aud` = `sts.amazonaws.com`.
3. **Helm** creates ServiceAccount `student-app-pdf-uploader` with `eks.amazonaws.com/role-arn` = the dev role (from dev.yaml).
4. **EKS** injects `AWS_ROLE_ARN` + `AWS_WEB_IDENTITY_TOKEN_FILE` into the pods.
5. **boto3** calls `sts:AssumeRoleWithWebIdentity` by itself. The keys last about 1 hour and boto3 renews them.

> ⚠️ Names are written in two places: Terraform `var.environments` / `var.service_account` and the Helm namespace /
> `<release>-pdf-uploader`. If you rename the release, change `var.service_account` too.

## App endpoints

| Method + path | What it does |
|---|---|
| `GET /` | web page: upload form, "simulate" button, latest uploads (click = presigned download) |
| `POST /upload` | multipart field `file`; must really be a PDF (starts with `%PDF-`, else 415); max 10 MB (413) |
| `POST /simulate?count=N` | the app generates N (1–20) sample PDFs itself and uploads them |
| `GET /files` | JSON list of `uploads/` |
| `GET /download?key=uploads/…` | redirect to a 5-minute presigned S3 URL |
| `POST /delete` (field `key=uploads/…`) | the **Delete** button: deletes the PDF from S3 for good (no versioning). Missing file → 404, key outside `uploads/` → 400 |
| `GET /whoami` | the pod's AWS identity → `assumed-role/om-eks-pdf-uploader-<env>/…` |
| `GET /healthz` | probe + ALB health check (no AWS call) |
| `GET /metrics` | Prometheus metrics of both gunicorn workers, summed (scraped by Alloy → Grafana Cloud) |

### Metrics (`/metrics`)

| Metric | Labels | Meaning |
|---|---|---|
| `pdf_uploads_total` | `source` = upload / simulate, `result` = ok / no_file / not_pdf / too_large / s3_error | one +1 per upload attempt |
| `pdf_upload_size_bytes` (histogram) | `source` | size of each PDF stored in S3 |
| `pdf_upload_duration_seconds` (histogram) | `source` | time of the S3 `PutObject` call |
| `pdf_uploader_s3_check_ok` | none | 1 = the startup S3 self-check passed in every running worker |
| `pdf_deletes_total` | `result` = ok / not_found / bad_key / s3_error | one +1 per click on Delete (log line: `deleted s3://… (<n> bytes)`) |

gunicorn runs 2 worker processes, so the app uses prometheus_client's multiprocess mode. Each worker writes its numbers to
`$PROMETHEUS_MULTIPROC_DIR` (`/tmp/prometheus`, emptied by [gunicorn.conf.py](gunicorn.conf.py) at start), and `/metrics` adds them up.

## One-time setup (done 8 Dec 2026)

```powershell
$env:AWS_PROFILE = "terraform"

# 1. AWS: bucket + role for dev, ECR repo (own state: s3://omverma-tfstate/resume/eks-s3-upload.tfstate)
cd A:\Resume\terraform\eks-s3-upload
terraform init
terraform plan
terraform apply
terraform output        # role_arns + bucket_names → already in dev.yaml (pdfUploader:)

# 2. AWS: the pipeline's ECR role may also push to pdf-uploader
aws iam put-role-policy --role-name github-actions-ecr-push --policy-name ecr-push-student-app `
  --policy-document file://A:/Resume/kubernates/cicd/iam/ecr-push-policy.json
```

Namespace dev already exists ([environments/00-namespaces.yaml](../helm/environments/00-namespaces.yaml)).
The uploader needs no Secret, because IRSA replaces keys.

## Deploy

**Normal way: the pipeline.** A push to `develop` builds `student-app:helm-<sha7>` **and** `pdf-uploader:helm-<sha7>`,
then runs `helm upgrade … -n dev -f dev.yaml --set image.tag=helm-<sha7>` (one tag for both).
A merge to `main` still deploys prod, but prod.yaml has the uploader off, so prod gets the web app only.

**By hand** (as done on 8 Dec, before the pipeline had built a `pdf-uploader:helm-…` image):

```powershell
# image (Windows PowerShell 5.1: pipe the password through cmd – a PS pipe breaks it → 400 Bad Request)
$reg = "430013478045.dkr.ecr.ap-south-1.amazonaws.com"
cmd /c "aws ecr get-login-password --region ap-south-1 | docker login --username AWS --password-stdin $reg"
docker build --platform linux/amd64 -t "$reg/pdf-uploader:1.0" A:\Resume\kubernates\pdf-uploader
docker push "$reg/pdf-uploader:1.0"

# keep dev's CURRENT web tag (helm get values student-app -n dev) and pin the uploader to 1.0
cd A:\Resume
helm upgrade --install student-app kubernates/helm/student-app -n dev -f kubernates/helm/student-app/dev.yaml `
  --set image.tag=helm-fa1bd4c --set pdfUploader.image.tag=1.0 --rollback-on-failure --timeout 6m
```

The next pipeline run does not pass `pdfUploader.image.tag`, so the uploader moves to `pdf-uploader:helm-<sha7>` automatically.

## Simulate uploads

```powershell
cd A:\Resume\kubernates\pdf-uploader
.\simulate-upload.ps1 -Count 3     # dev: laptop → ALB → pod → S3, then head-object + negative tests
```

or by hand:

```powershell
$alb = kubectl get ingress -n dev student-app-pdf-uploader -o jsonpath="{.status.loadBalancer.ingress[0].hostname}"
curl.exe http://$alb/whoami
curl.exe -X POST "http://$alb/simulate?count=3"
curl.exe -F "file=@C:\Users\me\Documents\some.pdf" http://$alb/upload
aws s3 ls s3://omverma-pdf-uploads-dev-430013478045/uploads/ --recursive
```

### Result on 8 Dec 2026

| Test | Result |
|---|---|
| `/whoami` | `assumed-role/om-eks-pdf-uploader-dev` ✅ |
| Uploads from the laptop through the ALB | in the dev bucket, `application/pdf`, `AES256` ✅ |
| Text file renamed `.pdf` / download outside `uploads/` | 415 / 400 ✅ |
| From the uploader pod: put in `other/`, delete in `uploads/`, list all buckets, list bucket root | all `AccessDenied` ✅ (least privilege) |

On 9 Dec 2026 the role also got `s3:DeleteObject` on `uploads/*`, for the Delete button. Deleting outside `uploads/` is still denied.
| a pod with ServiceAccount `default` in dev + a valid STS token → assume the dev role | `AccessDenied` ✅ |

## Proof in the logs (and in Grafana)

Since image `1.1`, each gunicorn worker checks S3 at startup (list → put `uploads/_selfcheck/<pod>.txt` → head) with the IRSA role and logs the result:

```powershell
kubectl logs -n dev deploy/student-app-pdf-uploader | Select-String "S3 access check|uploaded s3://|AWS call failed"
# INFO [pid 8] S3 access check OK: identity=arn:aws:sts::430013478045:assumed-role/om-eks-pdf-uploader-dev/… list=ok put=ok head=ok … sse=AES256
# INFO [pid 7] uploaded s3://omverma-pdf-uploads-dev-430013478045/uploads/2026/12/08/2bd6b612-invoice-1.pdf (611 bytes, upload)
```

The same lines go to Loki, where they are shown in the Grafana dashboard **PDF uploader – S3 access & logs** → [kubernates/logging/README.md](../logging/README.md).

Every upload also reaches **Grafana Cloud** (https://orangeelephant1089.grafana.net), as the `pdf_uploads_total` metric (Prometheus) and as the
`uploaded s3://…` line (Loki). Dashboard: **PDF uploader – uploads (Prometheus + Loki)**, one green marker per upload. Setup: [logging/README.md → Grafana Cloud](../logging/README.md#grafana-cloud-every-pdf-upload--prometheus--loki).

## Troubleshooting

| What I see | Fix |
|---|---|
| `/whoami` shows the **node** role or `role_from_env: null` | pod older than the SA annotation → `kubectl rollout restart deploy/student-app-pdf-uploader -n <env>` |
| `AccessDenied … AssumeRoleWithWebIdentity` | namespace / SA name ≠ Terraform `var.environments` / `var.service_account` |
| ALB URL times out | My IP changed → `pdfUploader.ingress.annotations.inbound-cidrs` in values.yaml → push / helm upgrade |
| `ImagePullBackOff` on the uploader | `pdf-uploader:<tag>` not in ECR → pipeline built only the web app? `aws ecr list-images --repository-name pdf-uploader --region ap-south-1` |
| Pipeline: `denied: … not authorized to perform ecr:InitiateLayerUpload … pdf-uploader` | step 2 of the one-time setup |

## Remove (the ALB costs ~$0.6/day)

```powershell
# pdfUploader.enabled: false in dev.yaml → push to develop (pipeline removes the pods + ALB om-eks-pdf-dev)
# then, after the ALB is gone:
cd A:\Resume\terraform\eks-s3-upload
terraform destroy       # bucket (incl. PDFs), role, ECR repo (incl. images)
```
