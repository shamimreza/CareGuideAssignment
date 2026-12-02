resource "aws_security_group" "app" {
  name        = "${local.name_prefix}-sg"
  description = "Restrict inbound traffic to application port only; no SSH exposed."
  vpc_id      = data.aws_vpc.default.id

  tags = {
    Name = "${local.name_prefix}-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "app_http" {
  for_each = toset(var.allowed_ingress_cidrs)

  security_group_id = aws_security_group.app.id
  description       = "Allow inbound HTTP traffic to application port"
  cidr_ipv4         = each.value
  from_port         = var.app_port
  to_port           = var.app_port
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "https_outbound" {
  security_group_id = aws_security_group.app.id
  description       = "Allow outbound HTTPS for container pulls, package updates, and AWS APIs"
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "dns_udp_outbound" {
  security_group_id = aws_security_group.app.id
  description       = "Allow outbound DNS (UDP)"
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 53
  to_port           = 53
  ip_protocol       = "udp"
}

resource "aws_vpc_security_group_egress_rule" "dns_tcp_outbound" {
  security_group_id = aws_security_group.app.id
  description       = "Allow outbound DNS (TCP)"
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 53
  to_port           = 53
  ip_protocol       = "tcp"
}

resource "aws_instance" "app" {
  ami                         = data.aws_ami.al2023.id
  instance_type               = var.instance_type
  subnet_id                   = data.aws_subnets.default.ids[0]
  vpc_security_group_ids      = [aws_security_group.app.id]
  iam_instance_profile        = aws_iam_instance_profile.ec2.name
  associate_public_ip_address = true
  monitoring                  = var.enable_detailed_monitoring
  user_data_replace_on_change = false

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size_gb
    encrypted             = true
    delete_on_termination = true
  }

  user_data = templatefile("${path.module}/templates/user_data.sh.tftpl", {
    aws_region      = var.aws_region
    app_port        = var.app_port
    app_version     = var.app_version
    log_level       = var.log_level
    environment     = var.environment
    container_image = var.container_image
    log_group_name  = aws_cloudwatch_log_group.app.name
  })

  tags = {
    Name = "${local.name_prefix}-app"
  }

  depends_on = [
    aws_cloudwatch_log_group.app,
    aws_iam_role_policy.ec2_app,
    aws_iam_role_policy_attachment.ec2_ssm,
  ]
}
