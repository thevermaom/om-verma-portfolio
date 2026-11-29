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
| `manifests/02-db-secret.yaml` | DB password (dummy) | same |
| `manifests/03-postgres-service.yaml` | stable name `postgres` | same |
| `manifests/04-postgres-statefulset.yaml` | database | `storageClassName: gp3` |
| `manifests/05-web-deployment.yaml` | website, 3 pods | image from **ECR** – **fill in account ID** |
| `manifests/06-web-service.yaml` | stable name `web` inside the cluster | `type: ClusterIP` (was NodePort) → open with port-forward |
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
kubectl delete -f eks/manifests/                    # 1. app + EBS disk (made BY Kubernetes)
kubectl get pvc -n om                               #    wait until nothing is left
eksctl delete cluster -f eks/cluster.yaml --wait    # 2. cluster + EC2 nodes (~10 min)
aws ecr delete-repository --repository-name student-app --force --region ap-south-1   # 3. image store
cd A:\Resume\terraform
terraform destroy -target="aws_vpc.main"            # 4. VPC + subnets + gateway (type any my_ip, then yes)
kubectl config use-context kind-learn               # 5. back to the laptop cluster
```
Why this order: deleting the cluster first can leave the EBS disk behind – it keeps costing money.
Finally check the console (region **Mumbai**) is empty: **EKS**, **EC2 → Instances / Volumes**, **CloudFormation** (eksctl stacks), **VPC**.

---

## Later: make it public with a load balancer (optional)

Change `manifests/06-web-service.yaml` → `type: LoadBalancer`, `kubectl apply -f eks/manifests/06-web-service.yaml`,
then `kubectl get svc web -n om` shows an `…elb.amazonaws.com` address (uses the subnet tag from terraform).
Extra cost ~$0.6/day, and the site is open to the whole internet. Delete it before the cluster.
