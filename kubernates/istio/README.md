# Istio on om-eks: canary and blue-green with a service mesh (tested)

The same blue (v1) / green (v2) demo as [`eks/ROLLOUTS.md`](../eks/ROLLOUTS.md), but the traffic is split
by **Istio** inside the cluster instead of by the AWS ALB.

Artifacts: [Istio explained (interactive)](https://claude.ai/artifact/TpUc81YA9prz8cXe7BrZ78) ·
[Istio animated (12 scenes)](https://claude.ai/artifact/8C1YrmBKDmxbPN6LRGnJHH)

```
                         CONTROL PLANE                         DATA PLANE
kubectl apply ──→ istiod (istio-system) ══ xDS push ══▶ Envoy in the ingress gateway  (istio-ingress)
Gateway                • turns YAML into Envoy config  ▶ Envoy sidecar in every pod of istio-demo
VirtualService         • gives out mTLS certificates
DestinationRule

browser → Cloudflare DNS → AWS NLB om-eks-istio-gw → ingress gateway Envoy
              │  Gateway shop-gw:      "let in istio-canary / istio-bg .omverma.trade on port 80"
              │  VirtualService:       "header? → v2   else 90% v1 / 10% v2"
              │  DestinationRule:      "subset v2 = pods with label version: v2"
              ▼
          pod shop-v2  [ istio-proxy (Envoy) ──localhost──→ nginx ]      READY 2/2
```

## How Istio works inside (what we saw on the cluster)

| Piece | What it is | Seen on om-eks |
|---|---|---|
| **istiod** | the manager (control plane). Reads Istio YAML + Services + pods, sends Envoy config, issues mTLS certificates | `kubectl get pods -n istio-system` → `istiod-…` 1/1 |
| **Sidecar injection** | namespace label `istio-injection=enabled` → a webhook adds containers to every **new** pod | every pod in `istio-demo` is **2/2**: `nginx` + `istio-proxy` |
| **istio-init** | init container that writes **iptables** rules: all traffic in → Envoy port **15006**, all traffic out → Envoy port **15001** | its args: `istio-iptables -p 15001 -z 15006 -u 1337 …` (1337 = Envoy's own user, so Envoy's traffic is not caught again) |
| **istio-proxy** | the Envoy sidecar. In Istio 1.30 it is a *native sidecar* (an init container with `restartPolicy: Always`) so it starts before the app and stops after it | `kubectl get pod … -o jsonpath='{.spec.initContainers[*].name}'` → `istio-init istio-proxy` |
| **xDS** | the live API istiod uses to push config: **L**isteners, **R**outes, **C**lusters, **E**ndpoints | `istioctl proxy-status` → every Envoy `SUBSCRIBED 4 (CDS,LDS,EDS,RDS)` |
| **Ingress gateway** | a standalone Envoy (no app) at the front door, behind an AWS NLB | `kubectl get svc -n istio-ingress` → `om-eks-istio-gw-….elb.ap-south-1.amazonaws.com` |

What the gateway Envoy really holds (`istioctl proxy-config`):
```
routes:     istio-canary.omverma.trade → VirtualService shop.istio-demo   (2 rules: header, then weights)
            istio-bg.omverma.trade     → VirtualService bg.istio-demo
clusters:   outbound|80|v1|shop.istio-demo.svc.cluster.local   ← subset v1 from the DestinationRule
            outbound|80|v2|shop.istio-demo.svc.cluster.local   ← subset v2
endpoints:  outbound|80|v2|shop… → 10.0.1.161:80 HEALTHY         ← the one shop-v2 pod IP
```
One access-log line from the shop-v2 sidecar (`kubectl logs deploy/shop-v2 -c istio-proxy`):
```
"GET / HTTP/1.1" 200 … "curl/8.11.1" … "shop" "10.0.1.161:80" inbound|80|| … outbound_.80_.v2_.shop.istio-demo.svc.cluster.local
                                                                                 ^ the caller's Envoy chose subset v2
```

## The 3 objects

| Object | Question it answers | File |
|---|---|---|
| **Gateway** | Which host names / ports come **in** at the front door? | `02-gateway.yaml` |
| **DestinationRule** | Which **groups (subsets)** does a Service have? (by pod label) | `03-destinationrules.yaml` |
| **VirtualService** | **Where** does a request go, in what %, by which header? | `04-vs-canary.yaml`, `05-vs-bluegreen.yaml` |

Difference to the ALB demo: **one Service per app** (`shop` selects v1 and v2 pods). The ALB needed one Service per version.
And the % does **not** depend on the pod count: 2 v1 pods + 1 v2 pod still give 90/10.

`gateways: [shop-gw, mesh]` in a VirtualService = the rule works for traffic from outside (`shop-gw`) **and** for
pod → pod calls inside the cluster (`mesh`, e.g. a pod calling `http://shop`). The ALB can only do the outside part.

## Files

| File | What |
|---|---|
| `helm/istiod-values.yaml` | istiod + sidecar settings, resources turned down for t3.medium, Envoy access logs on |
| `helm/gateway-values.yaml` | ingress gateway → **NLB** (`om-eks-istio-gw`), only my IP, cross-zone on |
| `00-namespace.yaml` | namespace `istio-demo` with `istio-injection: enabled` |
| `01-shop-apps.yaml` | blue/green pages, `shop-v1` (2) + `shop-v2` (1) → Service `shop`; `bg-blue` (2) + `bg-green` (2) → Service `bg` |
| `02-gateway.yaml` | Gateway `shop-gw`: hosts `istio-canary.omverma.trade`, `istio-bg.omverma.trade` |
| `03-destinationrules.yaml` | subsets `v1`/`v2` (label `version`), `blue`/`green` (label `color`) |
| `04-vs-canary.yaml` | header `x-canary: true` → v2, everyone else **90 / 10** |
| `05-vs-bluegreen.yaml` | header `x-preview: true` → green, everyone else **100 / 0** (blue) |
| `06-mtls-and-client.yaml` | **STRICT mTLS** in `istio-demo` + a `client` pod inside the mesh for tests |
| `../external-dns/values.yaml` | new source `istio-gateway` → Cloudflare CNAMEs for the Gateway hosts, made automatically |

## Install (what was run)

```powershell
cd A:\Resume\kubernates
helm repo add istio https://istio-release.storage.googleapis.com/charts; helm repo update
helm upgrade --install istio-base istio/base -n istio-system --create-namespace --version 1.30.9             # CRDs
helm upgrade --install istiod istio/istiod -n istio-system --version 1.30.9 -f istio/helm/istiod-values.yaml --wait
helm upgrade --install istio-ingressgateway istio/gateway -n istio-ingress --create-namespace --version 1.30.9 -f istio/helm/gateway-values.yaml --wait
kubectl apply -f istio/                          # namespace, apps, Gateway, DestinationRules, VirtualServices, mTLS
kubectl get pods -n istio-demo                   # all 2/2
helm upgrade external-dns external-dns/external-dns -n external-dns --version 1.24.0 -f external-dns/values.yaml   # DNS names
```
The 2 new pods (istiod, gateway) did not fit on the 2 full nodes → the **Cluster Autoscaler added a 3rd node** by itself.

`istioctl` (optional, for looking inside): download `istioctl-1.30.9-win.zip` from github.com/istio/istio/releases.
```powershell
istioctl analyze -n istio-demo                   # checks the YAML → "No validation issues found"
istioctl proxy-status                            # is every Envoy connected to istiod and up to date?
istioctl proxy-config routes <gateway-pod> -n istio-ingress
```

## Change the weights

Edit the two `weight:` numbers in `04-vs-canary.yaml` (or `05-vs-bluegreen.yaml`), then
`kubectl apply -f istio/04-vs-canary.yaml`. No restart; istiod pushes it to every Envoy.

| Canary | v1 | v2 |   | Blue-green | blue | green |
|---|---|---|---|---|---|---|
| start | 90 | 10 | | blue live, green on preview header | 100 | 0 |
| healthy → raise | 50 | 50 | | switch | 0 | 100 |
| promote | 0 | 100 | | rollback | 100 | 0 |
| rollback (any time) | 100 | 0 | | | | |

## Test results (6 Dec 2026, through the NLB, counted by page title)

| Canary step | Users on v1 / v2 |
|---|---|
| 90 / 10 (200 requests) | 185 / 15, again later 171 / 29 |
| header `x-canary: true` (30) | 0 / **30** |
| 50 / 50 (200) | 99 / 101 |
| 0 / 100 (100) | 0 / 100 |
| 100 / 0 rollback (100) | 100 / 0 – testers with the header still got v2 (30 / 30) |
| pod → pod inside the mesh, 90 / 10 (100, `client` → `http://shop`) | **90 / 10** |

| Blue-green | Result |
|---|---|
| normal users (100) | blue 100 |
| `x-preview: true` (30) | green 30 – while users stayed on blue |
| switch 100/0 → 0/100, request every ~0.1 s during it | 61 requests, **0 errors**; the first request after `kubectl apply` returned was already green (**~0.1 s**) |
| rollback | back on blue **~0.1 s** after `kubectl apply` |

| ALB demo vs Istio | ALB weights | Istio VirtualService |
|---|---|---|
| change live after apply | ~14–15 s (controller updates AWS) | **~0.1 s** (xDS push to Envoy) |
| Services needed | one per version | one + subsets |
| header-based routing / preview | separate preview host | one `match` rule |
| pod → pod canary | no | yes (`mesh`) |
| mTLS between pods | no | yes (STRICT, tested) |
| extra parts | none | istiod + gateway + a sidecar in every pod (~40 MiB each) |

**mTLS test:** a pod **without** a sidecar (namespace `om`) calling `http://shop.istio-demo/` → connection reset
(`curl` exit 56). Pods **with** a sidecar get through, because their Envoys talk TLS with certificates from istiod.

## Problems hit (and fixes)

| Problem | Cause | Fix |
|---|---|---|
| Some requests to the NLB timed out | NLB has 1 address per zone, the only gateway pod is in zone a; cross-zone is **off** by default → the zone-b address had no target | annotation `aws-load-balancer-attributes: load_balancing.cross_zone.enabled=true` (in `helm/gateway-values.yaml`) |
| `kubectl apply -f istio/` complained about the values files | Helm values are not Kubernetes objects | moved them to `istio/helm/` (apply does not read sub-folders) |
| Defaults too big for t3.medium | istiod asks 500m CPU + 2 GiB, each sidecar 100m + 128 MiB | lowered in `helm/istiod-values.yaml` |

## Remove (stops the extra cost: NLB ~$0.6/day + the 3rd node ~$1.2/day)

```powershell
kubectl delete -f istio/                                   # demo apps + Istio rules (DNS records go away by themselves)
helm uninstall istio-ingressgateway -n istio-ingress        # deletes the NLB
helm uninstall istiod -n istio-system
helm uninstall istio-base -n istio-system                   # Istio CRDs
kubectl delete namespace istio-ingress istio-system
# the Cluster Autoscaler removes the empty 3rd node after a few minutes
```

## Next (real-world)

- **Flagger** or **Argo Rollouts** change the VirtualService weights step by step **automatically** and check
  Prometheus (error rate, latency) between steps; bad numbers → automatic rollback.
- HTTPS on the Istio gateway: TLS on the NLB with the ACM certificate, or cert-manager + a `credentialName` in the Gateway.
- Put the Student app (`om`) in the mesh: label the namespace, restart, then canary `web` the same way.
