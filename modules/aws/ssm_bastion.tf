data "aws_ami" "al2023_arm64" {
  count       = var.enable_ssm_bastion ? 1 : 0
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-arm64"]
  }
}

resource "aws_iam_role" "ssm_bastion" {
  count = var.enable_ssm_bastion ? 1 : 0
  name  = "${var.project_name}-${var.environment}-ssm-bastion-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "ec2.amazonaws.com"
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  count      = var.enable_ssm_bastion ? 1 : 0
  role       = aws_iam_role.ssm_bastion[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "ssm_eks_describe" {
  count = var.enable_ssm_bastion ? 1 : 0
  name  = "${var.project_name}-${var.environment}-ssm-eks-describe"
  role  = aws_iam_role.ssm_bastion[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["eks:DescribeCluster"]
      Resource = aws_eks_cluster.main.arn
    }]
  })
}

resource "aws_iam_instance_profile" "ssm_bastion" {
  count = var.enable_ssm_bastion ? 1 : 0
  name  = "${var.project_name}-${var.environment}-ssm-bastion-profile"
  role  = aws_iam_role.ssm_bastion[0].name
}

data "aws_subnet" "bastion_target" {
  count = var.enable_ssm_bastion ? 1 : 0
  id    = local.private_subnet_ids[0]
}

resource "aws_security_group" "ssm_bastion" {
  count       = var.enable_ssm_bastion ? 1 : 0
  name        = "${var.project_name}-${var.environment}-ssm-bastion-sg"
  description = "Zero-ingress SG for SSM bastion"
  vpc_id      = data.aws_subnet.bastion_target[0].vpc_id

  egress {
    description = "HTTPS outbound for SSM and EKS API"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "DNS UDP outbound to VPC resolver"
    from_port   = 53
    to_port     = 53
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    description = "DNS TCP outbound to VPC resolver"
    from_port   = 53
    to_port     = 53
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }
}

resource "aws_security_group_rule" "eks_api_from_bastion" {
  count                    = var.enable_ssm_bastion ? 1 : 0
  type                     = "ingress"
  description              = "Allow SSM bastion to private EKS API"
  from_port                = 443
  to_port                  = 443
  protocol                 = "tcp"
  security_group_id        = aws_eks_cluster.main.vpc_config[0].cluster_security_group_id
  source_security_group_id = aws_security_group.ssm_bastion[0].id
}

resource "aws_instance" "ssm_bastion" {
  count                  = var.enable_ssm_bastion ? 1 : 0
  ami                    = data.aws_ami.al2023_arm64[0].id
  instance_type          = "t4g.micro"
  subnet_id              = local.private_subnet_ids[0]
  iam_instance_profile   = aws_iam_instance_profile.ssm_bastion[0].name
  vpc_security_group_ids = [aws_security_group.ssm_bastion[0].id]
  monitoring             = true
  ebs_optimized          = true

  # Pure SSM port-forwarding jumpbox; operators run kubectl/helm locally with individual IAM credentials.
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    encrypted = true
  }

  tags = {
    Name = "${var.project_name}-${var.environment}-ssm-bastion"
  }
}

# Bastion EC2 role is intentionally NOT granted EKS cluster-admin; use SSM port-forwarding with caller IAM identity.

output "ssm_bastion_instance_id" {
  value = var.enable_ssm_bastion ? aws_instance.ssm_bastion[0].id : ""
}
