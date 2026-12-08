locals {
  eks_api_port        = 443
  internet_cidr_block = "0.0.0.0/0"
  eks_cluster_name    = "${var.environment}-${var.cluster_name}-cluster"
  oidc_issuer_url     = replace(aws_eks_cluster.main.identity[0].oidc[0].issuer, "https://", "")
}
