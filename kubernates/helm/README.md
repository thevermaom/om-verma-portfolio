# Helm: the Student app in two environments (dev + prod) with one chart and one pipeline

```
feature branch ──PR──→ develop ──push──→ pipeline ──→ helm upgrade -n dev  -f dev.yaml   → namespace dev
                       develop ──PR──→ main ──push──→ pipeline ──→ helm upgrade -n prod -f prod.yaml  → namespace prod
```

One chart (`student-app/`), two small settings files, one pipeline
([`.github/workflows/student-app-helm.yml`](../../.github/workflows/student-app-helm.yml)).
**The branch decides the environment** – a run from `develop` can never deploy to prod.

| | dev | prod |
|---|---|---|
| Branch | `develop` | `main` |
| Namespace | `dev` | `prod` |
| Values file | `student-app/dev.yaml` | `student-app/prod.yaml` |
| Helm release | `student-app` | `student-app` |
| Web pods | 1 | 2–4 (HPA at 60% CPU) |
| Database | own Postgres `student-app-postgres`, 1 GiB EBS | own Postgres `student-app-postgres`, 2 GiB EBS |
| DB password | AWS `om-eks/student-app/db-dev` | AWS `om-eks/student-app/db-prod` |
| PDF uploader | ✓ 1 pod, ALB `om-eks-pdf-dev`, role `om-eks-pdf-uploader-dev`, bucket `omverma-pdf-uploads-dev-430013478045` | off (`pdfUploader.enabled: false`) |

The original kubectl setup in namespace `om` (Deployment `web`, pipeline `student-app-ci.yml`) is untouched.

## How the values are combined

```
values.yaml   (ALL defaults)
   + dev.yaml  or  prod.yaml   (only the differences)
   + --set image.tag=helm-<sha7>   (from the pipeline)
   = the final settings  →  templates/  →  YAML for the cluster
```

See it without deploying:
```powershell
cd A:\Resume\kubernates\helm
helm template student-app student-app -n dev  -f student-app/dev.yaml
helm template student-app student-app -n prod -f student-app/prod.yaml
```

## Folder

```
kubernates/helm/
├── README.md
├── environments/                       ONE-TIME setup by an admin (kubectl apply -f environments/)
│   ├── 00-namespaces.yaml              namespaces dev + prod
│   ├── 01-cluster-secretstore.yaml     ClusterSecretStore aws-secrets-envs (only dev + prod may use it)
│   └── 02-db-externalsecrets.yaml      Secret db-secret in dev and prod ← AWS Secrets Manager
└── student-app/                        THE CHART
    ├── Chart.yaml                      name, chart version, appVersion
    ├── values.yaml                     ALL default settings
    ├── dev.yaml                        dev differences: 1 pod, own Postgres, PDF uploader ON → dev role + bucket
    ├── prod.yaml                       prod differences: HPA 2–4, more CPU, own Postgres 2 GiB, PDF uploader OFF
    └── templates/
        ├── _helpers.tpl                names + labels (component = web / postgres / pdf-uploader)
        ├── pdf-uploader.yaml           ServiceAccount (IRSA) + Deployment + Service + Ingress (ALB) – if pdfUploader.enabled
        ├── deployment.yaml             web pods (wait-for-db, envFrom db-config + db-secret, probe, preStop)
        ├── service.yaml                student-app:80 → web pods :8000
        ├── db-configmap.yaml           db-config (DB_HOST, DB_NAME …) – if database.createConfigMap
        ├── postgres.yaml               Postgres StatefulSet + Service + EBS disk – if postgres.enabled
        ├── hpa.yaml                    if autoscaling.enabled (prod)
        └── ingress.yaml                if ingress.enabled (off: it would make a new ALB)
```

**PDF uploader** (`pdfUploader:` in values.yaml, **on in dev only**): a 2nd image (`kubernates/pdf-uploader`) with a public
upload endpoint on its own ALB. Its pods write to S3 through an IAM role for the ServiceAccount (IRSA). Role and bucket
are made by Terraform (`terraform/eks-s3-upload`, `var.environments = ["dev"]`; add "prod" to get a separate prod role + bucket).
The pipeline builds both images with the same `helm-<sha7>` tag. Walkthrough: [../pdf-uploader/README.md](../pdf-uploader/README.md).

Why is the Secret not in the chart? The password must never be in Git. External Secrets copies it from
AWS Secrets Manager into each namespace. The chart only **uses** `db-secret`.
Why are the namespaces not in the chart? The pipeline's role may only work **inside** dev/prod/om – it cannot
create namespaces. An admin creates them once.

## The pipeline

| Event | lint | build | deploy |
|---|---|---|---|
| PR into `develop` or `main` | ✓ (dev.yaml **and** prod.yaml) | – | – |
| push / merge to `develop` | ✓ | ✓ `helm-<sha7>` | ✓ → **dev** |
| push / merge to `main` | ✓ | ✓ `helm-<sha7>` | ✓ → **prod** |
| Run workflow by hand, branch + `image_tag` | ✓ | – | ✓ that tag → dev or prod (by branch) |

Runs when `kubernates/helm/**`, `kubernates/student-app/**` or the workflow file changes.
Deploy = `helm upgrade --install student-app … -n <env> -f <env>.yaml --set image.tag=… --rollback-on-failure --timeout 6m`:
if the new pods are not ready in time, Helm rolls back to the last good revision by itself.

## One-time setup (done on 7 Dec 2026)

```powershell
# 1. AWS: both GitHub roles trust main AND develop (kubernates/cicd/iam/trust-policy.json)
cd A:\Resume\kubernates\cicd\iam
aws iam update-assume-role-policy --role-name github-actions-ecr-push   --policy-document file://trust-policy.json
aws iam update-assume-role-policy --role-name github-actions-eks-deploy --policy-document file://trust-policy.json

# 2. AWS: the deploy role may edit om, dev and prod (and nothing else)
aws eks associate-access-policy --cluster-name om-eks --region ap-south-1 `
  --principal-arn arn:aws:iam::430013478045:role/github-actions-eks-deploy `
  --policy-arn arn:aws:eks::aws:cluster-access-policy/AmazonEKSEditPolicy `
  --access-scope type=namespace,namespaces=om,dev,prod

# 3. AWS: one random DB password per environment ({"DB_PASSWORD":"..."}), never in Git
aws secretsmanager create-secret --region ap-south-1 --name om-eks/student-app/db-dev  --secret-string file://dev.json
aws secretsmanager create-secret --region ap-south-1 --name om-eks/student-app/db-prod --secret-string file://prod.json

# 4. Cluster: namespaces, secret store, DB secrets
kubectl apply -f A:\Resume\kubernates\helm\environments\
kubectl get externalsecret -A          # dev/db-secret + prod/db-secret → SecretSynced, READY True

# 5. Git: the develop branch
git push origin main:develop
```

## Check, open, roll back

```powershell
helm list -A                                                   # student-app in dev and prod
kubectl get pods,hpa -n prod                                   # web pods + student-app-postgres-0
kubectl port-forward -n dev  svc/student-app 8081:80           # dev  → http://localhost:8081
kubectl port-forward -n prod svc/student-app 8082:80           # prod → http://localhost:8082
helm history student-app -n prod
helm rollback student-app <revision> -n prod
gh workflow run student-app-helm.yml --ref main -f image_tag=helm-abc1234   # redeploy an old image to prod
```

## Remove

```powershell
helm uninstall student-app -n dev; helm uninstall student-app -n prod
kubectl delete pvc -n dev  data-student-app-postgres-0         # the DB disks are KEPT by helm uninstall
kubectl delete pvc -n prod data-student-app-postgres-0
kubectl delete -f A:\Resume\kubernates\helm\environments\       # secrets, store, namespaces
aws secretsmanager delete-secret --region ap-south-1 --secret-id om-eks/student-app/db-dev  --recovery-window-in-days 7
aws secretsmanager delete-secret --region ap-south-1 --secret-id om-eks/student-app/db-prod --recovery-window-in-days 7
```

## Next steps (real world)

- GitHub **environment** `prod` with "required reviewers" → a person must approve before prod deploys.
  (It changes the OIDC subject to `…:environment:prod`, so the trust policy must list that instead of the branch.)
- **Build once, promote:** deploy to prod the exact image tested in dev instead of building again from main.
- Branch protection: only merge to `main` through a PR from `develop` with a green lint.
