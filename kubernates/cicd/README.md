# CI/CD: build the Student app, push it to Amazon ECR, deploy it to EKS

Every push to `main` that changes `kubernates/student-app/` builds a new Docker image, pushes it to ECR
tagged with the short commit id (**CI**), then rolls it out to the `web` Deployment on EKS `om-eks` (**CD**).

```
git push ─→ job 1 build-and-push ─OIDC→ role github-actions-ecr-push ─→ docker build ─→ ECR student-app:<sha7>
         └→ job 2 deploy          ─OIDC→ role github-actions-eks-deploy ─→ kubectl set image (namespace om)
                                          → rolling update 3 pods, one at a time (maxSurge 1, maxUnavailable 0)
                                          → kubectl rollout status (wait up to 180 s) → failed? kubectl rollout undo
```

### CD pieces

| Piece | Where | What it does |
|---|---|---|
| Job `deploy` | `.github/workflows/student-app-ci.yml` | runs after a successful build (or alone with a hand-given tag) |
| IAM role | `github-actions-eks-deploy` · trust `iam/trust-policy.json` | same rule: this repo, branch `main` or `develop` (develop added for the Helm dev environment, `../helm/README.md`) |
| IAM permission | `iam/eks-deploy-policy.json` | only `eks:DescribeCluster` on om-eks (to build the kubeconfig) |
| EKS access entry | om-eks → Access → `github-actions-eks-deploy` | Kubernetes rights: **AmazonEKSEditPolicy, namespaces `om`, `dev`, `prod` only** (dev/prod for the Helm pipeline) |
| Rolling strategy | `eks/manifests/05-web-deployment.yaml` | `maxSurge: 1`, `maxUnavailable: 0`, `minReadySeconds: 5` → zero downtime |
| Repo variable | `AWS_EKS_DEPLOY_ROLE_ARN` | which role the deploy job uses |

Set up again:
```powershell
cd A:\Resume\kubernates\cicd\iam
aws iam create-role --role-name github-actions-eks-deploy --assume-role-policy-document file://trust-policy.json
aws iam put-role-policy --role-name github-actions-eks-deploy --policy-name eks-describe-om-eks --policy-document file://eks-deploy-policy.json
aws eks create-access-entry --cluster-name om-eks --region ap-south-1 --principal-arn arn:aws:iam::430013478045:role/github-actions-eks-deploy --type STANDARD
aws eks associate-access-policy --cluster-name om-eks --region ap-south-1 --principal-arn arn:aws:iam::430013478045:role/github-actions-eks-deploy `
  --policy-arn arn:aws:eks::aws:cluster-access-policy/AmazonEKSEditPolicy --access-scope type=namespace,namespaces=om,dev,prod
gh variable set AWS_EKS_DEPLOY_ROLE_ARN --body "arn:aws:iam::430013478045:role/github-actions-eks-deploy" --repo thevermaom/om-verma-portfolio
```
(`create-access-entry` right after `create-role` may say "invalid principal": wait ~10 s and retry.)

### Zero downtime behind the ALB (tested)

The first CD run worked, but a probe every second saw **16 of 74 requests fail** during the rollout:
Kubernetes was fine, the **ALB** lagged behind. Three fixes, then **98 / 98 requests OK** during a full rollout (52 s):

| Problem | Fix | Where |
|---|---|---|
| New pod "Ready" before the ALB has registered and health-checked it → rollout removes old pods too early | **Pod readiness gate**: pod is Ready only when the ALB target is healthy | label `elbv2.k8s.aws/pod-readiness-gate-inject: enabled` on namespace `om` (`eks/manifests/00-namespace.yaml`) |
| Old pod exits at once, ALB still sends it requests for a few seconds → 502/504 | `preStop: sleep 15` + `terminationGracePeriodSeconds: 45` | `05-web-deployment.yaml` |
| ALB keeps a removed pod in "draining" for 300 s, health checks every 15 s | `deregistration_delay=30`, health check every 5 s (timeout 3 s, must be < interval), healthy after 2 | annotations in `07-ingress.yaml` |

Check: `kubectl get pods -n om -l app=web -o custom-columns=POD:.metadata.name,GATES:.spec.readinessGates[*].conditionType`
(gates appear only on pods created after the namespace label).

### Deploy or roll back by hand

```powershell
gh workflow run student-app-ci.yml -f image_tag=0af1df0     # deploy an existing image (no build)
kubectl rollout history deployment/web -n om                # versions, with "CD <sha> run <id>" notes
kubectl rollout undo deployment/web -n om                   # back to the previous version
kubectl get deploy web -n om -o jsonpath="{.spec.template.spec.containers[0].image}"   # what runs now
```
⚠️ `05-web-deployment.yaml` still says `student-app:1.0`. Applying it by hand rolls the cluster back to 1.0.

---

## CI part

```
developer ──git push──→ GitHub ──Actions: student-app-ci.yml──→ OIDC token ──→ AWS IAM role github-actions-ecr-push
                                                                     │
                     docker build (kubernates/student-app) ──push──→ ECR 430013478045.dkr.ecr.ap-south-1.amazonaws.com/student-app:<sha7>
```

| Piece | Where | What it does |
|---|---|---|
| Workflow | `.github/workflows/student-app-ci.yml` | checkout → AWS login (OIDC) → ECR login → `docker build` → push `:<sha7>` |
| OIDC provider | AWS IAM: `token.actions.githubusercontent.com` | lets AWS trust GitHub's short-lived login tokens – **no access keys stored** |
| IAM role | `github-actions-ecr-push` · trust `iam/trust-policy.json` | only repo `thevermaom/om-verma-portfolio`, branch `main` or `develop` may use it |
| Permission | inline policy `iam/ecr-push-policy.json` | ECR login + push to **student-app only** |
| Repo variable | GitHub → Settings → Secrets and variables → Actions → Variables: `AWS_ECR_ROLE_ARN` | tells the workflow which role to use |

## Set up again from scratch (one time)

```powershell
cd A:\Resume\kubernates\cicd\iam
aws iam create-open-id-connect-provider --url https://token.actions.githubusercontent.com --client-id-list sts.amazonaws.com
aws iam create-role --role-name github-actions-ecr-push --assume-role-policy-document file://trust-policy.json
aws iam put-role-policy --role-name github-actions-ecr-push --policy-name ecr-push-student-app --policy-document file://ecr-push-policy.json
gh variable set AWS_ECR_ROLE_ARN --body "arn:aws:iam::430013478045:role/github-actions-ecr-push" --repo thevermaom/om-verma-portfolio
```

## Use it

| Want | Do |
|---|---|
| Build automatically | change anything in `kubernates/student-app/`, commit, `git push` |
| Build by hand | GitHub → **Actions** → *student-app CI (build & push to ECR)* → **Run workflow**, or `gh workflow run student-app-ci.yml` |
| Watch it | `gh run watch` or the Actions tab |
| See the images | `aws ecr list-images --region ap-south-1 --repository-name student-app` |
| Use a new image on EKS (until CD exists) | put the new tag in `eks/manifests/05-web-deployment.yaml` → `kubectl apply -f eks/manifests/05-web-deployment.yaml` |

## Why OIDC instead of access keys

| Access keys in GitHub secrets | OIDC role |
|---|---|
| long-lived password, works from anywhere if leaked | token lives ~1 hour and works only for this repo + branch |
| you rotate it by hand | nothing to rotate |
| usually too many permissions | push to one ECR repo only |

## Troubleshooting

| You see | Fix |
|---|---|
| `Could not assume role` / `Not authorized to perform sts:AssumeRoleWithWebIdentity` | the token's `sub` doesn't match the trust policy. This repo uses GitHub's **immutable** subject format: `repo:thevermaom@125112323/om-verma-portfolio@1455006291:ref:refs/heads/main` (owner and repo IDs included). Check with `gh api repos/thevermaom/om-verma-portfolio/actions/oidc/customization/sub`, or see the real value in CloudTrail → `AssumeRoleWithWebIdentity`. Also: other branches are not allowed, and `permissions: id-token: write` must be set |
| `Credentials could not be loaded` | repo variable `AWS_ECR_ROLE_ARN` missing → `gh variable list` |
| `denied: … not authorized to perform ecr:InitiateLayerUpload` | pushing to a repo other than `student-app` → check `ECR_REPOSITORY` |
| workflow did not start | the push changed no file under `kubernates/student-app/` → run it by hand |
| deploy: `the server has asked for the client to provide credentials` / `Unauthorized` | EKS access entry for `github-actions-eks-deploy` missing → `aws eks list-access-entries --cluster-name om-eks --region ap-south-1` |
| deploy: `… is forbidden: User … cannot patch resource "deployments" … in the namespace "…"` | the access policy is scoped to namespace `om` only (on purpose) |
| deploy: `rollout status … exceeded its progress deadline` / timed out | new pods not ready (image pull error, crash, readiness probe) → job rolls back; see `kubectl describe pod -n om` |
| deploy job fails to assume role after adding `environment:` | environments change the OIDC subject to `…:environment:<name>` → add that subject to the trust policy |
