data "aws_ec2_managed_prefix_list" "allow_list_ingress" {
  filter {
    name   = "prefix-list-name"
    values = ["allow_list_ingress"]
  }
}

data "aws_availability_zones" "available" {}

locals {
  vpc_cidr = "10.100.0.0/16"
  azs      = slice(data.aws_availability_zones.available.names, 0, 3)

  public_subnet_cidrs = [
    for idx in range(length(local.azs)) :
    cidrsubnet(local.vpc_cidr, 8, idx + 1)
  ]

  private_subnet_cidrs = [
    for idx in range(length(local.azs)) :
    cidrsubnet(local.vpc_cidr, 8, idx + 101)
  ]

  tags = {
    Service = "${var.pj_name}"
  }

  ami_id = var.ami_name
}

### VPC  #######################################################
resource "aws_vpc" "vpc" {
  cidr_block           = local.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true
  tags = {
    Name = "${var.pj_name}_vpc"
  }
}

resource "aws_subnet" "private_subnet" {
  count             = var.subnet_count
  vpc_id            = aws_vpc.vpc.id
  cidr_block        = local.private_subnet_cidrs[count.index]
  availability_zone = local.azs[count.index]
  tags = {
    Name = "${var.pj_name}_private_subnet"
  }
}

resource "aws_subnet" "public_subnet" {
  # ALB は異なる AZ のサブネットが最低 2 つ必要
  count             = var.public_subnet_count
  vpc_id            = aws_vpc.vpc.id
  cidr_block        = local.public_subnet_cidrs[count.index]
  availability_zone = local.azs[count.index]
  tags = {
    Name = "${var.pj_name}_public_subnet"
  }
}

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.vpc.id
}

resource "aws_route_table" "public_rt" {
  vpc_id = aws_vpc.vpc.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }
  tags = {
    Name = "${var.pj_name}_public_rt"
  }
}

resource "aws_route_table_association" "public_assoc" {
  count = length(aws_subnet.public_subnet)

  route_table_id = aws_route_table.public_rt.id
  subnet_id      = aws_subnet.public_subnet[count.index].id
}

### SecurityGroup  #######################################################
resource "aws_security_group" "sg_vpc_endpoint" {
  name   = "sg_vpc_endpoint"
  vpc_id = aws_vpc.vpc.id
  tags = {
    Name = "${var.pj_name}_sg_vpc_endpoint"
  }
}

resource "aws_security_group" "sg_ec2" {
  name   = "sg_ec2"
  vpc_id = aws_vpc.vpc.id
  tags = {
    Name = "${var.pj_name}_sg_ec2"
  }
}

resource "aws_vpc_security_group_ingress_rule" "sg_vpc_endpoint_ingress" {
  security_group_id            = aws_security_group.sg_vpc_endpoint.id
  from_port                    = 443
  ip_protocol                  = "tcp"
  to_port                      = 443
  referenced_security_group_id = aws_security_group.sg_ec2.id
}

resource "aws_vpc_security_group_egress_rule" "sg_vpc_endpoint_egress" {
  security_group_id = aws_security_group.sg_vpc_endpoint.id
  from_port         = 0
  to_port           = 65335
  ip_protocol       = "tcp"
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "sg_ec2_egress" {
  security_group_id = aws_security_group.sg_ec2.id
  from_port         = 0
  to_port           = 65335
  ip_protocol       = "tcp"
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "sg_ec2_ingress" {
  security_group_id            = aws_security_group.sg_ec2.id
  from_port                    = 443
  to_port                      = 443
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.sg_vpc_endpoint.id
}

# ALB -> EC2 (OTLP/HTTP)
resource "aws_vpc_security_group_ingress_rule" "sg_ec2_ingress_otlp_http" {
  security_group_id            = aws_security_group.sg_ec2.id
  from_port                    = var.otlp_http_port
  to_port                      = var.otlp_http_port
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.sg_alb.id
}

# ALB -> EC2 (collector health_check extension)
resource "aws_vpc_security_group_ingress_rule" "sg_ec2_ingress_healthcheck" {
  security_group_id            = aws_security_group.sg_ec2.id
  from_port                    = var.otel_health_check_port
  to_port                      = var.otel_health_check_port
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.sg_alb.id
}

resource "aws_security_group" "sg_alb" {
  name   = "sg_alb"
  vpc_id = aws_vpc.vpc.id
  tags = {
    Name = "${var.pj_name}_sg_alb"
  }
}

# クライアント (Claude Code) -> ALB (HTTPS) : 許可リストのプレフィックスリストに限定
resource "aws_vpc_security_group_ingress_rule" "sg_alb_ingress_https" {
  security_group_id = aws_security_group.sg_alb.id
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
  prefix_list_id    = data.aws_ec2_managed_prefix_list.allow_list_ingress.id
}

resource "aws_vpc_security_group_egress_rule" "sg_alb_egress_otlp_http" {
  security_group_id            = aws_security_group.sg_alb.id
  from_port                    = var.otlp_http_port
  to_port                      = var.otlp_http_port
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.sg_ec2.id
}

resource "aws_vpc_security_group_egress_rule" "sg_alb_egress_healthcheck" {
  security_group_id            = aws_security_group.sg_alb.id
  from_port                    = var.otel_health_check_port
  to_port                      = var.otel_health_check_port
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.sg_ec2.id
}

### ALB  #######################################################
resource "aws_lb" "otel_alb" {
  name               = "${var.pj_name}-otel-alb"
  load_balancer_type = "application"
  internal           = false
  security_groups    = [aws_security_group.sg_alb.id]
  subnets            = aws_subnet.public_subnet[*].id
  tags = {
    Name = "${var.pj_name}_otel_alb"
  }
}

resource "aws_lb_target_group" "otel_http" {
  name        = "${var.pj_name}-otel-http"
  port        = var.otlp_http_port
  protocol    = "HTTP"
  target_type = "instance"
  vpc_id      = aws_vpc.vpc.id

  health_check {
    path     = "/"
    port     = tostring(var.otel_health_check_port)
    protocol = "HTTP"
    matcher  = "200"
  }
}

resource "aws_lb_target_group_attachment" "otel_http" {
  target_group_arn = aws_lb_target_group.otel_http.arn
  target_id        = aws_instance.test-server.id
  port             = var.otlp_http_port
}

# HTTPS は ALB で終端し、ALB -> EC2 は VPC 内の HTTP で転送する
resource "aws_lb_listener" "otel_https" {
  load_balancer_arn = aws_lb.otel_alb.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate.otel_alb.arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.otel_http.arn
  }
}

### TLS 証明書 (PoC 用の自己署名) ###############################################
# ALB の DNS 名を SAN に入れるため、ALB 作成後に Terraform 内で CA とサーバー証明書を作り ACM にインポートする。
# 注意: 秘密鍵は tfstate に平文で保存される (PoC 限定の運用)
resource "tls_private_key" "otel_ca" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "otel_ca" {
  private_key_pem       = tls_private_key.otel_ca.private_key_pem
  is_ca_certificate     = true
  validity_period_hours = 24 * 365
  allowed_uses          = ["cert_signing", "crl_signing", "digital_signature"]

  subject {
    common_name  = "${var.pj_name} OTel PoC CA"
    organization = var.pj_name
  }
}

resource "tls_private_key" "otel_server" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_cert_request" "otel_server" {
  private_key_pem = tls_private_key.otel_server.private_key_pem
  # ALB の DNS 名は CN の上限 (64 文字) を超えうるため SAN のみに入れる
  dns_names = [aws_lb.otel_alb.dns_name]

  subject {
    common_name  = "${var.pj_name}-otel-alb"
    organization = var.pj_name
  }
}

resource "tls_locally_signed_cert" "otel_server" {
  cert_request_pem      = tls_cert_request.otel_server.cert_request_pem
  ca_private_key_pem    = tls_private_key.otel_ca.private_key_pem
  ca_cert_pem           = tls_self_signed_cert.otel_ca.cert_pem
  validity_period_hours = 24 * 180
  allowed_uses          = ["digital_signature", "key_encipherment", "server_auth"]
}

resource "aws_acm_certificate" "otel_alb" {
  private_key       = tls_private_key.otel_server.private_key_pem
  certificate_body  = tls_locally_signed_cert.otel_server.cert_pem
  certificate_chain = tls_self_signed_cert.otel_ca.cert_pem
  tags = {
    Name = "${var.pj_name}_otel_alb"
  }

  lifecycle {
    create_before_destroy = true
  }
}

# クライアント (Claude Code) の NODE_EXTRA_CA_CERTS に指定する CA 証明書
resource "local_file" "otel_ca_cert" {
  content         = tls_self_signed_cert.otel_ca.cert_pem
  filename        = "${path.root}/otel-ca.pem"
  file_permission = "0644"
}

### Endpoint  #######################################################
resource "aws_vpc_endpoint" "s3" {
  vpc_id          = aws_vpc.vpc.id
  service_name    = "com.amazonaws.${var.region}.s3"
  route_table_ids = [aws_route_table.private_rt.id]
}

resource "aws_vpc_endpoint" "ssm" {
  vpc_id              = aws_vpc.vpc.id
  service_name        = "com.amazonaws.${var.region}.ssm"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids = [
    aws_subnet.private_subnet[0].id
  ]
  security_group_ids = [aws_security_group.sg_vpc_endpoint.id]
}

resource "aws_vpc_endpoint" "ssmmessages" {
  vpc_id              = aws_vpc.vpc.id
  service_name        = "com.amazonaws.${var.region}.ssmmessages"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids = [
    aws_subnet.private_subnet[0].id
  ]
  security_group_ids = [aws_security_group.sg_vpc_endpoint.id]
}

resource "aws_vpc_endpoint" "ec2messages" {
  vpc_id              = aws_vpc.vpc.id
  service_name        = "com.amazonaws.${var.region}.ec2messages"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids = [
    aws_subnet.private_subnet[0].id
  ]
  security_group_ids = [aws_security_group.sg_vpc_endpoint.id]
}

# OTel Collector (awscloudwatchlogs / awsemf) の送信先。NAT を経由せず VPC 内から CloudWatch Logs に送る
resource "aws_vpc_endpoint" "logs" {
  vpc_id              = aws_vpc.vpc.id
  service_name        = "com.amazonaws.${var.region}.logs"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids = [
    aws_subnet.private_subnet[0].id
  ]
  security_group_ids = [aws_security_group.sg_vpc_endpoint.id]
  tags = {
    Name = "${var.pj_name}_vpce_logs"
  }
}

# OTel Collector (otlphttp/aws_traces) の送信先。NAT を経由せず VPC 内から X-Ray OTLP traces エンドポイントに送る
resource "aws_vpc_endpoint" "xray" {
  vpc_id              = aws_vpc.vpc.id
  service_name        = "com.amazonaws.${var.region}.xray"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids = [
    aws_subnet.private_subnet[0].id
  ]
  security_group_ids = [aws_security_group.sg_vpc_endpoint.id]
  tags = {
    Name = "${var.pj_name}_vpce_xray"
  }
}


### IAM  #######################################################
resource "aws_iam_role" "ec2_role" {
  name = "ec2_role"
  assume_role_policy = jsonencode({
    "Version" : "2012-10-17",
    "Statement" : [
      {
        "Action" : "sts:AssumeRole",
        "Principal" : {
          "Service" : "ec2.amazonaws.com"
        },
        "Effect" : "Allow",
        "Sid" : ""
      }
    ]
  })
}

# resource "aws_iam_policy" "bedrock_invoke_model_policy" {
#   name   = "iam_policy"
#   policy = file("iam_policy.json")
# }

# resource "aws_iam_role_policy_attachment" "ec2_iam_policy_attachment" {
#   role       = aws_iam_role.ec2_role.name
#   policy_arn = aws_iam_policy.bedrock_invoke_model_policy.arn
# }

resource "aws_iam_role_policy_attachment" "ec2_role_ssm_access_policy_attachment" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

### CloudWatch (OTel Collector の出力先) #######################################
# bin/bootstrap.sh の Collector 設定と名前を揃えること
resource "aws_cloudwatch_log_group" "claude_code_events" {
  name              = "/claude-code/otel/events"
  retention_in_days = 30
}

# awsemf が書き込む EMF ログ。CloudWatch がここからメトリクス (名前空間 ClaudeCode) を抽出する
resource "aws_cloudwatch_log_group" "claude_code_metrics" {
  name              = "/claude-code/otel/metrics"
  retention_in_days = 30
}

data "aws_iam_policy_document" "otel_cloudwatch" {
  statement {
    sid = "WriteOtelLogs"
    actions = [
      "logs:CreateLogGroup",
      "logs:CreateLogStream",
      "logs:DescribeLogStreams",
      "logs:PutLogEvents",
      "logs:PutRetentionPolicy",
    ]
    resources = flatten([
      for lg in [aws_cloudwatch_log_group.claude_code_events, aws_cloudwatch_log_group.claude_code_metrics] :
      [lg.arn, "${lg.arn}:*"]
    ])
  }
}

resource "aws_iam_role_policy" "otel_cloudwatch" {
  name   = "otel_cloudwatch"
  role   = aws_iam_role.ec2_role.id
  policy = data.aws_iam_policy_document.otel_cloudwatch.json
}

### X-Ray (OTel Collector の Trace 出力先) ##################################
# OTLP traces エンドポイント (https://xray.<region>.amazonaws.com/v1/traces) への
# SigV4 署名リクエストに必要な権限は xray:PutTraceSegments のみ
data "aws_iam_policy_document" "otel_xray" {
  statement {
    sid = "WriteOtelTraces"
    actions = [
      "xray:PutTraceSegments",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "otel_xray" {
  name   = "otel_xray"
  role   = aws_iam_role.ec2_role.id
  policy = data.aws_iam_policy_document.otel_xray.json
}

resource "aws_iam_instance_profile" "ec2_profile" {
  name = "ec2_profile"
  role = aws_iam_role.ec2_role.name
}

### EC2  #######################################################
resource "aws_instance" "test-server" {
  ami                    = local.ami_id
  instance_type          = "t3a.medium"
  subnet_id              = aws_subnet.private_subnet[0].id
  vpc_security_group_ids = [aws_security_group.sg_ec2.id]
  iam_instance_profile   = aws_iam_instance_profile.ec2_profile.id
  tags = {
    Name = "test-server"
  }
  # Collector の Export 先に logs / xray VPC エンドポイントの DNS 名とリージョンを埋め込む
  user_data = replace(
    replace(
      replace(
        file("../bin/bootstrap.sh"),
        "__LOGS_VPCE_ENDPOINT__",
        "https://${aws_vpc_endpoint.logs.dns_entry[0].dns_name}"
      ),
      "__XRAY_VPCE_ENDPOINT__",
      "https://${aws_vpc_endpoint.xray.dns_entry[0].dns_name}/v1/traces"
    ),
    "__REGION__",
    var.region
  )
  # user_data は初回起動時のみ実行されるため、変更時はインスタンスを作り直す
  user_data_replace_on_change = true

  # Collector が起動時に書き込めるよう、出力先と権限を先に用意する
  # (ロググループを Collector に自動作成させると Terraform 側と衝突する)
  depends_on = [
    aws_cloudwatch_log_group.claude_code_events,
    aws_cloudwatch_log_group.claude_code_metrics,
    aws_iam_role_policy.otel_cloudwatch,
    aws_iam_role_policy.otel_xray,
  ]
}



### NAT Gateway  #######################################################
resource "aws_nat_gateway" "nat_gateway" {
  vpc_id            = aws_vpc.vpc.id
  availability_mode = "regional"

  tags = {
    Name = "Test NAT Gateway"
  }
}

resource "aws_route_table" "private_rt" {
  vpc_id = aws_vpc.vpc.id
  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat_gateway.id
  }
  tags = {
    Name = "${var.pj_name}_private_rt"
  }
}

resource "aws_route_table_association" "private_assoc" {
  count = length(aws_subnet.private_subnet)

  route_table_id = aws_route_table.private_rt.id
  subnet_id      = aws_subnet.private_subnet[count.index].id
}

