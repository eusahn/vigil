# EKS runbook (phase 5)

Deploying Vigil to real managed Kubernetes on AWS. **This costs money while
running** (~$0.10/hr control plane + spot nodes + ALB ≈ ~$0.50/session) and is
*not* forgiveness-cheap like a scale-to-zero serverless stack — a forgotten
cluster is ~$3/day. Always finish with `make eks-down`.

The app code and Helm chart are identical to local k3d; only the cluster and
ingress class change. That portability is the point of building local-first.

## Prerequisites

- `aws` CLI authenticated to your account, `terraform`, `kubectl`, `helm`, `docker`
- Optional budget email: `echo 'alert_email = "you@example.com"' > terraform/terraform.tfvars`

## Bring it up

```bash
make eks-up           # 1. VPC + EKS + ECR + IRSA role + budget (~15 min). Review plan, type yes.
make eks-kubeconfig   # 2. point kubectl at the cluster
make eks-push         # 3. build + push the image to ECR
```

### 4. Install the AWS Load Balancer Controller (one-time per cluster)

The Ingress needs this controller to turn into a real ALB. The IRSA role was
created by Terraform; wire its ServiceAccount and install via Helm:

```bash
ROLE=$(terraform -chdir=terraform output -raw alb_controller_role_arn)
CLUSTER=$(terraform -chdir=terraform output -raw cluster_name)

kubectl create serviceaccount aws-load-balancer-controller -n kube-system
kubectl annotate serviceaccount aws-load-balancer-controller -n kube-system \
  eks.amazonaws.com/role-arn=$ROLE

helm repo add eks https://aws.github.io/eks-charts && helm repo update
helm install aws-load-balancer-controller eks/aws-load-balancer-controller \
  -n kube-system \
  --set clusterName=$CLUSTER \
  --set serviceAccount.create=false \
  --set serviceAccount.name=aws-load-balancer-controller
```

### 5. Deploy Vigil (ECR image + RDS DSN + ALB ingress overlay)

```bash
ECR=$(terraform -chdir=terraform output -raw ecr_repository_url)
kubectl apply -f k8s/namespace.yaml

# RDS replaces the in-cluster DB on EKS — create the vigil-db secret from the
# DSN Terraform built (the deployments mount its `dsn` key).
kubectl create secret generic vigil-db -n vigil \
  --from-literal=dsn="$(terraform -chdir=terraform output -raw db_dsn)"

helm upgrade --install vigil charts/vigil -n vigil \
  -f charts/vigil/values.yaml -f charts/vigil/values-eks.yaml \
  --set image.repository=$ECR --set image.tag=latest
```

`values-eks.yaml` sets `postgres.enabled=false`, so no in-cluster database is
deployed — the api/operator pods read the DSN secret you created and connect to
RDS. (History is best-effort, so if the secret is missing the app still runs;
`/api/status` just won't show uptime %.)

### 6. Find the status page

```bash
kubectl -n vigil get ingress vigil      # ADDRESS = the ALB DNS name (takes ~2-3 min to provision)
```

Open that hostname in a browser — same status page, now internet-facing.
`make smoke http://<alb-dns>` runs the suite against it (skip step 1's rollout
check timing if the ALB is still warming up).

## Tear down (do this every time you stop)

`make eks-down` now runs the helm cleanup first (via `eks-clean`), then
terraform — so a single command does it in the safe order:

```bash
make eks-down
```

What it does and why the order is non-negotiable:

```
eks-clean:  helm uninstall vigil + alb-controller   → controller deletes the ALB
            sleep 45                                 → let the ALB + its SGs actually go
eks-down:   terraform destroy                        → cluster, VPC, ECR, IRSA, budget
```

If you `terraform destroy` *before* the helm uninstalls, the controller-created
ALB and its security groups aren't in Terraform state → they orphan (and bill),
**and** the leftover SGs/ENIs make the VPC destroy hang on DependencyViolation.

After it finishes, confirm nothing lingers:

```bash
aws elbv2 describe-load-balancers      # should be empty (the only out-of-state resource)
```

RDS is Terraform-managed, so `terraform destroy` removes it cleanly (with
`skip_final_snapshot`, no leftover snapshot). The ALB is the only thing the
helm-uninstall-first ordering protects against — there's no PVC/EBS orphan
class anymore, which is why moving to RDS made teardown *simpler*, not harder.

## Gotchas

- **Orphaned ALB**: if you `terraform destroy` before `helm uninstall`, the ALB
  the controller made isn't in Terraform state — it lingers and bills. Order matters.
- **Local Terraform state**: `terraform/terraform.tfstate` is gitignored and
  lives only on this machine. Lose it with a cluster live = orphaned cluster.
  Destroy before wiping anything.
- **Image pulls**: `pullPolicy: Always` + tag `latest` — re-push then
  `kubectl -n vigil rollout restart` to ship code changes.
