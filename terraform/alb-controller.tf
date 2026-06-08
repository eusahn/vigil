# IRSA role for the AWS Load Balancer Controller: a Kubernetes ServiceAccount
# assumes this IAM role via the cluster's OIDC provider — no static keys. The
# controller (installed via Helm, see the runbook) then provisions ALBs from
# Ingress resources.

module "alb_controller_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.0"

  role_name                              = "${local.name}-alb-controller"
  attach_load_balancer_controller_policy = true

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["kube-system:aws-load-balancer-controller"]
    }
  }
}
