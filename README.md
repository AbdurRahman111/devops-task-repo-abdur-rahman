# DevOps Task

A small FastAPI service taken from source code to a deployed, observable state.

- [Run locally](#1-run-locally) · [Observability](#2-observability) · [Tests and scripts](#3-tests-and-health-script) · [CI/CD](#4-cicd) · [Terraform](#5-terraform-aws) · [Kubernetes](#6-kubernetes)
- [Architecture](#7-architecture) · [Design decisions](#8-design-decisions) · [Deployment and rollback](#9-deployment-and-rollback) · [Security](#10-security-considerations) · [Cost](#11-monthly-cost-estimate) · [Improvements](#12-what-i-would-improve-with-more-time) · [AI use](#13-use-of-ai-tools)

## Prerequisites

Docker with Compose v2, Git. For Kubernetes: `kubectl` and `kind`. For AWS: AWS CLI v2 and Terraform 1.10 or newer. For tests outside Docker: Python 3.13.

Commands below are written for PowerShell or bash; differences are noted.

## 1. Run locally

```bash
docker compose up -d --build
docker compose ps                      # status becomes "healthy"
curl http://localhost:8080/            # use curl.exe in PowerShell
curl http://localhost:8080/health
curl http://localhost:8080/metrics
```

| Variable | Default | Purpose |
|---|---|---|
| `PORT` | `8080` | Listen port |
| `LOG_LEVEL` | `INFO` | Log level |
| `ENVIRONMENT` | `local` | Environment name, written into request logs |
| `APP_VERSION` | `0.1.0` | Reported by `GET /` |
| `ENABLE_ERROR_ENDPOINT` | `false` | Adds `/simulate-error` for the monitoring demo only |

**Image size:** 97 MB on disk, 23.1 MB compressed.

## 2. Observability

Create `.env` from `.env.example` and set `GRAFANA_ADMIN_PASSWORD`, then:

```bash
docker compose -f docker-compose.yml -f docker-compose.monitoring.yml up -d --build
```

Grafana is at http://localhost:3000 (user and password from `.env`). Data sources and the three dashboards are provisioned from `monitoring/grafana/`.

Generate traffic with roughly 20% errors (PowerShell):

```powershell
1..600 | ForEach-Object { curl.exe -s http://localhost:8080/ | Out-Null; if ($_ % 4 -eq 0) { curl.exe -s http://localhost:8080/simulate-error | Out-Null }; Start-Sleep -Milliseconds 500 }
```

### Dashboards

**Application**: request rate, error rate, p50/p95/p99 latency and error logs.
![Application dashboard](docs/screenshots/12-grafana-app.png)

**Host** (Node Exporter)
![Host dashboard](docs/screenshots/13-grafana-host.png)

**Containers** (cAdvisor)
![Containers dashboard](docs/screenshots/14-grafana-containers.png)

With Docker Desktop, "host" means the Linux VM that runs the containers, not Windows.

### Alerts

![Alert rules](docs/screenshots/15-grafana-alerts.png)

| Alert | Condition and `for` | Reasoning |
|---|---|---|
| AppDown | scrape fails for 1m | About six missed scrapes: ignores one blip, still reports an outage quickly |
| HighErrorRate | 5xx above 5% (5m rate) for 2m | 5% is clearly abnormal for this service; the delay skips short bursts |
| HostDiskAlmostFull | above 80% for 10m | Disks fill slowly and 80% leaves time to act |
| ContainerMemoryNearLimit | above 90% of limit for 5m | Close to an OOM kill; brief peaks are ignored |

Alerts are evaluated by Prometheus and shown in Grafana. No notification routing is configured.

### Logs and label cardinality

Alloy discovers containers through the Docker API and sends their logs to Loki. Labels are `container`, `service` and, for the app, `level`: all have few values. `path` and `status` are stored as structured metadata, so they can be filtered without creating new streams:

```logql
{service="app", level="ERROR"} | path="/simulate-error"
```

Retention: Prometheus 15 days, Loki 7 days.

### Host access granted to the monitoring agents

| Container | Access | Why |
|---|---|---|
| Node Exporter | `/` read-only, host PID namespace | Read host filesystem and process statistics |
| cAdvisor | privileged; `/`, `/var/run`, `/sys`, `/var/lib/docker` read-only | Read cgroups and container metadata |
| Alloy | Docker socket | Discover containers and read their logs |

A read-only mount of the Docker socket does not restrict the Docker API, so Alloy and cAdvisor must be treated as trusted. A socket proxy would narrow this. Only Grafana (and the app itself) publishes a port; the other components sit on an internal network.

### An error spike appears. How do I find the cause?

1. **Application dashboard:** the error-rate panel shows when it started and how large it is.
2. **Request rate by path:** shows which endpoint's traffic changed at the same time.
3. **Error logs panel below:** open an entry from that window and read the `exception` traceback.
4. **Explore (Loki):** narrow down with `{service="app", level="ERROR"} | path="..."`.
5. **Containers and Host dashboards:** rule out memory near the limit, CPU saturation or a full disk.
6. **Correlate with deployments:** if it began at a release, roll back (section 9).

## 3. Tests and health script

```bash
python -m venv .venv && source .venv/bin/activate   # Windows: .venv\Scripts\activate
pip install -r requirements-dev.txt
ruff check .
pytest --cov=app --cov-report=term-missing
```

`scripts/system_health.sh` reports CPU, memory, disks, load and the top five processes by memory.

```bash
./scripts/system_health.sh --help
./scripts/system_health.sh --disk 80 --cpu 90 --mem 85 --json
# from Windows:
docker run --rm -v "${PWD}/scripts:/s" ubuntu:24.04 bash /s/system_health.sh
```

Exit codes: `0` healthy, `1` warning, `2` critical (above `--crit`, default 95), `3` script or usage error. The log rotates at 1 MiB and keeps five old files.

Run every five minutes with systemd:

```bash
sudo install -m 755 scripts/system_health.sh /usr/local/bin/
sudo cp scripts/systemd/system-health.{service,timer} /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now system-health.timer
```

or with cron:

```cron
*/5 * * * * /usr/local/bin/system_health.sh --log /var/log/devops-task/health_log.txt >/dev/null 2>&1
```

(create `/var/log/devops-task` first).

## 4. CI/CD

- **Pull request** (`ci.yml`): Ruff, tests with a coverage floor of 80%, hadolint, shellcheck, image build and a Trivy scan that fails on CRITICAL findings.
- **Push to main** (`cd.yml`): the same checks, then a `linux/amd64` and `linux/arm64` build with layer caching, push to GHCR, and deployment to EC2 through SSM.

Images are tagged `<VERSION>.<run number>` and `sha-<commit>`. `latest` is not used.

| Repository variable | Value |
|---|---|
| `EC2_INSTANCE_ID` | Terraform output. The deploy job is skipped when this is empty |
| `AWS_DEPLOY_ROLE_ARN` | Terraform output |
| `AWS_REGION` | Terraform output |

No repository secrets are needed: GHCR uses the built-in `GITHUB_TOKEN` and AWS uses OIDC. The GHCR package must be public so EC2 can pull it.

Pipeline evidence: [workflow runs](docs/screenshots/01-actions-overview.png), [CI checks on a pull request](docs/screenshots/03-ci-checks.png), [first CD run, before the infrastructure existed (deploy skipped)](docs/screenshots/02-cd-run.png), [image tags in GHCR](docs/screenshots/04-ghcr-tags.png).

## 5. Terraform (AWS)

```powershell
# once per account: state bucket and GitHub OIDC provider
cd terraform/bootstrap
terraform init
terraform apply
$bucket = terraform output -raw state_bucket

cd ..
terraform init "-backend-config=bucket=$bucket" "-backend-config=key=production/terraform.tfstate"
terraform plan "-var-file=env/production.tfvars" "-out=tfplan"
terraform apply tfplan
```

In bash, use `bucket=$(terraform output -raw state_bucket)`.

For staging, run `terraform init -reconfigure` with `key=staging/terraform.tfstate` and use `env/staging.tfvars`. Only production was applied during this task.

To use another repository, change `github_subject_prefix` and `image_ref` in the tfvars file. Repositories created after July 15, 2026 put numeric owner and repository IDs in the OIDC subject.

Created: EC2 instance in the default VPC, security group with port 80 only, instance profile (SSM plus writing to one log group), CloudWatch log group with retention, and a deploy role limited to this instance. State is in S3 with native lock files.

Evidence (resources were destroyed afterwards):

| | |
|---|---|
| Plan | [05-terraform-plan.png](docs/screenshots/05-terraform-plan.png) |
| Apply | [06-terraform-apply.png](docs/screenshots/06-terraform-apply.png) |
| Health check on EC2 | [07-ec2-health.png](docs/screenshots/07-ec2-health.png) |
| CD deploy run | [08-cd-deploy.png](docs/screenshots/08-cd-deploy.png) |
| CloudWatch log group, 1 month retention | [09-cloudwatch-logs.png](docs/screenshots/09-cloudwatch-logs.png) |
| Destroy | [destroy.png](docs/screenshots/destroy.png) |

Apply result: `Apply complete! Resources: 11 added, 0 changed, 0 destroyed.`

## 6. Kubernetes

```powershell
kind create cluster --name devops-task
kubectl apply -f k8s/namespace.yaml
kubectl create secret generic devops-task-secret -n devops-task --from-literal=API_TOKEN=$([guid]::NewGuid().ToString('N'))
kubectl apply -k k8s
kubectl -n devops-task rollout status deployment/devops-task

# metrics-server, needed by the HPA
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.9.2/components.yaml
kubectl patch deployment metrics-server -n kube-system --type=json --patch-file k8s/metrics-server-patch.json

# access (instead of an Ingress)
kubectl -n devops-task port-forward service/devops-task 8080:80
```

In bash, generate the token with `$(openssl rand -hex 16)`.

The Secret is created on the cluster and never committed. The app does not currently need a secret value; this shows how one is injected. The `--kubelet-insecure-tls` patch is for kind only.

![Pods, service and HPA](docs/screenshots/11-k8s-hpa.png)

### Zero-downtime update and rollback

A probe pod requested the Service every 0.5 s while the image was changed and then rolled back.

```powershell
kubectl -n devops-task run probe --image=busybox:1.37 --restart=Never -- sh -c 'while true; do wget -qO- -T 2 http://devops-task/ || echo FAIL; echo; sleep 0.5; done'
docker build --provenance=false --build-arg APP_VERSION=0.2.0 -t devops-task:0.2.0 .
kind load docker-image devops-task:0.2.0 --name devops-task
```

```text
> kubectl -n devops-task set image deployment/devops-task app=devops-task:0.2.0
deployment.apps/devops-task image updated
> kubectl -n devops-task rollout status deployment/devops-task
Waiting for deployment "devops-task" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-task" rollout to finish: 1 old replicas are pending termination...
deployment "devops-task" successfully rolled out
> kubectl -n devops-task rollout undo deployment/devops-task
deployment.apps/devops-task rolled back
> kubectl -n devops-task rollout status deployment/devops-task
deployment "devops-task" successfully rolled out
> kubectl -n devops-task rollout history deployment/devops-task
REVISION  CHANGE-CAUSE
2         <none>
3         <none>
> kubectl -n devops-task logs probe | Select-String "0.2.0" | Select-Object -First 1
{"message":"Hello from DevOps Task!","status":"running","version":"0.2.0"}
> (kubectl -n devops-task logs probe | Select-String "FAIL").Count
0
```

### What would change on EKS

- **Ingress:** AWS Load Balancer Controller with an ALB and an ACM certificate.
- **Secrets:** AWS Secrets Manager through External Secrets Operator.
- **Scaling:** Karpenter or Cluster Autoscaler for nodes, alongside the HPA.
- **AWS access:** IAM Roles for Service Accounts or EKS Pod Identity, no keys in pods.
- **Availability:** nodes in several zones, topology spread and a PodDisruptionBudget.

## 7. Architecture

```mermaid
flowchart LR
  dev[Commit / PR] --> ci[CI: lint, test, scan]
  ci --> build[Multi-arch build]
  build --> ghcr[(GHCR)]
  build --> deploy[GitHub Actions deploy via OIDC]
  deploy -->|SSM| ec2[EC2: Docker container]
  ghcr --> ec2
  ec2 --> cw[(CloudWatch Logs)]
  ghcr --> k8s
  subgraph k8s[Kubernetes on kind]
    cm[ConfigMap and Secret] --> pods[Deployment: 2 to 5 pods]
    svc[Service] --> pods
    hpa[HPA] --> pods
  end
```

```mermaid
flowchart LR
  app[App] -->|/metrics| prom[(Prometheus)]
  node[Node Exporter] --> prom
  cad[cAdvisor] --> prom
  app -->|stdout JSON| alloy[Alloy]
  other[Other containers] --> alloy
  alloy --> loki[(Loki)]
  prom --> graf[Grafana]
  loki --> graf
```

## 8. Design decisions

- **Alpine over distroless:** small, and it keeps a shell for debugging. Distroless would reduce the attack surface further.
- **EC2 over ECS or EKS:** the task asks for a simple target and one container needs no orchestrator. ECS would be my next step for production; EKS is justified with many services.
- **GHCR over ECR:** no extra AWS resources or registry credentials. The trade-off is a public package.
- **SSM over SSH:** no open port 22 and no key to manage.
- **Tags:** the commit SHA is deployed, so a running container maps to one commit.
- **Secrets:** OIDC for CI, instance profile for EC2, `.env` (ignored by Git) for Grafana.
- **Labels:** only low-cardinality values are labels (section 2).

## 9. Deployment and rollback

A change reaches production by pull request, passing CI, merge to `main`, build and push, then deploy. `scripts/deploy.sh` pulls the new image first, replaces the container and checks `/health`. If the check fails it restarts the previous image and the pipeline fails.

The EC2 replacement causes a few seconds of downtime, because one container is stopped before the next starts.

Manual rollback: revert the commit and merge, or redeploy an older tag on the instance:

```bash
sudo /usr/local/bin/deploy.sh ghcr.io/abdurrahman111/devops-task-repo-abdur-rahman:sha-<commit>
```

`/usr/local/bin/deploy.sh` is installed at first boot and is used for manual rollback; CD sends the current copy from the repository.

Kubernetes: `kubectl -n devops-task rollout undo deployment/devops-task`.

## 10. Security considerations

- **Secrets:** none in the repository; CI uses short-lived OIDC credentials.
- **Images:** pinned base image, non-root user, Trivy gate in CI (the amd64 build is scanned).
- **IAM:** the instance writes to one log group and uses the AWS managed SSM policy; the deploy role can send commands to one instance. Terraform was run from a laptop with a temporary admin user, whose access key should be deleted after use.
- **Network:** port 80 only, IMDSv2 required, encrypted root volume.
- **Runtime:** read-only filesystem and dropped capabilities on EC2 and Kubernetes.
- **Known gaps:** no HTTPS, and `/metrics` is reachable from the internet on EC2. A load balancer with TLS that blocks `/metrics` would fix both.

## 11. Monthly cost estimate

Rough on-demand figures for `ap-south-1`, 730 hours, excluding tax and free tier.

| Current design | USD/month |
|---|---|
| 1 x t3.micro at about $0.0112/h | 8.2 |
| Public IPv4 at $0.005/h | 3.7 |
| 8 GB gp3 volume (assumed about $0.09/GB) | 0.7 |
| CloudWatch Logs and S3 state at low volume | under 1 |
| **Total** | **about 13** |

A highly available version (2 x t3.small behind an Application Load Balancer) would be roughly $70 to $90. That figure is an estimate and should be checked in the AWS Pricing Calculator.

## 12. What I would improve with more time

- HTTPS with a load balancer and certificate, and private subnets.
- Two instances or ECS for zero-downtime deploys.
- Alertmanager routing to Slack.
- Scan both architectures, sign images with Cosign and publish an SBOM.
- Terraform checks in CI, and applying the staging environment.
- A Docker socket proxy for the monitoring agents.

## 13. Use of AI tools

I used an AI assistant (Claude) extensively. It generated the initial application code, configuration, scripts and this documentation, and helped diagnose problems. I ran each step on my own machine and accounts, deployed and tested it, collected the evidence and reported issues back for fixes.
