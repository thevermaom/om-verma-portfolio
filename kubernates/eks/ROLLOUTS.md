# Canary and blue-green rollouts on om-eks (with the ALB, tested)

Three ways to replace v1 with v2 – all three now exist on this cluster:

| | **Rolling update** (CD pipeline, `web`) | **Canary** (`canary.omverma.trade`) | **Blue-green** (`bluegreen.omverma.trade`) |
|---|---|---|---|
| Idea | replace pods one by one | send a **small %** of users to v2, raise it step by step | run a **full second copy**, switch **all** users at once |
| v1 and v2 live together? | briefly, mixed | yes, in chosen proportions | yes, but users see only one (plus a preview URL) |
| Extra pods needed | +1 (maxSurge) | a few for v2 | **double** (full copy) |
| Rollback | `kubectl rollout undo` (pods recreated, ~1 min) | weight back to 100/0 (~15 s) | flip weights back (~15 s), old copy still running |
| Risk if v2 is bad | everyone hits it during the rollout | only the canary % | nobody, if tested on preview first |
| Good for | everyday releases | risky changes, watch real users | big changes, instant rollback, DB-safe cut-over |

```
CANARY      canary.omverma.trade ─ALB─┬─ 90% → Service shop-v1 → 3 pods (v1, blue page)
                                       └─ 10% → Service shop-v2 → 1 pod  (v2, green page)

BLUE-GREEN  bluegreen.omverma.trade ─ALB─┬─ 100% → Service bg-blue  → 2 pods (v1)   ← live
                                          └─   0% → Service bg-green → 2 pods (v2)   ← idle, full size
            bluegreen-preview.omverma.trade ─→ bg-green only (test before switching)
```

**How:** the AWS ALB can forward one rule to several target groups with **weights**.
In `07-ingress.yaml` an annotation `alb.ingress.kubernetes.io/actions.<name>` holds the weights, and the rule's
backend is `service: { name: <name>, port: { name: use-annotation } }`. No Istio and no extra controller.

| File | What |
|---|---|
| `manifests/10-rollout-demo.yaml` | 2 page versions (ConfigMaps), Deployments `shop-v1` (3) / `shop-v2` (1) / `bg-blue` (2) / `bg-green` (2), their ClusterIP Services |
| `manifests/07-ingress.yaml` | annotations `actions.canary-split` (90/10) and `actions.bluegreen-switch` (100/0), hosts canary / bluegreen / bluegreen-preview |
| DNS | created automatically by ExternalDNS |

## Change the weights

Edit the numbers in `07-ingress.yaml`, then:
```powershell
kubectl apply -f eks/manifests/07-ingress.yaml
kubectl describe ingress student-app -n om | Select-String "Successfully reconciled"   # ~15 s later the ALB uses them
```

| Canary step | `shop-v1` | `shop-v2` |
|---|---|---|
| start | 90 | 10 |
| healthy → raise | 50 | 50 |
| promote | 0 | 100 → then make v2 the new v1, delete the old |
| rollback (any time) | 100 | 0 |

| Blue-green | `bg-blue` | `bg-green` |
|---|---|---|
| blue live, green on preview | 100 | 0 |
| switch | 0 | 100 |
| rollback | 100 | 0 |
| done → next release goes to the idle colour | | |

## Test results (100 requests per step, counted by page title)

| Canary weights v1/v2 | Users on v1 / v2 |
|---|---|
| 90 / 10 | 86 / 14 |
| 50 / 50 | 45 / 55 |
| 0 / 100 | 0 / 100 |
| 100 / 0 (rollback) | 99 / 0 (1 request failed while the rule changed) |
| 90 / 10 (reset) | 90 / 10 |

| Blue-green (request every 0.3 s) | Result |
|---|---|
| preview before switch | v2 only, while users stayed on v1 |
| switch 100/0 → 0/100 | 81 requests, **0 errors**, clean cut-over ~14.9 s after `kubectl apply` (time for the controller to update the ALB) |
| rollback | 75 requests, **0 errors**, back on v1 after ~13.6 s |

Weights are a probability per request, not exact counts. A user can see v1 on one click and v2 on the next
(add `targetGroupStickinessConfig` to the action to keep a user on one version).

## Count it yourself

```powershell
$ip = (Resolve-DnsName om-eks-student-app-733428606.ap-south-1.elb.amazonaws.com -Server 1.1.1.1 | Where-Object IPAddress | Select-Object -First 1).IPAddress
1..50 | ForEach-Object { [regex]::Match((curl.exe -s --resolve "canary.omverma.trade:443:$ip" https://canary.omverma.trade/) -join '','<title>(.*?)</title>').Groups[1].Value } | Group-Object | Select-Object Name,Count
```
In the browser: open https://canary.omverma.trade and refresh – mostly blue, sometimes green.

## Doing it for real (next steps)

- Here the weights are changed **by hand**. Tools automate the steps and check metrics between them:
  **Argo Rollouts** or **Flagger** (canary with ALB or Istio, automatic promote/rollback on error rate),
  or **Istio** `VirtualService` weights (also splits traffic *between* services inside the cluster).
  The same demo done with Istio, with measured results: [`../istio/README.md`](../istio/README.md)
  (switch live in ~0.1 s instead of ~15 s).
- For the Student app: deploy v2 as a second Deployment + Service (e.g. `web-v2`), add an `actions.` annotation
  for `student-app.omverma.trade`, and let the pipeline change the weights step by step.
- Blue-green with a database: both colours share the same DB, so schema changes must work for v1 **and** v2.

## Remove the demo

```powershell
kubectl delete -f eks/manifests/10-rollout-demo.yaml
# and delete the 3 rollout rules + 2 actions.* annotations from 07-ingress.yaml, then apply it
```
