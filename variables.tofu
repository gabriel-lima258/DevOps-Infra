variable "aws_region" {
  description = "AWS region (also used by the S3 backend)"
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "The environment for the S3 bucket (development, homolog, production)"
  type        = string
  default     = "development"
}

variable "vpc_cidr_block" {
  description = "The CIDR block for the VPC"
  type        = string
  default     = "172.25.0.0/16"
}

variable "vpc_name" {
  description = "The name of the VPC"
  type        = string
  default     = "algadelivery-vpc"
}

variable "subnet_pub_config" {
  description = "Configuration for public subnets grouped by name (e.g. public, dmz)"
  type = map(map(object({
    cidr_block = string
    az         = string
  })))
  default = {
    public = {
      "pub_a" = { cidr_block = "172.25.1.0/24", az = "a" },
      "pub_b" = { cidr_block = "172.25.2.0/24", az = "b" },
      "pub_c" = { cidr_block = "172.25.3.0/24", az = "c" }
    }
  }
}

variable "subnet_pvt_config" {
  description = "Configuration for private subnets grouped by name (e.g. management, cluster)"
  type = map(map(object({
    cidr_block = string
    az         = string
  })))
  default = {
    management = {
      "pvt_mgmt_a" = { cidr_block = "172.25.4.0/24", az = "a" },
      "pvt_mgmt_b" = { cidr_block = "172.25.5.0/24", az = "b" },
      "pvt_mgmt_c" = { cidr_block = "172.25.6.0/24", az = "c" }
    },
    cluster = {
      "pvt_cluster_a" = { cidr_block = "172.25.7.0/24", az = "a" },
      "pvt_cluster_b" = { cidr_block = "172.25.8.0/24", az = "b" },
      "pvt_cluster_c" = { cidr_block = "172.25.9.0/24", az = "c" }
    },
    database = {
      "pvt_db_a" = { cidr_block = "172.25.10.0/24", az = "a" },
      "pvt_db_b" = { cidr_block = "172.25.11.0/24", az = "b" },
      "pvt_db_c" = { cidr_block = "172.25.12.0/24", az = "c" }
    }
  }
}

variable "ngw_regional_mode" {
  description = "The availability mode regional"
  type        = bool
  default     = true
}

variable "instance_type" {
  description = "The type of instance to use"
  type        = string
  default     = "t3.micro"
}

variable "keypair_name" {
  type    = string
  default = "algadelivery-bastion"
}

variable "ami_id" {
  description = "The ID of the AMI to use for the instance"
  type        = string
  default     = "ami-04680790a315cd58d"
}

variable "bastion_security_group_config" {
  type = object({
    name        = string
    description = string
    ingress_rules = list(object({
      description = string
      from_port   = number
      to_port     = number
      protocol    = string
      cidr_blocks = list(string)
    }))
    egress_rules = list(object({
      description = string
      from_port   = number
      to_port     = number
      protocol    = string
      cidr_blocks = list(string)
    }))
  })
  default = null
}

variable "db_subnet_group_name" {
  description = "The name of the DB subnet group"
  type        = string
  default     = "algadelivery-db-subnet-group"
}

variable "db_parameter_group_name" {
  description = "The name of the DB parameter group"
  type        = string
  default     = "algadelivery-db-parameter-group"
}

variable "db_parameter_group_options" {
  description = "The options for the DB parameter group"
  type        = map(string)
  default = {
    max_connections          = "300"
    shared_preload_libraries = "pg_stat_statements,pgaudit"
  }

}

variable "db_engine" {
  description = "The database engine to use"
  type        = string
  default     = "postgres"
}

variable "db_engine_version" {
  description = "The version of the database engine to use"
  type        = string
  default     = "18"
}

variable "db_name" {
  description = "Db Name"
  type        = string
  default     = "delivery"
}

variable "db_instance_class" {
  description = "The instance class for the DB instance"
  type        = string
  default     = "db.t4g.micro"
}

variable "db_username" {
  description = "The username for the DB instance"
  type        = string
  default     = "postgres"
}

variable "db_storage" {
  description = "The amount of storage to allocate for the DB instance"
  type        = number
  default     = 20
}

variable "db_multi_az" {
  description = "Whether to create a Multi-AZ DB instance"
  type        = bool
  default     = false
}

variable "db_skip_final_snapshot" {
  description = "Whether to skip the final snapshot when deleting the DB instance"
  type        = bool
  default     = true
}

variable "db_identifier" {
  description = "The identifier for the DB instance"
  type        = string
  default     = "algadelivery-db"
}

variable "db_port" {
  description = "Db port"
  type        = number
  default     = 5432
}

variable "db_security_group_config" {
  description = "The security group configuration for the DB instance"
  type = object({
    name        = string
    description = string
    ingress_rules = list(object({
      description = string
      from_port   = number
      to_port     = number
      protocol    = string
      cidr_blocks = list(string)
    }))
    egress_rules = list(object({
      description = string
      from_port   = number
      to_port     = number
      protocol    = string
      cidr_blocks = list(string)
    }))
  })
  default = null
}

variable "db_backup_retention_period" {
  description = "The number of days to retain backup copies"
  type        = string
  default     = "10"
}

variable "db_backup_window" {
  description = "The time window for database backups"
  type        = string
  default     = "02:00-03:00"
}

variable "db_maintenance_window" {
  description = "The maintenance window for the DB instance"
  type        = string
  default     = "Mon:03:00-Mon:04:00"
}

# ElastiCache Serverless
variable "elasticache_major_engine_version" {
  description = "The major version of the Valkey engine (e.g. 8)"
  type        = string
  default     = "8"
}

variable "elasticache_data_storage_maximum" {
  description = "Maximum data storage limit in GB"
  type        = number
  default     = 5
}

variable "elasticache_data_storage_minimum" {
  description = "Minimum data storage limit in GB"
  type        = number
  default     = 1
}

variable "elasticache_ecpu_per_second_maximum" {
  description = "Maximum number of ECPUs per second"
  type        = number
  default     = 5000
}

variable "elasticache_ecpu_per_second_minimum" {
  description = "Minimum number of ECPUs per second"
  type        = number
  default     = 1000
}

variable "elasticache_snapshot_retention_limit" {
  description = "Number of days to retain automatic snapshots (0 = disabled)"
  type        = number
  default     = 0
}

variable "elasticache_daily_snapshot_time" {
  description = "Time to take daily snapshots in UTC (e.g. 05:00). Null disables scheduled snapshots."
  type        = string
  default     = null
}

variable "elasticache_security_group_config" {
  description = "Security group configuration for ElastiCache. When null, a default is generated from vpc_cidr_block."
  type = object({
    name        = string
    description = string
    ingress_rules = list(object({
      description = string
      from_port   = number
      to_port     = number
      protocol    = string
      cidr_blocks = list(string)
    }))
    egress_rules = list(object({
      description = string
      from_port   = number
      to_port     = number
      protocol    = string
      cidr_blocks = list(string)
    }))
  })
  default = null
}

# MSK Serverless
variable "msk_security_group_config" {
  description = "Security group configuration for MSK. When null, a default is generated from vpc_cidr_block."
  type = object({
    name        = string
    description = string
    ingress_rules = list(object({
      description = string
      from_port   = number
      to_port     = number
      protocol    = string
      cidr_blocks = list(string)
    }))
    egress_rules = list(object({
      description = string
      from_port   = number
      to_port     = number
      protocol    = string
      cidr_blocks = list(string)
    }))
  })
  default = null
}

## EKS cluster
variable "cluster_name" {
  description = "The name of the EKS cluster"
  type        = string
  default     = "algadelivery"
}

variable "cluster_version" {
  description = "The version of the EKS cluster"
  type        = string
  default     = "1.37"
}

variable "cluster_authentication_mode" {
  description = "The authentication mode for the EKS cluster"
  type        = string
  default     = "API_AND_CONFIG_MAP"
}

variable "cluster_bootstrap_cluster_creator_admin_permissions" {
  description = "Whether to grant admin permissions to the bootstrap cluster creator"
  type        = bool
  default     = true
}

variable "cluster_endpoint_access" {
  description = "The endpoint access configuration for the EKS cluster"
  type = object({
    public  = bool
    private = bool
  })
  default = {
    public  = true
    private = true
  }
}

variable "cluster_upgrade_policy_support_type" {
  description = "The support type for the EKS cluster upgrade policy"
  type        = string
  default     = "STANDARD"
}

variable "cluster_log_types" {
  description = "The types of logs to enable for the EKS cluster"
  type        = list(string)
  default     = ["api", "authenticator"]
}

variable "cluster_log_retention_in_days" {
  description = "The number of days to retain the EKS cluster logs"
  type        = number
  default     = 7
}

# EKS node group

variable "cluster_bootstrap_self_managed_addons" {
  description = "Whether to bootstrap self-managed add-ons for the EKS cluster"
  type        = bool
  default     = false
}

variable "eks_node_group_name" {
  description = "The name of the EKS node group"
  type        = string
  default     = "algadelivery-ng-default"
}

variable "eks_node_group_scaling" {
  description = "The scaling configuration for the EKS node group"
  type = object({
    desired_size = number
    max_size     = number
    min_size     = number
  })
  default = {
    desired_size = 1
    max_size     = 2
    min_size     = 1
  }
}

variable "eks_node_group_max_unavailable" {
  description = "The maximum number of unavailable nodes during an update for the EKS node group"
  type        = number
  default     = 1
}

variable "eks_node_group_instance_types" {
  description = "The instance types for the EKS node group (Free Plan accounts only accept free-tier eligible types, e.g. c7i-flex.large)"
  type        = list(string)
  default     = ["c7i-flex.large"]
}

variable "eks_node_group_capacity_type" {
  description = "The capacity type for the EKS node group (SPOT or ON_DEMAND)"
  type        = string
  default     = "ON_DEMAND"
}

variable "eks_node_group_ami_type" {
  description = "The AMI type for the EKS node group (AL2_x86_64, AL2_x86_64_GPU, AL2_ARM_64, AL2_ARM_64_NVIDIA)"
  type        = string
  default     = "BOTTLEROCKET_x86_64"
}

variable "eks_node_group_disk_size" {
  description = "The disk size in GiB for the EKS node group"
  type        = number
  default     = 40
}

variable "eks_node_group_labels" {
  description = "The labels to apply to the EKS node group"
  type        = map(string)
  default = {
    "environment" = "development"
    "team"        = "delivery"
  }
}

variable "eks_node_role_policy_arns" {
  description = "The ARNs of the IAM policies to attach to the EKS node group role"
  type        = list(string)
  default = [
    "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
  ]
}

variable "eks_addons" {
  description = "A map of EKS add-ons to be created"
  type = map(object({
    version = optional(string)
  }))
  default = {
    vpc-cni = {
      version = "v1.22.4-eksbuild.10"
    }
    kube-proxy = {}
    coredns    = {}
    metrics-server = {
      version = "v0.9.1-eksbuild.2"
    }
  }
}

variable "eks_addon_csi_driver" {
  description = "Configuration for the EKS add-on for the AWS EBS CSI driver"
  type = object({
    version        = string
    name           = string
    serviceaccount = string
    namespace      = string
    iam_policy_arn = string
  })
  default = {
    version        = "v1.67.2-eksbuild.1"
    name           = "aws-ebs-csi-driver"
    serviceaccount = "ebs-csi-controller-sa"
    namespace      = "kube-system"
    iam_policy_arn = "arn:aws:iam::aws:policy/AmazonEBSCSIDriverPolicyV2"
  }
}

variable "alb_controller" {
  description = "Configuration for the AWS Load Balancer Controller"
  type = object({
    name           = string
    serviceaccount = string
    repository     = string
    chart          = string
    chart_version  = string
    namespace      = string
    policyName     = string
  })
  default = {
    name           = "aws-load-balancer-controller"
    serviceaccount = "aws-load-balancer-controller"
    repository     = "https://aws.github.io/eks-charts"
    chart          = "aws-load-balancer-controller"
    chart_version  = "3.6.2"
    namespace      = "kube-system"
    policyName     = "AWSLoadBalancerControllerIAMPolicy"
  }
}

// Cloudflare
variable "cloudflare_api_token" {
  description = "Cloudflare API token for managing DNS records"
  type        = string
  default     = ""
}

variable "cloudflare_zone_id" {
  description = "Cloudflare Zone ID for the domain"
  type        = string
  default     = ""
}

variable "cloudflare_dns_ttl" {
  description = "TTL for Cloudflare DNS records"
  type        = number
  default     = 300
}

variable "cloudflare_validation_timeout" {
  description = "Timeout for ACM certificate validation"
  type        = string
  default     = "10m"
}

variable "domain_name" {
  description = "The domain name for the ACM certificate"
  type        = string
  default     = ""
}

variable "delivery_tracking_helm_values" {
  description = "Additional Helm values for the delivery-tracking chart"
  type = object({
    namespace        = string
    image_repository = string
    image_tag        = string
    ingress_host     = string
  })
  default = {
    namespace        = "delivery-tracking"
    image_repository = "algaworks/delivery-tracking"
    image_tag        = "1.0.3"
    ingress_host     = "delivery-tracking.dev.algadelivery.com.br"
  }
}