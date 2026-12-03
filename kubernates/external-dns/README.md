# ExternalDNS → Cloudflare (automatic DNS records)

No more adding records by hand: add a `host:` to the Ingress and the DNS record appears in Cloudflare;
remove it and the record is deleted.

```
Ingress host demo.omverma.trade ─→ ExternalDNS pod (namespace external-dns, every 1 min)
                                     ─Cloudflare API token─→ CNAME demo → om-eks-student-app-….elb.amazonaws.com
                                                             TXT  _extdns-cname.demo → "owner=om-eks" (ownership note)
```

| File / object | What it is |
|---|---|
| `values.yaml` | Helm settings: provider cloudflare, source ingress, only `omverma.trade`, policy sync, owner `om-eks` |
| Secret `cloudflare-api-token` (ns `external-dns`) | the Cloudflare token – **created by hand, never in Git** |
| Helm release `external-dns` | chart `external-dns/external-dns` 1.24.0 (app 0.24.0) |
| `eks/manifests/07-ingress.yaml` | `demo.omverma.trade` rule = the example managed by ExternalDNS |

## Setup

1. **Cloudflare token** – dash.cloudflare.com → My Profile → API Tokens → Create Token → policy **Edit zone DNS**,
   zone resources **Specific zone: omverma.trade** → Create → copy (shown once).
2. **Install**
   ```powershell
   cd A:\Resume\kubernates
   kubectl create namespace external-dns
   kubectl create secret generic cloudflare-api-token -n external-dns --from-literal=apiToken=<token>
   helm repo add external-dns https://kubernetes-sigs.github.io/external-dns/
   helm upgrade --install external-dns external-dns/external-dns -n external-dns --version 1.24.0 -f external-dns/values.yaml
   kubectl logs -n external-dns deploy/external-dns      # "All records are already up to date" = logged in to Cloudflare
   ```

## Use it

```powershell
# add a host to 07-ingress.yaml, then:
kubectl apply -f eks/manifests/07-ingress.yaml
kubectl logs -n external-dns deploy/external-dns --since=5m | Select-String "Changing record"
Resolve-DnsName demo.omverma.trade -Server 1.1.1.1      # CNAME → the ALB
```

Tested:

| Action | Result |
|---|---|
| added `demo.omverma.trade` to the Ingress | CNAME + TXT created in ~10 s; `https://demo.omverma.trade` → Website 1, valid certificate (wildcard) |
| removed it | CNAME + TXT deleted (`action=DELETE`) |
| hand-made `website1`, `website2`, `student-app` | untouched – they have no ownership TXT |

## Safety settings (values.yaml)

| Setting | Why |
|---|---|
| `domainFilters: [omverma.trade]` | never touches another domain |
| `registry: txt`, `txtOwnerId: om-eks` | only changes/deletes records it created itself (TXT "owner=om-eks" next to each) |
| `txtPrefix: "_extdns-%{record_type}."` | the TXT note goes to `_extdns-cname.<host>`, because a CNAME name can't also hold a TXT |
| `policy: sync` | creates **and deletes** its own records (`upsert-only` would never delete) |
| not proxied (grey cloud) | the ALB only allows my IP (`inbound-cidrs`); Cloudflare's proxy IPs would be blocked |
| token = DNS Edit on one zone | if it leaks, it can only change DNS of omverma.trade |

## Hand over the old hand-made records (optional)

To let ExternalDNS manage `website1`/`website2`/`student-app` too: delete each record in Cloudflare;
within a minute ExternalDNS creates it again with its ownership note (a short DNS gap while it does).

## Troubleshooting

| You see | Fix |
|---|---|
| pod `CreateContainerConfigError` | Secret `cloudflare-api-token` missing in namespace `external-dns` |
| log `Authentication error` / `403` | token wrong or not allowed on omverma.trade → new token, re-create the Secret, `kubectl rollout restart deploy/external-dns -n external-dns` |
| no "Changing record" for a host | host not under `omverma.trade`, or the Ingress has no ADDRESS yet |
| log mentions a record it "cannot update" / skips it | a hand-made record with that name already exists (no owner TXT) → delete it in Cloudflare |
| record exists but the name doesn't open | DNS cache: `ipconfig /flushdns` (admin) or wait a few minutes |

Remove: `helm uninstall external-dns -n external-dns` (records it created stay; delete them first by removing the hosts, or by hand).
