terraform {
  required_version = ">= 1.6.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = "ap-northeast-1"
}

resource "random_id" "suffix" {
  byte_length = 3
}

resource "aws_s3_bucket" "raw_csv" {
  bucket = "mleague-scores-raw-${random_id.suffix.hex}"
}

resource "aws_dynamodb_table" "scores" {
  name         = "mleague-scores"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "PK"
  range_key    = "SK"

  attribute {
    name = "PK"
    type = "S"
  }
  attribute {
    name = "SK"
    type = "S"
  }
}

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ingest_role" {
  name               = "mleague-ingest-lambda-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy" "ingest_policy" {
  name = "mleague-ingest-policy"
  role = aws_iam_role.ingest_role.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "arn:aws:logs:*:*:*"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:ListBucket"]
        Resource = [aws_s3_bucket.raw_csv.arn, "${aws_s3_bucket.raw_csv.arn}/*"]
      },
      {
        Effect   = "Allow"
        Action   = ["dynamodb:Query", "dynamodb:PutItem", "dynamodb:DeleteItem", "dynamodb:BatchWriteItem"]
        Resource = aws_dynamodb_table.scores.arn
      }
    ]
  })
}

resource "aws_lambda_function" "ingest" {
  function_name = "mleague-scores-ingest"
  role          = aws_iam_role.ingest_role.arn
  handler       = "ingest.lambda_handler"
  runtime       = "python3.12"
  filename      = "ingest.zip"
  timeout       = 30

  environment {
    variables = {
      TABLE_NAME  = aws_dynamodb_table.scores.name
      SEASON_ID   = "2026H2"
      TARGET_COLS = "9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40"
    }
  }
}

resource "aws_lambda_permission" "allow_s3" {
  statement_id  = "AllowS3Invoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.ingest.function_name
  principal     = "s3.amazonaws.com"
  source_arn    = aws_s3_bucket.raw_csv.arn
}

resource "aws_s3_bucket_notification" "csv_upload" {
  bucket = aws_s3_bucket.raw_csv.id

  lambda_function {
    lambda_function_arn = aws_lambda_function.ingest.arn
    events              = ["s3:ObjectCreated:*"]
    filter_suffix       = ".csv"
  }

  depends_on = [aws_lambda_permission.allow_s3]
}

resource "aws_apigatewayv2_api" "public_api" {
  name          = "mleague-scores-public-api"
  protocol_type = "HTTP"
  cors_configuration {
    allow_origins = ["*"]
    allow_methods = ["GET", "OPTIONS"]
    allow_headers = ["*"]
  }
}

resource "aws_iam_role" "read_role" {
  name               = "mleague-read-lambda-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy" "read_policy" {
  name = "mleague-read-policy"
  role = aws_iam_role.read_role.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "arn:aws:logs:*:*:*"
      },
      {
        Effect   = "Allow"
        Action   = ["dynamodb:Query"]
        Resource = aws_dynamodb_table.scores.arn
      }
    ]
  })
}

resource "aws_lambda_function" "read_api" {
  function_name = "mleague-scores-read"
  role          = aws_iam_role.read_role.arn
  handler       = "read_api.lambda_handler"
  runtime       = "python3.12"
  filename      = "read_api.zip"
  timeout       = 15

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.scores.name
    }
  }
}

resource "aws_apigatewayv2_integration" "read_integration" {
  api_id                 = aws_apigatewayv2_api.public_api.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.read_api.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "get_players" {
  api_id    = aws_apigatewayv2_api.public_api.id
  route_key = "GET /seasons/{season_id}/players"
  target    = "integrations/${aws_apigatewayv2_integration.read_integration.id}"
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.public_api.id
  name        = "$default"
  auto_deploy = true
}

resource "aws_lambda_permission" "allow_apigw" {
  statement_id  = "AllowAPIGWInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.read_api.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.public_api.execution_arn}/*/*"
}

output "api_endpoint" {
  value = aws_apigatewayv2_api.public_api.api_endpoint
}

output "upload_bucket" {
  value = aws_s3_bucket.raw_csv.bucket
}
