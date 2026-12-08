output "certificate_arn" {
  description = "ARN of the VALIDATED certificate (use it in alb.ingress.kubernetes.io/certificate-arn)"
  value       = aws_acm_certificate_validation.main.certificate_arn
}

output "domain_name" {
  description = "Domain name covered by the certificate"
  value       = aws_acm_certificate.main.domain_name
}

output "validation_record_names" {
  description = "Names of the Cloudflare DNS records used for validation"
  value       = [for record in cloudflare_dns_record.validation : record.name]
}
