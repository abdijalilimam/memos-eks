## Step 1 - Repo setup
Created the GitHub repo with terraform/, argocd/, k8s/, docs/ and .github/workflows/. Reused the existing Route 53 zone abdijalil.dev and added the subdomain eks.abdijalil.dev instead of creating a new domain.

## Step 2 - memos local build
Built memos locally to validate the app before containerizing it. The frontend must be built before the Go binary, because the Go build embeds the frontend output (otherwise: "No embeddable frontend found"). Default port is 8081, and build output and *.db files are in .gitignore.

## Step 3 - Postgres with Docker Compose
docker-compose.local.yml (local testing only) runs memos and Postgres together, with a healthcheck so memos waits for Postgres readiness and --driver/--dsn passed through command:. 13 tables in Postgres confirmed memos uses it instead of SQLite, and data survives down/up (only down -v deletes it).

## Step 4 - Dockerfile
Three stages: Node (frontend), Go (backend), Alpine (runtime, non-root). The pnpm install needs web/patches and pnpm-workspace.yaml copied in first and libc6-compat on Alpine, and the frontend writes to ../server/frontend/dist, so web/ and server/ must sit side by side. Alpine over scratch for a debug shell (see decisions.md).

## Step 5 - Push image to ECR
Built with --platform linux/amd64 (arm64 Mac, Intel EKS nodes; the Go build takes about 4 minutes under emulation). Pushed to ECR repo memos (us-east-2, immutable tags, scan on push) as tag cf084ac, the git commit hash.

## Step 6 - Remote state
Created the S3 state bucket by hand (versioned, encrypted, public access blocked), because the backend must exist before Terraform can use it, and it is excluded from teardown. Locking uses native S3 locking (use_lockfile), so DynamoDB is not needed (the table I created was deleted unused).

## Step 7 - Terraform: VPC and IAM modules
Terraform v1.16.4 and AWS provider ~> 6.24 (needed for the regional NAT gateway), with default_tags in provider.tf and the lock file committed. The vpc module builds 3 public and 3 private subnets from a locals map with for_each, an internet gateway, one regional NAT gateway and two route tables. The iam module builds a cluster role (AmazonEKSClusterPolicy) and a node role (three managed policies, no instance profile, since the managed node group creates one).

## Step 7 (continued) - sg, eks, root module
The sg module creates a node security group with ingress TCP 30000-32767 from each public subnet CIDR, using CIDRs because the load balancer is created later by Traefik and has no known security group ID. The eks module creates the cluster (public and private endpoint), a launch template attaching the node SG and the EKS cluster SG, and a managed node group in the private subnets, with depends_on on the iam outputs and NAT gateway. The root module wires the modules through outputs, and variables.tf has no defaults, with values in terraform.tfvars. First apply created 30 resources with 3 nodes Ready on Kubernetes 1.37, then it was destroyed.

## Step 8 - ArgoCD via Terraform
Added the hashicorp/helm provider (~> 3.0, installed 3.3.0), authenticating to the cluster with the endpoint, the decoded CA and an aws eks get-token exec. A helm_release installs argo-cd chart 10.10.5 into the argocd namespace with depends_on module.eks, and all 7 pods reached Running.

## Step 9 - Secrets groundwork
Wrote k8s/namespaces/memos.yaml, one namespace for memos and Postgres, and added an OIDC provider to the eks module (with oidc_provider_arn and oidc_provider_url outputs) to enable IRSA. The external-secrets module creates an IAM role trusted only by the service account external-secrets/external-secrets, allowed GetSecretValue and DescribeSecret on memos-eks/prod/* only. The secret itself is created once with the AWS CLI, so the password never enters Terraform state. Applied in Step 11.

## Step 10 - Disk driver and DNS role
The eks module installs the EBS CSI driver as an EKS add-on with an IRSA role (AmazonEBSCSIDriverPolicy, trusting ebs-csi-controller-sa in kube-system) and depends_on the node group; EBS volumes are single-AZ, and a StorageClass is needed in the Postgres manifests. The external-dns module creates an IRSA role for the service account external-dns/external-dns with ChangeResourceRecordSets scoped to the abdijalil.dev zone (found with a data lookup). ExternalDNS must not touch the earlier project's records in the same zone, which is handled by the domain filter and the TXT ownership id (see Step 12). Applied in Step 11.

## Step 11 - First full run
Created the Postgres password once in AWS Secrets Manager (memos-eks/prod/postgres, JSON key `password`, random hex from openssl), so it never touches git or Terraform state. `terraform apply` built 39 resources, the two role ARN outputs matched the ArgoCD files, and applying `app-of-apps.yaml` made ArgoCD create all five Applications.

## Step 12 - Fixes during the first sync
Two Applications showed Unknown because `targetRevision` was still a placeholder, so I pinned real chart versions (external-dns 1.23.0, kube-prometheus-stack 92.17.1; external-secrets 2.14.0, traefik 42.2.0). memos stayed 0/1 Ready because Kubernetes injects a MEMOS_PORT variable from the memos Service, so memos read port 0; `enableServiceLinks: false` fixed it. ExternalDNS created nothing until domainFilters matched the zone name (abdijalil.dev, not eks.abdijalil.dev), then it created the A, AAAA and two TXT ownership records.

## Step 13 - Teardown order (first run)
Scale the ArgoCD controller to 0, delete the Ingress (ExternalDNS removes the records), delete the Traefik Service (removes the load balancer), delete the apps and their PVCs, check `kubectl get pv` is empty, then `terraform destroy` (39 destroyed). The PVCs must go first, or the EBS disks stay in the account and keep billing. The HTTPS certificate was still open at this point (see Step 20).

## Step 14 - Idle Elastic IPs
The November bill was $17.60, of which $14.45 was VPC. The regional NAT gateway creates its own Elastic IPs, `terraform destroy` doesn't release them, and 4 idle ones kept billing. Found them with `aws ec2 describe-addresses` and CloudTrail (user RegionalEC2ClientSession), and released them with `aws ec2 release-address`. `describe-addresses` is now part of the post-destroy checks.

## Step 15 - Pipeline sign-in (terraform/bootstrap)
A separate Terraform folder with its own state key (memos-eks/bootstrap/terraform.tfstate), applied by hand. The account already had a GitHub OIDC provider, so a data source looks it up. It creates memos-eks-github-terraform (AdministratorAccess, trusted for main and pull requests) and memos-eks-github-app (AmazonEC2ContainerRegistryPowerUser, main only). The first pipeline run failed with "Not authorized to perform sts:AssumeRoleWithWebIdentity" because repos created after July 15, 2026 send a subject with the IDs (`repo:abdijalilimam@137457871/memos-eks@1380529624:...`) and my trust rule used names only. A temporary debug step printed the claims, then I pinned owner ID 137457871 and repo ID 1380529624 and applied (2 changed). An empty backend.tf had earlier made init fall back to local state silently; `terraform init -reconfigure` fixed it.

## Step 16 - Terraform workflow
.github/workflows/terraform.yaml runs on changes to terraform/environments/prod and terraform/modules. On a pull request the plan job runs fmt -check, init, validate and plan. On a push to main the apply job runs `plan -out=tfplan` and `apply tfplan`. A concurrency group (terraform, no cancel) stops two runs from sharing the state. fmt -check failed twice (a misaligned line and a test comment after the last brace); `terraform fmt -recursive` fixed it, and format-only commits to main use `[skip ci]` so no apply runs. A test pull request passed the plan in 21 seconds.

## Step 17 - App workflow and Trivy
.github/workflows/app.yaml runs on pushes to main that change memos/. It signs in with the app role, builds the image, scans it with Trivy (CRITICAL, ignore-unfixed, exit code 1), pushes it to ECR, then updates the image tag in k8s/memos/deployment.yaml and commits it as the bot. The Trivy action is pinned to v0.36.0 because tags of that action were hijacked in March 2026. The first run was blocked on purpose: CVE-2026-118264 in echo/v5 v5.3.1, fixed by upgrading to v5.4.1 (go get and go mod tidy), so tag 2c69068 never reached ECR. The next run pushed 18a94cc and the bot commit a52e082 updated deployment.yaml. The tag is passed between steps with step outputs, which removed the VS Code "Context access might be invalid" warnings. Alpine 3.21 is end of life (later list).

## Step 18 - Cluster access entry
The pipeline role creates the cluster, so only it would be an admin. Added an aws_eks_access_entry and an aws_eks_access_policy_association (AmazonEKSClusterAdminPolicy, cluster scope) for my IAM user, through the admin_principal_arn variable. The first apply failed with "authentication mode must be API or API_AND_CONFIG_MAP", because the cluster was created in CONFIG_MAP mode. Adding access_config with API_AND_CONFIG_MAP made the plan want to replace the cluster, because bootstrap_cluster_creator_admin_permissions (true at creation) cannot change. Setting it to true in the block made it an in-place update: 3 to add, 1 to change, 0 to destroy.

## Step 19 - Building the cluster through the pipeline
PR #2 ran the plan (41 to add) and merging it started the apply. The cluster took 8m34s, then the node group and the EBS add-on, and the apply stopped at the access entry (Step 18). After PR #3 the second apply finished (3 added, 1 changed) and created ArgoCD. `aws eks update-kubeconfig` connected kubectl, 3 nodes were Ready, `kubectl apply -f argocd/bootstrap/app-of-apps.yaml` created the two root apps, and all five Applications became Synced and Healthy.

## Step 20 - HTTPS certificate (fixed)
Traefik requests the certificate once, at startup, and does not retry. First attempt: NXDOMAIN, because the record did not exist yet. After a restart: "tls: unrecognized name", because Traefik had not finished loading its challenge setup. I used Let's Encrypt staging first (caServer line) so failures don't count against production. A harmless change on the live ingress (annotation traefik.ingress.kubernetes.io/router.priority) made Traefik reload and ask again, and the staging certificate arrived (issuer "(STAGING) Ersatz Emmer YR2"). For production I cleared /data/acme.json, removed the caServer line, and merged it through PR #4 (my first push went to a side branch, so ArgoCD saw nothing). Traefik failed once more at startup, the same annotation change fixed it, and the browser showed "Verified by Let's Encrypt" (issuer CN=YR1, HTTP/2 200).

## Step 21 - Monitoring
Traefik metrics are exposed through the chart's ServiceMonitor. In Prometheus (port-forward 9090) the target serviceMonitor/traefik/traefik/0 showed 1/1 up. In Grafana (port-forward 3000, password from the monitoring-grafana secret) I imported the official Traefik dashboard (ID 17346), which showed requests, status codes and response times.

## Step 22 - Final teardown
Deleted all ArgoCD apps first (`kubectl delete application --all -n argocd`), so nothing was recreated, then the namespaces memos, traefik, monitoring, external-dns and external-secrets. Checked that no LoadBalancer service, PVC or PV was left and that only the 3 node volumes remained. `terraform destroy` in environments/prod destroyed 41 resources. Post-destroy checks were all empty: EKS clusters, load balancers, volumes, NAT gateways and Elastic IPs. ExternalDNS had been deleted before it could clean up, so the A, AAAA and two TXT records stayed in Route 53 and I deleted them by hand (records went from 9 to 5).