# 10. Organização dos arquivos (e módulos)

Com a VPC, o projeto deixou de ter um `main.tofu` único. Agora cada assunto fica num arquivo.

## A estrutura atual

> **Atualização (2026-12-02):** depois de passar um tempo em `envs/dev` e `envs/prod` (doc 24), o root module **voltou para a raiz**. O ambiente agora é um arquivo de valores (`dev.tfvars`, `prod.tfvars`), ver [29-ambientes-com-tfvars.md](29-ambientes-com-tfvars.md).

```
devops/
├── .env                    # credenciais (fora do git)
├── providers.tofu          # bloco terraform (versões + backend S3 com key por ambiente) e provider "aws"
├── data.tofu               # data sources: seu IP, AMI Ubuntu
├── vpc.tofu                # CHAMA modules/vpc (source = "./modules/vpc")
├── ec2.tofu                # CHAMA modules/ec2 (bastion; rancher comentado)
├── rds.tofu                # CHAMA modules/rds (module "database")
├── elasticache.tofu        # CHAMA modules/elasticache (module "elasticache")
├── msk.tofu                # CHAMA modules/msk (module "msk")
├── eks.tofu                # recursos diretos: IAM role, SG, log group e cluster EKS (doc 30)
├── eks_addons.tofu         # recursos diretos: add-ons do EKS com for_each (doc 33) + CSI driver/IRSA (doc 34)
├── eks_storage_class.tofu  # recursos Kubernetes: StorageClass gp3 (doc 34)
├── acm.tofu                # certificado ACM validado por DNS no Cloudflare (doc 39)
├── eks_alb_controller.tofu # policy + role IRSA + helm_release do AWS Load Balancer Controller (doc 37)
├── policy/iam_policy.json  # JSON da policy, lido com file() (doc 37)
├── eks_nodegroup.tofu      # recursos diretos: role dos nodes, policies e node group (doc 32)
├── local.tofu              # context_name, my_public_ip, common_tags, configs de SG, nome do cluster
├── variables.tofu          # DECLARAÇÕES + defaults (os de development)
├── outputs.tofu            # repassa outputs dos módulos + EKS
├── example.tfvars          # modelo versionado dos valores
├── dev.tfvars, prod.tfvars # VALORES de cada ambiente (fora do git)
└── modules/
    ├── vpc/                # MÓDULO: VPC, 12 subnets em grupos, IGW, NAT, route tables (docs 21-22)
    ├── ec2/                # MÓDULO: chave + key pair + .pem, SG (dynamic), EC2, Elastic IP (doc 23)
    ├── rds/                # MÓDULO: subnet group, parameter group, SG, RDS PostgreSQL (doc 26)
    ├── elasticache/        # MÓDULO: SG + ElastiCache Serverless Valkey (doc 27)
    └── msk/                # MÓDULO: SG + MSK Serverless Kafka (doc 28)
```

| Arquivo | O que vai nele |
|---------|----------------|
| `providers.tofu` | `terraform { required_providers, backend }` e `provider "aws"`: a "configuração da ferramenta" |
| `vpc.tofu` | A **chamada** do módulo de rede, com os inputs (ver [21-modules.md](21-modules.md)) |
| `modules/vpc/` | O **módulo** com toda a rede. Antes era o `networking.tofu` |
| `data.tofu` | **Leituras** de coisas que já existem (data sources), ver [18-data-sources-e-functions.md](18-data-sources-e-functions.md) |
| `ec2.tofu` | As **chamadas** do módulo de servidor (bastion, rancher), ver [23-modulo-ec2.md](23-modulo-ec2.md) |
| `modules/ec2/` | O **módulo** de servidor (antes: `ec2.tofu` + `security_group.tofu` na raiz) |
| `local.tofu` | Valores calculados (`locals`), ver [06-variaveis.md](06-variaveis.md#locals-valores-derivados) |
| `variables.tofu` | Entradas (ver [06-variaveis.md](06-variaveis.md)) |
| `outputs.tofu` | Saídas (ver [07-outputs.md](07-outputs.md)) |
| `eks.tofu` | O cluster EKS e suas peças, **sem módulo** (ver [30-eks.md](30-eks.md)) |
| `eks_addons.tofu` | Os add-ons gerenciados do EKS (ver [33-eks-addons.md](33-eks-addons.md)) e o EBS CSI driver com OIDC + role (ver [34](34-eks-ebs-csi-driver.md)) |
| `k8s/helm/postgres/` | **Não é OpenTofu:** um Helm chart (ver [35-helm-chart-values-release.md](35-helm-chart-values-release.md)). `templates/` (plural) é obrigatório |
| `acm.tofu` | Recursos de **dois providers** (aws + cloudflare) que formam uma coisa só: o certificado e a prova de posse do domínio (ver [39](39-acm-https-cloudflare.md)) |
| `eks_alb_controller.tofu` | Um chart Helm instalado **pelo OpenTofu** (provider `helm`) + a IAM dele (ver [37](37-aws-load-balancer-controller-helm.md)) |
| `policy/` | Arquivos JSON de policy lidos com `file("${path.module}/policy/...")` |
| `eks_storage_class.tofu` | Objetos **do Kubernetes** (provider `kubernetes`): StorageClass gp3 (ver [34](34-eks-ebs-csi-driver.md)) |
| `eks_nodegroup.tofu` | Os nodes do EKS: role, policies e managed node group (ver [32-eks-node-group.md](32-eks-node-group.md)) |
| `*.tfvars` | Os **valores** de cada ambiente (ver [29-ambientes-com-tfvars.md](29-ambientes-com-tfvars.md)) |

## Como o OpenTofu enxerga isso

O OpenTofu lê **todos** os `.tofu` e `.tf` da pasta e junta tudo, como se fosse um arquivo só:

- A ordem dos arquivos não importa. A ordem de criação vem das referências (ver doc 05).
- `networking.tofu` usa `var.vpc_cidr_block` declarado em `variables.tofu` sem nenhum import.
- O nome do arquivo não tem significado para a ferramenta. `networking.tofu` poderia se chamar `xyz.tofu`; o nome é para **humanos**.
- Mover um recurso de um arquivo para outro **não muda nada** no plan, porque o endereço (`aws_vpc.algadelivery`) continua o mesmo.

## Arquivo ≠ módulo

> **Atualização:** o projeto agora tem um **módulo de verdade**, `modules/vpc`. Ver [21-modules.md](21-modules.md). A comparação abaixo continua valendo.

No dia a dia é comum dizer "separei em módulos", mas no OpenTofu **módulo** é outra coisa:

| | Arquivos separados (o que temos) | Módulo |
|---|---|---|
| O que é | Vários `.tofu` na **mesma pasta** | Uma **pasta** com seus `.tofu`, chamada por um bloco `module` |
| Escopo | Tudo compartilhado: qualquer arquivo vê qualquer `var`/recurso | Isolado: só entra o que for passado como variável e só sai o que for output |
| Reuso | Não | Sim: o mesmo módulo cria a VPC de dev, homolog e prod |
| Endereço | `aws_vpc.algadelivery` | `module.rede.aws_vpc.this` |

Tecnicamente, a pasta raiz já é um módulo, o **root module**. Ele só não é *chamado* por ninguém.

Prévia de como ficaria com um módulo de verdade (assunto futuro):

```
devops/
├── providers.tofu
├── main.tofu              # module "rede" { source = "./modules/vpc" ... }
└── modules/
    └── vpc/
        ├── main.tofu      # resource "aws_vpc" "this"
        ├── variables.tofu
        └── outputs.tofu
```

```hcl
module "rede" {
  source     = "./modules/vpc"
  cidr_block = var.vpc_cidr_block
  name       = var.vpc_name
}
```

## Um state por camada

A key do backend agora identifica a **camada**, não um recurso específico:

```hcl
key = "${var.environment}/networking/remote.tfstate"
```

```
development/networking/remote.tfstate
└─ ambiente ┘└─ camada ─┘
```

Por que separar camadas (rede, banco, aplicação…) em states diferentes:

- **Raio de impacto menor:** um `apply` errado na aplicação não toca na rede.
- **Plan mais rápido:** cada state tem menos recursos para checar.
- **Permissões:** quem mexe na aplicação não precisa de permissão sobre a VPC.
- A rede muda pouco; a aplicação muda o tempo todo.

Para uma camada ler valores de outra (ex.: a aplicação precisa do `vpc_id`), usa-se `terraform_remote_state` ou `data "aws_vpc"`, assunto para depois.

### O que aconteceu com o state do S3

A key antiga era `development/s3/algadelivery-teste-devops/remote.tfstate`. Ao trocar a key, o OpenTofu passa a apontar para **outro arquivo**: o state antigo não é movido nem apagado. Neste estudo, o bucket do S3 foi destruído e o arquivo de state antigo removido, então hoje o bucket de state só tem:

```
development/networking/remote.tfstate
```

> Trocar a key é trocar de state. Se o state antigo ainda tivesse recursos, eles ficariam "órfãos": existiriam na AWS, mas nenhum código os gerenciaria. Antes de trocar, faça `destroy` ou migre-os (`tofu init -migrate-state`, `tofu state mv`).

## Pegadinhas

- Dois arquivos declarando o mesmo bloco (`variable "aws_region"` em `variables.tofu` e em `providers.tofu`) dão erro `Duplicate variable declaration`.
- Só um bloco `backend` por projeto e só um `provider "aws"` sem `alias`.
- Arquivos em **subpastas não são lidos** automaticamente; só por meio de `module`.
- `.tofu` e `.tf` com o mesmo nome (`networking.tofu` e `networking.tf`): o OpenTofu usa o `.tofu` e ignora o `.tf`. Útil para manter compatibilidade com o Terraform.
- Rode `tofu fmt` na pasta toda: ele formata todos os arquivos de uma vez.
