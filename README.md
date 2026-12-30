# memos-eks

A production-style deployment of [memos](https://github.com/usememos/memos) (an open-source notes app) with a Postgres database on Amazon EKS (AWS's managed Kubernetes). Everything is built from code: Terraform creates the AWS infrastructure, ArgoCD deploys the apps, and GitHub Actions tests and ships changes.

Served at `https://eks.abdijalil.dev` while the cluster is running. The cluster is torn down when not in use to avoid cost.

## What's in it

| Part | Tool | What it does |
|---|---|---|
| Infrastructure | Terraform | Builds the VPC (network), EKS cluster, worker nodes and IAM roles |
| Deployments | ArgoCD | Watches this repo and keeps the cluster matching it (GitOps) |
| Pipelines | GitHub Actions | Terraform plan and apply, plus app build, scan and image push |
| Traffic | Traefik | Receives web traffic and gets a free Let's Encrypt HTTPS certificate |
| DNS | ExternalDNS | Creates the `eks.abdijalil.dev` record in Route 53 |
| Secrets | External Secrets Operator | Copies passwords from AWS Secrets Manager into Kubernetes Secrets |
| Database storage | EBS CSI driver | Creates the permanent AWS disk that Postgres uses |
| Monitoring | kube-prometheus-stack | Prometheus collects metrics and Grafana shows them |

## How it works

1. Terraform builds the network, the cluster, the worker nodes and the IAM roles.
2. ArgoCD reads the `argocd/` folder and installs the helper tools (Traefik, ExternalDNS, External Secrets, monitoring) and the memos app. The app manifests are in `k8s/memos/` and `k8s/postgres/`.
3. Postgres runs as a StatefulSet with a permanent EBS disk. memos runs as a Deployment and connects to it.
4. ExternalDNS creates the DNS record, and Traefik requests the HTTPS certificate.
5. Traffic flows from the browser to Traefik to the memos pod.

## Pipelines

- **Terraform workflow:** on a pull request it runs `fmt -check` and `plan`. On merge to `main` it runs `apply` using the saved plan.
- **App workflow:** builds the Docker image, scans it with Trivy (it fails on CRITICAL findings), pushes it to ECR, then commits the new image tag into `k8s/memos/deployment.yaml`. ArgoCD picks up that change.
- **No stored AWS keys:** both workflows sign in to AWS through GitHub OIDC roles that give temporary credentials.

## Repo layout

```
memos-eks/
├── .github/
│   └── workflows/
│       ├── app.yaml                   Build, scan, push image, update tag
│       └── terraform.yaml             Terraform plan on PR, apply on merge
├── argocd/
│   ├── bootstrap/
│   │   └── app-of-apps.yaml           The one app that creates all the others
│   ├── infra/
│   │   ├── external-dns.yaml          Creates the Route 53 record
│   │   ├── external-secrets.yaml      Copies secrets into Kubernetes
│   │   ├── kube-prometheus-stack.yaml Prometheus and Grafana
│   │   └── traefik.yaml               Traffic entry point and HTTPS
│   └── apps/
│       └── memos.yaml                 The memos app
├── k8s/
│   ├── namespaces/
│   │   └── memos.yaml
│   ├── ingress/
│   │   └── memos-ingress.yaml         Routes eks.abdijalil.dev to memos
│   ├── memos/
│   │   ├── configmap.yaml
│   │   ├── deployment.yaml
│   │   ├── externalsecret.yaml
│   │   └── service.yaml
│   └── postgres/
│       ├── externalsecret.yaml
│       ├── secretstore.yaml           Connects External Secrets to AWS
│       ├── service.yaml
│       ├── statefulset.yaml
│       └── storageclass.yaml          gp3 EBS disks
├── memos/                             memos app source and Dockerfile
├── terraform/
│   ├── bootstrap/                     State bucket, ECR, GitHub OIDC roles (run once)
│   │   ├── backend.tf
│   │   ├── main.tf
│   │   ├── outputs.tf
│   │   └── provider.tf
│   ├── environments/
│   │   └── prod/                      The cluster stack
│   │       ├── backend.tf
│   │       ├── main.tf
│   │       ├── outputs.tf
│   │       ├── provider.tf
│   │       ├── terraform.tfvars
│   │       └── variables.tf
│   └── modules/                       Each has main.tf, outputs.tf, variables.tf
│       ├── eks/                       Cluster, nodes, access entry
│       ├── external-dns/              IAM role for ExternalDNS
│       ├── external-secrets/          IAM role for External Secrets
│       ├── iam/                       Cluster, node and GitHub roles
│       ├── sg/                        Security groups
│       └── vpc/                       Network (also has locals.tf)
└── docs/
    ├── overview.md
    ├── decisions.md
    ├── errors.md
    ├── scratchpad.md
    └── screenshots/                   14 screenshots, 01 to 14
```

## Build and tear down

**Build**
1. Create the Terraform state S3 bucket by hand (Terraform needs it before `init`).
2. Run `terraform apply` in `terraform/bootstrap`.
3. Merge to `main`. The Terraform workflow builds the cluster, and ArgoCD deploys everything else.

**Tear down (order matters)**
1. Delete the ArgoCD apps and the namespaces first, so the load balancer and disks are removed.
2. Check that no LoadBalancer services and no PVCs remain.
3. Run `terraform destroy` in `terraform/environments/prod`.
4. Check `aws ec2 describe-addresses`. The NAT gateway's Elastic IPs are not always released.
5. Delete the leftover ExternalDNS records in Route 53.

## Screenshots

All 14 are in `docs/screenshots/`. The final ones:

| | |
|---|---|
| ArgoCD apps synced and healthy | `docs/screenshots/10-argocd-apps-synced-healthy.png` |
| HTTPS padlock | `docs/screenshots/11-site-https-padlock.png` |
| Route 53 record | `docs/screenshots/12-route53-record.png` |
| Grafana Traefik dashboard | `docs/screenshots/13-grafana-traefik.png` |
| Prometheus Traefik target up | `docs/screenshots/14-prometheus-traefik-up.png` |

## Docs

- [Overview](docs/overview.md): the build, step by step
- [Decisions](docs/decisions.md): why each choice was made
- [Errors](docs/errors.md): what broke and how it was fixed