# Student App on AWS EKS (in my own VPC)

The same Student Records website + PostgreSQL that runs on my laptop (kind), now on **AWS EKS**,
inside the VPC **`demo-vpc`** made by `A:\Resume\terraform`.

> ⚠️ **Costs about $5 / day** (EKS control plane $0.10/h + 2 × t3.medium + small EBS disk). **Not free tier.**
> Do **Step 10 (delete everything)** the same day.

The website is **not on the internet**. You open it from your laptop with **`kubectl port-forward`**:
no load balancer, no public URL, only someone with your AWS login can reach it.

```
your laptop                      AWS
localhost:8080 ──kubectl port-forward──→ EKS API ──→ Service web (06, ClusterIP) ──→ web pods ×3 (05)
                (encrypted, needs your AWS login)                                         │
                                         Service postgres (03) ←─────────────────────────┘
                                               └──→ postgres-0 (04) ──→ EBS disk (gp3)
      ┌──────────────────────── demo-vpc 10.0.0.0/16 (Mumbai) ───────────────────────────┐
      │  demo-public-subnet   10.0.1.0/24  ap-south-1a  │  demo-public-subnet-b 10.0.3.0/24  ap-south-1b │
      │      EC2 node 1 (t3.medium)                     │      EC2 node 2 (t3.medium)                     │
      └──────────────────────────────────────────────────────────────────────────────────┘
                         EKS control plane (the "brain") – run by AWS
```

## Laptop (kind) vs AWS (EKS)

| | Laptop | EKS |
|---|---|---|
| Brain (control plane) | `learn-control-plane` container | managed by AWS |
| Worker nodes | 2 Docker containers | 2 **EC2** servers |
| Network | Docker | **demo-vpc** public subnets |
| Website image | `kind load docker-image` | pushed to **ECR** |
| Database disk | StorageClass `standard` (laptop folder) | StorageClass **`gp3`** (real **EBS** disk) |
| Open the site | `localhost:30080` (NodePort) | `kubectl port-forward` → **localhost:8080** (Service stays ClusterIP) |

## Files

| File | What it is | Changed vs laptop? |
|---|---|---|
| `cluster.yaml` | the EKS cluster for **eksctl**: uses demo-vpc, 2 nodes, add-ons | new – **fill in 3 IDs** |
| `storageclass-gp3.yaml` | "menu" for EBS gp3 disks | new |
| `manifests/00-namespace.yaml` | namespace `om` | same |
| `manifests/01-db-configmap.yaml` | DB settings | same |
| ~~`manifests/02-db-secret.yaml`~~ | removed – the password is no longer in Git | replaced by 11 + 12 |
| `manifests/11-secretstore.yaml` | how to reach **AWS Secrets Manager** (IAM role via IRSA) | new – EKS only ("External Secrets" section) |
| `manifests/12-db-externalsecret.yaml` | copies the DB password from AWS into Secret `db-secret` | new – EKS only |
| `manifests/03-postgres-service.yaml` | stable name `postgres` | same |
| `manifests/04-postgres-statefulset.yaml` | database | `storageClassName: gp3` |
| `manifests/05-web-deployment.yaml` | website, 3 pods | image from **ECR** – **fill in account ID** |
| `manifests/06-web-service.yaml` | stable name `web` inside the cluster | `type: ClusterIP` (was NodePort) → open with port-forward |
| `manifests/07-ingress.yaml` | public URL through an AWS ALB, host + path rules | new – EKS only, needs the ALB controller ("ALB Ingress" section) |
| `manifests/08-website1.yaml` | Website 1: nginx, 2 pods, ClusterIP Service | new – reached via `/path1` or `website1.omverma.trade` |
| `manifests/09-website2.yaml` | Website 2: nginx, 2 pods, ClusterIP Service | new – reached via `/path2` or `website2.omverma.trade` |
| `../autoscaling/` | HPA (pods 3–10) + Cluster Autoscaler (nodes 1–3) + load test, with results | new – see `autoscaling/README.md` |
| `../istio/` | Istio service mesh: canary + blue-green with Gateway / VirtualService / DestinationRule, strict mTLS, with results | new – see `istio/README.md` (namespace `istio-demo`, own NLB) |
| `../../terraform/network.tf` | the VPC | public subnets tagged `kubernetes.io/role/elb = 1` (only needed if you later switch 06 to `LoadBalancer`; harmless) |

Why **public** subnets for the nodes? `demo-private-subnet` has no NAT gateway → nodes there could not download images.
Companies use private subnets + NAT gateway (~$1+/day more); public is fine for learning.

---

## Important commands (quick reference)

| Step | Command | What it does |
|---|---|---|
| Who am I in AWS | `aws sts get-caller-identity` | shows the account and user you're signed in as |
| Create the cluster | `eksctl create cluster -f eks/cluster.yaml` | builds EKS + 2 EC2 nodes in demo-vpc (~15 min) |
| Connect kubectl | `aws eks update-kubeconfig --region ap-south-1 --name om-eks` | lets kubectl talk to the EKS cluster |
| Which cluster | `kubectl config current-context` | EKS (`…om-eks…`) or laptop (`kind-learn`)? |
| Nodes | `kubectl get nodes -o wide` | the 2 EC2 worker nodes and their VPC IPs (10.0.1.x / 10.0.3.x) |
| Image repo | `aws ecr create-repository --repository-name student-app --region ap-south-1` | creates the image store in AWS |
| ECR login | `$pw = aws ecr get-login-password --region ap-south-1` then `docker login --username AWS --password $pw $REG` | lets Docker upload to ECR (no `\|` pipe in PowerShell 5.1) |
| Upload image | `docker tag student-app:1.0 "$REG/student-app:1.0"` + `docker push "$REG/student-app:1.0"` | sends the image to ECR |
| Deploy | `kubectl apply -f eks/storageclass-gp3.yaml` + `kubectl apply -f eks/manifests/` | starts the database and the website |
| Check the app | `kubectl get pods,pvc,svc -n om` | pods Running, EBS disk Bound, Services |
| Open the app | `kubectl port-forward -n om svc/web 8080:80` | private tunnel → http://localhost:8080 |
| VPC check | `aws eks describe-cluster --name om-eks --region ap-south-1 --query cluster.resourcesVpcConfig` | proves the cluster uses demo-vpc |
| ALB controller | `helm install aws-load-balancer-controller eks/aws-load-balancer-controller -n kube-system …` | installs the Ingress controller (see "ALB Ingress") |
| Public URL | `kubectl apply -f eks/manifests/07-ingress.yaml` + `kubectl get ingress -n om` | builds an ALB → `http://<ADDRESS>` |
| Clean up | `kubectl delete -f eks/manifests/` + `eksctl delete cluster -f eks/cluster.yaml --wait` | deletes everything → cost stops |

**Best 4 to show live:**
1. `kubectl get nodes -o wide`
2. `kubectl get pods,pvc -n om`
3. `kubectl port-forward -n om svc/web 8080:80` → open http://localhost:8080
4. AWS console → **EKS → om-eks** (region **Asia Pacific (Mumbai)**, not N. Virginia!)

---

## Step 1 – Tools (once)

```powershell
winget install eksctl.eksctl            # close + reopen PowerShell afterwards
eksctl version
aws --version; kubectl version --client; docker version
```

## Step 2 – Sign in to AWS

```powershell
aws login                               # or: aws configure  (access key, secret, region ap-south-1)
aws sts get-caller-identity             # shows your 12-digit Account = signed in
```
The AWS user needs admin-like rights (EKS, EC2, IAM, CloudFormation, ECR).

## Step 3 – Create the VPC (only the network part of terraform/)

```powershell
cd A:\Resume\terraform
terraform init
terraform apply -target="aws_route_table_association.public" -target="aws_route_table_association.public_b"
#   asks for my_ip → type anything (e.g. 1.2.3.4); not used by the network
#   type "yes" → creates demo-vpc, 2 public subnets, internet gateway, route table
```
`-target` = create only these (and what they need), not the EC2 server / S3 buckets in the same folder.

Get the IDs and put them in `cluster.yaml` (`vpc-REPLACE_ME`, `subnet-REPLACE_ME_A`, `subnet-REPLACE_ME_B`):
```powershell
aws ec2 describe-subnets --region ap-south-1 --filters "Name=tag:Name,Values=demo-public-subnet,demo-public-subnet-b" `
  --query "Subnets[].[Tags[?Key=='Name']|[0].Value, AvailabilityZone, SubnetId, VpcId]" --output table
```
`demo-public-subnet` (ap-south-1a) → `REPLACE_ME_A`, `demo-public-subnet-b` (ap-south-1b) → `REPLACE_ME_B`.

## Step 4 – Create the EKS cluster (~15–20 min)

```powershell
cd A:\Resume\kubernates
eksctl create cluster -f eks/cluster.yaml
kubectl get nodes                       # 2 nodes Ready
kubectl config current-context          # ...om-eks... = kubectl now talks to AWS
kubectl get pods -n kube-system         # aws-node, coredns, kube-proxy, ebs-csi-*  Running
```
Switch between clusters any time:
```powershell
kubectl config get-contexts             # * = active
kubectl config use-context kind-learn   # back to the laptop
```

## Step 5 – Put the website image in ECR

```powershell
$ACC  = aws sts get-caller-identity --query Account --output text
$REG  = "$ACC.dkr.ecr.ap-south-1.amazonaws.com"

aws ecr create-repository --repository-name student-app --region ap-south-1
$pw = aws ecr get-login-password --region ap-south-1          # temporary password (12 h)
docker login --username AWS --password $pw $REG                # → Login Succeeded
#   Don't use  "... | docker login --password-stdin"  in Windows PowerShell 5.1:
#   the pipe adds hidden characters to the password → "400 Bad Request".
docker tag  student-app:1.0 "$REG/student-app:1.0"      # image must exist: docker images student-app
docker push "$REG/student-app:1.0"

# write your account ID into the web Deployment
(Get-Content -Encoding UTF8 eks\manifests\05-web-deployment.yaml) -replace '<ACCOUNT_ID>', $ACC | Set-Content -Encoding UTF8 eks\manifests\05-web-deployment.yaml
Select-String -Path eks\manifests\05-web-deployment.yaml -Pattern "image:"
```
No `student-app:1.0` image? Build it first: `cd student-app; docker build -t student-app:1.0 .; cd ..`
Don't commit the file with your account ID if you prefer to keep it private.

## Step 6 – Deploy the app

First do steps 1–3 of **"External Secrets"** below (AWS secret + operator + role) – the DB password now comes from AWS.

```powershell
kubectl apply -f eks/storageclass-gp3.yaml
kubectl apply -f eks/manifests/
kubectl get pods -n om -w               # postgres-0 then 3 web pods → Running (Ctrl+C)
kubectl get pvc -n om                   # data-postgres-0  Bound  gp3   = EBS disk created
kubectl get svc -n om                   # web  ClusterIP  (no EXTERNAL-IP – that's intended)
```

## Step 7 – Open the website with port-forward

```powershell
kubectl config current-context                      # must be the EKS one (…om-eks…)
kubectl port-forward -n om svc/web 8080:80          # leave this terminal OPEN
```
Open **http://localhost:8080** → the Student Records site, running on AWS. Add a student – it's stored on the EBS disk.

| Part | Meaning |
|---|---|
| `-n om` | namespace of the app |
| `svc/web` | the Service (06) – kubectl picks one of the 3 web pods behind it |
| `8080:80` | **laptop port 8080** → **Service port 80** (→ pod port 8000) |

- It works **only while that terminal is open**. Ctrl+C = site gone (the app keeps running in AWS).
- Port 8080 busy? Use another: `kubectl port-forward -n om svc/web 9090:80` → http://localhost:9090
- Tunnel stopped by itself ("lost connection to pod")? Just run the command again.
- Same idea works for anything in the cluster, e.g. the database for DBeaver:
  `kubectl port-forward -n om svc/postgres 5432:5432` → localhost:5432 (user `om_user`, db `portfolio_db`)
- The laptop (kind) app also uses 8080? No – kind uses 30080, so both can run at the same time.

## Step 8 – Look around (same commands as on the laptop)

```powershell
kubectl get pods -n om -o wide          # which EC2 node each pod is on
kubectl logs -n om -l app=web --prefix  # website logs
kubectl get pv                          # the real EBS disk (pvc-...)
aws ec2 describe-volumes --region ap-south-1 --filters "Name=tag:kubernetes.io/created-for/pvc/name,Values=data-postgres-0" --query "Volumes[].[VolumeId,Size,AvailabilityZone,State]" --output table
kubectl delete pod -n om postgres-0     # comes back, SAME EBS disk, students still there
kubectl scale deployment web -n om --replicas=5
```
AWS console: **EKS → om-eks**, **EC2 → Instances** (2 nodes), **EC2 → Volumes**, **ECR → student-app**.

## Step 9 – Troubleshooting

| You see | Meaning → fix |
|---|---|
| `eksctl create` fails on subnets | wrong IDs in `cluster.yaml`, or subnet in another zone than written |
| nodes never `Ready` | subnets need internet: public route table + `map_public_ip_on_launch = true` (already in terraform) |
| web pod `ImagePullBackOff` | `<ACCOUNT_ID>` not replaced, or image not pushed → `kubectl describe pod -n om <pod>` |
| PVC `Pending` | EBS add-on missing / no permission → `kubectl get pods -n kube-system \| Select-String ebs` |
| web pod stuck `Init:0/1` | waiting for the database → check `postgres-0` and its PVC |
| port-forward: `unable to listen on port 8080` | port already used on the laptop → use `9090:80` |
| port-forward: `error: ... pod is not running` | web pods not Ready yet → `kubectl get pods -n om` |
| port-forward: `lost connection to pod` | tunnel dropped (e.g. pod restarted, Wi-Fi blip) → run it again |
| `localhost:8080` won't open | the port-forward terminal was closed, or use `http://` (not https) |
| `kubectl` shows laptop pods / wrong site | wrong context → `kubectl config use-context` (EKS one) |
| `error: You must be logged in` / token expired | `aws login` again, then retry |

## Step 10 – Delete everything (same day!) – in THIS order

```powershell
cd A:\Resume\kubernates
kubectl delete -f eks/manifests/                    # 1. app + EBS disk + ALB (made BY Kubernetes)
kubectl get pvc,ingress -n om                       #    wait until nothing is left
aws elbv2 describe-load-balancers --region ap-south-1 --names om-eks-student-app   # → "not found" = ALB gone
eksctl delete cluster -f eks/cluster.yaml --wait    # 2. cluster + EC2 nodes (~10 min)
aws ecr delete-repository --repository-name student-app --force --region ap-south-1   # 3. image store
aws secretsmanager delete-secret --region ap-south-1 --secret-id om-eks/student-app/db --force-delete-without-recovery   #    DB password ($0.40/month)
cd A:\Resume\terraform
terraform destroy -target="aws_vpc.main"            # 4. VPC + subnets + gateway (type any my_ip, then yes)
kubectl config use-context kind-learn               # 5. back to the laptop cluster
```
Why this order: the ALB and EBS disk are made by controllers INSIDE the cluster. Delete the cluster first
and nobody is left to remove them – they keep costing money.
Finally check the console (region **Mumbai**) is empty: **EKS**, **EC2 → Instances / Volumes / Load Balancers / Target Groups**, **CloudFormation** (eksctl stacks), **VPC**.

---

## ALB Ingress (public URL through an AWS Application Load Balancer)

```
browser ─http─→ ALB om-eks-student-app (public subnets a + b) ─→ web pods :8000 (pod IPs, target-type ip)
                  ↑ built by the AWS Load Balancer Controller from manifests/07-ingress.yaml
```

| Piece | What it is | Where |
|---|---|---|
| IAM role + ServiceAccount | lets the controller create ALBs | `cluster.yaml` → `iam.serviceAccounts` |
| AWS Load Balancer Controller | the "receptionist": reads Ingresses, builds ALBs | helm chart `eks/aws-load-balancer-controller` (3.7.0) in kube-system |
| IngressClass `alb` | name Ingresses use to pick this controller | created by the chart |
| `manifests/07-ingress.yaml` | the rules: `/` → Service `web:80` | namespace `om` |
| Subnet tag `kubernetes.io/role/elb=1` | where public ALBs may go | `terraform/network.tf` (already on both public subnets) |

**Setup (once per cluster)**

```powershell
cd A:\Resume\kubernates
winget install Helm.Helm                              # then reopen PowerShell
eksctl create iamserviceaccount -f eks/cluster.yaml --include "kube-system/aws-load-balancer-controller" --approve
helm repo add eks https://aws.github.io/eks-charts
helm repo update eks
helm install aws-load-balancer-controller eks/aws-load-balancer-controller -n kube-system `
  --set clusterName=om-eks --set serviceAccount.create=false --set serviceAccount.name=aws-load-balancer-controller `
  --set region=ap-south-1 --set vpcId=vpc-0a14388dd2a7ee1f8
kubectl get pods -n kube-system -l app.kubernetes.io/name=aws-load-balancer-controller   # 2 × Running
kubectl get ingressclass                                                                 # alb
```

**Deploy the Ingress**

```powershell
(Invoke-WebRequest -UseBasicParsing https://checkip.amazonaws.com).Content   # my public IP → put it in 07 (inbound-cidrs)
kubectl apply -f eks/manifests/07-ingress.yaml
kubectl get ingress -n om                     # ADDRESS = om-eks-student-app-….ap-south-1.elb.amazonaws.com
```
Wait 2–3 min (ALB becomes active, health checks on `/healthz` pass), then open `http://<ADDRESS>`.

| Annotation in 07 | Meaning |
|---|---|
| `scheme: internet-facing` | public ALB in the subnets tagged `kubernetes.io/role/elb` |
| `target-type: ip` | ALB sends straight to pod IPs (works because VPC CNI gives pods VPC IPs); Service stays ClusterIP |
| `healthcheck-path: /healthz` | ALB only sends traffic to pods that answer `ok` |
| `listen-ports: [{"HTTP": 80}]` | plain HTTP. HTTPS needs a domain + ACM certificate (`certificate-arn` annotation) |
| `inbound-cidrs: <my IP>/32` | **only my IP can connect** – the app has no login. `0.0.0.0/0` = everyone |

**Check / troubleshoot**

```powershell
kubectl describe ingress student-app -n om                  # Events: "Successfully reconciled" or the error
kubectl logs -n kube-system deploy/aws-load-balancer-controller --tail=30
aws elbv2 describe-target-health --region ap-south-1 --target-group-arn (aws elbv2 describe-target-groups --region ap-south-1 --load-balancer-arn (aws elbv2 describe-load-balancers --region ap-south-1 --names om-eks-student-app --query "LoadBalancers[0].LoadBalancerArn" --output text) --query "TargetGroups[0].TargetGroupArn" --output text)
```

| You see | Meaning → fix |
|---|---|
| ADDRESS stays empty | controller not running, wrong `ingressClassName`, or IAM error → controller logs |
| `AccessDenied` in controller logs | IAM ServiceAccount missing → re-run `eksctl create iamserviceaccount …` |
| `couldn't auto-discover subnets` | subnet tag `kubernetes.io/role/elb=1` missing |
| page times out | your IP changed → update `inbound-cidrs`, re-apply |
| `502 / 503` | targets unhealthy → `kubectl get pods -n om`, check `/healthz` |

Extra cost ~$0.6/day. Port-forward (Step 7) still works alongside it.

---

## HTTPS with a free ACM certificate

```
browser ══HTTPS 443══→ ALB (ACM certificate: omverma.trade + *.omverma.trade) ──HTTP──→ pods
http:// 80 ──301 redirect──→ https://
```

1. **Request** the certificate in the **same region as the ALB** (Mumbai):
   ```powershell
   aws acm request-certificate --region ap-south-1 --domain-name omverma.trade `
     --subject-alternative-names "*.omverma.trade" --validation-method DNS
   aws acm describe-certificate --region ap-south-1 --certificate-arn <ARN> `
     --query "Certificate.DomainValidationOptions[].ResourceRecord"      # the proof-of-ownership record
   ```
2. **Prove you own the domain**: Cloudflare → DNS → Add record → **CNAME**, Name `_9364cc…`, Target `_37be…acm-validations.aws`, **DNS only**.
   Keep this record forever – ACM uses it to **auto-renew** the certificate.
3. **Wait for ISSUED** (took ~15 s): `aws acm describe-certificate --region ap-south-1 --certificate-arn <ARN> --query Certificate.Status`
4. **Tell the ALB** (annotations in `07-ingress.yaml`), then `kubectl apply -f eks/manifests/07-ingress.yaml`:

| Annotation | Meaning |
|---|---|
| `listen-ports: [{"HTTP": 80}, {"HTTPS": 443}]` | ALB listens on both |
| `certificate-arn: arn:aws:acm:ap-south-1:…:certificate/2fb14e48-…` | which ACM certificate |
| `ssl-redirect: '443'` | port 80 answers `301` → `https://` |
| `ssl-policy: ELBSecurityPolicy-TLS13-1-2-2021-06` | TLS 1.2 + 1.3 only |

Result (tested with full certificate check): `https://website1.omverma.trade`, `https://website2.omverma.trade`,
`https://student-app.omverma.trade/path1 · /path2 · /` → HTTP 200, certificate valid; `http://…` → 301 to `https://`.
ACM certificates on AWS load balancers are **free** and renew automatically.

---

## Two more websites behind the same ALB (host-based + path-based routing)

Website 1 and Website 2 are tiny nginx sites. Their Services are **ClusterIP** (internal only).
The **one** ALB reaches them through rules in `07-ingress.yaml`:

```
                               ┌─ /path1 ────────────────────────→ Service website1 → 2 pods
ALB  ─ path-based (any name) ──┼─ /path2 ────────────────────────→ Service website2 → 2 pods
om-eks-student-app             └─ /  ────────────────────────────→ Service web (Student Records)
                               ┌─ Host website1.omverma.trade ─────→ website1
     ─ host-based ─────────────┼─ Host website2.omverma.trade ─────→ website2
                               └─ Host student-app.omverma.trade ──→ /path1 website1 · /path2 website2 · / web
```

```powershell
kubectl apply -f eks/manifests/08-website1.yaml -f eks/manifests/09-website2.yaml
kubectl apply -f eks/manifests/07-ingress.yaml
kubectl get pods,svc -n om                    # website1/website2: 2 pods each, TYPE ClusterIP
kubectl describe ingress student-app -n om    # all rules + "Successfully reconciled"
$ALB = kubectl get ingress student-app -n om -o jsonpath="{.status.loadBalancer.ingress[0].hostname}"
```

**Test path-based** (works in the browser too):
```powershell
curl.exe -s http://$ALB/path1      # Website 1
curl.exe -s http://$ALB/path2      # Website 2
curl.exe -s http://$ALB/           # Student Records
```
**DNS for host-based** (domain on Cloudflare → DNS → Records → Add record, 3 times):

| Type | Name | Target | Proxy |
|---|---|---|---|
| CNAME | `website1` | `om-eks-student-app-733428606.ap-south-1.elb.amazonaws.com` | **DNS only** (grey cloud) |
| CNAME | `website2` | same | DNS only |
| CNAME | `student-app` | same | DNS only |

Then open `http://website1.omverma.trade`, `http://website2.omverma.trade`, `http://student-app.omverma.trade/path1` in the browser.
Grey cloud because `inbound-cidrs` only lets MY IP in; with the orange cloud the ALB would see Cloudflare's IPs and block them.

**Test host-based without DNS** (send the Host header):
```powershell
curl.exe -s -H "Host: website1.omverma.trade"    http://$ALB/         # Website 1
curl.exe -s -H "Host: website2.omverma.trade"    http://$ALB/         # Website 2
curl.exe -s -H "Host: student-app.omverma.trade" http://$ALB/path1    # Website 1
```
With a real domain: create DNS records (Route 53 alias / CNAME) for those names pointing at `$ALB`.

| Tested | Answered by |
|---|---|
| `/path1`, `/path1/abc` | Website 1 |
| `/path2` | Website 2 |
| `/` | Student Records |
| `Host: website1.omverma.trade` / | Website 1 |
| `Host: website2.omverma.trade` /anything | Website 2 |
| `Host: student-app.omverma.trade` /path1 · /path2 · / | Website 1 · Website 2 · Student Records |
| 6 × `/path1` | 3 × each website1 pod (load balanced) |

Notes:
- **Prefix** paths: `/path1` also matches `/path1/abc`, not `/path10`.
- The ALB passes the path on unchanged (`/path1`), so the app must answer on that path. These nginx sites answer every path; a normal app would need its routes under `/path1`.
- Each page shows the pod name, host and path it received – refresh to watch the pod change.

---

## External Secrets (DB password from AWS Secrets Manager, not from Git)

```
AWS Secrets Manager                External Secrets Operator               k8s Secret          app
om-eks/student-app/db  ◄──reads──  (pod in ns external-secrets)  ──writes──►  db-secret  ──►  web pods + postgres
{"DB_PASSWORD": "..."}   IAM role external-secrets-reader (IRSA)                (same name as before – app unchanged)
     ▲ created BY HAND                every refreshInterval (1h)
```

| Piece | What it is | Where |
|---|---|---|
| AWS secret `om-eks/student-app/db` | the real password, encrypted, ~$0.40/month | Secrets Manager, Mumbai (made by hand) |
| External Secrets Operator (ESO) | controller that copies AWS secrets into k8s Secrets | helm chart `external-secrets/external-secrets` 2.15.0 |
| ServiceAccount `external-secrets-reader` + IAM role | may **only read** `om-eks/student-app/*` | `cluster.yaml` → `iam.serviceAccounts` |
| SecretStore `aws-secrets` | "where is the vault, which login" | `manifests/11-secretstore.yaml` |
| ExternalSecret `db-secret` | "fetch DB_PASSWORD, save it as Secret db-secret" | `manifests/12-db-externalsecret.yaml` |

**Setup (once per cluster)**

1. **Create the secret in AWS by hand**: console → region **Mumbai** → **Secrets Manager → Store a new secret** →
   *Other type of secret* → key `DB_PASSWORD`, value = the DB password → name `om-eks/student-app/db` → Store.
   ⚠️ On an existing database use the password it was **created with** (postgres reads it only on first start).
2. **Install the operator**:
   ```powershell
   helm repo add external-secrets https://charts.external-secrets.io
   helm repo update external-secrets
   helm install external-secrets external-secrets/external-secrets --version 2.15.0 -n external-secrets --create-namespace `
     --set webhook.create=false --set certController.create=false
   kubectl get pods -n external-secrets          # 1 pod Running
   ```
   `webhook` / `certController` off = 1 pod instead of 3. A t3.medium holds only 17 pods and the cluster was nearly
   full. They only check YAML before it's saved; syncing works without them.
3. **Role for reading the secret** (IRSA, like the ALB controller):
   ```powershell
   eksctl create iamserviceaccount -f eks/cluster.yaml --include "om/external-secrets-reader" --approve
   ```
4. **Store + ExternalSecret**, then restart the app so pods read the Secret:
   ```powershell
   kubectl apply -f eks/manifests/11-secretstore.yaml -f eks/manifests/12-db-externalsecret.yaml
   kubectl get secretstore,externalsecret -n om  # Valid / SecretSynced, READY True
   kubectl rollout restart deployment/web -n om
   ```
   Moving from the old file: `kubectl delete secret db-secret -n om` first, so ESO creates and owns it.

**Change a value**: edit it in AWS → wait ≤ 1h (or force: `kubectl annotate externalsecret db-secret -n om force-sync=$(Get-Date -UFormat %s) --overwrite`)
→ `kubectl rollout restart deployment/web -n om` (pods read env vars only at start).
For the DB password also change it inside postgres (`ALTER USER om_user PASSWORD '…'`), otherwise logins fail.

**Tested**: Secret re-created by ESO with the same value → `web` restarted → Student Records page loads its rows from the DB.
Sync test: a value changed in AWS (`hello-1` → `hello-2`) appeared in the k8s Secret right after `force-sync`.

| You see | Meaning → fix |
|---|---|
| SecretStore not `Valid` | ServiceAccount missing or not linked to the role → step 3 |
| ExternalSecret `SecretSyncedError`, `AccessDenied` | the IAM policy doesn't cover that secret name |
| `ResourceNotFoundException` | wrong secret name or region (`ap-south-1`) |
| `no matches for kind "SecretStore"` | operator not installed yet → step 2 |
| website `password authentication failed` | AWS value ≠ the password the DB was created with |
| new value in AWS, app still old | pods need `rollout restart` |
| `kubectl get externalsecret` → details | `kubectl describe externalsecret db-secret -n om` (Events) · `kubectl logs -n external-secrets deploy/external-secrets` |
