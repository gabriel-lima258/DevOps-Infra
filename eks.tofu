resource "aws_eks_cluster" "main" {
  name     = local.eks_cluster_name
  version  = var.cluster_version
  role_arn = aws_iam_role.cluster.arn

  bootstrap_self_managed_addons = var.cluster_bootstrap_self_managed_addons

  access_config {
    authentication_mode                         = var.cluster_authentication_mode
    bootstrap_cluster_creator_admin_permissions = var.cluster_bootstrap_cluster_creator_admin_permissions
  }

  vpc_config {
    subnet_ids              = module.vpc.subnet_pvt_ids["cluster"]
    security_group_ids      = [aws_security_group.cluster.id]
    endpoint_private_access = var.cluster_endpoint_access.private
    endpoint_public_access  = var.cluster_endpoint_access.public
    public_access_cidrs     = [local.internet_cidr_block]
  }

  upgrade_policy {
    support_type = var.cluster_upgrade_policy_support_type
  }

  enabled_cluster_log_types = var.cluster_log_types

  tags = merge(
    local.common_tags, {
      "Name" = local.eks_cluster_name
  })

  # Ensure that IAM Role permissions are created before and deleted
  # after EKS Cluster handling. Otherwise, EKS will not be able to
  # properly delete EKS managed EC2 infrastructure such as Security Groups.
  # The log group must exist before the cluster, or EKS creates its own
  # (with infinite retention) and the one below is never used.
  depends_on = [
    aws_iam_role_policy_attachment.cluster,
    aws_cloudwatch_log_group.cluster
  ]
}

resource "aws_iam_role" "cluster" {
  name = "${local.eks_cluster_name}-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "sts:AssumeRole",
          "sts:TagSession"
        ]
        Effect = "Allow"
        Principal = {
          Service = "eks.amazonaws.com"
        }
      },
    ]
  })

  tags = merge(
    local.common_tags, {
      "Name" = "${local.eks_cluster_name}-role"
  })
}

resource "aws_iam_role_policy_attachment" "cluster" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
  role       = aws_iam_role.cluster.name
}

resource "aws_security_group" "cluster" {
  name        = "${local.eks_cluster_name}-sg"
  description = "Additional security group for the EKS control plane ENIs"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description = "API do Kubernetes a partir da VPC"
    from_port   = local.eks_api_port
    to_port     = local.eks_api_port
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr_block]
  }

  egress {
    description = "Todo o trafego de saida"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [local.internet_cidr_block]
  }

  tags = merge(
    local.common_tags, {
      "Name" = "${local.eks_cluster_name}-sg"
  })
}

resource "aws_cloudwatch_log_group" "cluster" {
  # O EKS grava sempre em /aws/eks/<nome-do-cluster>/cluster.
  name              = "/aws/eks/${local.eks_cluster_name}/cluster"
  retention_in_days = var.cluster_log_retention_in_days

  tags = merge(
    local.common_tags, {
      "Name" = "${local.eks_cluster_name}-logs"
  })
}
