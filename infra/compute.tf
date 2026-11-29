resource "aws_ecr_repository" "runtime" {
  name                 = "${local.prefix}-runtime"
  image_tag_mutability = "IMMUTABLE"
  image_scanning_configuration { scan_on_push = true }
  encryption_configuration { encryption_type = "AES256" }
}

resource "aws_ecr_repository_policy" "runtime" {
  repository = aws_ecr_repository.runtime.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "LambdaImageRetrieval", Effect = "Allow",
      Principal = { Service = "lambda.amazonaws.com" },
      Action    = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"],
      Condition = { StringLike = { "aws:sourceArn" = "arn:${local.partition}:lambda:${var.aws_region}:${local.account_id}:function:${local.prefix}-*" } }
    }]
  })
}

resource "aws_iam_role" "runtime" {
  name = "${local.prefix}-runtime"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "lambda.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy" "runtime" {
  role = aws_iam_role.runtime.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "arn:${local.partition}:logs:${var.aws_region}:${local.account_id}:log-group:/aws/lambda/${local.prefix}-*:*" },
      { Effect = "Allow", Action = ["s3:ListBucket", "s3:GetBucketLocation"], Resource = aws_s3_bucket.data.arn },
      { Effect = "Allow", Action = ["s3:GetObject", "s3:GetObjectVersion", "s3:PutObject", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"], Resource = "${aws_s3_bucket.data.arn}/*" },
      { Effect = "Allow", Action = ["s3:DeleteObject"], Resource = ["${aws_s3_bucket.data.arn}/warehouse/*", "${aws_s3_bucket.data.arn}/athena-results/*"] },
      { Effect = "Allow", Action = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:DeleteItem", "dynamodb:TransactWriteItems"], Resource = aws_dynamodb_table.state.arn },
      { Effect = "Allow", Action = ["athena:StartQueryExecution", "athena:GetQueryExecution", "athena:GetQueryResults", "athena:StopQueryExecution", "athena:ListQueryExecutions", "athena:BatchGetQueryExecution", "athena:GetWorkGroup"], Resource = aws_athena_workgroup.pipeline.arn },
      { Effect = "Allow", Action = ["glue:GetDatabase", "glue:GetDatabases", "glue:GetTable", "glue:GetTables", "glue:GetPartition", "glue:GetPartitions", "glue:BatchGetPartition"], Resource = ["${local.glue_arn}:catalog", "${local.glue_arn}:database/${local.raw_db}", "${local.glue_arn}:table/${local.raw_db}/*", "${local.glue_arn}:database/${local.analytics}", "${local.glue_arn}:table/${local.analytics}/*", "${local.glue_arn}:database/${local.candidate}*", "${local.glue_arn}:table/${local.candidate}*/*"] },
      { Effect = "Allow", Action = ["glue:CreateDatabase", "glue:UpdateDatabase", "glue:CreateTable", "glue:UpdateTable", "glue:DeleteTable", "glue:BatchCreatePartition", "glue:BatchDeletePartition"], Resource = ["${local.glue_arn}:catalog", "${local.glue_arn}:database/${local.candidate}*", "${local.glue_arn}:table/${local.candidate}*/*", "${local.glue_arn}:database/${local.analytics}", "${local.glue_arn}:table/${local.analytics}/*"] },
      { Effect = "Allow", Action = ["ses:SendEmail", "ses:SendRawEmail"], Resource = aws_ses_email_identity.sender.arn, Condition = { StringEquals = { "ses:FromAddress" = var.sender_email }, "ForAllValues:StringEquals" = { "ses:Recipients" = [var.recipient_email] } } },
      { Effect = "Allow", Action = ["states:DescribeExecution", "states:GetExecutionHistory"], Resource = "arn:${local.partition}:states:${var.aws_region}:${local.account_id}:execution:${local.prefix}:*" },
      { Effect = "Allow", Action = ["sqs:SendMessage"], Resource = aws_sqs_queue.delivery_failure.arn }
    ]
  })
}

locals {
  functions = {
    ingest    = { memory = 1024, timeout = 300 }
    transform = { memory = 2048, timeout = 900 }
    release   = { memory = 512, timeout = 120 }
    notify    = { memory = 256, timeout = 60 }
  }
}

resource "aws_cloudwatch_log_group" "runtime" {
  for_each          = local.functions
  name              = "/aws/lambda/${local.prefix}-${each.key}"
  retention_in_days = 14
}

resource "aws_lambda_function" "runtime" {
  for_each      = local.functions
  function_name = "${local.prefix}-${each.key}"
  role          = aws_iam_role.runtime.arn
  package_type  = "Image"
  image_uri     = coalesce(var.image_uri, "${aws_ecr_repository.runtime.repository_url}:latest")
  architectures = ["x86_64"]
  memory_size   = each.value.memory
  timeout       = each.value.timeout
  image_config { command = ["retail_pipeline.aws_runtime.handler"] }
  ephemeral_storage { size = 2048 }
  environment {
    variables = {
      OPERATION                 = each.key
      DATA_BUCKET               = aws_s3_bucket.data.id
      STATE_TABLE               = aws_dynamodb_table.state.name
      RAW_DATABASE              = aws_glue_catalog_database.raw.name
      ANALYTICS_DATABASE        = aws_glue_catalog_database.analytics.name
      CANDIDATE_DATABASE_PREFIX = local.candidate
      ATHENA_WORKGROUP          = aws_athena_workgroup.pipeline.name
      ATHENA_OUTPUT_LOCATION    = "s3://${aws_s3_bucket.data.id}/athena-results/"
      ATHENA_DATA_LOCATION      = "s3://${aws_s3_bucket.data.id}/warehouse/"
      CONTRACT_PATH             = "/var/task/contracts/datasets.yaml"
      DBT_PROJECT_DIR           = "/var/task/dbt"
      SES_SENDER                = var.sender_email
      NOTIFICATION_RECIPIENT    = var.recipient_email
      PYTHONUNBUFFERED          = "1"
    }
  }
  depends_on = [aws_iam_role_policy.runtime, aws_cloudwatch_log_group.runtime, aws_ecr_repository_policy.runtime]
}

resource "aws_ses_email_identity" "sender" { email = var.sender_email }

resource "aws_lambda_function_event_invoke_config" "notify" {
  function_name                = aws_lambda_function.runtime["notify"].function_name
  maximum_event_age_in_seconds = 21600
  maximum_retry_attempts       = 2
  destination_config {
    on_failure { destination = aws_sqs_queue.delivery_failure.arn }
  }
}
