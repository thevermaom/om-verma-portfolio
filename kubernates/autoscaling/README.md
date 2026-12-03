# Autoscaling on om-eks: pods (HPA) and nodes (Cluster Autoscaler)

```
  users / load ──→ web pods get busy (CPU ↑)
                        │  metrics-server measures CPU every ~15 s
                        ▼
  HPA web ── "average CPU > 50% of request" ──→ Deployment web: 3 → 10 pods        (POD scaling)
                        │
                        ▼  no room left on the nodes (17 pods max per t3.medium)
  new pods Pending ──→ Cluster Autoscaler ──→ AWS Auto Scaling group: 2 → 3 EC2 nodes (NODE scaling)
                                                   new node Ready → Pending pods start there

  load stops ──→ HPA: 10 → 3 pods ──→ node mostly empty for 2 min ──→ Cluster Autoscaler drains it → 3 → 2 nodes
```

| Piece | What it does | Where |
|---|---|---|
| **metrics-server** | measures CPU/memory of pods and nodes (`kubectl top`) | EKS add-on (already installed with the cluster) |
| **HPA** `web` | changes the **number of pods** (3–10) from CPU use | `autoscaling/web-hpa.yaml` |
| **Cluster Autoscaler** | changes the **number of EC2 nodes** (1–3) when pods can't be placed / nodes are empty | helm chart `autoscaler/cluster-autoscaler` 9.61.0 (app 1.37.0 = same as Kubernetes), `autoscaling/cluster-autoscaler-values.yaml` |
| IAM role on ServiceAccount `kube-system/cluster-autoscaler` | lets it change the Auto Scaling group's size | `eks/cluster.yaml` → `wellKnownPolicies: autoScaler` |
| ASG tags `k8s.io/cluster-autoscaler/enabled`, `…/om-eks` | how it finds the node group | added by EKS automatically (managed node group) |
| Load generator | fake users for the test – **delete after** | `autoscaling/load-generator.yaml` |

**HPA only works if the pods have a CPU *request*** (`05-web-deployment.yaml`: `requests.cpu: 50m`). 50% target = ~25m per pod.
**The Cluster Autoscaler never goes beyond the node group's min/max** (1–3 in `eks/cluster.yaml`), so the cost is capped at 3 nodes.

## Setup (once per cluster)

```powershell
cd A:\Resume\kubernates
kubectl top nodes                                   # works = metrics-server OK
eksctl create iamserviceaccount -f eks/cluster.yaml --include "kube-system/cluster-autoscaler" --approve
helm repo add autoscaler https://kubernetes.github.io/autoscaler
helm repo update autoscaler
helm install cluster-autoscaler autoscaler/cluster-autoscaler --version 9.61.0 -n kube-system -f autoscaling/cluster-autoscaler-values.yaml
kubectl logs -n kube-system -l app.kubernetes.io/name=aws-cluster-autoscaler | Select-String "Registering ASG"   # found the node group
kubectl apply -f autoscaling/web-hpa.yaml
kubectl get hpa -n om                               # TARGETS cpu: 2%/50% (not <unknown>)
```

## Test it

```powershell
kubectl apply -f autoscaling/load-generator.yaml    # start fake users
kubectl get hpa -n om -w                            # watch CPU and REPLICAS go up   (Ctrl+C)
kubectl get pods -n om -l app=web                   # some Pending = no room → node scale-up
kubectl get nodes -w                                # a 3rd node appears, Ready after ~1 min
kubectl get events -n om --field-selector reason=TriggeredScaleUp
kubectl delete -f autoscaling/load-generator.yaml   # stop → pods go down, then the extra node is removed
```

## Test results (3 Dec 2026)

**Scale up** (load started at 0 s):

| Time | HPA CPU (goal 50%) | web replicas | Nodes |
|---|---|---|---|
| 20 s | 2% | 3 | 2 |
| 45 s | 530% | 7 (7 Pending – no room) | 2 → Cluster Autoscaler: `TriggeredScaleUp 2->3` |
| 69 s | 644% | 10 (max) | **3**, new node `ip-10-0-3-219` Ready |
| 95 s | 645% | 10, all Running (7 on the new node) | 3 |

**Scale down** (load stopped at 0 s):

| Time | What happened |
|---|---|
| 66 s | CPU 2% |
| 89 s → 205 s | HPA 10 → 8 → 6 → 4 → 3 pods (1 min wait, then 2 pods / 30 s) |
| ~395 s | Cluster Autoscaler cordons the empty node (2 min "unneeded" + 2 min after scale-up) |
| ~513 s | node drained and **terminated**: 3 → 2 nodes, ASG desired back to 2 |

The website stayed up the whole time.

**Seen during the burst:** while 7 new pods and a new node were starting, a few requests took **5 s** and the load generator logged
`bad address 'web'` (DNS lookups timing out). 5 s = the DNS retry timeout. Once things settled: 40/40 lookups OK and
requests 0.04–0.13 s. The app opens a new DB connection (= new DNS lookup) on **every** request, and both CoreDNS pods run on
one node. Real fixes: connection pooling in the app, NodeLocal DNSCache, CoreDNS spread over nodes.

## Settings explained

| Setting | Value | Why |
|---|---|---|
| HPA `minReplicas` / `maxReplicas` | 3 / 10 | never below today's 3; 10 caps cost |
| HPA `averageUtilization` | 50 | % of the CPU **request** (50m) |
| HPA `scaleUp` | +4 pods / 15 s, no wait | react quickly to load |
| HPA `scaleDown` | wait 60 s, then −2 pods / 30 s | default wait is 5 min; shortened for the demo |
| CA `scale-down-unneeded-time` | 2m | node must be unneeded this long (default 10m) |
| CA `scale-down-delay-after-add` | 2m | don't remove right after adding (default 10m) |
| CA `skip-nodes-with-system-pods` | false | allow removing a node that runs kube-system pods |
| CA `expander` | least-waste | which node group to grow if there are several |

For real workloads use the defaults (5 min / 10 min) so the cluster doesn't flap up and down.

## Good to know

- The HPA now owns the **number** of web pods. `05-web-deployment.yaml` still says `replicas: 3`; applying it by hand
  resets to 3 and the HPA corrects it within ~15 s. The CD pipeline (`kubectl set image`) doesn't touch replicas.
- Scale-up of **nodes** only happens when pods are **Pending**, not when CPU is high. High CPU → HPA → more pods → Pending → node.
- Cluster Autoscaler won't remove a node if its pods can't go elsewhere (e.g. postgres: its EBS disk is in zone 1a).
- Extra node cost: ~$0.05/hour while it exists (t3.medium, Mumbai).
- Karpenter is the newer alternative to the Cluster Autoscaler (picks instance types itself, no node groups needed).

## Troubleshooting

| You see | Meaning → fix |
|---|---|
| HPA TARGETS `<unknown>` | no CPU request on the pod, or metrics-server not ready → `kubectl top pods -n om` |
| HPA at max, pods `Pending`, no new node | Cluster Autoscaler logs: IAM `AccessDenied`, ASG tags missing, or already at `maxSize` |
| `kubectl describe pod` → `Too many pods` | node pod limit (17 for t3.medium) – this is what triggers node scale-up |
| node never removed | pods with local storage / no PDB room / can't move (zone-bound disk) → CA logs `ScaleDown` reasons |

```powershell
kubectl logs -n kube-system -l app.kubernetes.io/name=aws-cluster-autoscaler --tail=50
kubectl get configmap cluster-autoscaler-status -n kube-system -o yaml
kubectl describe hpa web -n om
```

## Remove

```powershell
kubectl delete -f autoscaling/web-hpa.yaml
helm uninstall cluster-autoscaler -n kube-system
eksctl delete iamserviceaccount --cluster om-eks --region ap-south-1 --namespace kube-system --name cluster-autoscaler
```
