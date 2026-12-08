output "cluster_name" {
  description = "The name of the EKS cluster"
  value       = aws_eks_cluster.main.name
}

output "cluster_arn" {
  description = "The ARN of the EKS cluster"
  value       = aws_eks_cluster.main.arn
}

output "cluster_endpoint" {
  description = "The Kubernetes API endpoint of the EKS cluster"
  value       = aws_eks_cluster.main.endpoint
}

output "cluster_version" {
  description = "The Kubernetes version of the EKS cluster"
  value       = aws_eks_cluster.main.version
}

output "cluster_certificate_authority_data" {
  description = "Base64-encoded CA certificate of the cluster (decode it before use)"
  value       = aws_eks_cluster.main.certificate_authority[0].data
}

output "security_group_id" {
  description = "The ID of the additional EKS cluster security group"
  value       = aws_security_group.cluster.id
}

output "cluster_role_arn" {
  description = "ARN of the control plane IAM role"
  value       = aws_iam_role.cluster.arn
}

output "node_group_name" {
  description = "Name of the default managed node group"
  value       = aws_eks_node_group.default.node_group_name
}

output "node_group_role_arn" {
  description = "ARN of the node group IAM role"
  value       = aws_iam_role.node_group.arn
}

output "oidc_provider_arn" {
  description = "ARN of the IAM OIDC provider of the cluster (IRSA)"
  value       = aws_iam_openid_connect_provider.eks.arn
}

output "oidc_issuer_url" {
  description = "OIDC issuer URL without https:// (used in IRSA trust policies)"
  value       = local.oidc_issuer_url
}

output "csi_driver_role_arn" {
  description = "ARN of the IRSA role of the EBS CSI driver"
  value       = aws_iam_role.eks_addon_csi_driver.arn
}

output "alb_controller_role_arn" {
  description = "ARN of the IRSA role of the AWS Load Balancer Controller"
  value       = aws_iam_role.alb_controller.arn
}
