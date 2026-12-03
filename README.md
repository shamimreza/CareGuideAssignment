# CareGuide DevOps Engineer Assessment

Production-ready, containerized, observable Go microservice deployed end-to-end with GitHub Actions CI/CD, AWS Terraform IaC, local Kubernetes (`kind`), a 6-component Prometheus + Loki + Grafana observability stack, and Linux host health automation.

---

## Table of Contents

1. [Repository Structure](#repository-structure)
2. [Architecture Diagram](#architecture-diagram)
3. [Prerequisites & Quick Start (Local Docker Compose)](#prerequisites--quick-start-local-docker-compose)
4. [Step 1: Application & Containerization](#step-1-application--containerization)
5. [Step 2: CI/CD Pipeline (GitHub Actions)](#step-2-cicd-pipeline-github-actions)
6. [Step 3: Infrastructure as Code (Terraform)](#step-3-infrastructure-as-code-terraform)
7. [Step 4: Kubernetes Deployment](#step-4-kubernetes-deployment)
8. [Step 5: Observability Stack](#step-5-observability-stack)
9. [Step 6: Linux Automation Scripting](#step-6-linux-automation-scripting)
10. [Design Decisions](#design-decisions)
11. [Deployment & Rollback Strategy](#deployment--rollback-strategy)
12. [Security Considerations](#security-considerations)
13. [Monthly AWS Cost Estimate (Production)](#monthly-aws-cost-estimate-production)
14. [What I Would Improve With More Time](#what-i-would-improve-with-more-time)
15. [AI Tools Usage Note](#ai-tools-usage-note)

---

## Repository Structure

```text
.
├── .github/workflows/
│   ├── ci.yml                              # PR checks: golangci-lint, go test -race, hadolint, shellcheck, Trivy CRITICAL gate
│   └── cd.yml                              # Main/tag CD: multi-arch build/push (GHCR + ECR) & SSM EC2 deploy + rollback
├── cmd/server/main.go                      # Entrypoint, graceful SIGTERM shutdown, -healthcheck probe
├── internal/
│   ├── config/                             # Env-based configuration & validation + unit tests
│   ├── metrics/                            # Zero-dependency Prometheus 0.0.4 registry + unit tests
│   └── server/                             # HTTP handlers, JSON logging middleware, route normalization + unit tests
├── terraform/
│   ├── bootstrap/                          # S3 remote state bucket (versioned, encrypted, TLS-only) + DynamoDB lock table
│   ├── environments/                       # staging.tfvars & production.tfvars
│   ├── templates/user_data.sh.tftpl        # AL2023 Docker + SSM + CloudWatch awslogs bootstrap script
│   ├── backend.tf, compute.tf, data.tf     # Default VPC, SG (8080 only), IMDSv2 EC2, encrypted gp3 EBS
│   └── ecr_logs.tf, iam.tf, outputs.tf, variables.tf, versions.tf
├── k8s/
│   ├── kind-config.yaml                    # Local kind cluster with ingress port mappings
│   ├── kustomization.yaml, namespace.yaml
│   ├── configmap.yaml, secret.example.yaml # Secret template (real secrets applied imperatively, never committed)
│   └── deployment.yaml, service.yaml, ingress.yaml, hpa.yaml, pdb.yaml
├── monitoring/
│   ├── alloy/config.alloy                  # Docker service discovery & low-cardinality JSON log pipeline
│   ├── loki/loki-config.yaml               # TSDB v13 local storage + 168h retention compactor
│   ├── prometheus/
│   │   ├── prometheus.yml                  # Scrapes app, node-exporter, cadvisor, prometheus
│   │   └── alerts.yml                      # 5 alerting rules with threshold/duration rationale
│   └── grafana/
│       ├── provisioning/                   # Datasources (Prometheus, Loki) & dashboard provider as code
│       └── dashboards/                     # application.json, host.json, containers.json
├── scripts/
│   ├── system_health.sh                    # Host health collector, thresholds, JSON mode, exit codes, log rotation
│   └── systemd/                            # system-health.service & system-health.timer (every 5 min)
├── docs/screenshots/                       # Live Grafana dashboard captures
├── Dockerfile                              # Multi-stage static Go build -> gcr.io/distroless/static-debian12:nonroot
├── docker-compose.yml                      # Local app service (port 8080, hardened, resource limits)
├── docker-compose.monitoring.yml           # 6-component observability stack (internal network, Grafana on :3000)
├── .env.example                            # Local environment template
├── .golangci.yml                           # golangci-lint configuration
└── VERSION                                 # Semantic version source of truth (1.0.0)
```

---

## Architecture Diagram

```mermaid
flowchart TD
    Dev[Developer Push / PR] --> GH[GitHub Repository]

    subgraph CI[GitHub Actions - Pull Request CI]
        LintGo[golangci-lint + go vet + go test -race + coverage]
        LintInfra[hadolint Dockerfile + shellcheck scripts]
        TrivyCI[Docker Build + Trivy Scan - fail on CRITICAL]
    end

    subgraph CD[GitHub Actions - Main / Tag CD]
        BuildMulti[Multi-Arch Buildx - amd64 & arm64 + GHA Cache]
        TagPush[Push sha-7char & semver tags]
        OIDC[GitHub OIDC AssumeRole - zero static keys]
        SSMDeploy[AWS SSM SendCommand -> /health smoke test -> auto-rollback on fail]
    end

    GH -->|Pull Request| CI
    GH -->|Push to main / v* tag| CD
    BuildMulti --> TagPush
    TagPush --> GHCR[(GHCR)]
    TagPush -->|When AWS vars set| ECR[(Amazon ECR)]
    CD --> OIDC --> SSMDeploy

    subgraph AWS[AWS Production / Staging - Terraform]
        TFState[(S3 Remote State + Lock)]
        EC2[EC2 AL2023 t3.micro + SG 8080 only + IAM Instance Profile]
        CW[(CloudWatch Logs)]
        SSMDeploy --> EC2
        ECR -->|IAM Pull| EC2
        EC2 -->|awslogs driver| CW
    end

    subgraph K8S[Local Kubernetes - kind]
        Ingress[Nginx Ingress / port-forward] --> K8sSvc[ClusterIP Service :80]
        K8sSvc --> Pods[Deployment 2-5 Pods via HPA - non-root & read-only rootfs]
        K8sCfg[ConfigMap + Imperative Secret] --> Pods
    end

    subgraph OBS[Local Observability Stack - Docker Compose app-net]
        App[Go App :8080] -->|/metrics| Prom[Prometheus 15d retention]
        NodeExp[Node Exporter] -->|/metrics| Prom
        cAdv[cAdvisor] -->|/metrics| Prom
        App -->|JSON stdout| Alloy[Grafana Alloy Docker SD]
        Alloy -->|Parsed logs + low-card labels| Loki[Loki 7d retention]
        Prom -->|PromQL + Alerts| Graf[Grafana :3000 - Only Exposed Port]
        Loki -->|LogQL| Graf
    end
```

---

## Prerequisites & Quick Start (Local Docker Compose)

### Prerequisites

- **Docker Engine / Docker Desktop** with Compose v2 (`docker compose version`)
- **Go 1.24+** (only needed to run unit tests outside Docker)
- **kubectl** and **kind** (for Step 4 Kubernetes deployment)
- **Terraform 1.9+** (or run via `hashicorp/terraform:1.10` Docker image for Step 3)

### Run the App + Full Observability Stack Locally

1. Clone the repository and create your local `.env` from the template:
   ```bash
   git clone https://github.com/shamimreza/CareGuideAssignment.git
   cd CareGuideAssignment
   cp .env.example .env
   ```
   *(Review `.env` and customize `GRAFANA_ADMIN_PASSWORD` if desired; `.env` is gitignored.)*

2. Start **only the application** (Step 1):
   ```bash
   docker compose up --build -d
   ```

3. Or start the **application + full 6-component observability stack** (Steps 1 + 5):
   ```bash
   docker compose -f docker-compose.yml -f docker-compose.monitoring.yml up --build -d
   ```

4. Verify containers and endpoints:
   ```bash
   docker compose -f docker-compose.yml -f docker-compose.monitoring.yml ps
   curl -s http://localhost:8080/
   curl -s http://localhost:8080/health
   curl -s http://localhost:8080/metrics | head -n 20
   ```

5. Access **Grafana**:
   - URL: `http://localhost:3000`
   - Username / Password: values from `.env` (`admin` / `changeme-local-only` by default in `.env.example`)
   - Navigate to **Dashboards → DevOps Task** to view:
     - **Application Overview & Logs**
     - **Host System Metrics**
     - **Container Metrics (cAdvisor)**

---

## Step 1: Application & Containerization

### Endpoints & Runtime Behavior

| Endpoint | Method | Response |
|---|---|---|
| `/` | `GET` | `200 OK`: `{"message":"Hello from DevOps Task!","status":"running","version":"<APP_VERSION>"}` |
| `/health` | `GET`, `HEAD` | `200 OK`: `{"status":"ok"}` (`503 Service Unavailable` during `SIGTERM` drain) |
| `/metrics` | `GET` | `200 OK` Prometheus text `0.0.4`: `app_info`, `app_uptime_seconds`, `http_requests_total`, `http_request_errors_total`, `http_request_duration_seconds` |

Configuration is read strictly from environment variables (`PORT`, `LOG_LEVEL`, `APP_ENV`, `APP_VERSION`, `SHUTDOWN_TIMEOUT`). Every HTTP request emits a structured JSON log line to `stdout` via Go's `log/slog`, and `SIGTERM`/`SIGINT` triggers `http.Server.Shutdown` with `/health` flipping to `503` while in-flight requests drain.

### Unit Tests

Run unit tests and coverage locally:

```bash
go vet ./...
go test -v -cover ./...
# On Linux/macOS (with CGO):
go test -v -race -covermode=atomic -coverprofile=coverage.out ./...
```

Observed test results & statement coverage:
- `devops-task/internal/config` — **PASS (`87.1%`)**
- `devops-task/internal/metrics` — **PASS (`96.1%`)**
- `devops-task/internal/server` — **PASS (`90.4%`)**

### Container Image

The multi-stage [Dockerfile](file:///c:/Users/shami/CareGuideAssignment/Dockerfile) compiles a static `CGO_ENABLED=0` binary inside `golang:1.27.4-alpine` (pinned by SHA256 digest) and copies only `/app/server` into `gcr.io/distroless/static-debian12:nonroot` (pinned by SHA256 digest), running as numeric `USER 65532:65532` with OCI labels and a built-in `-healthcheck` flag (`CMD ["/app/server", "-healthcheck"]`).

- **Final Image Size (`docker images`):** **16.7 MB** disk usage (**3.88 MB** content size).

---

## Step 2: CI/CD Pipeline (GitHub Actions)

### Pull Request Workflow (`.github/workflows/ci.yml`)

Runs on every Pull Request targeting `main`:
1. **`lint-and-test`**: `golangci-lint` (`v1.64.8`), `go vet`, `go test -v -race -covermode=atomic`, publishes coverage summary to `$GITHUB_STEP_SUMMARY`, and uploads `coverage.out`.
2. **`lint-infra`**: `hadolint` on `Dockerfile` (`failure-threshold: warning`) and `shellcheck --severity=warning` on all `*.sh` scripts.
3. **`container-scan`**: Builds the Docker image with Buildx GitHub Actions cache (`type=gha`) and runs Trivy failing on any `CRITICAL` CVE (`exit-code: "1"`).

### Main CD Workflow (`.github/workflows/cd.yml`)

Runs on push to `main` or `v*.*.*` tags:
1. **`build-and-push`**: Builds multi-architecture images (`linux/amd64`, `linux/arm64`) with QEMU + Buildx GHA layer caching, tagging with both immutable git SHA (`sha-<7chars>`) and semantic version (`VERSION` / tag) — never relying on `latest` alone. Pushes to **GHCR** (`ghcr.io`) automatically via `GITHUB_TOKEN`, and conditionally to **Amazon ECR** via GitHub OIDC.
2. **`deploy-ec2`**: When AWS repository variables are configured, authenticates via **GitHub OIDC** (`id-token: write`, zero static AWS keys) and executes an **AWS SSM `send-command`** script on the EC2 instance that pulls the new image, restarts the hardened container, runs up to 10 `/health` smoke checks, and **automatically rolls back** to `/var/lib/devops-task/last_good_image` if the smoke test fails.

### Required Secrets & Repository Variables

| Name | Type | Required For | Purpose |
|---|---|---|---|
| `GITHUB_TOKEN` | Built-in Secret | GHCR push | Automatic package authentication (`packages: write`); no manual secret needed |
| `AWS_REGION` | Repo Variable | AWS ECR + EC2 deploy | Target AWS region (e.g., `us-east-1`) |
| `AWS_ROLE_ARN` | Repo Variable | AWS ECR + EC2 deploy | IAM Role ARN trusting GitHub OIDC (`github_oidc_deploy_role_arn` Terraform output) |
| `ECR_REPOSITORY` | Repo Variable | AWS ECR push | ECR repository name (e.g., `devops-task-production`) |
| `EC2_INSTANCE_ID` | Repo Variable | EC2 SSM deploy | Target EC2 instance ID (`instance_id` Terraform output) |
| `AWS_LOG_GROUP` | Repo Variable | CloudWatch logging | Optional CloudWatch log group (`cloudwatch_log_group_name` output) |

No long-lived AWS access keys (`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`) are used anywhere.

---

## Step 3: Infrastructure as Code (Terraform)

All Terraform code lives under `terraform/` and supports both `staging` and `production` via `terraform/environments/*.tfvars`.

### 1. Bootstrap Remote State (One-Time)

Creates an encrypted, versioned, public-blocked, TLS-only S3 bucket and DynamoDB lock table:

```bash
cd terraform/bootstrap
terraform init
terraform apply -var="state_bucket_name=<unique-tfstate-bucket-name>"
```

### 2. Provision Staging or Production

```bash
cd terraform
terraform init \
  -backend-config="bucket=<unique-tfstate-bucket-name>" \
  -backend-config="key=devops-task/staging/terraform.tfstate" \
  -backend-config="region=us-east-1" \
  -backend-config="dynamodb_table=devops-task-tfstate-lock"

terraform plan -var-file="environments/staging.tfvars" -out=tfplan
terraform apply tfplan
```

### 3. Clean Up Resources

```bash
terraform destroy -var-file="environments/staging.tfvars"
```

### Validation & Live AWS Execution Status

Static validation via `hashicorp/terraform:1.10` and `aquasec/trivy:latest`:
- `terraform fmt -check -recursive` — **PASS**
- `terraform init -backend=false && terraform validate` (root + `bootstrap/`) — **`Success! The configuration is valid.`**
- `trivy config --severity HIGH,CRITICAL` — **0 findings** across IAM, IMDSv2 (`http_tokens = "required"`), encrypted `gp3` EBS, CloudWatch Logs retention, ECR immutability/scanning, and S3 public access blocks. *(Only expected Free-Tier items: outbound `443`/`53` on the SG for GHCR/ECR/SSM API access without paid VPC endpoints, and SSE-S3 `AES256` on the state bucket instead of a paid KMS CMK.)*

Live AWS Staging execution (`us-east-1`, Terraform `v1.10.5`, AWS provider `v5.100.0`) — **applied, verified end-to-end, and destroyed**:
- **Remote State Bootstrap (`terraform/bootstrap`):** `Apply complete! Resources: 6 added, 0 changed, 0 destroyed.` (versioned/encrypted/TLS-only S3 state bucket + DynamoDB `PAY_PER_REQUEST` lock table `ACTIVE`).
- **Staging Provisioning (`environments/staging.tfvars`):** `Plan: 13 to add, 0 to change, 0 to destroy.` → `Apply complete! Resources: 13 added, 0 changed, 0 destroyed.`
- **Real Bug Caught & Fixed Live:** Initial `ec2 get-console-output` surfaced `unknown log opt 'awslogs-stream-prefix' for awslogs log driver` (`awslogs-stream-prefix` is ECS-only; Docker Engine requires `awslogs-stream`). Fixed in [terraform/templates/user_data.sh.tftpl](terraform/templates/user_data.sh.tftpl) and [.github/workflows/cd.yml](.github/workflows/cd.yml), then replaced `aws_instance.app` (`1 added, 0 changed, 1 destroyed`).
- **Live HTTP Endpoints (`t3.micro`, port `8080`):**
  - `GET /` → `{"message":"Hello from DevOps Task!","status":"running","version":"1.0.0"}`
  - `GET /health` → `{"status":"ok"}`
  - `GET /metrics` → `app_info{version="1.0.0",env="staging"} 1`, `http_requests_total`, `http_request_duration_seconds_count`
- **CloudWatch Logs (`/devops-task/staging/app`, stream `devops-task-app`):** Verified structured JSON container logs delivered via Docker `awslogs` (`"msg":"server starting"` and `"msg":"http_request"` events for `/`, `/health`, `/metrics`).
- **Security & AWS Control Plane Checks:**
  - AWS SSM Agent: `PingStatus: "Online"` (`AgentVersion: "3.3.5828.0"`, Amazon Linux 2023)
  - IMDSv2 & Storage: `HttpTokens: "required"`, `HttpPutResponseHopLimit: 1`, root `20 GiB gp3` EBS `Encrypted: true`
  - Security Group: inbound TCP `8080` only (no SSH port `22`), outbound `443`/`53` only
  - Amazon ECR (`devops-task-staging`): `IMMUTABLE` tags, `scanOnPush: true`, `AES256` encryption
- **Teardown & Zero Leftover Verification:** `terraform destroy -var-file="environments/staging.tfvars"` → **`Destroy complete! Resources: 13 destroyed.`** Ephemeral test state bucket/DynamoDB table were also removed and verified empty across EC2, ECR, CloudWatch Logs, DynamoDB, and S3 (`$0` ongoing cost).

---

## Step 4: Kubernetes Deployment

Manifests under `k8s/` use Kustomize (`kustomization.yaml`) with security hardening (`runAsNonRoot: true`, UID/GID `65532`, `RuntimeDefault` seccomp, `readOnlyRootFilesystem: true`, `allowPrivilegeEscalation: false`, `capabilities.drop: ["ALL"]`, `automountServiceAccountToken: false`), CPU/memory requests & limits, `RollingUpdate` (`maxUnavailable: 0, maxSurge: 1`), `HorizontalPodAutoscaler` (`2–5` replicas at `70%` CPU), and `PodDisruptionBudget` (`minAvailable: 1`).

### Secrets Handling Approach

Plaintext secrets are **never** committed to Git (`k8s/secret.yaml` is in `.gitignore`, and `k8s/secret.example.yaml` is excluded from `k8s/kustomization.yaml`). Locally, the secret is created imperatively before applying manifests:

```bash
kubectl apply -f k8s/namespace.yaml
kubectl -n devops-task create secret generic devops-task-secret \
  --from-literal=APP_API_KEY="local-demo-key" \
  --dry-run=client -o yaml | kubectl apply -f -
```

### Local `kind` Deployment & Access

```bash
# Build v1.0.0 and v1.1.0 images locally
docker build --build-arg APP_VERSION=1.0.0 -t devops-task-app:1.0.0 .
docker build --build-arg APP_VERSION=1.1.0 -t devops-task-app:1.1.0 .

# Create cluster and load images
kind create cluster --name devops-task --config k8s/kind-config.yaml
kind load docker-image devops-task-app:1.0.0 devops-task-app:1.1.0 --name devops-task

# Apply namespace, imperative secret, and Kustomize manifests
kubectl apply -f k8s/namespace.yaml
kubectl -n devops-task create secret generic devops-task-secret --from-literal=APP_API_KEY=local-demo-key --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -k k8s/
kubectl -n devops-task rollout status deployment/devops-task --timeout=120s

# Access via port-forward (alternative to installing an Ingress controller in kind)
kubectl -n devops-task port-forward svc/devops-task 18080:80
```

### Zero-Downtime Rolling Update & Rollback (Captured Output)

```text
$ kubectl -n devops-task get pods,deploy,svc,hpa,pdb
NAME                               READY   STATUS    RESTARTS   AGE
pod/devops-task-6ddf455c97-2t4f9   1/1     Running   0          46s
pod/devops-task-6ddf455c97-zll9c   1/1     Running   0          46s

NAME                          READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/devops-task   2/2     2            2           46s

NAME                  TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)   AGE
service/devops-task   ClusterIP   10.96.241.131   <none>        80/TCP    46s

NAME                                              REFERENCE                TARGETS              MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/devops-task   Deployment/devops-task   cpu: <unknown>/70%   2         5         2          46s

NAME                                     MIN AVAILABLE   MAX UNAVAILABLE   ALLOWED DISRUPTIONS   AGE
poddisruptionbudget.policy/devops-task   1               N/A               1                     46s

# Probe initial v1.0.0 via port-forward:
{"message":"Hello from DevOps Task!","status":"running","version":"1.0.0"}

$ kubectl -n devops-task set image deployment/devops-task app=devops-task-app:1.1.0
deployment.apps/devops-task image updated
$ kubectl -n devops-task rollout status deployment/devops-task --timeout=120s
Waiting for deployment "devops-task" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-task" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-task" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-task" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "devops-task" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "devops-task" rollout to finish: 1 old replicas are pending termination...
deployment "devops-task" successfully rolled out
$ kubectl -n devops-task rollout history deployment/devops-task
deployment.apps/devops-task 
REVISION  CHANGE-CAUSE
1         <none>
2         <none>

# Probe updated v1.1.0 via port-forward:
{"message":"Hello from DevOps Task!","status":"running","version":"1.1.0"}

$ kubectl -n devops-task rollout undo deployment/devops-task
deployment.apps/devops-task rolled back
$ kubectl -n devops-task rollout status deployment/devops-task --timeout=120s
Waiting for deployment "devops-task" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-task" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-task" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-task" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "devops-task" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "devops-task" rollout to finish: 1 old replicas are pending termination...
deployment "devops-task" successfully rolled out
$ kubectl -n devops-task rollout history deployment/devops-task
deployment.apps/devops-task 
REVISION  CHANGE-CAUSE
2         <none>
3         <none>

# Probe rolled-back v1.0.0 via port-forward:
{"message":"Hello from DevOps Task!","status":"running","version":"1.0.0"}
```

### How This Setup Changes for Production on Amazon EKS

| Area | Local `kind` Setup | Production Amazon EKS |
|---|---|---|
| **Ingress & TLS** | `nginx` Ingress / `kubectl port-forward` over HTTP | **AWS Load Balancer Controller** provisioning an ALB with `alb.ingress.kubernetes.io/scheme: internet-facing`, ACM TLS certificates (`ssl-redirect`), and WAFv2 |
| **Secrets Management** | Imperative `kubectl create secret` | **External Secrets Operator (ESO)** or **AWS Secrets & Configuration Provider (ASCP) CSI driver** syncing from AWS Secrets Manager / SSM Parameter Store |
| **Autoscaling** | Pod HPA only (`metrics-server` optional) | **metrics-server** for HPA + **Karpenter** (or Cluster Autoscaler) for node provisioning across Multi-AZ spot/on-demand node pools |
| **IAM for Pods** | `automountServiceAccountToken: false` | **EKS Pod Identity** or **IRSA** (IAM Roles for Service Accounts) so pods needing AWS APIs (e.g., Secrets Manager) get short-lived scoped STS tokens without node-level over-permissioning |
| **Image Registry** | `kind load docker-image` (`IfNotPresent`) | Immutable ECR images (`<acct>.dkr.ecr.<region>.amazonaws.com/devops-task:sha-...`) pulled via VPC ECR endpoints |

---

## Step 5: Observability Stack

### Components & Retention

| Component | Pinned Image | Host Port | Retention | Role |
|---|---|---|---|---|
| **Prometheus** | `prom/prometheus:v3.2.1` | Internal only (`9090`) | `15d` / `2GB` | Scrapes `app:8080/metrics`, `node-exporter:9100`, `cadvisor:8080`, `localhost:9090` |
| **Loki** | `grafana/loki:3.4.2` | Internal only (`3100`) | `168h` (7d) + Compactor | TSDB v13 log store with structured metadata |
| **Grafana Alloy** | `grafana/alloy:v1.7.5` | Internal only (`12345`) | Stateless | Docker SD log collector, JSON parser, low-cardinality relabeling |
| **Node Exporter** | `prom/node-exporter:v1.9.0` | Internal only (`9100`) | Stateless | Host CPU, memory, disk, network, load metrics |
| **cAdvisor** | `gcr.io/cadvisor/cadvisor:v0.55.1` | Internal only (`8080`) | Stateless | Per-container CPU, memory, memory % of limit, network metrics |
| **Grafana** | `grafana/grafana:11.5.2` | `3000` (only exposed port) | Persistent volume | Provisioned datasources + 3 JSON dashboards |

### Log Label Cardinality Strategy (`monitoring/alloy/config.alloy`)

Loki indexes every unique label combination as a separate stream. High-cardinality fields (like raw `path`, `remote_addr`, or `duration_ms`) cause stream explosion and high memory/index overhead.

- **Indexed Stream Labels (`stage.labels`):** Only bounded, low-cardinality fields:
  - `service` / `container` (fixed set of Compose services)
  - `level` (`INFO`, `WARN`, `ERROR`)
  - `route` (normalized by the Go server to `/`, `/health`, `/metrics`, or `unmatched`)
  - `env` (`development`, `staging`, `production`)
- **Structured Metadata (`stage.structured_metadata`) & JSON Query Parsing:** High-cardinality per-request fields (`path`, `status`, `method`, `duration_ms`) are stored as structured metadata and parsed on-demand via `| json` in LogQL without fragmenting Loki's index.

### Alerting Rules & Justification (`monitoring/prometheus/alerts.yml`)

| Alert | Expression Summary | `for` | Severity | Reasoning |
|---|---|---|---|---|
| `AppInstanceDown` | `up{job="devops-task-app"} == 0` | `1m` | `critical` | 1m covers ~4 consecutive 15s scrapes, avoiding false pages on brief restarts while catching true outages fast |
| `AppHighErrorRate` | `error_ratio > 5%` (with traffic guard `> 0.05 req/s`) | `2m` | `warning` | Filters out single-request noise on quiet environments while alerting promptly on sustained 4xx/5xx regressions |
| `AppHighLatencyP95` | `p95(http_request_duration_seconds) > 0.5s` (excluding `/metrics`) | `5m` | `warning` | 500ms p95 indicates user-visible degradation; 5m smooths transient GC/cold-start spikes |
| `HostHighDiskUsage` | `(1 - avail/size) * 100 > 80%` (real filesystems) | `5m` | `warning` | 80% leaves headroom to investigate and rotate logs before disk exhaustion crashes Docker/Loki |
| `ContainerHighMemoryUsage` | `working_set / spec_limit > 85%` | `3m` | `warning` | Catches memory growth early enough to scale or investigate before the kernel OOM-killer terminates the container |

### Host Mounts & Privileges (`docker-compose.monitoring.yml`)

| Service | Mounts / Privileges | Why Needed |
|---|---|---|
| **Node Exporter** | `/proc:/host/proc:ro`, `/sys:/host/sys:ro`, `/:/rootfs:ro` (all read-only) | Reads host kernel CPU/memory/load (`/proc`), device/network stats (`/sys`), and host filesystem capacity (`/`) without write access |
| **cAdvisor** | `privileged: true`, `/:/rootfs:ro`, `/var/run:/var/run:ro`, `/sys:/sys:ro`, `/var/lib/docker/:/var/lib/docker:ro`, `/dev/disk/:/dev/disk:ro` | `privileged: true` + `/sys` + `/var/lib/docker` allow reading Linux cgroup v2 counters and Docker/containerd layer metadata; all host directories are mounted `:ro` |
| **Grafana Alloy** | `/var/run/docker.sock:/var/run/docker.sock:ro` | Discovers running containers and tails Docker JSON log files read-only without exposing Docker socket to the network |

### Dashboard Screenshots

#### 1. Application Overview & Logs (with side-by-side Loki Logs panel)
![Application Overview & Logs Dashboard](docs/screenshots/application-dashboard.png)

#### 2. Host System Metrics (Node Exporter)
![Host System Metrics Dashboard](docs/screenshots/host-dashboard.png)

#### 3. Container Metrics (cAdvisor)
![Container Metrics Dashboard](docs/screenshots/containers-dashboard.png)

### Walkthrough: *"An error spike appears on the Application dashboard. How do you find the cause using these tools?"*

1. **Scope the spike on the Application dashboard:** Look at **Error Rate (4xx/5xx req/s)** and **Request Rate by Route & Status** (`application-dashboard.png`). Identify the exact time window, HTTP status code (`404`, `405`, or `5xx`), and route (`route="/"`, `"/health"`, or `"unmatched"`), and check **Request Latency (p50/p95/p99)** to see whether failures are fast rejections (e.g., `404`/`405`) or slow timeouts (`5xx`).
2. **Correlate with Loki logs in the same view:** Immediately inspect the **Application Logs (Loki)** panel directly beside the latency chart for that same time range. Filter with `{service="app", level=~"WARN|ERROR"} | json` (or `| status >= 400`) to inspect the exact raw `path`, `method`, `status`, `remote_addr`, and error message — without ever leaving the dashboard.
3. **Rule out resource/host bottlenecks:** If logs show timeouts or slow `duration_ms` (`5xx`), switch to **Container Metrics (cAdvisor)** to verify whether `devops-task-app` hit its CPU throttle or `128 MiB` memory limit (`Container Memory Usage Relative to Limit`), then check **Host System Metrics** for disk exhaustion (`> 80%`), high load average, or network saturation.
4. **Trace to release & mitigate:** Check the `version` field in the structured JSON log or `app_info{version,env}` metric in Prometheus; if correlated with a recent rollout, trigger a rollback (`kubectl rollout undo` or CD image rollback).

---

## Step 6: Linux Automation Scripting

[scripts/system_health.sh](file:///c:/Users/shami/CareGuideAssignment/scripts/system_health.sh) (`set -euo pipefail`, `shellcheck` clean with 0 warnings) collects CPU usage (`/proc/stat`), memory usage (`/proc/meminfo`), disk usage across all mounted filesystems (`df -P -T`), load average (`/proc/loadavg`), and top 5 processes by memory (`ps` with a `/proc/[0-9]*/status` fallback).

### Usage & Flags

```bash
./scripts/system_health.sh --help
./scripts/system_health.sh --disk 80 --cpu 90 --mem 85
./scripts/system_health.sh --json --log-file /var/log/system_health/health_log.txt
```

- **Exit codes:** `0` = healthy, `1` = warning (`[WARNING]`), `2` = critical (`[CRITICAL]`).
- **Log rotation:** Rotates `health_log.txt` → `.1`..`.5` once size reaches `--max-log-bytes` (default `1048576` bytes).
- **Scheduling (every 5 minutes):** Install [system-health.service](file:///c:/Users/shami/CareGuideAssignment/scripts/systemd/system-health.service) + [system-health.timer](file:///c:/Users/shami/CareGuideAssignment/scripts/systemd/system-health.timer) under `/etc/systemd/system/` (`systemctl enable --now system-health.timer`), or add the documented `cron` entry:
  ```cron
  */5 * * * * /usr/local/bin/system_health.sh --log-file /var/log/system_health/health_log.txt >/dev/null 2>&1
  ```

### Observed Sample Output (Linux `debian:bookworm-slim`)

```text
=== System Health Check [2026-12-02T19:51:19Z] host=35f5596eea24 status=healthy ===
CPU Usage     : 13% (warn=99%, crit=100%)
Memory Usage  : 23% (1843/7875 MiB, warn=99%, crit=100%)
Load Average  : 3.37 (1m), 2.39 (5m), 1.55 (15m)
Disk Usage    :
  - /mnt (9p): 78% used (367788/475933 MiB, avail=108145 MiB)
  - /etc/hosts (ext4): 1% used (8926/1031018 MiB, avail=969647 MiB)
Top 5 Processes by Memory:
  - PID=27737 CMD=kube-apiserver MEM=4.0% RSS=312MiB
  - PID=32189 CMD=alloy MEM=2.5% RSS=195MiB
  - PID=32312 CMD=grafana MEM=2.4% RSS=191MiB
  - PID=107 CMD=dockerd MEM=1.6% RSS=129MiB
  - PID=31990 CMD=loki MEM=1.6% RSS=125MiB
```

`--json` output (validated with `yq`):
```json
{"timestamp":"2026-12-02T19:51:20Z","hostname":"35f5596eea24","status":"healthy","exit_code":0,"cpu_pct":12,"memory":{"use_pct":23,"used_mb":1844,"total_mb":7875},"load_average":{"1m":3.37,"5m":2.39,"15m":1.55},"disks":[{"mount":"/mnt","fstype":"9p","size_mb":475933,"used_mb":367788,"avail_mb":108145,"use_pct":78},{"mount":"/etc/hosts","fstype":"ext4","size_mb":1031018,"used_mb":8926,"avail_mb":969647,"use_pct":1}],"top_processes":[{"pid":27737,"command":"kube-apiserver","mem_pct":4.0,"rss_mb":312},{"pid":32189,"command":"alloy","mem_pct":2.5,"rss_mb":195},{"pid":32312,"command":"grafana","mem_pct":2.4,"rss_mb":191},{"pid":107,"command":"dockerd","mem_pct":1.6,"rss_mb":129},{"pid":31990,"command":"loki","mem_pct":1.6,"rss_mb":125}],"alerts":[]}
```

---

## Design Decisions

- **Distroless vs. Alpine:** Chose `gcr.io/distroless/static-debian12:nonroot` over Alpine because Go compiles to a static binary (`CGO_ENABLED=0`) needing no libc, package manager, or shell at runtime — minimizing attack surface (`0` OS CVEs in Trivy) and yielding a **16.7 MB** image (`3.88 MB` content). Added a `-healthcheck` flag in the binary so Docker `HEALTHCHECK` works without `curl` or `/bin/sh`.
- **Zero-Dependency Go Prometheus Registry vs. `client_golang`:** Implemented a small, thread-safe Prometheus `0.0.4` registry directly in the Go stdlib (`internal/metrics`), keeping `go.mod` dependency-free (zero third-party supply-chain CVEs and deterministic offline builds), while exposing standard counters and cumulative histogram buckets (`_bucket`, `_sum`, `_count`).
- **EC2 vs. ECS vs. EKS:** Used a single `t3.micro` EC2 instance in Terraform for Free-Tier simplicity and transparent host/Docker visibility, while building `k8s/` manifests to show readiness for Kubernetes orchestration. For managed container workloads without managing Kubernetes control planes, **ECS Fargate + ALB** would sit cleanly between single-EC2 and full EKS.
- **Image Tagging Strategy:** Every CD build pushes immutable git SHA tags (`sha-<7chars>`) alongside semantic versions (`VERSION` / `v*.*.*`). Deployments reference the SHA tag so rollbacks target a deterministic digest rather than a mutable `latest` tag.
- **AWS SSM vs. SSH:** Excluded port `22` completely from the EC2 Security Group and used **AWS Systems Manager (`AmazonSSMManagedInstanceCore`) + GitHub OIDC** for deployments — eliminating SSH key distribution and bastion maintenance.
- **Base Image Upgrade (`golang:1.24.1` → `1.27.4`):** Local Trivy scanning caught `CVE-2025-68121` in Go `1.24.1` `stdlib`; upgrading and digest-pinning to `golang:1.27.4-alpine` resolved it (`0 CRITICAL` CVEs).

---

## Deployment & Rollback Strategy

1. **Pre-merge gates (`.github/workflows/ci.yml`):** Every PR must pass `golangci-lint`, `go vet`, `go test -race`, `hadolint`, `shellcheck`, and Trivy (`CRITICAL` gate).
2. **Immutable promotion (`.github/workflows/cd.yml`):** Merging to `main` builds multi-arch (`amd64`/`arm64`) images tagged with `sha-<short_sha>` + semver and pushes to GHCR/ECR.
3. **EC2 automated rollout & rollback:** CD sends an SSM script that records the currently running `PREVIOUS_IMAGE`, pulls `NEW_IMAGE`, starts the hardened container, and probes `http://127.0.0.1:8080/health` (10 × 2s). If `/health` fails, it captures container logs, immediately restores `PREVIOUS_IMAGE`, re-verifies `/health`, and fails the workflow run.
4. **Kubernetes rollout & rollback:** `maxUnavailable: 0, maxSurge: 1` ensures new pods pass `/health` readiness before old pods receive `SIGTERM` and drain. Rollbacks execute instantaneously via `kubectl -n devops-task rollout undo deployment/devops-task`.

---

## Security Considerations

- **Secrets Management:** Zero secrets in Git (`.env` and `k8s/secret.yaml` are gitignored; `k8s/secret.example.yaml` is excluded from Kustomize). CI/CD authenticates to AWS exclusively via short-lived **GitHub OIDC** tokens (`id-token: write`); EC2 authenticates to ECR and CloudWatch Logs via its **IAM instance profile**.
- **Image & Code Scanning:** Automated `gosec`, `hadolint`, `shellcheck`, and `trivy` (`CRITICAL` blocking gate on PRs + `scan_on_push = true` in ECR).
- **Container & Host Hardening:** Distroless non-root UID `65532`, `readOnlyRootFilesystem: true` / `read_only: true`, `allowPrivilegeEscalation: false`, `no-new-privileges:true`, `cap_drop: ALL`, `RuntimeDefault` seccomp, IMDSv2 enforced (`http_tokens = "required"`), encrypted `gp3` EBS.
- **Network Exposure:** EC2 Security Group opens only port `8080` (no SSH); local observability stack runs on an internal Docker bridge (`app-net`) with **only Grafana (`3000`)** exposed to the host.

---

## Monthly AWS Cost Estimate (Production)

Estimated monthly cost in `us-east-1` for the Terraform-provisioned single-node setup:

| Resource | Configuration | AWS Free Tier (First 12 Mo) | Steady-State Post-Free-Tier (USD/mo) |
|---|---|---|---|
| **EC2 (`t3.micro`)** | 1 × On-Demand Linux (730 hrs) | \$0.00 (750 hrs/mo free) | ~\$7.59 |
| **EBS (`gp3`)** | 20 GiB encrypted root volume | \$0.00 (30 GiB free) | \$1.60 |
| **Amazon ECR** | < 500 MB private repo (10-image lifecycle) | \$0.00 (500 MB free) | ~\$0.05 |
| **CloudWatch Logs** | ~1 GB ingestion/mo, 30-day retention | \$0.00 (5 GB free) | ~\$0.53 |
| **S3 + DynamoDB (TF State)** | < 1 MB state, PAY_PER_REQUEST locks | \$0.00 | < \$0.05 |
| **Data Transfer Out** | ~5 GB/mo internet egress | \$0.00 (100 GB free) | \$0.45 |
| **Total Estimate** | | **\$0.00 / mo** | **~\$10.27 / mo** |

*(Note: Production ALB + NAT Gateway + Multi-AZ EKS would add ~\$73/mo for EKS control plane, ~\$22/mo for ALB, and ~\$32+/mo per NAT Gateway.)*

---

## What I Would Improve With More Time

- **TLS & Private Compute:** Place EC2/EKS nodes in private subnets behind an **ALB with ACM TLS + AWS WAF**, and use VPC Gateway/Interface Endpoints (ECR, SSM, CloudWatch) so outbound `0.0.0.0/0` egress can be removed entirely.
- **Alertmanager Routing & Distributed Tracing:** Add Prometheus **Alertmanager** (Slack/PagerDuty routing) and **OpenTelemetry + Grafana Tempo** for end-to-end trace-to-logs correlation.
- **Supply Chain Integrity:** Sign container images with **Cosign** (keyless OIDC) and attach CycloneDX/SPDX **SBOMs** in `cd.yml`.
- **Helm & GitOps:** Package `k8s/` as a parameterized **Helm chart** (`values-staging.yaml` / `values-prod.yaml`) synced via **ArgoCD**, plus `metrics-server` and a `k6` load test demonstrating live HPA scaling.
- **Automated `system_health.sh` Tests:** Add `bats-core` unit tests for `scripts/system_health.sh` in CI alongside `shellcheck`.

---

## AI Tools Usage Note

AI assistance (Antigravity / Gemini) was used as an engineering pair-programmer to draft boilerplate manifests, workflow YAML, unit tests, and documentation structure, and to iterate quickly on local tooling checks (such as diagnosing `hadolint` `DL3066`, `CVE-2025-68121` via Trivy, `cadvisor:v0.55.1` containerd support on Docker Desktop, and `/proc` fallback handling in `system_health.sh`). Every component, test suite, container build, Kubernetes rollout/rollback, observability query, and shell script was reviewed, understood, and verified locally.
