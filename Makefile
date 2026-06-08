CLUSTER = vigil
IMAGE = vigil:dev

.PHONY: cluster-up cluster-down build deploy redeploy smoke logs status \
        eks-up eks-kubeconfig eks-push eks-deploy eks-clean eks-down

cluster-up: ## Local k3d cluster; status page lands on http://localhost:8080
	k3d cluster create $(CLUSTER) --port "8080:80@loadbalancer" --wait

cluster-down:
	k3d cluster delete $(CLUSTER)

build: ## Build the image and load it into the cluster
	docker build -t $(IMAGE) .
	k3d image import $(IMAGE) -c $(CLUSTER)

deploy: ## Namespace via kubectl (carries the Pod Security labels), app via Helm
	kubectl apply -f k8s/namespace.yaml
	helm upgrade --install vigil charts/vigil -n vigil

redeploy: build ## Rebuild + restart after code changes
	kubectl -n vigil rollout restart deploy/vigil-operator deploy/vigil-api
	kubectl -n vigil rollout status deploy/vigil-api --timeout=60s

smoke:
	./scripts/smoke.sh

logs:
	kubectl -n vigil logs deploy/vigil-operator -f

checks: ## The CRD in action
	kubectl -n vigil get uptimechecks

status:
	@curl -s http://localhost:8080/api/status | python3 -m json.tool

# --- EKS (phase 5) — see docs/eks-runbook.md. You run these; they cost money. ---

eks-up: ## Provision VPC + EKS + ECR (~15 min, then it bills until eks-down)
	terraform -chdir=terraform init
	terraform -chdir=terraform apply

eks-kubeconfig: ## Point kubectl at the EKS cluster
	$$(terraform -chdir=terraform output -raw configure_kubectl)

eks-push: ## Build, tag, and push the image to ECR
	$(eval ECR := $(shell terraform -chdir=terraform output -raw ecr_repository_url))
	aws ecr get-login-password --region $(shell terraform -chdir=terraform output -raw region) \
	  | docker login --username AWS --password-stdin $(ECR)
	docker build -t $(ECR):latest .
	docker push $(ECR):latest

eks-clean: ## Remove in-cluster AWS resources (ALB, EBS) BEFORE terraform destroy
	-helm uninstall vigil -n vigil
	-helm uninstall aws-load-balancer-controller -n kube-system
	@echo "Waiting 45s for the controller to delete the ALB + its security groups..."
	@sleep 45
	@echo "Verify empty before eks-down:  aws elbv2 describe-load-balancers"

eks-down: eks-clean ## Full teardown: helm cleanup first (eks-clean), then terraform
	terraform -chdir=terraform destroy
