# Errors and fixes

Every problem hit during this project, grouped by area. Each entry says what went wrong, why, and how it was fixed.

---

## 1. App build (memos and Docker)

### "No embeddable frontend found"
- **Cause:** The Go build embeds the built frontend, and the frontend had not been built yet.
- **Fix:** Build the frontend first, then build the Go binary.

### `pnpm install` fails in the Docker build (Alpine)
- **Cause:** `web/patches` and `pnpm-workspace.yaml` were not copied into the image, and Alpine was missing glibc compatibility.
- **Fix:** COPY both files before the install, and add `libc6-compat` before installing pnpm.

---

## 2. Git

### Changes in other folders were not committed
- **Cause:** `git add .` only adds the current folder and everything below it.
- **Fix:** Run `git add -A` from the repo root.

### A push did nothing in ArgoCD
- **Cause:** The change was pushed to a side branch (`fix-auth-mode`). ArgoCD only reads `main`.
- **Fix:** Merge the branch into `main` through a pull request, then refresh the ArgoCD Application.

---

## 3. Terraform basics

### `validate` passed on an empty config
- **Cause:** It was run one folder too high. `validate` only checks the folder it is run in.
- **Fix:** Run it inside each module and inside `environments/prod`.

### Region value rejected in `provider.tf`
- **Cause:** The region string had no quotes.
- **Fix:** Quote it: `"us-east-2"`.

### "Missing required provider" on `validate`
- **Cause:** `.terraform` was deleted before `validate`, and `init` is what downloads the provider into it.
- **Fix:** Run `init`, then `validate`, then clean up.

### "Unreadable module directory"
- **Cause:** A typo in the module folder name (`external-secrects`).
- **Fix:** Rename the folder to match the `source` path, and check it with `ls`.

### `init` silently used local state (bootstrap)
- **Cause:** `backend.tf` and `provider.tf` were empty, so Terraform fell back to local state without warning.
- **Fix:** Fill in both files, then run `terraform init -reconfigure`.

---

## 4. CI/CD (GitHub Actions)

### "Not authorized to perform sts:AssumeRoleWithWebIdentity"
- **Cause:** New repos send a sign-in subject that includes the owner ID and repo ID (`repo:OWNER@ID/REPO@ID:...`). The role's trust rule used the old name-only format.
- **Fix:** Printed the claims in a temporary debug step, pinned the real IDs in the role's trust policy, and applied.

### `terraform fmt -check` failed
- **Cause:** A misaligned line, and a test comment added after the last `}`.
- **Fix:** Run `terraform fmt -recursive`. Push format-only fixes to `main` with `[skip ci]` so no apply runs.

### Trivy blocked the image push (CRITICAL CVE-2026-118264)
- **Cause:** A vulnerable Go dependency, `echo/v5` v5.3.1.
- **Fix:** Upgraded to v5.4.1 with `go get` and `go mod tidy`. The scan did its job: the bad image never reached ECR.

### VS Code warning "Context access might be invalid: TAG"
- **Cause:** The image tag was passed between steps with `GITHUB_ENV`.
- **Fix:** Use step outputs (`$GITHUB_OUTPUT`) instead.

---

## 5. Cluster build

### Access entry failed: "authentication mode must be API or API_AND_CONFIG_MAP"
- **Cause:** The cluster was created in the old `CONFIG_MAP` mode, because no `access_config` was set.
- **Fix:** Added `access_config { authentication_mode = "API_AND_CONFIG_MAP" }` to the cluster.

### The plan wanted to replace the whole cluster
- **Cause:** `bootstrap_cluster_creator_admin_permissions` was `true` when the cluster was created and cannot change afterwards. The new block left it out, so Terraform saw a change and marked it "forces replacement".
- **Fix:** Set `bootstrap_cluster_creator_admin_permissions = true` in the block. The plan became an in-place update (3 to add, 1 to change, 0 to destroy).
- **Note:** Always read the plan before merging.

---

## 6. Helm and ArgoCD

### "Planned version is different from configured version"
- **Cause:** The chart version was written as `10.10.05`.
- **Fix:** Use `10.10.5`.

### ArgoCD Application shows `Unknown` ("improper constraint: REPLACE_WITH_CHART_VERSION")
- **Cause:** `targetRevision` still held the placeholder.
- **Fix:** Pin a real chart version, push it, then refresh the Application.

---

## 7. Apps on the cluster

### memos pod `0/1 Running`, log says "Server running on port 0"
- **Cause:** Kubernetes service links set a `MEMOS_PORT` value in the form `tcp://...`, which memos cannot read.
- **Fix:** Set `enableServiceLinks: false` in the pod spec.

### ExternalDNS: "no changes for the matching hosted zones", site gives NXDOMAIN
- **Cause:** `domainFilters` was `eks.abdijalil.dev`, but the hosted zone is `abdijalil.dev`.
- **Fix:** Set the filter to the zone name.

---

## 8. HTTPS (Traefik and Let's Encrypt)

### Certificate request fails, first with NXDOMAIN, then with "tls: unrecognized name"
- **Cause:** Traefik asks for the certificate once, at startup. At that moment the DNS record does not exist yet and Traefik has not finished loading its challenge setup. It does not retry on its own, so it stays on the default certificate.
- **Fix:**
  1. Test with Let's Encrypt staging first (`caServer`), so failed attempts do not use up production limits.
  2. On a running Traefik, edit the ingress (the annotation `traefik.ingress.kubernetes.io/router.priority`). Traefik reloads and asks again.
  3. Check with `curl -vI https://eks.abdijalil.dev` and look at the `issuer` line.
  4. To switch to production: remove the `caServer` line and clear `/data/acme.json` so the staging certificate is not reused.
- **Note:** This happens on every fresh cluster build, so repeat step 2 after each one.

---

## 9. Billing and teardown

### $17.60 AWS bill for November ($14.45 from VPC)
- **Cause:** The regional NAT gateway creates its own Elastic IPs, and `terraform destroy` does not release them. 4 idle IPs kept billing.
- **Fix:** Released the 4 IPs with `aws ec2 release-address`.
- **Check after every destroy:** `aws ec2 describe-addresses`

### Route 53 records left behind after teardown
- **Cause:** The ArgoCD apps, and ExternalDNS with them, were deleted before ExternalDNS could clean up its own records.
- **Fix:** Delete the 4 records by hand (A, AAAA and the two TXT ownership records) after the destroy.

---

## Teardown checklist

1. Delete the ArgoCD apps (`kubectl delete application --all -n argocd`).
2. Delete the app namespaces (`memos`, `traefik`, `monitoring`, `external-dns`, `external-secrets`).
3. Check there are no LoadBalancer services, PVCs or PVs left.
4. Run `terraform destroy` from `environments/prod` (not `bootstrap`).
5. Check for leftovers: EKS clusters, load balancers, volumes, NAT gateways and Elastic IPs.
6. Delete any leftover Route 53 records by hand.