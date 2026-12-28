## App choice: memos + Postgres
memos with a dedicated Postgres database, instead of SQLite or a static app. A second service forces a real internal-vs-external traffic boundary: Postgres is a ClusterIP Service and is never exposed through the Ingress.

## Single environment for now
One environment (prod) instead of dev/staging/prod. Multi-environment (for example staging auto-sync and prod manual sync) is deferred to keep the first full build achievable.

## Domain: existing hosted zone, new subdomain
Reused the Route 53 zone abdijalil.dev and add only eks.abdijalil.dev, which ExternalDNS manages. No new hosted zone is needed.

## Custom Docker image built from source
Built memos from its source with my own Dockerfile instead of wrapping the upstream image. That gives the CI/CD pipeline a real build-and-scan step.

## Docker image: three stages, Alpine final image
Stages are Node (frontend), Go (backend) and a runtime image with only the finished binary, running as non-root. Alpine over scratch because it has a shell for debugging on EKS; scratch is a possible later hardening step compared with Trivy results.

## Image tags: git commit hash, immutable in ECR
Images are tagged with the short commit hash (for example cf084ac), never latest, and ECR tag immutability is on. Each tag maps to one build, so rollbacks are a tag change, and the pipeline's tag commit is what triggers the ArgoCD deploy. Built with --platform linux/amd64 because the laptop is arm64 and the nodes are Intel.

## Terraform state: S3 with native locking, created outside Terraform
Versioned, encrypted S3 bucket with public access blocked, and locking via use_lockfile (Terraform 1.10+) instead of the deprecated DynamoDB locking. Created by hand because the backend must exist before Terraform runs, and kept out of teardown.

## Custom Terraform modules instead of the community VPC module
Modules are vpc, iam, sg, eks, external-secrets and external-dns. A custom VPC module keeps every resource visible in the repo, so I can explain and change each one. Subnet values come in as variables, are grouped in a locals map and created with for_each.

## Shared tags: default_tags in the provider
Project and ManagedBy are set once in provider.tf. Each resource only sets its own Name tag, so there is no merge() on every resource.

## Version pinning: Terraform 1.16.x, AWS ~> 6.24, Helm ~> 3.0
required_version is ~> 1.16.4 and the pipeline must match. AWS provider ~> 6.24 because the regional NAT gateway needs 6.24+. The lock file is committed so the laptop and the pipeline install identical provider versions.

## VPC: public/private split with one regional NAT gateway
Worker nodes run in private subnets and the Traefik load balancer lands in public subnets. A single regional NAT gateway covers all three AZs, so losing one zone doesn't cut outbound internet for the private subnets.

## Security groups: custom node SG on top of the EKS cluster SG
The EKS cluster SG already handles control-plane-to-node and node-to-node traffic, so I leave it alone. The custom node SG only allows TCP 30000-32767 from the three public subnet CIDRs (CIDRs because the load balancer is created later by Traefik, so there is no SG ID to reference), and no 0.0.0.0/0 on the nodes. Both SGs attach through a launch template. The live test confirmed that traffic reaches Traefik with this rule set.

## IAM: separate roles for the control plane and the nodes
The cluster role trusts eks.amazonaws.com with AmazonEKSClusterPolicy. The node role trusts ec2.amazonaws.com with AmazonEKSWorkerNodePolicy, AmazonEKS_CNI_Policy and AmazonEC2ContainerRegistryReadOnly. No instance profile in code, because the managed node group creates it. The role ARN outputs depend_on the policy attachments, so nothing uses a role before its policies exist.

## Root module: variables and tfvars, no defaults
environments/prod holds main.tf (module calls only), variables.tf (typed and described inputs), terraform.tfvars (values) and outputs.tf. Environment-specific values have no defaults, so a missing value fails the plan instead of silently using a default.

## Cluster sizing and version
Kubernetes 1.37, the newest version on EKS, because AWS recommends the latest for new clusters. Three t3.medium nodes (min 2, max 4), since ArgoCD, Traefik and kube-prometheus-stack share the nodes with the app.

## Cluster access: EKS access entries, not the aws-auth ConfigMap
The cluster uses authentication mode API_AND_CONFIG_MAP, so access is granted with access entries and policy associations in Terraform. By default only the identity that created the cluster is an admin, and the pipeline role creates it, so my IAM user gets its own access entry with the AmazonEKSClusterAdminPolicy (the admin_principal_arn variable). That keeps kubectl working from my laptop without editing a ConfigMap. bootstrap_cluster_creator_admin_permissions is set to true in the block to match the cluster as created, because it can't be changed later and a mismatch makes Terraform replace the cluster.

## ArgoCD installed by Terraform
A helm_release in the root module with the chart version pinned (10.10.5), authenticated with the cluster endpoint, the decoded CA and an aws eks get-token exec. Terraform stops there, and everything else is ArgoCD's job.

## GitOps pattern: app-of-apps
Terraform creates the VPC, IAM, cluster and ArgoCD, then applies one bootstrap manifest (argocd/bootstrap/app-of-apps.yaml). Traefik, ExternalDNS, kube-prometheus-stack, ESO and the memos/Postgres app are managed only through ArgoCD, so there is one source of truth instead of two.

## Ingress and TLS: Traefik with built-in Let's Encrypt, no cert-manager
Traefik over NGINX Ingress, using its built-in ACME integration instead of cert-manager. Approved by the mentor, and it removes one moving part (no ClusterIssuer).

## Certificates: test on Let's Encrypt staging first
The caServer line points Traefik at Let's Encrypt staging while testing, so failed attempts don't count against the production limits (5 failed validations per hour), and it is removed for the final run. Switching to production also means clearing the saved acme.json, or Traefik keeps using the staging certificate. Traefik asks for the certificate once, at startup, before the DNS record exists, and it doesn't retry. On a fresh build I trigger a retry by changing a router setting on the ingress (the router.priority annotation) once Traefik is running, then check the issuer with curl.

## CI/CD deploys via a Git commit, not kubectl or helm
The pipeline's last step updates the image tag in k8s/memos/deployment.yaml and commits it. ArgoCD detects the change and deploys, so Git and ArgoCD are the only things that touch the cluster. The app workflow only runs on changes under memos/, so its own tag commit doesn't start another run.

## Two pipelines, one for infrastructure and one for the app
The Terraform workflow runs on changes to environments/prod and modules. On a pull request it runs fmt -check, init, validate and plan, so I can read the plan before merging. On a push to main it saves the plan (plan -out) and applies exactly that file. A concurrency group stops two runs from using the state at the same time. The app workflow builds, scans and pushes the image. Keeping them separate means a code change never touches infrastructure and the reverse. There is no destroy job: teardown stays a manual step on my laptop.

## Pipeline sign-in: GitHub OIDC with two separate roles
The pipelines get short-lived AWS credentials through OIDC, so no access keys are stored in GitHub. The Terraform role has AdministratorAccess because it creates IAM, VPC and EKS resources; the trade-off is that the role is broad, and the trust policy is what limits who can use it. The app role only has ECR push access. The trust policies pin the repo by owner ID and repo ID, because repos created after July 2026 send the IDs in the sign-in subject. The Terraform role trusts main and pull requests, and the app role trusts main only.

## Image scan: Trivy blocks the push on CRITICAL
Trivy runs on the built image before it is pushed, and a CRITICAL finding with a fix available fails the job, so a vulnerable image never reaches ECR. The Trivy action is pinned to an immutable release (v0.36.0), because tags of the same action were hijacked in March 2026; never master or latest. The first run did block on CVE-2026-118264 in echo/v5, fixed by upgrading to v5.4.1.

## Monitoring: explicit dashboard coverage
The default kube-prometheus-stack dashboards cover node and pod health but not Ingress traffic. Traefik exposes metrics through the chart's ServiceMonitor, and Prometheus picks it up because the selector doesn't filter on Helm labels. The official Traefik dashboard (Grafana ID 17346) is imported into Grafana to cover all four required areas: CPU/memory, pod health, node status and Ingress traffic.

## First deploy by hand, then destroyed
I ran the first apply from my laptop to find problems before writing the pipeline, then destroyed everything to avoid cost. The pipeline later repeated the same init, plan and apply and built the cluster. The state bucket and ECR repo are outside this state and survive a destroy, and so does the bootstrap stack (GitHub OIDC roles).

## One namespace for the app
memos and Postgres share the memos namespace. Secrets are namespace-scoped, so this means one copy of the password and the short address postgres for the connection. Infrastructure tools (Traefik, monitoring, ArgoCD) get their own namespaces.

## Secrets: AWS Secrets Manager with the External Secrets Operator
No password is committed to git. ESO reads the secret from Secrets Manager and builds the normal Kubernetes Secret, so the StatefulSet doesn't change, and the repo holds only a SecretStore and an ExternalSecret. Chosen over Sealed Secrets and plain Secret files because Kubernetes Secrets are only base64 and git keeps history. The secret is created once with the AWS CLI so it never enters Terraform state.

## One cluster OIDC provider, a separate IAM role per helper
The eks module creates the OIDC provider once. ESO, ExternalDNS and the EBS CSI driver each get their own IRSA role that trusts one specific service account and has only the permissions it needs, so no access keys exist in the cluster.

## Persistent storage: EBS CSI driver as an EKS add-on
EKS can't create AWS disks by default, so Postgres needs the EBS CSI driver. Installed as an EKS add-on (AWS manages updates) with AWS's managed AmazonEBSCSIDriverPolicy, and its role lives in the eks module because it only needs the cluster and the OIDC provider. EBS disks are single-AZ, so Postgres can only run in its disk's zone, which is fine with nodes in all three.

## CI/CD bootstrap folder: small, applied by hand once
The pipeline needs an AWS role before it can run Terraform, so the pipeline can't create it. A small separate Terraform folder (terraform/bootstrap) with its own state holds only the two pipeline roles and their policies, applied by hand once. The account already had a GitHub OIDC provider from older projects, and an account can only have one, so the folder looks it up with a data source instead of creating it. The state bucket and ECR repo stay manual.

## ExternalDNS: own module, scoped by ownership records
The role can edit records only in the abdijalil.dev zone, found with a data lookup. The domain filter is the zone name (abdijalil.dev), because a filter on eks.abdijalil.dev matches no zone. The old project's records stay safe because ExternalDNS only changes records carrying its TXT ownership note (txtOwnerId memos-eks).

## Chart versions pinned
Every helper chart has a real pinned version (external-secrets 2.14.0, external-dns 1.23.0, traefik 42.2.0, kube-prometheus-stack 92.17.1, argo-cd 10.10.5). A placeholder or floating version makes ArgoCD fail, and a pinned one gives the same install every time.

## memos pod: service links off
The memos pod sets enableServiceLinks: false. Kubernetes otherwise injects MEMOS_PORT from the memos Service, and memos reads that variable as its own port setting, which breaks it.

## Teardown order is part of the design
The ArgoCD apps are deleted first, so selfHeal doesn't recreate anything, then the app namespaces. That removes the Ingress, the Traefik Service and all PVCs, which create AWS resources (a load balancer, EBS disks) that Terraform doesn't own and that either bill or block the VPC delete if left behind. Then terraform destroy runs from environments/prod on my laptop, never from bootstrap. After it, I check for leftover clusters, load balancers, volumes, NAT gateways and Elastic IPs, and delete the Route 53 records ExternalDNS leaves behind.