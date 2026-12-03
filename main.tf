terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = "eu-central-1"
}

resource "aws_ecr_repository" "repo" {
  name                 = "counter-repo"
  image_tag_mutability = "MUTABLE"
}
locals {
  subnet_id            = "subnet-07e18babab8862338" 
  permissions_boundary = "arn:aws:iam::545618397441:policy/ECASBubbleOwnerPermissionBoundaries"
}

data "aws_subnet" "selected" {
  id = local.subnet_id
}

resource "aws_security_group" "fargate_sg" {
  name   = "counter-fargate-sg-v2"
  vpc_id = data.aws_subnet.selected.vpc_id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_ecs_cluster" "cluster" {
  name = "counter-cluster"
}

resource "aws_iam_role" "ecs_execution_role" {
  name                 = "counter-ecs-execution-role"
  permissions_boundary = local.permissions_boundary
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole", Effect = "Allow", Principal = { Service = "ecs-tasks.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_execution" {
  role       = aws_iam_role.ecs_execution_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# Task Definition: XS (0.25 vCPU, 512 MB RAM)
resource "aws_ecs_task_definition" "task_xs" {
  family                   = "counter-task-xs"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.ecs_execution_role.arn

  container_definitions = jsonencode([{
    name      = "counter-container"
    image     = "${aws_ecr_repository.repo.repository_url}:latest"
    essential = true
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.ecs_logs.name
        "awslogs-region"        = "eu-central-1"
        "awslogs-stream-prefix" = "ecs-xs"
      }
    }
  }])
}

# Task Definition: S (0.5 vCPU, 1024 MB RAM)
resource "aws_ecs_task_definition" "task_s" {
  family                   = "counter-task-s"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = "512"
  memory                   = "1024"
  execution_role_arn       = aws_iam_role.ecs_execution_role.arn

  container_definitions = jsonencode([{
    name      = "counter-container"
    image     = "${aws_ecr_repository.repo.repository_url}:latest"
    essential = true
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.ecs_logs.name
        "awslogs-region"        = "eu-central-1"
        "awslogs-stream-prefix" = "ecs-s"
      }
    }
  }])
}

resource "aws_cloudwatch_log_group" "ecs_logs" {
  name              = "/ecs/counter-task"
  retention_in_days = 1
}

resource "aws_iam_role" "lambda_role" {
  name                 = "counter-lambda-role"
  permissions_boundary = local.permissions_boundary
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole", Effect = "Allow", Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
}

resource "aws_iam_policy" "lambda_ecs_policy" {
  name        = "counter-lambda-ecs-policy"
  description = "Allows Lambda to run/stop ECS tasks and check ECR images"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "ecs:RunTask",
          "ecs:StopTask",
          "ecs:ListTasks",
          "ecs:DescribeTasks",
          "ecr:DescribeImages"
        ]
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = "iam:PassRole"
        Resource = "*"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "lambda_attach" {
  role       = aws_iam_role.lambda_role.name
  policy_arn = aws_iam_policy.lambda_ecs_policy.arn
}

data "archive_file" "lambda_zip" {
  type        = "zip"
  source_file = "lambda_function.py"
  output_path = "lambda.zip"
}

resource "aws_lambda_function" "counter_lambda" {
  filename         = data.archive_file.lambda_zip.output_path
  function_name    = "pull-info-dev"
  role             = aws_iam_role.lambda_role.arn
  handler          = "lambda_function.lambda_handler"
  runtime          = "python3.11"
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256

  environment {
    variables = {
      ECS_CLUSTER       = aws_ecs_cluster.cluster.name
      TASK_DEF_XS       = aws_ecs_task_definition.task_xs.family
      TASK_DEF_S        = aws_ecs_task_definition.task_s.family
      SUBNET_ID         = local.subnet_id
      SECURITY_GROUP_ID = aws_security_group.fargate_sg.id
      ECR_REPO_NAME     = aws_ecr_repository.repo.name
    }
  }
}

output "ecr_repository_url" {
  value = aws_ecr_repository.repo.repository_url
}

data "aws_subnets" "all" {
  filter {
    name   = "vpc-id"
    values = [data.aws_subnet.selected.vpc_id]
  }
}

output "all_subnet_ids" {
  value = data.aws_subnets.all.ids
}

resource "aws_cloudwatch_event_rule" "counter_schedule_rule" {
  name                = "counter-lambda-schedule"
  description         = "Triggers the counter Lambda function on a schedule"
  schedule_expression = "rate(5 minutes)"
}

resource "aws_cloudwatch_event_target" "counter_lambda_target" {
  rule      = aws_cloudwatch_event_rule.counter_schedule_rule.name
  target_id = "CounterLambdaTarget"
  arn       = aws_lambda_function.counter_lambda.arn

  input = jsonencode({
    trigger = "START"
  })
}

resource "aws_lambda_permission" "allow_eventbridge" {
  statement_id  = "AllowExecutionFromEventBridge"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.counter_lambda.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.counter_schedule_rule.arn
}

data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

resource "aws_iam_role" "github_actions_role" {
  name                 = "github-actions-deploy-role"
  permissions_boundary = local.permissions_boundary

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Federated = data.aws_iam_openid_connect_provider.github.arn
        }
        Action = "sts:AssumeRoleWithWebIdentity"
        Condition = {
          StringEquals = {
            "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          }
          StringLike = {
            "token.actions.githubusercontent.com:sub" = "repo:melissayim27/lambda_counter:*"
          }
        }
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "github_actions_poweruser" {
  role       = aws_iam_role.github_actions_role.name
  policy_arn = "arn:aws:iam::aws:policy/PowerUserAccess"
}

resource "aws_iam_role_policy_attachment" "github_actions_iam" {
  role       = aws_iam_role.github_actions_role.name
  policy_arn = "arn:aws:iam::aws:policy/IAMFullAccess"
}