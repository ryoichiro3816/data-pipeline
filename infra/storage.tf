locals {
  prefix     = replace(var.project_name, "_", "-")
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  raw_db     = "${var.project_name}_raw"
  analytics  = "${var.project_name}_analytics"
  candidate  = "${var.project_name}_candidate_"
  glue_arn   = "arn:${local.partition}:glue:${var.aws_region}:${local.account_id}"
  raw_columns = {
    iowrt = [
      { name = "series", type = "string" }, { name = "date", type = "string" },
      { name = "sales", type = "double" }, { name = "volume", type = "double" },
      { name = "volume_sa", type = "double" }
    ]
    iowrt_3d = [
      { name = "series", type = "string" }, { name = "date", type = "string" },
      { name = "group_code", type = "string" }, { name = "sales", type = "double" },
      { name = "volume", type = "double" }
    ]
    fuelprice = [
      { name = "series_type", type = "string" }, { name = "date", type = "string" },
      { name = "ron95", type = "double" }, { name = "ron97", type = "double" },
      { name = "diesel", type = "double" }
    ]
    msic = [{ name = "group_code", type = "string" }, { name = "desc_en", type = "string" }]
  }
}

resource "aws_s3_bucket" "data" {
  bucket        = "${local.prefix}-${local.account_id}-${var.aws_region}"
  force_destroy = false
}

resource "aws_s3_bucket_public_access_block" "data" {
  bucket                  = aws_s3_bucket.data.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "data" {
  bucket = aws_s3_bucket.data.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "data" {
  bucket = aws_s3_bucket.data.id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "data" {
  bucket     = aws_s3_bucket.data.id
  depends_on = [aws_s3_bucket_versioning.data]
  rule {
    id     = "query-results"
    status = "Enabled"
    filter { prefix = "athena-results/" }
    expiration { days = 7 }
  }
  rule {
    id     = "quarantine"
    status = "Enabled"
    filter { prefix = "quarantine/" }
    expiration { days = 90 }
  }
  rule {
    id     = "superseded-object-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration { noncurrent_days = 30 }
    abort_incomplete_multipart_upload { days_after_initiation = 7 }
  }
}

resource "aws_s3_bucket_policy" "data" {
  bucket = aws_s3_bucket.data.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport", Effect = "Deny", Principal = "*",
      Action    = "s3:*", Resource = [aws_s3_bucket.data.arn, "${aws_s3_bucket.data.arn}/*"],
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
}

resource "aws_dynamodb_table" "state" {
  name         = "${local.prefix}-state"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "pk"
  attribute {
    name = "pk"
    type = "S"
  }
  point_in_time_recovery { enabled = true }
}

resource "aws_glue_catalog_database" "raw" { name = local.raw_db }
resource "aws_glue_catalog_database" "analytics" { name = local.analytics }

resource "aws_glue_catalog_table" "raw" {
  for_each      = local.raw_columns
  name          = each.key
  database_name = aws_glue_catalog_database.raw.name
  table_type    = "EXTERNAL_TABLE"
  parameters = {
    "classification"              = "parquet"
    "EXTERNAL"                    = "TRUE"
    "projection.enabled"          = "true"
    "projection.snapshot_id.type" = "injected"
    "storage.location.template"   = "s3://${aws_s3_bucket.data.id}/raw/${each.key}/snapshot_id=$${snapshot_id}/"
  }
  partition_keys {
    name = "snapshot_id"
    type = "string"
  }
  storage_descriptor {
    location      = "s3://${aws_s3_bucket.data.id}/raw/${each.key}/"
    input_format  = "org.apache.hadoop.hive.ql.io.parquet.MapredParquetInputFormat"
    output_format = "org.apache.hadoop.hive.ql.io.parquet.MapredParquetOutputFormat"
    ser_de_info {
      serialization_library = "org.apache.hadoop.hive.ql.io.parquet.serde.ParquetHiveSerDe"
    }
    dynamic "columns" {
      for_each = each.value
      content {
        name = columns.value.name
        type = columns.value.type
      }
    }
  }
}

resource "aws_athena_workgroup" "pipeline" {
  name          = "${local.prefix}-etl"
  force_destroy = false
  configuration {
    enforce_workgroup_configuration    = true
    publish_cloudwatch_metrics_enabled = true
    bytes_scanned_cutoff_per_query     = 1073741824
    engine_version { selected_engine_version = "Athena engine version 3" }
    result_configuration {
      output_location = "s3://${aws_s3_bucket.data.id}/athena-results/"
      encryption_configuration { encryption_option = "SSE_S3" }
    }
  }
}
