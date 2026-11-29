variable "aws_region" {
  type        = string
  description = "AWS region for data, queries and SES identities."
}

variable "project_name" {
  type        = string
  default     = "retail_pipeline"
  description = "Resource prefix; lowercase letters, digits and underscores."
  validation {
    condition     = can(regex("^[a-z][a-z0-9_]{2,27}$", var.project_name))
    error_message = "Use 3-28 lowercase letters, digits or underscores, starting with a letter."
  }
}

variable "image_uri" {
  type        = string
  default     = null
  description = "Prebuilt Lambda-compatible x86_64 ECR image URI. Defaults to the managed repository's latest tag. Prefer a digest."
  nullable    = true
}

variable "sender_email" {
  type        = string
  description = "SES sender identity in aws_region; complete the verification email before sending."
  validation {
    condition     = can(regex("^[^@ ]+@[^@ ]+\\.[^@ ]+$", var.sender_email))
    error_message = "Set a valid sender email address."
  }
}

variable "recipient_email" {
  type        = string
  description = "Notification recipient, e.g. a Gmail address. Verify in SES while sandboxed."
  validation {
    condition     = can(regex("^[^@ ]+@[^@ ]+\\.[^@ ]+$", var.recipient_email))
    error_message = "Set a valid recipient email address."
  }
}

variable "schedule_expression" {
  type        = string
  default     = "cron(0 1 ? * MON *)"
  description = "UTC ingestion schedule; disabled by default until deployment checks pass."
}

variable "schedule_enabled" {
  type        = bool
  default     = false
  description = "Enable only after manual AWS integration and notification checks."
}

variable "monthly_budget_usd" {
  type        = number
  default     = 10
  description = "Monthly account-wide actual-cost budget."
  validation {
    condition     = var.monthly_budget_usd > 0
    error_message = "Budget must be greater than zero."
  }
}
