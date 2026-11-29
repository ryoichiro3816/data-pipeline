resource "aws_sqs_queue" "delivery_failure" {
  name                      = "${local.prefix}-notification-failures"
  message_retention_seconds = 1209600
  sqs_managed_sse_enabled   = true
}

resource "aws_sqs_queue" "scheduler_failure" {
  name                      = "${local.prefix}-scheduler-failures"
  message_retention_seconds = 1209600
  sqs_managed_sse_enabled   = true
}

resource "aws_cloudwatch_event_rule" "workflow_failure" {
  name = "${local.prefix}-execution-failure"
  event_pattern = jsonencode({
    source = ["aws.states"], "detail-type" = ["Step Functions Execution Status Change"],
    detail = {
      stateMachineArn = [aws_sfn_state_machine.pipeline.arn]
      status          = ["FAILED", "TIMED_OUT", "ABORTED"]
    }
  })
}

resource "aws_cloudwatch_event_target" "workflow_failure" {
  rule = aws_cloudwatch_event_rule.workflow_failure.name
  arn  = aws_lambda_function.runtime["notify"].arn
  retry_policy {
    maximum_event_age_in_seconds = 86400
    maximum_retry_attempts       = 185
  }
  dead_letter_config { arn = aws_sqs_queue.delivery_failure.arn }
}

resource "aws_lambda_permission" "events" {
  statement_id  = "EventBridgeExecutionFailures"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.runtime["notify"].function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.workflow_failure.arn
}

resource "aws_sqs_queue_policy" "delivery_failure" {
  queue_url = aws_sqs_queue.delivery_failure.url
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow", Principal = { Service = "events.amazonaws.com" },
      Action    = "sqs:SendMessage", Resource = aws_sqs_queue.delivery_failure.arn,
      Condition = { ArnEquals = { "aws:SourceArn" = [aws_cloudwatch_event_rule.workflow_failure.arn, aws_cloudwatch_event_rule.operational_alarm.arn] } }
    }]
  })
}

locals {
  queues = { delivery = aws_sqs_queue.delivery_failure, scheduler = aws_sqs_queue.scheduler_failure }
}

resource "aws_cloudwatch_metric_alarm" "queue_messages" {
  for_each            = local.queues
  alarm_name          = "${local.prefix}-${each.key}-messages"
  alarm_description   = "Failure messages need investigation. Notification delivery may be impaired; inspect the queue directly."
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  dimensions          = { QueueName = each.value.name }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching"
}

resource "aws_cloudwatch_metric_alarm" "notify_errors" {
  alarm_name          = "${local.prefix}-notify-errors"
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  dimensions          = { FunctionName = aws_lambda_function.runtime["notify"].function_name }
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching"
}

resource "aws_cloudwatch_metric_alarm" "transform_duration" {
  alarm_name          = "${local.prefix}-transform-duration"
  alarm_description   = "Review Lambda timeout headroom; consider moving the container to CodeBuild."
  namespace           = "AWS/Lambda"
  metric_name         = "Duration"
  dimensions          = { FunctionName = aws_lambda_function.runtime["transform"].function_name }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanThreshold"
  threshold           = 720000
  treat_missing_data  = "notBreaching"
}

resource "aws_cloudwatch_event_rule" "operational_alarm" {
  name = "${local.prefix}-operational-alarm"
  event_pattern = jsonencode({
    source = ["aws.cloudwatch"], "detail-type" = ["CloudWatch Alarm State Change"],
    detail = {
      alarmName = concat([for alarm in aws_cloudwatch_metric_alarm.queue_messages : alarm.alarm_name], [aws_cloudwatch_metric_alarm.notify_errors.alarm_name, aws_cloudwatch_metric_alarm.transform_duration.alarm_name])
      state     = { value = ["ALARM"] }
    }
  })
}

resource "aws_cloudwatch_event_target" "operational_alarm" {
  rule = aws_cloudwatch_event_rule.operational_alarm.name
  arn  = aws_lambda_function.runtime["notify"].arn
  retry_policy {
    maximum_event_age_in_seconds = 86400
    maximum_retry_attempts       = 185
  }
  dead_letter_config { arn = aws_sqs_queue.delivery_failure.arn }
}

resource "aws_lambda_permission" "alarm_events" {
  statement_id  = "EventBridgeOperationalAlarms"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.runtime["notify"].function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.operational_alarm.arn
}

resource "aws_budgets_budget" "monthly" {
  name         = "${local.prefix}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.recipient_email]
  }
}
