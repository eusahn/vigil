variable "region" {
  type    = string
  default = "us-west-1"
}

variable "alert_email" {
  description = "Inbox for the budget alarm; empty disables the budget. Set via terraform.tfvars (gitignored)."
  type        = string
  default     = ""
}

variable "budget_limit_usd" {
  type    = string
  default = "10"
}
