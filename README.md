# Cloud-native platform on AWS

A small production-style platform built end to end: infrastructure as code, a containerized API, keyless CI/CD, Helm deployment with autoscaling, monitoring, and resilience tests.

## Highlights

- **Infrastructure as code**: EC2, security group, key pair, ECR, GitHub OIDC provider and role, all in Terraform with remote state in S3
- **Keyless CI/CD**: GitHub Actions authenticates to AWS with OIDC, so no AWS keys are stored anywhere
- **Zero-downtime deploys**: rolling updates with `maxUnavailable: 0`, health probes and a `preStop` delay
- **Autoscaling**: HPA scales the API from 2 to 5 pods on CPU
- **Observability**: Prometheus and Grafana, with a dashboard stored as code
- **Cost-aware design**: no NAT gateway, no load balancer, no Elastic IP, and the instance is stopped between sessions

## Architecture

```mermaid
flowchart LR
  dev([Developer]) -->|git push| gh[GitHub]
  gh --> ci["GitHub Actions<br/>test + build"]
  ci -->|"OIDC, short-lived credentials"| ecr[(Amazon ECR)]
  tf([Terraform]) -.->|provisions| ec2
  subgraph aws["AWS eu-west-1"]
    ecr
    s3[(S3 Terraform state)]
    subgraph ec2["EC2 t3.medium, firewall open to my IP only"]
      subgraph k3s["k3s cluster"]
        app["FastAPI pods<br/>Helm + HPA 2 to 5"]
        prom[Prometheus]
        graf[Grafana]
      end
    end
  end
  ecr -->|image pull| app
  prom -->|scrape /metrics| app
  graf --> prom
  tf -.->|state| s3
```

**Flow**

1. Terraform creates the AWS resources and stores its state in S3.
2. A push to `main` triggers GitHub Actions, which runs the tests and builds the image.
3. The workflow assumes an IAM role through OIDC and pushes the image to ECR.
4. Helm deploys the image to k3s on the EC2 instance. k3s pulls it from ECR with a pull secret.
5. Prometheus scrapes the app's `/metrics` through a ServiceMonitor, and Grafana shows the dashboard.

## Tech stack

| Area | Tools |
|---|---|
| Infrastructure | Terraform (S3 backend with native locking), AWS EC2, VPC security group, ECR, IAM |
| Orchestration | k3s (single node Kubernetes), Helm |
| Application | Python, FastAPI, prometheus-client, multi-stage Dockerfile |
| CI/CD | GitHub Actions, OIDC federation to AWS |
| Monitoring | kube-prometheus-stack (Prometheus, Grafana, kube-state-metrics) |

## Repository layout

```
.
├── app/                  FastAPI service, Dockerfile, tests
├── terraform/            EC2, security group, key pair, ECR, OIDC role, S3 backend
├── helm/fastapi/         Helm chart: Deployment, Service, HPA, ServiceMonitor
├── monitoring/           Grafana dashboard (JSON)
├── .github/workflows/    CI pipeline (test, build, push to ECR)
├── start.sh, stop.sh     Session helpers: start the instance, stop it
└── docs/                 Screenshots
```

## Design decisions

- **k3s on EC2 instead of EKS.** It is the same Kubernetes API (Helm, HPA, ServiceMonitors all work), but the EKS control plane, NAT gateway and load balancer would have cost far more for a project of this size.
- **Least privilege.** The GitHub role can only push to one ECR repository, and only for the `main` branch of this repo. The security group only allows my IP on ports 22, 6443, 30080 and 30300.
- **Image hygiene.** ECR scans images on push, and a lifecycle policy keeps the last 5 images.
- **Cost control.** The instance is stopped at the end of each session, and the public IP is not an Elastic IP, so nothing bills while it is stopped except the 20 GB disk.
- **Deploys to the cluster are manual.** The cluster API is only reachable from my IP, so GitHub's runners cannot deploy to it. CI builds and pushes the image, and `helm upgrade` runs from my machine. A self-hosted runner would close this gap.

## The application

A small FastAPI service that exists to give the platform something to deploy, scale and watch:

| Endpoint | Purpose |
|---|---|
| `/health` | Readiness and liveness probes |
| `/items` | Simple API to call and load-test |
| `/metrics` | Request count and latency histogram for Prometheus |
| `/load` | Burns CPU on purpose, to trigger the HPA |

## Kubernetes setup

- **Deployment**: 2 replicas, `RollingUpdate` with `maxUnavailable: 0` and `maxSurge: 1`, readiness and liveness probes on `/health`, CPU and memory requests and limits, and a 10 s `preStop` sleep
- **Service**: NodePort on 30080
- **HPA**: 2 to 5 pods, target 50% average CPU
- **ServiceMonitor**: scrapes `/metrics` every 15 s

## Observability

The Grafana dashboard (`monitoring/fastapi-dashboard.json`) has four panels: request rate, p95 latency, pods available, and CPU per pod. It is loaded through a labeled ConfigMap, so it is versioned with the code instead of being clicked together.

![Dashboard baseline](docs/dashb.png)

## Resilience tests

| Test | Result |
|---|---|
| Delete a pod under traffic | 269 requests sampled while a pod was deleted: all HTTP 200. The Deployment started a replacement automatically. |
| Load on `/load` | CPU reached about 495% of the target. The HPA scaled 2 to 5 pods, CPU peaked near 1.5 cores and p95 latency rose to about 2 s under saturation. Pods scaled back to 2 after the cool-down. |
| Rolling update under traffic | First run: 396/400 OK (4 dropped requests). After adding a 10 s `preStop` delay: 400/400 OK. |

### Test 1: pod deletion

![Test 1 terminal](docs/test1_terminal.png)
![Test 1 dashboard](docs/test1.png)

### Test 2: autoscaling under load

![Test 2 terminal](docs/test2_terminal.png)
![Test 2 dashboard](docs/test2.png)

### Test 3: rolling update

![Test 3 terminal](docs/test3_terminal.png)
![Test 3 dashboard: p95 latency stays flat during the rollout](docs/test3.png)

## Problems I debugged

- **OIDC trust failure.** `AssumeRoleWithWebIdentity` failed even though the repo name was right. I added a debug workflow that prints the real token claims and found that GitHub now includes numeric owner and repository IDs in the `sub` claim, so I updated the role's trust policy to match.
- **Terraform wanting to replace a stopped instance.** `associate_public_ip_address` showed as a change while the instance was stopped, which forced a replacement. I added a `lifecycle { ignore_changes }` block for it and for the AMI.
- **Dropped requests during a rolling update.** A rollout under traffic lost 4 of 400 requests, because a terminating pod kept receiving traffic briefly before the Service removed it. A 10 s `preStop` sleep and a termination grace period fixed it (400/400 OK on the rerun).
- **Expiring registry credentials.** The ECR token used for the pull secret lasts 12 hours, so `start.sh` refreshes it at the start of each session.

## Run it yourself

Requirements: an AWS account, Terraform 1.10 or newer, AWS CLI, kubectl, Helm, Docker.

```
# 1. Infrastructure (create the S3 bucket for state first and set it in terraform/backend.tf)
cd terraform
export TF_VAR_my_ip="$(curl -s https://checkip.amazonaws.com)/32"
export TF_VAR_github_repo="<owner>/<repo>"
terraform init && terraform apply

# 2. k3s on the instance
ssh -i ~/.ssh/k3s-aws ubuntu@<instance-ip>
curl -sfL https://get.k3s.io | sh -

# 3. Registry pull secret, then the app
kubectl create secret docker-registry ecr-secret \
  --docker-server=<account-id>.dkr.ecr.eu-west-1.amazonaws.com \
  --docker-username=AWS --docker-password="$(aws ecr get-login-password --region eu-west-1)"
helm upgrade --install fastapi ./helm/fastapi

# 4. Monitoring
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack -n monitoring --create-namespace \
  --set grafana.service.type=NodePort --set grafana.service.nodePort=30300 \
  --set alertmanager.enabled=false \
  --set prometheus.prometheusSpec.serviceMonitorSelectorNilUsesHelmValues=false
```

Note: the OIDC trust rule in `terraform/ecr.tf` contains this repository's owner and repository IDs, so it must be updated if you fork the project.

## Cleanup

Run `terraform destroy` in `terraform/` to remove everything except the S3 state bucket.

## Next steps

- Self-hosted GitHub runner so the pipeline can also deploy to the cluster
- Trivy image scan in CI, and `terraform plan` on pull requests
- Multi-node cluster to test node drain and failover
- Ingress with TLS, and GitOps with ArgoCD
