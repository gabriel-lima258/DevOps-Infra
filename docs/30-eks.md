# 30. EKS: o cluster Kubernetes (control plane)

Visão geral: [ARQUITETURA.md](ARQUITETURA.md) · Subnets cluster: [15-subnets-privadas-e-nat-gateway.md](15-subnets-privadas-e-nat-gateway.md) · Ambientes: [29-ambientes-com-tfvars.md](29-ambientes-com-tfvars.md) · Comandos: [31-comandos.md](31-comandos.md#eks-doc-30)

> 💲 O cluster custa **US$ 0,10/h (~US$ 73/mês)** só por existir, mesmo sem nenhuma aplicação. Suba, teste e destrua no mesmo dia (ver [custos](#custos)).

## Para que serve

Até aqui o projeto tem rede, banco (RDS), cache (Valkey) e mensageria (MSK). Falta **onde rodar as aplicações** (o serviço de pedidos, de entregas...).

Poderia ser uma EC2 por aplicação, como o bastion. Mas com 10 serviços, cada um com 3 cópias, alguém precisa decidir em qual máquina cada cópia roda, reiniciar o que cai, distribuir as cópias entre as AZs e trocar as versões sem derrubar nada. Esse "alguém" é o **Kubernetes**.

Analogia: o Kubernetes é o **gerente da cozinha**. Você entrega a receita ("quero 3 cópias do serviço de pedidos, cada uma com 512 MB") e ele decide qual fogão usa, repõe quem sai e redistribui quando um fogão quebra.

**EKS** (Amazon Elastic Kubernetes Service) é o Kubernetes gerenciado da AWS: a AWS roda o "cérebro" do cluster para você.

## Control plane x nodes

Um cluster Kubernetes tem duas partes:

| Parte | O que é | Quem cuida no EKS | Neste projeto |
|-------|---------|-------------------|---------------|
| **Control plane** | O "cérebro": a API (`kubectl` fala com ela), o banco de estado (etcd), o agendador | **AWS** (em contas da própria AWS, com alta disponibilidade em 3 AZs) | ✅ `aws_eks_cluster.cluster` |
| **Nodes** (data plane) | As máquinas onde os containers (pods) rodam | **Você**: managed node group, Fargate ou Auto Mode | ❌ ainda não (ver [ponto 1](#1-sem-nodes-o-cluster-não-roda-nada)) |

```
          você (kubectl)
               │ HTTPS 443
               ▼
┌──────────── Control plane (conta da AWS) ────────────┐
│  API server · etcd · scheduler · controllers         │
└──────────────────────┬───────────────────────────────┘
                       │ ENIs nas subnets "cluster" da SUA VPC
                       ▼
     pvt-cluster-a   pvt-cluster-b   pvt-cluster-c     ← onde os nodes vão morar (futuro)
```

O control plane mora numa conta da AWS, mas coloca **placas de rede (ENIs)** nas subnets que você indica. É por elas que ele conversa com os nodes dentro da sua VPC.

## O que foi criado

Diferente de RDS, Valkey e MSK, o EKS **não é um módulo**: está direto na raiz, em `eks.tofu`.

```
eks.tofu
├── aws_iam_role.cluster                    ← a "identidade" que o EKS assume
├── aws_iam_role_policy_attachment.cluster  ← AmazonEKSClusterPolicy na role
├── aws_security_group.cluster              ← firewall extra das ENIs do control plane
├── aws_cloudwatch_log_group.cluster        ← onde os logs do control plane caem (7 dias)
└── aws_eks_cluster.cluster                 ← o cluster

variables.tofu  ← + 8 variáveis cluster_* (nome, versão, auth, endpoint, upgrade, logs)
local.tofu      ← + eks_api_port = 443, eks_cluster_name = "<env>-algadelivery-cluster"
outputs.tofu    ← + eks_cluster_name, _arn, _endpoint, _version, security_group_eks_id
dev/prod.tfvars ← + cluster_endpoint_access, cluster_log_types, cluster_log_retention_in_days
```

São **5 recursos**. A ordem de criação vem das referências e do `depends_on`:

```
aws_iam_role ──► aws_iam_role_policy_attachment ─┐
                                                 ├──(depends_on)──► aws_eks_cluster
aws_cloudwatch_log_group ────────────────────────┘                        ▲
module.vpc (subnets cluster) ──► aws_security_group ───(id)───────────────┘
```

## Passo 1: a IAM role do cluster

```hcl
resource "aws_iam_role" "cluster" {
  name = "${local.eks_cluster_name}-role"          # development-algadelivery-cluster-role
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = ["sts:AssumeRole", "sts:TagSession"]
      Effect    = "Allow"
      Principal = { Service = "eks.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "cluster" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
  role       = aws_iam_role.cluster.name
}
```

| Peça | O que faz | Por quê |
|------|-----------|---------|
| `assume_role_policy` | **Quem** pode "vestir" a role: só o serviço `eks.amazonaws.com` | O control plane precisa agir na sua conta (criar ENIs, SGs, ler subnets) |
| `sts:TagSession` | Permite ao EKS passar tags na sessão | Exigido pela documentação atual do EKS |
| `AmazonEKSClusterPolicy` | **O que** a role pode fazer | Policy gerenciada pela AWS com o mínimo para o control plane |
| `jsonencode(...)` | Escreve o JSON da policy em HCL | Evita string JSON solta; o doc 28 mostra a alternativa `data "aws_iam_policy_document"` |

## Passo 2: o security group

```hcl
resource "aws_security_group" "cluster" {
  name        = "${local.eks_cluster_name}-sg"
  description = "Additional security group for the EKS control plane ENIs"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description = "API do Kubernetes a partir da VPC"
    from_port   = local.eks_api_port      # 443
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
}
```

| Regra | Valor | Por quê |
|-------|-------|---------|
| Entrada | TCP **443** de `var.vpc_cidr_block` | Quem está **dentro** da VPC (bastion, futuros nodes) fala com a API pelo endpoint privado |
| Saída | tudo | O control plane precisa falar com os nodes (kubelet na 10250, webhooks) |

O EKS **também cria sozinho** um SG chamado *cluster security group* (`eks-cluster-sg-<nome>-...`), que ele gerencia e apaga no destroy. O nosso é um SG **adicional**: é onde você coloca as suas regras.

> Este SG **não** controla o acesso pela internet. O endpoint **público** é filtrado por `public_access_cidrs` (passo 3).

## Passo 3: o cluster

```hcl
resource "aws_eks_cluster" "cluster" {
  name     = local.eks_cluster_name                   # development-algadelivery-cluster
  version  = var.cluster_version                      # "1.37"
  role_arn = aws_iam_role.cluster.arn

  access_config {
    authentication_mode                         = var.cluster_authentication_mode   # API_AND_CONFIG_MAP
    bootstrap_cluster_creator_admin_permissions = var.cluster_bootstrap_cluster_creator_admin_permissions  # true
  }

  vpc_config {
    subnet_ids              = module.vpc.subnet_pvt_ids["cluster"]
    security_group_ids      = [aws_security_group.cluster.id]
    endpoint_private_access = var.cluster_endpoint_access.private   # true
    endpoint_public_access  = var.cluster_endpoint_access.public    # true
    public_access_cidrs     = [local.internet_cidr_block]           # 0.0.0.0/0
  }

  upgrade_policy {
    support_type = var.cluster_upgrade_policy_support_type          # STANDARD
  }

  enabled_cluster_log_types = var.cluster_log_types                 # api, audit, authenticator

  depends_on = [
    aws_iam_role_policy_attachment.cluster,
    aws_cloudwatch_log_group.cluster
  ]
}
```

| Bloco/argumento | O que faz | Detalhe |
|-----------------|-----------|---------|
| `name` | Nome do cluster | Vem de `local.eks_cluster_name`, usado também no log group (ver [passo 4](#passo-4-os-logs-e-o-bug-do-nome)) |
| `version` | Versão do Kubernetes | `1.37` é a padrão do EKS hoje (consultado com `aws eks describe-cluster-versions`). Subir de versão é **in-place**, uma por vez (1.37 → 1.38) |
| `access_config.authentication_mode` | Como o cluster decide **quem é quem** | Ver tabela abaixo |
| `bootstrap_cluster_creator_admin_permissions` | Quem criou o cluster vira admin | O usuário IAM do `.env` (quem rodou o `apply`) ganha um *access entry* com `AmazonEKSClusterAdminPolicy`. Só vale **na criação**: mudar depois **recria** o cluster |
| `vpc_config.subnet_ids` | Onde ficam as ENIs do control plane | As 3 subnets `cluster` (mínimo de 2 AZs). Foi para isso que o grupo `cluster` existe desde o doc 15 |
| `endpoint_private_access` | API acessível **de dentro** da VPC | Os nodes falam com a API sem sair para a internet |
| `endpoint_public_access` + `public_access_cidrs` | API acessível **da internet** | Necessário para o `kubectl` da sua máquina. `0.0.0.0/0` ver [ponto 3](#3-api-pública-para-0000) |
| `upgrade_policy.support_type` | O que acontece quando a versão sai do suporte padrão | `STANDARD`: a AWS **atualiza** o cluster sozinha. `EXTENDED`: mantém a versão velha cobrando **6×** mais (US$ 0,60/h) |
| `enabled_cluster_log_types` | Quais logs do control plane vão para o CloudWatch | `api`, `audit`, `authenticator` (também existem `controllerManager` e `scheduler`) |
| `depends_on` | Ordem que as referências não mostram | A policy precisa estar anexada **antes** de criar e só pode sair **depois** de apagar o cluster (senão o EKS não limpa as próprias ENIs/SGs). O log group precisa existir antes (passo 4) |

### Os 3 modos de autenticação

O Kubernetes não conhece usuários IAM. O EKS precisa **traduzir** "usuário IAM X" em "usuário Kubernetes Y com permissão Z":

| Modo | Onde fica o mapeamento | Quando usar |
|------|------------------------|-------------|
| `CONFIG_MAP` | No ConfigMap `aws-auth` dentro do cluster (YAML editado com `kubectl`) | Legado. Um erro no YAML tranca todo mundo para fora |
| `API` | Em **access entries**, recursos da API do EKS (dá para criar com `aws_eks_access_entry` no OpenTofu) | O recomendado hoje |
| **`API_AND_CONFIG_MAP`** (o do projeto) | Nos dois | Transição. Só dá para "avançar" (`CONFIG_MAP` → `API_AND_CONFIG_MAP` → `API`), nunca voltar |

## Passo 4: os logs (e o bug do nome)

```hcl
resource "aws_cloudwatch_log_group" "cluster" {
  name              = "/aws/eks/${local.eks_cluster_name}/cluster"   # /aws/eks/development-algadelivery-cluster/cluster
  retention_in_days = var.cluster_log_retention_in_days               # 7
}
```

O EKS **sempre** grava em `/aws/eks/<nome-do-cluster>/cluster`. Se o grupo já existir, ele usa; se não, **cria um** com retenção **infinita** (você paga o armazenamento para sempre e o OpenTofu não sabe que ele existe).

🔴 **Bug corrigido:** a primeira versão usava `/aws/eks/${var.cluster_name}/cluster` = `/aws/eks/algadelivery/cluster`, mas o cluster se chama `development-algadelivery-cluster`. Resultado: dois log groups, o do OpenTofu vazio e o do EKS sem retenção e **órfão** depois do destroy. A correção foi criar um `local` com o nome e usar o mesmo valor nos dois lugares:

```hcl
# local.tofu
eks_cluster_name = "${var.environment}-${var.cluster_name}-cluster"
```

> Regra geral: quando dois recursos precisam do **mesmo** texto, calcule uma vez num `local`. Duas cópias da mesma interpolação divergem.

## Passo 5: as variáveis e os outputs

| Variável | Default | No `.tfvars` |
|----------|---------|--------------|
| `cluster_name` | `algadelivery` | — |
| `cluster_version` | `1.37` | — |
| `cluster_authentication_mode` | `API_AND_CONFIG_MAP` | — |
| `cluster_bootstrap_cluster_creator_admin_permissions` | `true` | — |
| `cluster_endpoint_access` | `{ public = true, private = true }` | ✅ |
| `cluster_upgrade_policy_support_type` | `STANDARD` | — |
| `cluster_log_types` | `["api", "authenticator"]` | ✅ `["api", "audit", "authenticator"]` |
| `cluster_log_retention_in_days` | `7` | ✅ |

`cluster_endpoint_access` é um `object` (doc 06): agrupa as duas chaves que só fazem sentido juntas.

Outputs: `eks_cluster_name`, `eks_cluster_arn`, `eks_cluster_endpoint`, `eks_cluster_version`, `security_group_eks_id`.

## O plan e o apply reais (dev)

Só a rede e o cluster, com `-target` (sem bastion, RDS, Valkey e MSK):

```bash
tofu plan -var-file=dev.tfvars -target=module.vpc -target=aws_eks_cluster.cluster -out=eks.tfplan
tofu apply eks.tfplan
```

```
  # aws_cloudwatch_log_group.cluster will be created
  # aws_eks_cluster.cluster will be created
  # aws_iam_role.cluster will be created
  # aws_iam_role_policy_attachment.cluster will be created
  # aws_security_group.cluster will be created
  # module.vpc.aws_internet_gateway.main will be created
  # module.vpc.aws_nat_gateway.main will be created
  ...
Plan: 24 to add, 0 to change, 0 to destroy.
```

São 24 e não 34 porque a VPC e as 9 subnets privadas **já estavam** no state (sobras de um destroy incompleto, ver [ponto 6](#6-o-state-do-dev-não-estava-vazio)): o plan as reconheceu e criou só o que faltava.

Resultado do apply (2026-12-02):

```
aws_eks_cluster.cluster: Creation complete after 11m37s [id=development-algadelivery-cluster]
Apply complete! Resources: 24 added, 0 changed, 0 destroyed.
```

O cluster sozinho levou **11m37s**; o resto (NAT, route tables, SG, role, log group) ficou pronto no primeiro minuto.

## Como testar

O `kubectl` precisa das **mesmas credenciais** que criaram o cluster (foi esse usuário que virou admin):

```bash
source .env
aws eks update-kubeconfig --region us-east-1 --name development-algadelivery-cluster
kubectl cluster-info          # endereço da API
kubectl get svc               # o Service "kubernetes" (a própria API) no namespace default
kubectl get ns                # default, kube-node-lease, kube-public, kube-system
kubectl get nodes             # "No resources found": não há nodes (ponto 1)
kubectl auth whoami           # o seu usuário IAM, visto pelo Kubernetes
```

Na AWS:

```bash
aws eks describe-cluster --name development-algadelivery-cluster \
  --query 'cluster.{status:status,version:version,auth:accessConfig.authenticationMode}'
aws eks list-access-entries --cluster-name development-algadelivery-cluster
aws logs describe-log-groups --log-group-name-prefix /aws/eks/development-algadelivery-cluster \
  --query 'logGroups[].{name:logGroupName,retention:retentionInDays}'
```

Pods ficam `Pending` (sem nodes para rodar). Exemplo:

```bash
kubectl run teste --image=nginx
kubectl get pods                # teste   0/1   Pending
kubectl describe pod teste      # ... no nodes available to schedule pods
kubectl delete pod teste
```

## Custos

Preços on-demand em `us-east-1`:

| Item | Preço |
|------|-------|
| **Cluster EKS (suporte padrão)** | **US$ 0,10/h** (~US$ 73/mês) |
| Cluster EKS em **suporte estendido** | US$ 0,60/h (por isso o `upgrade_policy = STANDARD`) |
| Logs no CloudWatch | US$ 0,50/GB ingerido + armazenamento (7 dias de retenção) |
| NAT Gateway (necessário para os futuros nodes) | ~US$ 0,045/h + dados |
| Nodes (futuro) | preço das EC2 (ex.: 2 × `t3.medium` ≈ US$ 0,083/h) |

```
teste de 1 hora com -target (cluster + NAT): ~US$ 0,15
cluster ligado o mês todo:                    ~US$ 73 + NAT ~US$ 33
```

## Validação

| Checagem | Resultado |
|----------|-----------|
| `tofu fmt -check -recursive` | ✅ (também corrigiu `modules/ec2/main.tofu` e `modules/rds/variables.tofu`, pendentes desde o doc 25) |
| `tofu validate` | ✅ |
| `tofu plan` (dev, com `-target`) | ✅ 24 to add, sem warnings de variável não declarada |
| Versões do EKS (`DescribeClusterVersions`) | `1.37` padrão; `1.35–1.37` em suporte padrão; `1.32–1.34` em suporte estendido |
| `tofu apply` (dev, `-target`) | ✅ 24 added · cluster em 11m37s |
| `kubectl get svc` | ✅ `kubernetes   ClusterIP   10.100.0.1   443/TCP` |
| `kubectl get nodes` | `No resources found` (esperado: sem node group) |
| Log groups `/aws/eks/` | ✅ **um só**: `/aws/eks/development-algadelivery-cluster/cluster`, retenção 7 dias (o bug do nome não voltou) |
| `tofu destroy -var-file=dev.tfvars` | ✅ **36 destroyed** em ~3 min (cluster 2m49s, NAT 1m13s), incluindo as sobras do state (VPC, subnets, 2 SGs do MSK). Depois: state vazio, `aws eks list-clusters` vazio, nenhuma VPC do projeto, log group e role apagados |

## ⚠️ Pontos de atenção

### 1. Sem nodes, o cluster não roda nada

Só existe o control plane. O próximo passo é um **managed node group** nas subnets `cluster`:

```hcl
# sugestão (não existe no código)
resource "aws_iam_role" "nodes" {
  name = "${local.eks_cluster_name}-nodes-role"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Action = "sts:AssumeRole", Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" } }]
  })
}

resource "aws_iam_role_policy_attachment" "nodes" {
  for_each = toset([
    "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
  ])
  policy_arn = each.value
  role       = aws_iam_role.nodes.name
}

resource "aws_eks_node_group" "main" {
  cluster_name    = aws_eks_cluster.cluster.name
  node_group_name = "${local.eks_cluster_name}-nodes"
  node_role_arn   = aws_iam_role.nodes.arn
  subnet_ids      = module.vpc.subnet_pvt_ids["cluster"]
  instance_types  = ["t3.medium"]

  scaling_config {
    desired_size = 2
    min_size     = 1
    max_size     = 3
  }

  depends_on = [aws_iam_role_policy_attachment.nodes]
}
```

Os nodes precisam do NAT (subnets privadas) para baixar imagens de containers.

### 2. EKS fora de um módulo

RDS, Valkey e MSK viraram módulos; o EKS está solto na raiz. Funciona, mas quebra o padrão do projeto (docs 21–28) e, quando o node group entrar, a raiz vai crescer. O passo natural é um `modules/eks/` com o mesmo formato (`main.tofu`, `security_group.tofu`, `iam.tofu`, `variables.tofu`, `outputs.tofu`) e o SG via `security_group_config` + `dynamic`, como os outros. Atenção: mover para módulo muda os endereços → use blocos `moved` (doc 21) se o cluster estiver aplicado.

### 3. API pública para `0.0.0.0/0`

`public_access_cidrs = ["0.0.0.0/0"]`: qualquer um na internet alcança a API (ainda precisa de credencial IAM válida para fazer algo). Com o data source do seu IP que o projeto já tem (doc 18):

```hcl
public_access_cidrs = [local.my_public_ip]
```

Cuidado: se o seu IP mudar, o `kubectl` para de funcionar até o próximo `apply`.

### 4. Mudanças que recriam o cluster

`bootstrap_cluster_creator_admin_permissions`, `subnet_ids` (em parte) e `name` **forçam substituição**: o cluster é apagado e recriado (~15 min, tudo dentro dele se perde). Antes de mudar, leia o plan procurando `must be replaced`.

### 5. Admin = quem rodou o apply

O admin do cluster é o usuário IAM do `.env`. Outra pessoa (ou um CI) não acessa nada até ganhar um access entry:

```hcl
resource "aws_eks_access_entry" "colega" {
  cluster_name  = aws_eks_cluster.cluster.name
  principal_arn = "arn:aws:iam::<conta>:user/colega"
}

resource "aws_eks_access_policy_association" "colega" {
  cluster_name  = aws_eks_cluster.cluster.name
  principal_arn = aws_eks_access_entry.colega.principal_arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSViewPolicy"
  access_scope { type = "cluster" }
}
```

### 6. O state do dev não estava vazio

O `tofu state list` antes do apply mostrou VPC, 9 subnets privadas e **dois SGs do MSK** (`module.msk.aws_security_group.main` e um órfão `aws_security_group.algadelivery_msk`, de um endereço antigo): sobras de um `destroy` que falhou no meio (provavelmente no `prevent_destroy`). O `apply` com `-target` não toca nos SGs do MSK; o `destroy` completo no fim do teste limpa tudo.

### 7. `prevent_destroy` do MSK e do ElastiCache

Continuam `true` fixos (docs 27 e 28). Por isso o teste usou `-target`: subir a stack inteira deixaria o `destroy` bloqueado com dois recursos caros ligados.

## Pegadinhas

- **`kubectl` com outra credencial** → `error: You must be logged in to the server (Unauthorized)`. Rode `source .env` antes do `update-kubeconfig`.
- **Criação lenta:** o cluster leva ~10 min para ficar `ACTIVE`; o destroy, mais alguns minutos.
- **O nome do log group** precisa ser exatamente `/aws/eks/<cluster>/cluster` e existir **antes** do cluster (`depends_on`).
- **`-target` puxa as dependências**, mas não os vizinhos: sem `-target=module.vpc`, as route tables e o NAT não seriam criados (o cluster não depende deles, os nodes sim).
- **Versão:** uma por vez para cima, nunca para baixo. Com `STANDARD`, a AWS sobe sozinha quando o suporte padrão acaba.
