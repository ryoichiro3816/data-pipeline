resource "aws_iam_role" "workflow" {
  name = "${local.prefix}-workflow"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "states.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy" "workflow" {
  role = aws_iam_role.workflow.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "lambda:InvokeFunction", Resource = [for key in ["ingest", "transform", "release"] : aws_lambda_function.runtime[key].arn] },
      { Effect = "Allow", Action = ["logs:CreateLogDelivery", "logs:GetLogDelivery", "logs:UpdateLogDelivery", "logs:DeleteLogDelivery", "logs:ListLogDeliveries", "logs:PutResourcePolicy", "logs:DescribeResourcePolicies", "logs:DescribeLogGroups"], Resource = "*" }
    ]
  })
}

resource "aws_cloudwatch_log_group" "workflow" {
  name              = "/aws/vendedlogs/states/${local.prefix}"
  retention_in_days = 14
}

locals {
  transient_retry = [{
    ErrorEquals     = ["Lambda.ServiceException", "Lambda.AWSLambdaException", "Lambda.SdkClientException", "Lambda.TooManyRequestsException"]
    IntervalSeconds = 2, MaxAttempts = 3, BackoffRate = 2
  }]
}

resource "aws_sfn_state_machine" "pipeline" {
  name     = local.prefix
  role_arn = aws_iam_role.workflow.arn
  type     = "STANDARD"
  logging_configuration {
    log_destination        = "${aws_cloudwatch_log_group.workflow.arn}:*"
    include_execution_data = false
    level                  = "ERROR"
  }
  definition = jsonencode({
    Comment = "Immutable raw snapshots, isolated dbt candidates, tested view publication"
    StartAt = "Initialize", TimeoutSeconds = 1800
    States = {
      Initialize = {
        Type = "Pass", Parameters = { "run_id.$" = "States.UUID()", "request.$" = "$" }, Next = "Ingest"
      }
      Ingest = {
        Type           = "Task", Resource = "arn:${local.partition}:states:::lambda:invoke",
        Parameters     = { FunctionName = aws_lambda_function.runtime["ingest"].arn, "Payload.$" = "$" },
        ResultSelector = { "run_id.$" = "$.Payload.run_id", "run_date.$" = "$.Payload.run_date", "snapshots.$" = "$.Payload.snapshots" },
        ResultPath     = "$.context", Next = "Transform", Retry = local.transient_retry,
        Catch          = [{ ErrorEquals = ["States.ALL"], ResultPath = "$.failure", Next = "ReleaseAfterFailure" }]
      }
      Transform = {
        Type       = "Task", Resource = "arn:${local.partition}:states:::lambda:invoke",
        Parameters = { FunctionName = aws_lambda_function.runtime["transform"].arn, "Payload.$" = "$.context" },
        ResultPath = "$.result", Next = "Release", Retry = local.transient_retry,
        Catch      = [{ ErrorEquals = ["States.ALL"], ResultPath = "$.failure", Next = "ReleaseAfterFailure" }]
      }
      Release = {
        Type       = "Task", Resource = "arn:${local.partition}:states:::lambda:invoke",
        Parameters = { FunctionName = aws_lambda_function.runtime["release"].arn, Payload = { operation = "release", "run_id.$" = "$.run_id" } },
        Retry      = local.transient_retry, End = true
      }
      ReleaseAfterFailure = {
        Type       = "Task", Resource = "arn:${local.partition}:states:::lambda:invoke",
        Parameters = { FunctionName = aws_lambda_function.runtime["release"].arn, Payload = { operation = "release", "run_id.$" = "$.run_id", "error.$" = "$.failure" } },
        ResultPath = "$.cleanup", Retry = local.transient_retry, Next = "Failed",
        Catch      = [{ ErrorEquals = ["States.ALL"], ResultPath = "$.cleanup_failure", Next = "Failed" }]
      }
      Failed = { Type = "Fail", Error = "PipelineFailed", Cause = "Inspect execution history, quality results, and writer lock before retrying." }
    }
  })
  depends_on = [aws_iam_role_policy.workflow]
}

resource "aws_iam_role" "scheduler" {
  name = "${local.prefix}-scheduler"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "scheduler.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy" "scheduler" {
  role = aws_iam_role.scheduler.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "states:StartExecution", Resource = aws_sfn_state_machine.pipeline.arn },
      { Effect = "Allow", Action = "sqs:SendMessage", Resource = aws_sqs_queue.scheduler_failure.arn }
    ]
  })
}

resource "aws_scheduler_schedule" "pipeline" {
  name                         = local.prefix
  schedule_expression          = var.schedule_expression
  schedule_expression_timezone = "UTC"
  state                        = var.schedule_enabled ? "ENABLED" : "DISABLED"
  flexible_time_window { mode = "OFF" }
  target {
    arn      = aws_sfn_state_machine.pipeline.arn
    role_arn = aws_iam_role.scheduler.arn
    input    = "{}"
    retry_policy {
      maximum_event_age_in_seconds = 3600
      maximum_retry_attempts       = 3
    }
    dead_letter_config { arn = aws_sqs_queue.scheduler_failure.arn }
  }
  depends_on = [aws_iam_role_policy.scheduler]
}
