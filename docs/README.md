# Estudos de OpenTofu (IaC) na AWS

Documentação didática do projeto: como instalar, configurar e rodar o OpenTofu, e o que cada parte do código faz.

## 🗺️ [Arquitetura atual (diagrama)](ARQUITETURA.md)

Como tudo se conecta hoje: VPC, subnets, gateways e o que ainda falta. Atualizado a cada mudança.

## Ordem de leitura

| # | Doc | Assunto |
|---|-----|---------|
| 1 | [01-instalacao.md](01-instalacao.md) | Instalar OpenTofu e AWS CLI (Linux/WSL2 e macOS) |
| 2 | [02-credenciais-aws.md](02-credenciais-aws.md) | Credenciais AWS: `.env` x `aws configure` |
| 3 | [03-providers-e-init.md](03-providers-e-init.md) | Bloco `terraform`, providers e `tofu init` |
| 4 | [04-fluxo-de-trabalho.md](04-fluxo-de-trabalho.md) | Fluxo init → plan → apply → show → destroy |
| 5 | [05-bucket-s3-versionado.md](05-bucket-s3-versionado.md) | Bucket S3 + versionamento e referências entre recursos |
| 6 | [06-variaveis.md](06-variaveis.md) | Variáveis: declarar, usar, `.tfvars`, precedência e validação |
| 7 | [07-outputs.md](07-outputs.md) | Outputs: expor ARN, URL etc. e `tofu output` |
| 8 | [08-state.md](08-state.md) | State: anatomia, serial/lineage, histórico, drift, `tofu state`, criptografia |
| 9 | [09-backend-remoto-s3.md](09-backend-remoto-s3.md) | Backend remoto S3: um state por ambiente, migração, lock |
| 10 | [10-organizacao-dos-arquivos.md](10-organizacao-dos-arquivos.md) | Código separado por arquivos, arquivo x módulo, state por camada |
| 11 | [11-vpc.md](11-vpc.md) | VPC: CIDR, recursos automáticos, custos, próximos passos |
| 12 | [12-subnets.md](12-subnets.md) | Subnets: para que servem, pública x privada, AZs, CIDR |
| 13 | [13-loops-for-each-e-for.md](13-loops-for-each-e-for.md) | Loops: `for_each`, `count`, expressões `for`, `moved` |
| 14 | [14-internet-gateway.md](14-internet-gateway.md) | Internet Gateway: para que serve, IGW x NAT, ingredientes de subnet pública |
| 15 | [15-subnets-privadas-e-nat-gateway.md](15-subnets-privadas-e-nat-gateway.md) | Subnets privadas (management/cluster) e NAT Gateway zonal x regional |
| 16 | [16-route-tables.md](16-route-tables.md) | Route tables: como o tráfego é roteado, pública x privada, targets, associations |
| 17 | [17-security-groups.md](17-security-groups.md) | Security Groups: firewall stateful, SG x NACL, padrão bastion, menor privilégio |
| 18 | [18-data-sources-e-functions.md](18-data-sources-e-functions.md) | Data sources (ler o que existe) e functions (`trimspace`, `merge`…), com o porquê das mudanças |
| 19 | [19-ec2-bastion-e-vm-privada.md](19-ec2-bastion-e-vm-privada.md) | EC2: AMI via data source, chave SSH (tls/local), bastion e VM privada, como acessar |
| 20 | [20-dynamic-blocks.md](20-dynamic-blocks.md) | Dynamic blocks: regras de SG geradas por lista, padrões no local, revisão das regras |
| 21 | [21-modules.md](21-modules.md) | Modules: inputs, outputs, escopo isolado, refatorar sem destruir (`moved`) |
| 22 | [22-modulo-vpc-grupos-de-subnets.md](22-modulo-vpc-grupos-de-subnets.md) | Módulo VPC com grupos de subnets: `map(map(object))`, achatamento com `merge(...)`, outputs agrupados, `moved` por chave |
| 23 | [23-modulo-ec2.md](23-modulo-ec2.md) | Módulo EC2: um módulo chamado 2× (bastion/rancher), SG como `object`, `count` no EIP, nomes únicos, migração |
| 24 | [24-multiplos-ambientes.md](24-multiplos-ambientes.md) | Múltiplos ambientes com pastas `envs/dev` e `envs/prod` (histórico: substituído pelo 29) |
| 25 | [25-lifecycle.md](25-lifecycle.md) | `lifecycle`: `ignore_changes`, `prevent_destroy`, `create_before_destroy`, `replace_triggered_by` |
| 26 | [26-modulo-rds.md](26-modulo-rds.md) | Módulo RDS: PostgreSQL gerenciado passo a passo (subnet group, parameter group, SG, instância, senha, túnel) |
| 27 | [27-modulo-elasticache.md](27-modulo-elasticache.md) | Módulo ElastiCache: Valkey Serverless (cache em memória, limites de GB/ECPU, SG, default com `!= null`, TLS, custos) |
| 28 | [28-modulo-msk.md](28-modulo-msk.md) | Módulo MSK: Kafka Serverless (mensageria/eventos, tópicos e partições, autenticação IAM, data source dependente de recurso, DNS na VPC, custos 💲💲) |
| 29 | [29-ambientes-com-tfvars.md](29-ambientes-com-tfvars.md) | Ambientes com `.tfvars`: um root module na raiz, `-var-file`, backend com variável, `example.tfvars`, riscos |
| 30 | [30-eks.md](30-eks.md) | EKS: Kubernetes gerenciado (control plane x nodes, IAM role, SG, logs, modos de autenticação, testar com `kubectl`, custos 💲) |
| 31 | [31-comandos.md](31-comandos.md) | Cheat sheet de comandos |
| 32 | [32-eks-node-group.md](32-eks-node-group.md) | EKS node group: role dos nodes, SPOT, Bottlerocket, labels x tags, testar com `k8s/whoami.yaml`, custos |
| 33 | [33-eks-addons.md](33-eks-addons.md) | EKS add-ons: `vpc-cni`, `kube-proxy`, `coredns`, self-managed x gerenciado, versões, ordem de criação, o apply parcial do dev e como recuperar |
| 34 | [34-eks-ebs-csi-driver.md](34-eks-ebs-csi-driver.md) | EBS CSI driver: PVC/PV/StorageClass, IRSA com OIDC (role por service account), policy V2, provider kubernetes, StorageClass gp3 default, testar com `k8s/pvc-demo.yaml`, EBS órfãos |
| 35 | [35-helm-chart-values-release.md](35-helm-chart-values-release.md) | Helm: chart x values x release, anatomia (`Chart.yaml`, `templates/`), templates Go, precedência de values, install/upgrade/history/rollback, onde a release fica, `helm template` como "plan", chart do Postgres (StatefulSet + Secret + Service headless) |
| 36 | [36-eks-addon-metrics-server.md](36-eks-addon-metrics-server.md) | Desafio Metrics Server: add-on community, por que não precisa de IRSA, uma linha no map, plan só com o add-on, 4 provas reais, HPA (50% do request), diagnóstico, versão fixa x sem versão, o bloqueio do Free Plan |
| 37 | [37-aws-load-balancer-controller-helm.md](37-aws-load-balancer-controller-helm.md) | AWS Load Balancer Controller: ClusterIP x NodePort x LoadBalancer x Ingress, ALB/NLB, por que Helm e não add-on, provider `helm` (`helm_release`, `yamlencode`), policy oficial do JSON, IRSA reaproveitando o OIDC, Ingress de exemplo, tags de subnet, ALB órfão no destroy |
| 38 | [38-ingress-host-path-cloudflare.md](38-ingress-host-path-cloudflare.md) | Ingress por host e por caminho no ALB (`k8s/apps.yaml`, `ingress-host.yaml`, `ingress-path.yaml`): anotações, IngressGroup, CNAME no Cloudflare, proxy laranja x DNS only, modos SSL, Universal SSL x subdomínio de 2º nível |
| 39 | [39-acm-https-cloudflare.md](39-acm-https-cloudflare.md) | Certificado ACM `*.dev` validado por DNS no Cloudflare (provider `cloudflare` v5, `for_each` em `domain_validation_options`, `aws_acm_certificate_validation`), listener HTTPS no ALB (`certificate-arn`, `ssl-redirect`), proxy x DNS only, token no `.env` |
| 40 | [40-modulos-eks-acm.md](40-modulos-eks-acm.md) | Desafio: EKS e ACM viram `modules/eks` e `modules/acm` (variáveis, outputs, `versions.tofu` com `cloudflare/cloudflare`, `path.module`), raiz só compõe; prova por comparação de plans; caminho B com `tofu state mv` e extra com `moved` (documentados) |
| 41 | [41-helm-chart-delivery-tracking.md](41-helm-chart-delivery-tracking.md) | Desafio: os 6 manifestos do delivery-tracking viram chart (porta num lugar só, `required`, `range`/`quote`, sem `replicas` com HPA, `checksum/config`), Postgres da 6.09 com override de imagem, prova no EKS, upgrade/rollback e limpeza de PVC |
| 42 | [42-deploy-helm-opentofu.md](42-deploy-helm-opentofu.md) | Deploy do delivery-tracking pelo OpenTofu: `helm_release` com chart local, senha do RDS via Secrets Manager + `jsondecode` + `set_sensitive`, namespace como recurso, o bug do `database.url` (chart 1.1.0) e pontos de atenção |
| 📘 | [types_expression.md](types_expression.md) | Material de apoio (aula 04.04): tipos de coleção e for expressions, com exercícios |
| — | [CHANGELOG.md](CHANGELOG.md) | Diário de estudo: o que mudou e quando |

> Os docs 05 e 07 usam exemplos do bucket S3, que saiu do código. Ficam como referência dos conceitos.

## Estado atual do projeto

```
devops/
├── .env                   # credenciais AWS (fora do git)
├── .gitignore             # .env, .terraform/, *.tfstate, *.pem, *.tfvars (menos example.tfvars)...
├── providers.tofu         # versões, backend S3 (key por var.environment) e provider aws
├── data.tofu · local.tofu · variables.tofu · outputs.tofu
├── vpc.tofu · ec2.tofu · rds.tofu · elasticache.tofu · msk.tofu   # chamadas dos módulos
├── eks.tofu               # CHAMA modules/eks (cluster, node group, add-ons, CSI/IRSA, StorageClass, LBC)
├── deploy.tofu            # helm_release do delivery-tracking (chart local) + namespace + senha do RDS (doc 42)
├── acm.tofu               # CHAMA modules/acm (certificado ACM + CNAME de validação no Cloudflare)
├── k8s/                   # manifestos Kubernetes (whoami.yaml, pvc-demo.yaml, apps.yaml, ingress-host.yaml, ingress-path.yaml, ingress-https.yaml) + TUTORIAL.md do Kind
│   ├── helm/postgres/     # Helm chart: Chart.yaml, values.yaml, templates/ (Secret, Service headless, StatefulSet) + values-eks.yaml (override)
│   └── helm/delivery-tracking/ # Helm chart do microsserviço (doc 41) + values-dev.yaml
├── example.tfvars         # modelo versionado dos valores
├── dev.tfvars · prod.tfvars   # valores de cada ambiente (fora do git)
├── modules/
│   ├── vpc/               # MÓDULO: VPC, 12 subnets em grupos, IGW, NAT regional, route tables
│   ├── ec2/               # MÓDULO: chave + key pair + .pem, SG (dynamic), EC2, Elastic IP (count)
│   ├── rds/               # MÓDULO: subnet group, parameter group, SG, RDS PostgreSQL
│   ├── elasticache/       # MÓDULO: SG + ElastiCache Serverless (Valkey)
│   └── msk/               # MÓDULO: SG + MSK Serverless (Kafka, auth IAM)
└── docs/                  # esta documentação (+ fluxo-opentofu.png)
```

- **OpenTofu:** 1.13.1
- **Providers:** `hashicorp/aws` 6.75.0 (`~> 6.0`), `hashicorp/kubernetes` 3.6.0 (`~> 3.5`), `hashicorp/helm` 3.3.0 (fixo), `cloudflare/cloudflare` 5.29.0 (fixo), `hashicorp/http` (`~> 3.0`), `hashicorp/tls` (`~> 4.0`), `hashicorp/local` (`~> 2.0`), `hashicorp/random` (`~> 3.7`). Um `.terraform.lock.hcl` na raiz
- **Região:** `us-east-1`
- **Ambiente = arquivo de valores:** o mesmo código serve dev e prod; o `-var-file` escolhe os valores **e** o state ([doc 29](29-ambientes-com-tfvars.md)).

| Ambiente | Valores | State | VPC | Status |
|----------|---------|-------|-----|--------|
| development | `dev.tfvars` | `algadelivery/development/remote.tfstate` | `172.25.0.0/16` | 💤 destruído em 2026-12-02 (state vazio, custo zero), depois do teste do EKS |
| production | `prod.tfvars` | `algadelivery/production/remote.tfstate` | `172.26.0.0/16` | ⏸️ nunca aplicado (`tofu init -reconfigure -var-file=prod.tfvars`) |

- **Em cada ambiente:** `module.vpc` (VPC, 3 públicas + 9 privadas em grupos management/cluster/database, IGW, NAT regional 💲, route tables) e `module.bastion` (EC2 Ubuntu `t3.micro`, Elastic IP, SG via `dynamic`, key pair + `.pem`). `module.database` (RDS PostgreSQL 18 `db.t4g.micro` nas subnets database, senha no Secrets Manager; backup 10 dias + janela de manutenção). `module.elasticache` (Valkey Serverless 8 nas subnets management, SG 6379; ⚠️ `prevent_destroy = true` e mínimos cobrados ~US$ 67/mês). `module.msk` (Kafka Serverless nas subnets management, auth IAM na 9098; 💲💲 ~US$ 547/mês e `prevent_destroy = true`). **EKS** (`eks.tofu`: control plane Kubernetes 1.37 nas subnets cluster; 💲 US$ 0,10/h) + **node group** (`eks_nodegroup.tofu`: 1–2 `c7i-flex.large` ON_DEMAND Bottlerocket nas subnets cluster) + **add-ons** (`eks_addons.tofu`: `vpc-cni`, `kube-proxy`, `coredns`, `metrics-server`, `aws-ebs-csi-driver` com IRSA) + **StorageClass gp3** (`eks_storage_class.tofu`, provider kubernetes). VPC com DNS hostnames ligado. `module.rancher` está comentado.
- Pendências e riscos: [ARQUITETURA.md](ARQUITETURA.md#pendências).

## Rodando rápido

![Fluxo de trabalho OpenTofu](fluxo-opentofu.png)

```bash
source .env                                    # credenciais AWS (na RAIZ do projeto)
tofu init -reconfigure -var-file=dev.tfvars    # providers + backend S3 do ambiente (prod: prod.tfvars)
tofu plan    -var-file=dev.tfvars              # mostra o que vai mudar
tofu apply   -var-file=dev.tfvars              # aplica (pede confirmação "yes")
tofu show                                      # mostra o que está no state
tofu output                                    # mostra os outputs (ARN, endpoint…)
tofu destroy -var-file=dev.tfvars              # remove tudo que o projeto criou
```

> Primeira vez num clone novo: `cp example.tfvars dev.tfvars` (os `.tfvars` de ambiente ficam fora do Git).
