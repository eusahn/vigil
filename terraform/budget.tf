# Guard rail: EKS is not forgiveness-cheap like a pure-serverless stack. A
# forgotten cluster is ~$3/day. This emails when forecasted spend crosses the
# threshold — cheap insurance against "I forgot to run eks-down".

resource "aws_budgets_budget" "vigil" {
  count = var.alert_email == "" ? 0 : 1

  name         = "vigil-monthly"
  budget_type  = "COST"
  limit_amount = var.budget_limit_usd
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.alert_email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.alert_email]
  }
}
