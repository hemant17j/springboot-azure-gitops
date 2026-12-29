# Spring Boot on AKS with GitOps
 
A small Spring Boot service taken all the way from source code to a GitOps-managed Kubernetes deployment on Azure, with three environments, approval gates and a private container registry.
 
- **dev**: http://dev.hemantsimran.tech
- **stg**: http://stg.hemantsimran.tech
- **prd**: http://prd.hemantsimran.tech
- **Argo CD**: http://argocd.hemantsimran.tech
 
> HTTPS is not enabled yet. It is planned as the last step (cert-manager + Let's Encrypt).
 
---
 
## Architecture
 
```
Developer ──push──► GitHub (hemant17j/springboot-azure-gitops)
                        │
                        │  CI on self-hosted runner (Azure VM, East Asia)
                        ▼
        build → test → scan (Trivy) → push image ──► ACR (private, Premium)
                        │                                  ▲
                        │ bot commits tag@digest           │ private endpoint
                        ▼                                  │
              deploy/overlays/{dev,stg,prd}                │
                        │                                  │
                        │  Argo CD watches Git             │
                        ▼                                  │
   AKS (India South Central) ─────────────────────────────┘
     ├─ nginx-gateway : NGINX Gateway Fabric, static public IP
     ├─ argocd        : Argo CD
     ├─ dev / stg / prd namespaces : the application
```
 
**Request path:** `*.hemantsimran.tech` → static IP → NGINX Gateway → HTTPRoute → Service → Pod.
 
---
 
## Tech stack
 
| Area | Choice |
|---|---|
| Application | Java 25, Spring Boot 4.2.1, Maven wrapper |
| Container | Multi-stage Dockerfile, distroless Java 25 runtime, non-root (UID 65532) |
| CI | GitHub Actions on a self-hosted Azure VM runner |
| Registry | Azure Container Registry (private, private endpoints only) |
| Infrastructure | Terraform (azurerm), remote state in Azure Storage |
| Cluster | AKS, 2 × Standard_B2ms, Azure CNI Overlay |
| Ingress | Gateway API + NGINX Gateway Fabric |
| CD | Argo CD (GitOps), Kustomize overlays per environment |
| Security scan | Trivy (build fails on fixable CRITICAL CVEs) |
 
---
 
## The application
 
| Endpoint | Purpose |
|---|---|
| `/` | Homepage showing version, environment, pod name and start time |
| `/api/health` | Returns `UP` (200) or `503` when not ready |
| `/api/info` | Service name, version, environment, hostname, start time |
| `/actuator/health/liveness` | Kubernetes liveness probe |
| `/actuator/health/readiness` | Kubernetes readiness probe |
 
`APP_VERSION` is baked into the image at build time. `APP_ENVIRONMENT` comes from a ConfigMap in each environment.
 
### Run locally
 
```bash
./mvnw clean verify
java -jar target/demo-app-0.1.0.jar
curl http://localhost:8080/api/health
```
 
### Run with Docker
 
```bash
docker build -t demo-app:local .
docker run --rm -p 8080:8080 -e APP_ENVIRONMENT=local demo-app:local
```
 
---
 
## Repository layout
 
```
.github/workflows/
  ci.yml               build, scan, push, deploy dev, promote stg/prd
  infra-deploy.yml     Terraform: VM, static IP, AKS + ACR
  infra-destroy.yml    Terraform destroy with checkboxes
  argocd-deploy.yml    installs Gateway, Argo CD and the 3 apps
platform/
  VM/                  self-hosted runner VM + cloud-init
  AKS/                 AKS, private ACR, private endpoints
  PIP/                 static public IP for the gateway
argocd/                Helm values for Argo CD, apps and gateway
deploy/
  base/                Deployment, Service, ServiceAccount, HTTPRoute
  overlays/dev|stg|prd namespace, hostname, environment, image tag
src/                   application code and tests
Dockerfile
```
 
---
 
## Environments
 
All three environments are identical except for namespace, hostname and image version.
 
| Env | Namespace | URL | Deployment |
|---|---|---|---|
| dev | `dev` | dev.hemantsimran.tech | Automatic on every push to `main` |
| stg | `stg` | stg.hemantsimran.tech | After approval |
| prd | `prd` | prd.hemantsimran.tech | After approval |
 
The **same image digest** moves from dev to stg to prd. Nothing is rebuilt between environments.
 
---
 
## Deployment process
 
### 1. One-time setup
 
1. **Terraform state storage**: a storage account `sttfstatehemant01` with container `tfstate`.
2. **Service principal** for Terraform, with Owner on the subscription.
3. **GitHub App + Key Vault** (`kv-github-dev-inc-01`) holding the app's client ID, installation ID and private key. The runner VM uses them to register itself.
4. **GitHub secrets**
 
   | Secret | Used by |
   |---|---|
   | `ARM_CLIENT_ID`, `ARM_CLIENT_SECRET`, `ARM_TENANT_ID`, `ARM_SUBSCRIPTION_ID` | infra workflows |
   | `VM_ADMIN_PASSWORD` | VM workflow |
 
5. **GitHub variables**
 
   | Variable | Value |
   |---|---|
   | `ACR_NAME` | `acrappdevisc01` |
   | `IMAGE_REPOSITORY` | `apps/demo-app` |
   | `APP_DOMAIN` | `hemantsimran.tech` |
   | `AKS_RESOURCE_GROUP` | `rg-app-dev-isc-01` |
   | `AKS_NAME` | `aks-dev-cluster-isc-01` |
 
6. **GitHub environments** `stg` and `prd` with required reviewers (repo owner and mentor), limited to the `main` branch.
7. **Runner group**: the org's Default runner group allows public repositories.
8. **DNS**: an `A` record `*.hemantsimran.tech` pointing to the static gateway IP.
 
### 2. Infrastructure
 
Run **infra-deploy** (push to `platform/**` or run manually): (Wait for approx 10 min for the pipeline to complete)
 
```
vm  ──►  aks
pip ─┘
```
 
- **VM**: Ubuntu 24.04 runner with Java 25, Docker, az, kubectl, kubelogin, Helm, Terraform, kustomize and Trivy. It registers itself as an org runner on first boot.
- **PIP**: static public IP `pip-gateway-dev-isc-01`. It lives outside the cluster so it survives cluster rebuilds and DNS never changes.
- **AKS**: cluster, private ACR, private endpoints in the AKS and runner VNets, and AcrPull for the nodes.
 
### 3. Cluster add-ons (Wait for 5 minutes)
 
Run **argocd-deploy** (push to `argocd/**` or run manually). It runs on the VM using its managed identity:
 
1. Installs the Gateway API CRDs.
2. Installs NGINX Gateway Fabric and creates `main-gateway` on the static IP.
3. Installs Argo CD.
4. Creates the Argo CD apps `app-dev`, `app-stg` and `app-prd`.
 
Argo CD then deploys whatever is in `deploy/overlays/*`.
 
### 4. Releasing a change
 
```
push to main
  └─ CI: Build, test and scan
       ├─ unit tests (./mvnw verify)
       ├─ image tag = <pom version>-<short sha>
       ├─ docker build
       ├─ Trivy scan (fails on CRITICAL)
       └─ push to ACR
  └─ Deploy to dev        bot commits tag@digest to overlays/dev
  └─ Promote to stg  ⏸   approval → commit to overlays/stg
  └─ Promote to prd  ⏸   approval → commit to overlays/prd
 
Argo CD notices each commit and rolls out the matching namespace.
```
 
Pull requests to `main` run build, test and scan only. Nothing is pushed or deployed.
 
### 5. Rollback
 
Revert the bot commit for the environment, for example:
 
```bash
git revert <sha of "deploy(prd): ...">
git push
```
 
Argo CD syncs the previous image back.
 
### 6. Tear down
 
Run **infra-destroy**, tick the components to remove and type `DESTROY`. To remove only Argo CD and the gateway, run **argocd-deploy** with `destroy`.
 
---
 
## Security notes
 
- No long-lived credentials in CI. ACR login uses the VM's managed identity, and Git pushes use the built-in `GITHUB_TOKEN`.
- ACR has no public access. Images are pulled and pushed through private endpoints.
- Containers run non-root with a read-only filesystem and all Linux capabilities dropped.
- Only the `dev`, `stg` and `prd` namespaces can attach routes to the public gateway.
- Argo CD UI exec is disabled.
- Pull requests from forks need manual approval before running on the self-hosted runner.
 
---
 
## Screenshots
 
_To be added: build, scan, push, Argo CD apps, each environment, approvals._
 
---
 
## Next steps
 
- HTTPS with cert-manager and Let's Encrypt
- Tighter least-privilege roles for the runner VM
