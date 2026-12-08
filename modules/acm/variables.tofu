variable "environment" {
  description = "Environment name (used in tags and in the validation record comment)"
  type        = string
}

variable "domain_name" {
  description = "The domain name for the ACM certificate"
  type        = string
}

variable "zone_id" {
  description = "Cloudflare Zone ID where the validation records are created"
  type        = string
}

variable "dns_ttl" {
  description = "TTL for the Cloudflare validation records"
  type        = number
}

variable "validation_timeout" {
  description = "Timeout for ACM certificate validation"
  type        = string
}

variable "common_tags" {
  description = "Common tags to apply to all resources"
  type        = map(string)
}
