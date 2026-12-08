# 40. Desafio: modularizar o EKS e o ACM (`modules/eks`, `modules/acm`)

Visão geral: [ARQUITETURA.md](ARQUITETURA.md) · Módulos e `moved`: [21-modules.md](21-modules.md) · Módulo RDS (o padrão seguido): [26-modulo-rds.md](26-modulo-rds.md) · EKS: [30](30-eks.md) a [37](37-aws-load-balancer-controller-helm.md) · ACM: [39-acm-https-cloudflare.md](39-acm-https-cloudflare.md) · Comandos: [31-comandos.md](31-comandos.md#migrar-recursos-para-um-módulo-doc-40)

> 💲 Esta mudança **não cria nem apaga nada**: só muda a organização do código. Foi feita pelo **caminho A** (o dev estava destruído, state vazio). O caminho B (migrar um cluster no ar) está documentado [abaixo](#caminho-b-migrar-o-state-sem-destruir), mas não foi executado.

## Para que serve

Desde o doc 21, cada serviço tem o seu módulo em `modules/` (vpc, ec2, rds, elasticache, msk), e a raiz só **compõe**: chama os módulos e liga a saída de um na entrada do outro. O EKS e o ACM cresceram "do jeito que deu": seis arquivos soltos na raiz, misturados com o resto.

Analogia da cozinha: a cozinha central foi dividida em **estações** (grelha, confeitaria, saladas). Cada estação tem o seu balcão de entrada (as **variáveis**: o que ela precisa receber) e o seu balcão de saída (os **outputs**: o que ela entrega). O chefe (a raiz) não entra na estação para mexer nas panelas: ele só faz o pedido e recebe o prato.

Regra de ouro do desafio: **modularizar muda a organização, não o resultado.** Nenhum nome, tag, chave de `for_each` ou parâmetro pode mudar.

## Antes × depois

```
ANTES (raiz)                               DEPOIS
eks.tofu               cluster, role,      eks.tofu ── module "eks" { source = "./modules/eks" ... }
                       SG, log group       acm.tofu ── module "acm" { source = "./modules/acm" ... }
eks_nodegroup.tofu     node group + role
eks_addons.tofu        add-ons, OIDC, CSI  modules/eks/
eks_storage_class.tofu StorageClass gp3    ├── versions.tofu        providers que o módulo usa (aws, tls, kubernetes, helm)
eks_alb_controller.tofu LBC (IAM + helm)   ├── locals.tofu          eks_cluster_name, oidc_issuer_url, eks_api_port, internet_cidr_block
acm.tofu               certificado + CNAME ├── main.tofu            cluster, role do control plane, SG, log group
policy/iam_policy.json                     ├── node_group.tofu      node group + role dos nodes
                                           ├── addons.tofu          add-ons, OIDC provider, role IRSA do CSI
                                           ├── storage_class.tofu   StorageClass gp3 + gp2 sem default
                                           ├── alb_controller.tofu  policy, role IRSA, helm_release
                                           ├── policy/iam_policy.json
                                           ├── variables.tofu       27 entradas
                                           └── outputs.tofu         13 saídas
                                           modules/acm/
                                           ├── versions.tofu        aws + cloudflare/cloudflare
                                           ├── main.tofu            certificado, CNAME de validação, espera
                                           ├── variables.tofu       6 entradas
                                           └── outputs.tofu         certificate_arn, domain_name, validation_record_names
```

## Passo 1: o módulo ACM (o pequeno, para aprender o caminho)

São só 3 recursos, e o caminho é o mesmo do EKS: variáveis, outputs, chamada.

### `modules/acm/versions.tofu`: o provider que não é `hashicorp/`

```hcl
terraform {
  required_providers {
    aws = {
      source = "hashicorp/aws"
    }
    cloudflare = {
      source = "cloudflare/cloudflare"
    }
  }
}
```

| Peça | Por quê |
|------|---------|
| `cloudflare = { source = "cloudflare/cloudflare" }` | **Cada módulo** declara os providers que usa. Sem a declaração, o OpenTofu supõe o namespace padrão `hashicorp/` e o `init` procura um **`hashicorp/cloudflare`, que não existe** (erro `Failed to query available provider packages`) |
| Sem `version` | A versão exata (`5.29.0`) fica **só na raiz**. O módulo diz "de onde", a raiz diz "qual" |
| `aws`, `tls`, `kubernetes`, `helm` em `modules/eks/versions.tofu` | São `hashicorp/*`, então funcionariam sem declarar, mas declarar deixa claro do que o módulo depende |

O módulo **não** tem bloco `provider "cloudflare" { api_token = ... }`: ele **herda** a configuração da raiz. O token continua entrando só por `TF_VAR_cloudflare_api_token`.

### Entradas e saídas

```hcl
# acm.tofu (raiz)
module "acm" {
  source = "./modules/acm"

  environment        = var.environment
  domain_name        = var.domain_name
  zone_id            = var.cloudflare_zone_id
  dns_ttl            = var.cloudflare_dns_ttl
  validation_timeout = var.cloudflare_validation_timeout

  common_tags = local.common_tags
}
```

| Antes (raiz) | Dentro do módulo | Vem de |
|--------------|------------------|--------|
| `var.cloudflare_zone_id` | `var.zone_id` | a raiz repassa |
| `var.cloudflare_dns_ttl` | `var.dns_ttl` | idem |
| `var.cloudflare_validation_timeout` | `var.validation_timeout` | idem |
| `local.common_tags` | `var.common_tags` | idem (padrão de todos os módulos) |

O output principal é o **ARN do certificado validado**, o que vai na anotação `alb.ingress.kubernetes.io/certificate-arn`:

```hcl
output "certificate_arn" {
  value = aws_acm_certificate_validation.main.certificate_arn   # validado, não o "cru"
}
```

Na raiz, `output "acm_certificate_arn" { value = module.acm.certificate_arn }`. Depois do apply, `tofu output -raw acm_certificate_arn` entrega o ARN para o Ingress, sem copiar do console.

## Passo 2: o módulo EKS

### O que entra (variáveis)

**Regra: o módulo não pode referenciar nada da raiz.** Tudo o que ele via "de fora" virou variável:

| Antes (no arquivo da raiz) | Dentro do módulo | A raiz passa |
|----------------------------|------------------|--------------|
| `module.vpc.vpc_id` | `var.vpc_id` | `module.vpc.vpc_id` |
| `module.vpc.subnet_pvt_ids["cluster"]` | `var.subnet_ids` | `module.vpc.subnet_pvt_ids["cluster"]` |
| `var.vpc_cidr_block` (SG do control plane) | `var.vpc_cidr_block` | `var.vpc_cidr_block` |
| `var.aws_region` (values do LBC) | `var.aws_region` | `var.aws_region` |
| `local.common_tags` | `var.common_tags` | `local.common_tags` |
| `local.eks_cluster_name`, `local.oidc_issuer_url`, `local.eks_api_port`, `local.internet_cidr_block` | `modules/eks/locals.tofu` (**mesma fórmula**) | — |
| `var.environment`, `var.cluster_name`, `var.cluster_*`, `var.eks_*`, `var.alb_controller` | variáveis com o **mesmo nome e tipo** | `var.<mesmo nome>` |

As variáveis do módulo **não têm default** (como no módulo rds): o default mora num lugar só, a raiz. Um default duplicado poderia divergir sem ninguém perceber.

O nome do cluster é a peça mais sensível: ele aparece nas tags do ALB, no IRSA, no `update-kubeconfig`. Por isso o `local.eks_cluster_name` dentro do módulo é **a mesma expressão** de antes: `"${var.environment}-${var.cluster_name}-cluster"`. Se ele mudasse, não seria modularização: seria **outro cluster**.

### `path.module` muda de significado

```hcl
policy = file("${path.module}/policy/iam_policy.json")
```

`path.module` é "a pasta do módulo onde esta linha está". Na raiz, era `./`; agora é `./modules/eks/`. Por isso o JSON da policy do LBC foi movido junto (`git mv policy modules/eks/policy`). Se ficasse na raiz, o plan falharia: `Invalid value for "path" parameter: no file exists at "modules/eks/policy/iam_policy.json"`.

### O que sai (outputs)

| Output | Quem usa |
|--------|----------|
| `cluster_name` | `data "aws_eks_cluster_auth"`, output da raiz, `update-kubeconfig` |
| `cluster_endpoint`, `cluster_certificate_authority_data` | providers `kubernetes` e `helm` da raiz |
| `cluster_arn`, `cluster_version`, `security_group_id` | outputs da raiz (os mesmos de antes) |
| `oidc_provider_arn`, `oidc_issuer_url` | futuras roles IRSA **fora** do módulo (de outra aplicação) |
| `cluster_role_arn`, `node_group_role_arn`, `csi_driver_role_arn`, `alb_controller_role_arn` | conferência, outros módulos |
| `node_group_name` | conferência |

## Passo 3: a raiz só compõe

```hcl
# data.tofu
data "aws_eks_cluster_auth" "main" {
  name = module.eks.cluster_name
}

# providers.tofu
provider "kubernetes" {
  host                   = module.eks.cluster_endpoint
  cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)
  token                  = data.aws_eks_cluster_auth.main.token
}

provider "helm" {
  kubernetes = {
    host                   = module.eks.cluster_endpoint
    cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)
    token                  = data.aws_eks_cluster_auth.main.token
  }
}
```

- Os providers `kubernetes` e `helm` continuam **na raiz**: módulo não deve configurar provider (só declarar). O módulo EKS usa esses providers para criar a StorageClass e o `helm_release`, e os recebe por herança.
- O `base64decode` ficou na raiz: o output entrega o dado "cru", como o atributo da AWS.
- `outputs.tofu` da raiz: os 5 `eks_*` de antes agora repassam `module.eks.*`, e entraram 4 novos: `eks_oidc_provider_arn`, `eks_node_group_role_arn`, `eks_alb_controller_role_arn`, `acm_certificate_arn`.
- `local.tofu` perdeu `eks_api_port`, `eks_cluster_name` e `oidc_issuer_url` (foram para o módulo). O `internet_cidr_block` ficou, porque os SGs do bastion, RDS, Valkey e MSK também usam.

## Endereço novo é recurso novo

Para o OpenTofu, o **endereço** é a identidade do recurso no state:

| Antes | Depois |
|-------|--------|
| `aws_eks_cluster.main` | `module.eks.aws_eks_cluster.main` |
| `aws_iam_role.cluster` · `aws_iam_role_policy_attachment.cluster` | `module.eks.aws_iam_role.cluster` · `module.eks.aws_iam_role_policy_attachment.cluster` |
| `aws_security_group.cluster` · `aws_cloudwatch_log_group.cluster` | `module.eks.aws_security_group.cluster` · `module.eks.aws_cloudwatch_log_group.cluster` |
| `aws_iam_role.node_group` · `aws_iam_role_policy_attachment.node_group_role_attachment["…"]` (3) | `module.eks.…` (mesmas chaves) |
| `aws_eks_node_group.default` | `module.eks.aws_eks_node_group.default` |
| `aws_eks_addon.main["vpc-cni"/"kube-proxy"/"coredns"/"metrics-server"]` | `module.eks.aws_eks_addon.main[…]` |
| `aws_eks_addon.csi_driver` · `aws_iam_role.eks_addon_csi_driver` · `aws_iam_role_policy_attachment.eks_addon_csi_driver` | `module.eks.…` |
| `aws_iam_openid_connect_provider.eks` (+ `data.tls_certificate.oidc`) | `module.eks.…` |
| `kubernetes_storage_class_v1.gp3` · `kubernetes_annotations.gp2_not_default` | `module.eks.…` |
| `aws_iam_policy.alb_controller` · `aws_iam_role.alb_controller` · `aws_iam_role_policy_attachment.alb_controller` · `helm_release.alb_controller` | `module.eks.…` |
| `aws_acm_certificate.main` · `cloudflare_dns_record.validation["*.dev.algadelivery.com.br"]` · `aws_acm_certificate_validation.main` | `module.acm.…` |

São **24 recursos** no `module.eks` (+1 data source) e **3** no `module.acm`. Com o state vazio, isso não importa: o próximo apply cria tudo já no endereço novo. **Com um cluster no ar**, o plan mostraria 27 recursos para **criar** (endereço novo, sem state) e 27 para **destruir** (endereço antigo, que sumiu do código): é derrubar e recriar o cluster. Daí o caminho B.

## A prova: o plan antes e depois

Com o state vazio, não dá para pedir "No changes". A prova usada foi comparar **o que cada plan quer criar**:

1. **Antes** de mexer no código: `tofu plan -target=module.vpc -target=aws_eks_cluster.main ... -target=aws_acm_certificate_validation.main -out=before.tfplan` → `tofu show -json` → `before.json`.
2. **Depois**: `tofu plan -target=module.vpc -target=module.eks -target=module.acm -out=after.tfplan` → `after.json`.
3. Um script Python leu os `planned_values` dos dois, **tirou o prefixo `module.eks.`/`module.acm.`** dos endereços e comparou atributo por atributo.

Resultado real:

```
antes: 57 depois: 57
só antes:  ['data.aws_eks_cluster_auth.main']
só depois: ['aws_iam_role_policy_attachment.eks_addon_csi_driver']
valores diferentes: []
```

- **`valores diferentes: []`**: todos os recursos em comum têm exatamente os mesmos nomes, tags, chaves de `for_each` e parâmetros. ✅
- A única diferença de lista vem do **`-target`**, não do código:
  - o attachment da role do CSI não é referenciado por ninguém, então o `-target=aws_eks_addon.csi_driver` antigo não o puxava (o mesmo problema do doc 34, ponto 1). O `-target=module.eks` novo pega o módulo inteiro;
  - o data source da raiz não estava entre os alvos do segundo plan.
- `Plan: 55 to add` (antes) × `Plan: 56 to add` (depois): a diferença é o mesmo attachment.

## Caminho B: migrar o state sem destruir

> ⏸️ **Não executado** (o dev estava destruído). É o caminho de produção: o cluster no ar passa para os módulos sem ser tocado.

### 1. Backup e "plan antes"

```bash
source .env
tofu state pull > backup-pre-modulos.tfstate          # cópia local, fora do Git
tofu plan -var-file=dev.tfvars > plan-antes.txt       # com o código ANTIGO: deve dar "No changes"
kubectl get nodes -o wide > nodes-antes.txt           # nome e idade dos nodes
```

### 2. Trocar o código (o que este doc descreve) e mover os endereços

```bash
# ACM primeiro (3 recursos); for_each move inteiro, sem a chave
tofu state mv aws_acm_certificate.main            module.acm.aws_acm_certificate.main
tofu state mv cloudflare_dns_record.validation    module.acm.cloudflare_dns_record.validation
tofu state mv aws_acm_certificate_validation.main module.acm.aws_acm_certificate_validation.main

# EKS: TODOS, antes de qualquer plan/apply
for r in \
  aws_iam_role.cluster aws_iam_role_policy_attachment.cluster \
  aws_security_group.cluster aws_cloudwatch_log_group.cluster aws_eks_cluster.main \
  aws_iam_role.node_group aws_iam_role_policy_attachment.node_group_role_attachment aws_eks_node_group.default \
  aws_eks_addon.main aws_eks_addon.csi_driver \
  aws_iam_openid_connect_provider.eks aws_iam_role.eks_addon_csi_driver aws_iam_role_policy_attachment.eks_addon_csi_driver \
  kubernetes_storage_class_v1.gp3 kubernetes_annotations.gp2_not_default \
  aws_iam_policy.alb_controller aws_iam_role.alb_controller aws_iam_role_policy_attachment.alb_controller helm_release.alb_controller
do
  tofu state mv "$r" "module.eks.$r"
done
```

- `tofu state mv aws_eks_addon.main module.eks.aws_eks_addon.main` (sem `["coredns"]`) leva **todas** as instâncias do `for_each`.
- Data sources (`data.tls_certificate.oidc`) não precisam mover: são relidos a cada plan.
- Cada `state mv` grava no S3 **na hora** (com backup automático `*.backup` local).

### 3. A prova

```bash
tofu state list | grep -vE '^(module\.|data\.)'      # nada de aws_eks_*, aws_iam_*, helm_release, kubernetes_*, aws_acm_* na raiz
tofu plan -var-file=dev.tfvars -target=module.eks -target=module.acm
#   No changes. Your infrastructure matches the configuration.
kubectl get nodes                                    # mesmos nomes e mesma AGE do nodes-antes.txt
curl -sv https://hellojava.dev.algadelivery.com.br 2>&1 | grep subject:   # o Ingress HTTPS segue respondendo
```

### Por que migrar pela metade recria o cluster

Se só o `aws_eks_cluster.main` for movido, o plan responde **`module.eks.aws_eks_cluster.main must be replaced`**:
- dentro do módulo, o `role_arn` do cluster aponta para `module.eks.aws_iam_role.cluster`;
- esse endereço ainda **não está no state** → o OpenTofu acha que a role vai ser criada → o ARN vira `(known after apply)`;
- `role_arn` de um cluster EKS **não pode mudar sem recriar** → replace.

Um apply nesse meio-termo destrói o cluster, **mesmo com `-target`** (o alvo inclui as dependências). Regra: mova **tudo**, depois rode o plan, e só aplique se der "No changes".

### Se algo der errado (antes de qualquer apply)

```bash
tofu state push -force backup-pre-modulos.tfstate    # volta o state exatamente como era
git checkout -- . && git clean -fd modules/eks modules/acm   # e o código antigo
```

### Uma pasta só

A pasta antiga e a nova usam a **mesma key** de state no S3 (`algadelivery/development/remote.tfstate`). Depois de migrar, opere **só pelo código novo**: um apply no código antigo veria os endereços da raiz vazios e tentaria **criar um segundo cluster** com o mesmo nome (e falharia no meio, deixando sujeira).

## Desafio extra: `moved` × `tofu state mv`

O mesmo resultado, declarado no código:

```hcl
# moved.tofu (na raiz)
moved {
  from = aws_eks_cluster.main
  to   = module.eks.aws_eks_cluster.main
}

moved {
  from = aws_eks_addon.main            # for_each inteiro
  to   = module.eks.aws_eks_addon.main
}

moved {
  from = aws_acm_certificate.main
  to   = module.acm.aws_acm_certificate.main
}
# ...um bloco por recurso da tabela acima (27)
```

O plan mostra cada um como `# aws_eks_cluster.main has moved to module.eks.aws_eks_cluster.main`, com `0 to add, 0 to change, 0 to destroy`.

| | `tofu state mv` | bloco `moved` |
|--|-----------------|---------------|
| Fica registrado no Git? | ❌ só no histórico do shell | ✅ é código: revisado em PR, com autor e data |
| Quando acontece | **Na hora**, direto no state remoto | Só no **próximo apply** |
| Dá para ver antes? | ❌ não existe "plan" de um `state mv` | ✅ o plan mostra cada `has moved to` |
| Vários ambientes (dev, prod) | Repetir os comandos em cada state, à mão | Cada ambiente migra sozinho no seu próximo apply |
| Quem usa o módulo de fora | Precisa saber os comandos | Recebe a migração junto com a versão nova |
| Desfazer | `state push -force` do backup | Reverter o commit antes do apply |
| Quando remover | — | Depois que **todos** os states aplicaram (ou deixar como histórico) |

Por isso o `moved` (doc 21) é a forma preferida em times. O `state mv` serve para consertos pontuais, ou quando o refactor não cabe num `moved` (por exemplo, mover entre states diferentes).

Neste repositório **não** entrou um `moved.tofu`: o state está vazio, então não há nada para migrar. Se o `prod` tivesse um cluster no ar, o `moved.tofu` faria a migração dele no próximo apply.

## ⚠️ Pontos que quebram (do enunciado)

| Ponto | O que acontece | Como foi tratado |
|-------|----------------|------------------|
| Endereço novo é recurso novo | Sem migrar o state, o plan quer criar 27 e destruir 27 | State vazio (caminho A). Caminho B ou `moved` documentados |
| Migrar pela metade recria o cluster | `role_arn` `(known after apply)` → `must be replaced` | Mover todos de uma vez; plan antes de qualquer apply |
| `path.module` muda | O `file()` procura o JSON em `modules/eks/policy/` | `git mv policy modules/eks/policy` |
| Cloudflare não é `hashicorp/` | `init` procura `hashicorp/cloudflare` | `modules/acm/versions.tofu` com `source = "cloudflare/cloudflare"` |

## Pendências: bugs conhecidos, NÃO corrigidos aqui

O desafio proíbe mudar comportamento numa modularização. Estes ficam para mudanças separadas:

1. `helm_release.alb_controller` sem `depends_on` do node group (doc 37, ponto 2).
2. `policyName` fixo (`AWSLoadBalancerControllerIAMPolicy`): colide entre dev e prod (doc 37, ponto 5).
3. Subnets públicas sem `kubernetes.io/role/elb` (doc 37, ponto 1): o Ingress não ganha ALB.
4. A role dos nodes sem tags.
5. `cloudflare_api_token` com default `""` e sem `sensitive` (doc 39, ponto 3).
6. O attachment da role do CSI fora do grafo de quem o usa (doc 34, ponto 1): agora o `-target=module.eks` o inclui, mas o `depends_on` continua faltando no add-on.

## Critérios de aceitação

| Critério | Resultado |
|----------|-----------|
| `modules/eks/` e `modules/acm/` com `variables.tofu` e `outputs.tofu` | ✅ |
| Na raiz só `eks.tofu` e `acm.tofu`, nenhum `eks_*.tofu` | ✅ |
| `tofu fmt -check -recursive` | ✅ |
| `tofu validate -var-file=dev.tfvars` | ✅ `Success! The configuration is valid.` |
| Mesmos nomes, tags, chaves e parâmetros | ✅ comparação dos plans: `valores diferentes: []` |
| `tofu state list` sem recursos EKS/ACM na raiz | ✅ trivial (state vazio); no próximo apply, tudo nasce em `module.eks`/`module.acm` |
| `kubectl get nodes` Ready, Ingress HTTPS no navegador | ⏸️ exige cluster no ar (e as pendências 3 e o token/zone do Cloudflare) |
| Caminho B: `No changes` e os mesmos nodes | ⏸️ não executado (documentado) |

## Pegadinhas

- **Default duplicado**: se o módulo tivesse `default = "1.37"` e a raiz mudasse para `1.38` sem repassar, o módulo seguiria em `1.37` em silêncio. Sem default no módulo, esquecer de repassar dá erro no `validate`.
- **`tofu init` depois de criar um módulo**: módulo novo (ou `source` novo) exige `init`, senão `Module not installed`.
- **Provider configurado dentro do módulo**: não faça. Um módulo com bloco `provider` não pode ser usado com `count`/`for_each` e dificulta o destroy.
- **`-var-file` vence `TF_VAR_*`**: o `dev.tfvars` tem `cloudflare_api_token = ""`, e esse vazio **ganha** do `TF_VAR_cloudflare_api_token` do `.env`. O provider recusa token vazio (`API tokens must only contain characters a-z, A-Z, 0-9, hyphens and underscores`). Tire a linha do `dev.tfvars` (ou use `-var`, que vence os dois).
