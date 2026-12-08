# `devops-gitops` – Declarative Kubernetes & Argo CD Configuration

Independent GitOps repository driving **DEV**, **QA**, and **PRD** deployments on k3s via **Kustomize** and **Argo CD**.

> **Note**: Do NOT modify the central course repository (`elevy99927-demos/gitops`) without explicit authorization. This repository is completely independent and self-contained.

## Repository Structure

```text
devops-gitops/
├── base/
│   ├── configmap.yaml
│   ├── deployment.yaml
│   ├── service.yaml
│   ├── networkpolicy.yaml
│   └── kustomization.yaml
├── overlays/
│   ├── dev/   (1 replica, NodePort 30080, auto-sync + selfHeal + prune)
│   ├── qa/    (1 replica, NodePort 30081, controlled promotion + auto-sync)
│   └── prd/   (2 replicas, NodePort 30082, manual approval sync)
├── argocd/
│   ├── project.yaml
│   ├── dev-application.yaml
│   ├── qa-application.yaml
│   └── prd-application.yaml
├── monitoring/
│   ├── prometheus-values.yaml
│   ├── loki-values.yaml
│   ├── promtail-values.yaml
│   ├── servicemonitors/devops-app-servicemonitor.yaml
│   ├── alerts/app-alert-rules.yaml
│   └── dashboards/python-app-dashboard.json
├── .gitignore
└── README.md
```

## Environment Matrix

| Environment | Namespace | Replicas | NodePort | Argo CD Sync Policy | Resources (Req / Lim) |
|---|---|---:|---:|---|---|
| **DEV** | `dev` | 1 | `30080` | Automated (`prune`, `selfHeal`) | `100m/128Mi` -> `250m/256Mi` |
| **QA** | `qa` | 1 | `30081` | Automated on Git promotion (`prune`, `selfHeal`) | `100m/128Mi` -> `300m/256Mi` |
| **PRD** | `prd` | 2 | `30082` | **Manual Approval** in Argo CD | `200m/256Mi` -> `500m/512Mi` |

> **Architectural Limitation – Single-EC2 High Availability**:
> Although `prd` runs `replicas: 2` with `RollingUpdate` (`maxUnavailable: 0`, `maxSurge: 1`) for zero-downtime rollouts and pod-level resiliency, all pods are scheduled onto a **single EC2 k3s node**. Multiple replicas on one EC2 instance do **not** provide infrastructure-level High Availability (host or AZ outages affect all replicas). True HA requires multi-AZ worker nodes (e.g., Amazon EKS).

## Validation

```powershell
kubectl kustomize overlays/dev | Out-Null
kubectl kustomize overlays/qa  | Out-Null
kubectl kustomize overlays/prd | Out-Null
```

## Secret Management Policy
Plaintext Kubernetes `Secret` manifests are **never** committed to this repository (blocked by `.gitignore`). Create runtime secrets out-of-band (or via Sealed Secrets / External Secrets Operator):
```bash
kubectl -n dev create secret generic devops-app-secret --from-literal=EXAMPLE_KEY=value
```
