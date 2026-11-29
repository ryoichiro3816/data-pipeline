mock_provider "aws" {
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/mock" }
  }
  mock_resource "aws_lambda_function" {
    defaults = { arn = "arn:aws:lambda:ap-southeast-1:123456789012:function:mock" }
  }
  mock_resource "aws_sqs_queue" {
    defaults = { arn = "arn:aws:sqs:ap-southeast-1:123456789012:mock", url = "https://sqs.ap-southeast-1.amazonaws.com/123456789012/mock" }
  }
  mock_resource "aws_sfn_state_machine" {
    defaults = { arn = "arn:aws:states:ap-southeast-1:123456789012:stateMachine:mock" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:ap-southeast-1:123456789012:log-group:mock" }
  }
  mock_resource "aws_cloudwatch_event_rule" {
    defaults = { arn = "arn:aws:events:ap-southeast-1:123456789012:rule/mock" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::mock" }
  }
  mock_resource "aws_ses_email_identity" {
    defaults = { arn = "arn:aws:ses:ap-southeast-1:123456789012:identity/sender@example.com" }
  }
  mock_resource "aws_ecr_repository" {
    defaults = { repository_url = "123456789012.dkr.ecr.ap-southeast-1.amazonaws.com/mock" }
  }
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
      arn        = "arn:aws:iam::123456789012:user/test"
      user_id    = "test"
    }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws", dns_suffix = "amazonaws.com" }
  }
}

variables {
  aws_region      = "ap-southeast-1"
  sender_email    = "sender@example.com"
  recipient_email = "recipient@example.com"
  image_uri       = "123456789012.dkr.ecr.ap-southeast-1.amazonaws.com/retail-pipeline-runtime:fixture"
}

run "pipeline_topology" {
  command = apply

  assert {
    condition     = aws_scheduler_schedule.pipeline.state == "DISABLED"
    error_message = "A fresh deployment must not start ingestion before integration checks."
  }
  assert {
    condition     = length(aws_glue_catalog_table.raw) == 4 && alltrue([for table in aws_glue_catalog_table.raw : table.parameters["projection.snapshot_id.type"] == "injected"])
    error_message = "All four raw datasets must require an explicit snapshot partition."
  }
  assert {
    condition     = aws_s3_bucket_versioning.data.versioning_configuration[0].status == "Enabled" && !aws_s3_bucket.data.force_destroy
    error_message = "Data must be versioned and protected from forced deletion."
  }
  assert {
    condition     = aws_athena_workgroup.pipeline.configuration[0].engine_version[0].selected_engine_version == "Athena engine version 3"
    error_message = "Iceberg writes require the selected engine version."
  }
  assert {
    condition     = jsondecode(aws_sfn_state_machine.pipeline.definition).States.ReleaseAfterFailure.Next == "Failed" && jsondecode(aws_sfn_state_machine.pipeline.definition).States.Failed.Type == "Fail"
    error_message = "A caught quality failure must remain a failed execution for notifications."
  }
  assert {
    condition     = contains(jsondecode(aws_cloudwatch_event_rule.workflow_failure.event_pattern).detail.status, "TIMED_OUT") && contains(jsondecode(aws_cloudwatch_event_rule.workflow_failure.event_pattern).detail.status, "ABORTED")
    error_message = "Execution timeout and cancellation must be observed independently of Task Catch."
  }
  assert {
    condition     = aws_lambda_function.runtime["transform"].timeout == 900 && aws_lambda_function.runtime["transform"].environment[0].variables["CANDIDATE_DATABASE_PREFIX"] == "retail_pipeline_candidate_"
    error_message = "Runtime candidate naming and execution timeout must match orchestration."
  }
  assert {
    condition     = aws_lambda_function_event_invoke_config.notify.maximum_retry_attempts == 2 && aws_sqs_queue.delivery_failure.message_retention_seconds == 1209600
    error_message = "Notification processing failures must retry and remain inspectable."
  }
}
