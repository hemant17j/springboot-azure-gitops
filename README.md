# Spring Boot on AKS with GitOps
 
A small Spring Boot service taken all the way from source code to a GitOps-managed Kubernetes deployment on Azure, with three environments, approval gates, a private container registry and automatic HTTPS.
 
- **dev**: https://dev.hemantsimran.tech
- **stg**: https://stg.hemantsimran.tech
- **prd**: https://prd.hemantsimran.tech
- **Argo CD**: https://argocd.hemantsimran.tech
 
---
 
## Deployment process
 
### 1. One-time setup
 
1. **Terraform state storage**: storage account `sttfstatehemant01`, container `tfstate`.
2. **Service principal** for Terraform, with Owner on the subscription.
3. **Key Vault** `kv-github-dev-inc-01`. It holds:
   - the GitHub App credentials the runner VM uses to register itself
   - the backup of the TLS certificate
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
   | `KEYVAULT_NAME` | `kv-github-dev-inc-01` |
 
6. **GitHub environments** `stg` and `prd` with required reviewers (repo owner and mentor), limited to the `main` branch.
7. **Runner group**: the org's Default runner group allows public repositories. Fork pull requests need approval before they run.
8. **DNS**: an `A` record `*.hemantsimran.tech` pointing to the static gateway IP.
 
### 2. Infrastructure (Wait time 10 minutes)
 
Run **infra-deploy** (push to `platform/**` or run manually):
 
```
vm  ──►  aks
pip ─┘
```
 
- **VM**: Ubuntu 24.04 runner with Java 25, Docker, az, kubectl, kubelogin, Helm, Terraform, kustomize and Trivy. It registers itself as an org runner on first boot.
- **PIP**: static public IP `pip-gateway-dev-isc-01`. It lives outside the cluster, so it survives rebuilds and DNS never changes.
- **AKS**: cluster, private ACR, private endpoints in the AKS and runner VNets, and AcrPull for the nodes.
 
### 3. Cluster add-ons (Initiate this after 10 minutes the infra pipeline is complete)
Validate the self hosted runner - It should be online.
 
Run **argocd-deploy** (push to `argocd/**` or run manually). It runs on the VM using its managed identity:
 
1. Installs the Gateway API CRDs and NGINX Gateway Fabric (`main-gateway` on the static IP).
2. Installs cert-manager.
3. **Restores** the TLS certificate from Key Vault, if a backup exists.
4. Applies the Let's Encrypt issuer, the certificate and the HTTP → HTTPS redirect. It waits until the certificate is Ready.
5. **Backs up** the certificate to Key Vault.
6. Installs Argo CD and creates the apps `app-dev`, `app-stg` and `app-prd`.
 
Because the certificate is restored from Key Vault, the cluster can be rebuilt any number of times without requesting new certificates (which avoids Let's Encrypt rate limits). cert-manager renews the certificate automatically before it expires.
 
### 4. Releasing a change
 The CI&CD pipeline can be ran manually as well.
```
push to main
  └─ Build, test and scan
       ├─ unit tests (./mvnw verify)
       ├─ image tag = <pom version>-<short sha>
       ├─ docker build (version baked in)
       ├─ Trivy scan (fails on CRITICAL)
       └─ push to ACR
  └─ Deploy to dev        bot commits tag@digest to overlays/dev
  └─ Promote to stg  ⏸   approval → commit to overlays/stg
  └─ Promote to prd  ⏸   approval → commit to overlays/prd
 
Argo CD notices each commit and rolls out the matching namespace.
```
 
Pull requests to `main` run build, test and scan only. Nothing is pushed or deployed.
 
### 5. Rollback
 
Revert the bot commit for the environment:
 
```bash
git revert <sha of "deploy(prd): ...">
git push
```
 
Argo CD syncs the previous image back.
 
### 6. Tear down
 
- **infra-destroy**: tick the components to remove and type `DESTROY`.
- **argocd-deploy** with `destroy`: removes only Argo CD, cert-manager and the gateway. The certificate backup in Key Vault is kept.
 
---
 
## Architecture
 
```
Developer ──push──► GitHub (hemant17j/springboot-azure-gitops)
                        │
                        │  CI/CD on self-hosted runner (Azure VM, East Asia)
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
     ├─ nginx-gateway : NGINX Gateway Fabric on a static public IP (HTTP → HTTPS)
     ├─ cert-manager  : Let's Encrypt certificate, backed up to Key Vault
     ├─ argocd        : Argo CD
     └─ dev / stg / prd : the application
```
 
**Request path:** `*.hemantsimran.tech` → static IP → NGINX Gateway (TLS) → HTTPRoute → Service → Pod.
 
---
 
## Tech stack
 
| Area | Choice |
|---|---|
| Application | Java 25, Spring Boot 4.2.1, Maven wrapper |
| Container | Multi-stage Dockerfile, distroless Java 25 runtime, non-root (UID 65532) |
| CI/CD | GitHub Actions on a self-hosted Azure VM runner |
| Registry | Azure Container Registry (private, private endpoints only) |
| Infrastructure | Terraform (azurerm), remote state in Azure Storage |
| Cluster | AKS, 2 × Standard_B2ms, Azure CNI Overlay |
| Ingress | Gateway API + NGINX Gateway Fabric |
| TLS | cert-manager + Let's Encrypt, certificate backed up in Azure Key Vault |
| CD | Argo CD (GitOps), Kustomize overlays per environment |
| Security scan | Trivy (build fails on fixable CRITICAL CVEs) |
 
---
 
## The application
 
| Endpoint | Purpose |
|---|---|
| `/` | Homepage: test phrase, version, environment, pod name, start time |
| `/api/health` | Returns `UP` (200) or `503` when not ready |
| `/api/info` | Service name, version, environment, hostname, start time |
| `/test-phrase.txt` | The current test phrase |
| `/actuator/health/liveness` | Kubernetes liveness probe |
| `/actuator/health/readiness` | Kubernetes readiness probe |
 
- `APP_VERSION` is baked into the image at build time (`<pom version>-<short commit sha>`).
- `APP_ENVIRONMENT` comes from a ConfigMap in each environment.
- The test phrase is read from `src/main/resources/static/test-phrase.txt`.
 
### Run locally
 
```bash
./mvnw clean verify
java -jar target/demo-app-0.1.0.jar
curl http://localhost:8080/api/health
```
 
### Run with Docker
 
```bash
docker build --build-arg APP_VERSION=local-test -t demo-app:local .
docker run --rm -p 8080:8080 -e APP_ENVIRONMENT=local demo-app:local
```
 
---
 
## Repository layout
 
```
.github/workflows/
  ci-cd.yml            build, scan, push, deploy dev, promote stg/prd
  infra-deploy.yml     Terraform: VM, static IP, AKS + ACR
  infra-destroy.yml    Terraform destroy with checkboxes
  argocd-deploy.yml    gateway, cert-manager, TLS, Argo CD and the 3 apps
platform/
  VM/                  self-hosted runner VM + cloud-init
  AKS/                 AKS, private ACR, private endpoints
  PIP/                 static public IP for the gateway
argocd/                Helm values, TLS issuer/certificate, HTTPS redirect
deploy/
  base/                Deployment, Service, ServiceAccount, HTTPRoute
  overlays/dev|stg|prd namespace, hostname, environment, image tag
src/                   application code, homepage and test phrase
Dockerfile
```
 
---
 
## Environments
 
All three environments are identical except for namespace, hostname and image version.
 
| Env | Namespace | URL | Deployment |
|---|---|---|---|
| dev | `dev` | https://dev.hemantsimran.tech | Automatic on every push to `main` |
| stg | `stg` | https://stg.hemantsimran.tech | After approval |
| prd | `prd` | https://prd.hemantsimran.tech | After approval |
 
The **same image digest** moves from dev to stg to prd. Nothing is rebuilt between environments.

---
 
## Validating a release
 
Every release can be traced end to end with two things: the **version** and the **test phrase**.
 
### Version
 
The version is `<pom version>-<short commit sha>`, for example `0.1.0-a0253c6`.
 
| Where | How to check |
|---|---|
| Homepage | The **Version** row |
| API | `curl -s https://dev.hemantsimran.tech/api/info` |
| Git | The bot commit `deploy(dev): 0.1.0-a0253c6` |
| Cluster | `kubectl get deploy app -n dev -o jsonpath='{.spec.template.spec.containers[0].image}'` |
| Registry | `az acr repository show-tags -n acrappdevisc01 --repository apps/demo-app -o table` |
 
The short sha in the version matches the commit that was built. Each environment shows whichever version it was last promoted to.
 
### Test phrase
 
A visible marker that changes with every release.
 
1. Edit `src/main/resources/static/test-phrase.txt`, for example:
   ```
   Release 2: dark mode is coming
   ```
2. Commit and push to `main`.
3. Watch the phrase move through the environments:
 
| Step | dev | stg | prd |
|---|---|---|---|
| After push | **new phrase**, new version | old phrase | old phrase |
| After stg approval | new | **new** | old |
| After prd approval | new | new | **new** |
 
Check it from the command line:
 
```bash
for env in dev stg prd; do
  echo "$env: $(curl -s https://$env.hemantsimran.tech/test-phrase.txt) | $(curl -s https://$env.hemantsimran.tech/api/info | jq -r .version)"
done
```
 
---
 
## Security notes
 
- No long-lived credentials in CI/CD. ACR and Key Vault access use the VM's managed identity, and Git pushes use the built-in `GITHUB_TOKEN`.
- All public traffic is HTTPS. HTTP redirects to HTTPS.
- The TLS private key is stored only in the cluster and in Key Vault, never in Git.
- Containers run non-root with a read-only filesystem and all Linux capabilities dropped.
- Only the `dev`, `stg` and `prd` namespaces can attach routes to the public HTTPS listener.
- Argo CD UI exec is disabled.
- Deployments to `stg` and `prd` need approval from a required reviewer.
 
---
 
## Screenshots
 
_To be added: pipeline run, approvals, Argo CD apps, each environment showing version and test phrase._
 
---
 
