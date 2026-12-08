terraform {
  required_providers {
    aws = {
      source = "hashicorp/aws"
    }
    # O provider da Cloudflare não é hashicorp/: sem esta linha, o init
    # procuraria um "hashicorp/cloudflare" que não existe.
    cloudflare = {
      source = "cloudflare/cloudflare"
    }
  }
}
