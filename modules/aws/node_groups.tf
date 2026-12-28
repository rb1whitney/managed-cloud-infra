locals {
  size_presets = {
    # small/medium stay on Free-plan eligible types; large needs a paid plan
    small  = { min = 2, desired = 2, max = 3, types = ["m7i-flex.large"] }
    medium = { min = 3, desired = 3, max = 4, types = ["m7i-flex.large"] }
    large  = { min = 3, desired = 4, max = 10, types = ["m6i.xlarge", "m6a.xlarge"] }
  }
  node_cfg = local.size_presets[var.cluster_size]
}

resource "aws_launch_template" "nodes" {
  name_prefix = "${var.project_name}-${var.environment}-eks-node-"

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = 30
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }
}

resource "aws_eks_node_group" "nodes" {
  cluster_name    = aws_eks_cluster.main.name
  node_group_name = "${var.project_name}-${var.environment}-nodes"
  node_role_arn   = aws_iam_role.node_role.arn
  subnet_ids      = local.private_subnet_ids
  instance_types  = length(var.instance_types) > 0 ? var.instance_types : local.node_cfg.types
  capacity_type   = var.capacity_type

  launch_template {
    id      = aws_launch_template.nodes.id
    version = aws_launch_template.nodes.latest_version
  }

  scaling_config {
    desired_size = local.node_cfg.desired
    max_size     = local.node_cfg.max
    min_size     = local.node_cfg.min
  }

  update_config {
    max_unavailable = 1
  }

  # Ensure nodes can access EKS Control Plane
  depends_on = [
    aws_iam_role_policy_attachment.node_worker,
    aws_iam_role_policy_attachment.node_ecr_read_only,
    aws_eks_addon.vpc_cni,
    aws_route_table_association.private,
  ]
}

# IAM Role for Nodes
resource "aws_iam_role" "node_role" {
  name = "${var.project_name}-${var.environment}-node-role"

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

resource "aws_iam_role_policy_attachment" "node_worker" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
  role       = aws_iam_role.node_role.name
}

# VPC CNI uses dedicated IRSA (module.irsa_vpc_cni); do not attach AmazonEKS_CNI_Policy to node_role.

resource "aws_iam_role_policy_attachment" "node_ecr_read_only" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
  role       = aws_iam_role.node_role.name
}

# Renamed. Without these, a running cluster could lose both policies: the old attachment can be deleted last.
moved {
  from = aws_iam_role_policy_attachment.node_AmazonEKSWorkerNodePolicy
  to   = aws_iam_role_policy_attachment.node_worker
}

moved {
  from = aws_iam_role_policy_attachment.node_AmazonEC2ContainerRegistryReadOnly
  to   = aws_iam_role_policy_attachment.node_ecr_read_only
}
