# CI: build the Student app and push it to Amazon ECR

Step 1 of the delivery pipeline. Every push to `main` that changes `kubernates/student-app/` builds a new
Docker image and pushes it to ECR, tagged with the short commit id. Deploying it to EKS (CD) is the next step.

```
developer ──git push──→ GitHub ──Actions: student-app-ci.yml──→ OIDC token ──→ AWS IAM role github-actions-ecr-push
                                                                     │
                     docker build (kubernates/student-app) ──push──→ ECR 430013478045.dkr.ecr.ap-south-1.amazonaws.com/student-app:<sha7>
```

| Piece | Where | What it does |
|---|---|---|
| Workflow | `.github/workflows/student-app-ci.yml` | checkout → AWS login (OIDC) → ECR login → `docker build` → push `:<sha7>` |
| OIDC provider | AWS IAM: `token.actions.githubusercontent.com` | lets AWS trust GitHub's short-lived login tokens – **no access keys stored** |
| IAM role | `github-actions-ecr-push` · trust `iam/trust-policy.json` | only repo `thevermaom/om-verma-portfolio`, branch `main` may use it |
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
