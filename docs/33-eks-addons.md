# 33. EKS Add-ons: rede, Services e DNS do cluster

> 📦 **Atualização (doc 40):** este código agora vive em `modules/eks/`; na raiz fica só a chamada `module "eks"` e os endereços ganharam o prefixo `module.eks.`. Ver [40-modulos-eks-acm.md](40-modulos-eks-acm.md).

Visão geral: [ARQUITETURA.md](ARQUITETURA.md) · Control plane: [30-eks.md](30-eks.md) · Nodes: [32-eks-node-group.md](32-eks-node-group.md) · Tipos (`optional`): [06-variaveis.md](06-variaveis.md) · Loops: [13-loops-for-each-e-for.md](13-loops-for-each-e-for.md) · `moved`: [21-modules.md](21-modules.md) · Comandos: [31-comandos.md](31-comandos.md#eks-add-ons-doc-33)

> Os add-ons **não têm custo próprio**: rodam como pods nos seus nodes e gastam um pouco da CPU e da memória deles.

## Para que serve

Com o control plane (doc 30) e os nodes (doc 32), parece que o cluster está pronto. Não está. Um Kubernetes "pelado" não sabe:

- **dar IP para um pod** (sem isso, nenhum pod sobe);
- **fazer um Service apontar para os pods** (o `whoami` do `k8s/whoami.yaml` não seria alcançável);
- **traduzir nomes** como `whoami` ou `whoami.default.svc.cluster.local` em IP.

Quem faz isso são três componentes que rodam **dentro** do cluster, como pods. No EKS eles se chamam **add-ons**.

Analogia da cozinha (docs 30 e 32): o gerente e os fogões já existem. Faltam o **gás** que chega em cada fogão (CNI), o **encanamento** entre as bancadas (kube-proxy) e a **lista de ramais** para achar cada cozinheiro pelo nome (CoreDNS).

## Os 3 add-ons essenciais

| Add-on | O que faz | Como roda | Sem ele… |
|--------|-----------|-----------|----------|
| **`vpc-cni`** (Amazon VPC CNI) | Dá a cada pod um **IP real da VPC** (`172.25.7.x`, da subnet cluster), criando ENIs extras no node | **DaemonSet** `aws-node` (1 pod por node) | O node fica `NotReady` e nenhum pod recebe IP |
| **`kube-proxy`** | Transforma o IP do **Service** (`10.100.x.x`, ClusterIP) em regras de iptables que levam aos pods certos | **DaemonSet** `kube-proxy` (1 por node) | Pods sobem, mas `curl whoami` não chega a lugar nenhum |
| **`coredns`** | Servidor de **DNS interno**: `whoami` → `10.100.x.x` | **Deployment** `coredns` (2 réplicas) | Só dá para falar com os serviços pelo IP, nunca pelo nome |

```
pod A ──"curl http://whoami"──► CoreDNS: "whoami = 10.100.37.12"   (coredns)
pod A ──► 10.100.37.12 ──iptables──► 172.25.8.41 (pod do whoami)    (kube-proxy)
                                     └─ IP real da VPC              (vpc-cni)
```

Repare na ligação com o doc 32: a policy `AmazonEKS_CNI_Policy` da role dos nodes existe **para o `vpc-cni`**. É ele quem cria ENIs e pega IPs da VPC usando essa permissão.

## Self-managed x add-on gerenciado

Existem dois jeitos de ter esses componentes:

| | **Self-managed** (`bootstrap_self_managed_addons = true`) | **Add-on gerenciado** (o do projeto: `false` + `aws_eks_addon`) |
|--|--|--|
| Quem instala | O EKS, uma vez, na criação do cluster | O OpenTofu, via API do EKS |
| Como fica | YAML solto no `kube-system`; a AWS **esquece** que existe | A AWS acompanha: status, saúde, versões compatíveis |
| Versão | A que veio na criação, para sempre | Escrita no código; upgrade = trocar a versão e `apply` |
| Aparece no OpenTofu | ❌ não | ✅ `aws_eks_addon.main["..."]` |

Por isso o `eks.tofu` ganhou:

```hcl
resource "aws_eks_cluster" "main" {
  ...
  bootstrap_self_managed_addons = var.cluster_bootstrap_self_managed_addons   # false
  ...
}
```

Com `false`, o cluster nasce **sem nada** e o `eks_addons.tofu` instala os três como gerenciados.

> ⚠️ `bootstrap_self_managed_addons` só vale na **criação**: mudar depois **recria o cluster** (`must be replaced`), como o `bootstrap_cluster_creator_admin_permissions` (doc 30, ponto 4).

## O que foi criado

```
eks_addons.tofu
└── aws_eks_addon.main  (for_each sobre var.eks_addons)
    ├── ["vpc-cni"]
    ├── ["kube-proxy"]
    └── ["coredns"]

variables.tofu ← + eks_addons (map de add-ons) e cluster_bootstrap_self_managed_addons (bool)
eks.tofu       ← + bootstrap_self_managed_addons · recurso renomeado: aws_eks_cluster.cluster → aws_eks_cluster.main
eks_nodegroup.tofu, outputs.tofu ← referências para aws_eks_cluster.main
```

## Passo 1: a variável `eks_addons`

```hcl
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
  }
}
```

| Peça | O que faz | Por quê |
|------|-----------|---------|
| `map(...)` | A **chave** é o nome do add-on (`vpc-cni`, `coredns`...) | O nome vira a chave do `for_each`: adicionar um add-on = adicionar uma linha |
| `object({ version = ... })` | Cada add-on carrega suas configurações | Hoje só a versão; amanhã cabe `configuration_values`, `service_account_role_arn`... sem mudar o formato |
| `optional(string)` | O campo pode faltar | `kube-proxy = {}` é válido: `version` vira `null` (doc 06 e [types_expression.md](types_expression.md)) |
| `version = null` | Não manda versão para a AWS | A AWS instala a **versão padrão** para a versão do Kubernetes do cluster |

## Passo 2: o recurso `aws_eks_addon`

```hcl
resource "aws_eks_addon" "main" {
  for_each = var.eks_addons

  cluster_name  = aws_eks_cluster.main.name
  addon_name    = each.key
  addon_version = each.value.version

  tags = merge(local.common_tags, {
    "Name" = "${var.environment}-${var.cluster_name}-addon-${each.key}"
  })

  depends_on = [aws_eks_cluster.main]
}
```

| Argumento | O que faz | Detalhe |
|-----------|-----------|---------|
| `for_each = var.eks_addons` | Um recurso por add-on | Endereços estáveis por nome: `aws_eks_addon.main["coredns"]`. Tirar um do map apaga só ele (doc 13) |
| `cluster_name` | Em qual cluster instalar | A referência já cria a dependência do cluster |
| `addon_name = each.key` | Nome **exato** do catálogo da AWS | `vpc-cni`, `kube-proxy`, `coredns` (não `aws-vpc-cni`, não `CoreDNS`) |
| `addon_version = each.value.version` | Versão fixa ou `null` | Com `null`, o plan mostra `addon_version = (known after apply)` |
| `tags` | Tags da AWS | `development-algadelivery-addon-coredns` |
| `depends_on` | Ordem explícita | Redundante aqui (ver [ponto 2](#2-depends_on-redundante)) |

## Versões

Cada add-on tem versões compatíveis com cada versão do Kubernetes. Para descobrir:

```bash
aws eks describe-addon-versions --kubernetes-version 1.37 --addon-name vpc-cni \
  --query 'addons[].addonVersions[].[addonVersion, compatibilities[0].defaultVersion]' --output table
```

Consultado em 2026-12-05, para o Kubernetes 1.37:

| Add-on | No código | Padrão da AWS | Mais nova |
|--------|-----------|---------------|-----------|
| `vpc-cni` | `v1.22.4-eksbuild.10` (fixa) | `v1.22.4-eksbuild.14` | `v1.23.3-eksbuild.2` |
| `kube-proxy` | `null` → padrão | `v1.37.0-eksbuild.39` | `v1.37.0-eksbuild.39` |
| `coredns` | `null` → padrão | `v1.14.7-eksbuild.35` | `v1.14.7-eksbuild.35` |

| Estratégia | Vantagem | Risco |
|------------|----------|-------|
| **Fixar** a versão | Reprodutível: dev e prod iguais, o plan não muda sozinho | Envelhece; você precisa lembrar de atualizar |
| **Deixar `null`** | Sempre a padrão na criação | A versão **não** sobe sozinha depois; só na próxima criação |

Upgrade de um add-on = trocar a versão no `.tfvars`/default e rodar `apply` (in-place, os pods são trocados aos poucos). No `vpc-cni`, suba **uma minor por vez** (1.22 → 1.23). Ao subir o cluster (1.37 → 1.38), atualize `kube-proxy` e `coredns` junto: eles acompanham a versão do Kubernetes.

## Ordem certa de criação

```
aws_eks_cluster.main
   ├──► vpc-cni ─┐
   ├──► kube-proxy ─┼──► node group: os nodes ficam Ready (precisam de IP de pod e de rede)
   │             │              │
   └─────────────┘              └──► coredns: as 2 réplicas finalmente têm onde rodar → ACTIVE
```

- `vpc-cni` e `kube-proxy` são DaemonSets: só rodam quando um node aparece, mas **precisam existir antes** para o node ficar `Ready`.
- `coredns` é um Deployment: sem nodes, os pods ficam `Pending` e o add-on fica **`DEGRADED`**. O OpenTofu espera o add-on ficar `ACTIVE` e, sem nodes, desiste depois de ~20 min.

No código atual os três dependem **só do cluster**, então são criados **ao mesmo tempo** que o node group. O resultado real está logo abaixo.

## O que aconteceu no primeiro apply (dev, 2026-12-05)

O apply foi rodado sem `-target=module.vpc` (só cluster, node group e add-ons). O que ficou na AWS (consultado às ~13:40 UTC):

| Peça | Na AWS | No state | Por quê |
|------|--------|----------|---------|
| Cluster | ✅ `ACTIVE` (13:08 UTC) | ✅ | — |
| `vpc-cni`, `kube-proxy` | ✅ `ACTIVE` | ✅ | DaemonSets: ficam `ACTIVE` mesmo sem node |
| `coredns` | ⚠️ `DEGRADED`: `InsufficientNumberOfReplicas ... no nodes available to schedule pods` | ❌ | Sem nodes para rodar as 2 réplicas |
| Node group | ⏳ `CREATING` desde 13:17 UTC | ❌ | Subnets **sem NAT e sem route table**: as EC2 não alcançam a API nem o ECR, nunca entram no cluster |
| NAT, route tables, subnets públicas | ❌ não existem | ❌ | O `-target` puxa só as **dependências** (as subnets), não os vizinhos (doc 30, pegadinhas) |

A lição fica no recurso: **coredns depende de nodes, e nodes dependem do NAT**. Nada no código diz isso ao OpenTofu, então ele não tem como acertar a ordem sozinho.

Como recuperar sem destruir o cluster:

```bash
# 1) criar a rede que faltou (NAT + route tables)
tofu apply -var-file=dev.tfvars -target=module.vpc

# 2) trazer para o state o que existe na AWS mas o OpenTofu não conhece
#    (o node group só quando sair de CREATING; se virar CREATE_FAILED, apague no console e deixe o apply recriar)
tofu import -var-file=dev.tfvars 'aws_eks_addon.main["coredns"]' development-algadelivery-cluster:coredns
tofu import -var-file=dev.tfvars aws_eks_node_group.default development-algadelivery-cluster:algadelivery-ng-default

# 3) conferir: o plan não deve querer criar nada do EKS de novo
tofu plan -var-file=dev.tfvars -target=module.vpc -target=aws_eks_node_group.default -target=aws_eks_addon.main
```

Sem o passo 2, o próximo apply tenta **criar** o `coredns` e o node group de novo e falha com `ResourceInUseException` (já existem).

### O desfecho: destroy, órfãos e import com blocos

O dev acabou sendo destruído em vez de recuperado. Nesse caminho apareceram mais duas lições.

**1. `DependencyViolation` ao apagar a VPC.** O `tofu destroy` apagou o cluster, os add-ons e as subnets privadas, mas parou na VPC:

```
Error: deleting EC2 VPC (vpc-075ce...): api error DependencyViolation:
The vpc 'vpc-075ce...' has dependencies and cannot be deleted.
```

Na VPC ainda havia **10 recursos fora do state**: NAT regional, IGW, 3 subnets públicas, 2 route tables e 3 associações. Eles foram criados pelo `apply -target=module.vpc` das 13:27 UTC e não ficaram registrados no state. O OpenTofu só apaga o que conhece; a AWS não apaga uma VPC com coisas dentro.

**2. `tofu import` da linha de comando não funcionou.** O código já tinha um `provider "kubernetes"` lendo o endpoint de `aws_eks_cluster.main`, e o cluster não existia mais:

```
Error: Invalid provider configuration
  on providers.tofu line 40: provider "kubernetes" {
The configuration for provider[...kubernetes] depends on values that cannot be determined until apply.
```

A solução foram os **blocos `import`** (OpenTofu ≥ 1.5), avaliados pelo `plan` normal, que aceita valores desconhecidos. Um arquivo temporário:

```hcl
# zz_import_tmp.tofu (apagado depois)
import {
  to = module.vpc.aws_nat_gateway.main
  id = "nat-1f35ae25ca9e64bc1"
}
import {
  to = module.vpc.aws_route_table_association.public["pub_a"]
  id = "subnet-01a6241f04b9f327c/rtb-08c2b690955617603"   # formato: <subnet>/<route table>
}
# ... um bloco por recurso órfão
```

```bash
tofu plan -var-file=dev.tfvars \
  -target=module.vpc.aws_nat_gateway.main -target=module.vpc.aws_internet_gateway.main \
  -target=module.vpc.aws_subnet.public -target=module.vpc.aws_route_table.public \
  -target=module.vpc.aws_route_table.private -target=module.vpc.aws_route_table_association.public \
  -out=import.tfplan                 # Plan: 10 to import, 0 to add, 1 to change, 0 to destroy
tofu apply import.tfplan             # só registra no state, não cria nada
rm zz_import_tmp.tofu
tofu plan -destroy -var-file=dev.tfvars -out=destroy.tfplan   # 11 to destroy
tofu apply destroy.tfplan            # 11 destroyed (NAT e IGW ~1 min)
```

O `-target` garante que o plan **só importe**: sem ele, o mesmo plan também criaria tudo que falta no código. O "1 to change" eram só atributos calculados do NAT (`secondary_allocation_ids`).

Resultado: state vazio e, na AWS, nenhuma VPC, NAT, EIP, cluster, role ou OIDC provider do projeto. Custo zero.

> O erro anterior, `Inconsistent dependency lock file ... hashicorp/kubernetes`, vinha do provider novo: resolve-se com `tofu init -upgrade -var-file=dev.tfvars`. O `-upgrade` também atualiza os outros providers dentro das faixas permitidas (aws 6.69.1 → 6.75.0). Confira o `.terraform.lock.hcl` no diff.

## O plan real (dev)

Com o state vazio, rede + node group + add-ons:

```bash
tofu plan -var-file=dev.tfvars -target=module.vpc -target=aws_eks_node_group.default -target=aws_eks_addon.main -out=eks.tfplan
```

```
  # aws_eks_addon.main["coredns"] will be created
  # aws_eks_addon.main["kube-proxy"] will be created
  # aws_eks_addon.main["vpc-cni"] will be created
  ...
Plan: 42 to add, 0 to change, 0 to destroy.
```

42 = 39 (VPC + cluster + node group, doc 32) + **3 add-ons**.

## A troca de nome: `aws_eks_cluster.cluster` → `aws_eks_cluster.main`

O recurso do cluster foi renomeado. Para o OpenTofu, endereço novo = recurso novo: se o cluster já estivesse no state com o nome antigo, o plan mostraria **destroy do `.cluster` + create do `.main`** (~15 min, tudo dentro perdido). Hoje não aconteceu porque o state estava vazio quando o código mudou.

Num cluster aplicado, a troca segura é um bloco `moved` (doc 21):

```hcl
moved {
  from = aws_eks_cluster.cluster
  to   = aws_eks_cluster.main
}
```

## Como testar

Depois que o node group estiver `ACTIVE`:

```bash
source .env
aws eks update-kubeconfig --region us-east-1 --name development-algadelivery-cluster

# na AWS
aws eks list-addons --cluster-name development-algadelivery-cluster
aws eks describe-addon --cluster-name development-algadelivery-cluster --addon-name coredns \
  --query 'addon.{status:status,version:addonVersion,issues:health.issues}'

# no cluster
kubectl get daemonset -n kube-system            # aws-node e kube-proxy: DESIRED = número de nodes
kubectl get deployment coredns -n kube-system   # READY 2/2
kubectl get pods -n kube-system -o wide         # IPs 172.25.7-9.x: o vpc-cni dando IP da VPC

# DNS + Service de ponta a ponta (com o app de teste do doc 32)
kubectl apply -f k8s/whoami.yaml
kubectl run dns-test --rm -it --image=busybox:1.36 --restart=Never -- nslookup whoami
kubectl run curl-test --rm -it --image=curlimages/curl:8.10.1 --restart=Never -- curl -s http://whoami
kubectl delete -f k8s/whoami.yaml
```

O `nslookup` testa o **coredns**; o `curl` pelo nome testa os **três** juntos.

## Validação

| Checagem | Resultado |
|----------|-----------|
| `tofu fmt -check -recursive` | ✅ |
| `tofu validate -var-file=dev.tfvars` | ✅ (depois de alinhar `aws_eks_cluster.main` em todos os arquivos) |
| `tofu plan` (state vazio, `-target` VPC + node group + add-ons) | ✅ 42 to add · ⚠️ 3 warnings de variável não declarada |
| `apply` no dev (13:08–13:17 UTC) | ⚠️ parcial: `vpc-cni` e `kube-proxy` `ACTIVE`; `coredns` `DEGRADED` e node group `CREATING`, ambos fora do state ([ver acima](#o-que-aconteceu-no-primeiro-apply-dev-2026-12-05)) |
| `destroy` no dev | ⚠️ `DependencyViolation` (10 órfãos na VPC) → blocos `import` + `-target` (10 imported) → ✅ **11 destroyed**, state vazio, nada na AWS ([desfecho](#o-desfecho-destroy-órfãos-e-import-com-blocos)) |

## ⚠️ Pontos de atenção

### 1. `coredns` criado antes dos nodes

É o que deixou o `coredns` `DEGRADED`. Separe o `coredns` para depender do node group:

```hcl
resource "aws_eks_addon" "main" {
  for_each = { for k, v in var.eks_addons : k => v if k != "coredns" }   # vpc-cni, kube-proxy
  ...
}

resource "aws_eks_addon" "coredns" {
  cluster_name  = aws_eks_cluster.main.name
  addon_name    = "coredns"
  addon_version = try(var.eks_addons["coredns"].version, null)
  depends_on    = [aws_eks_node_group.default]
}
```

E faça o node group esperar a rede dos pods: `depends_on = [aws_eks_addon.main]` no `aws_eks_node_group.default`. Se o `coredns` já estiver no state como `aws_eks_addon.main["coredns"]`, use `moved { from = aws_eks_addon.main["coredns"]  to = aws_eks_addon.coredns }`.

### 2. `depends_on` redundante

`cluster_name = aws_eks_cluster.main.name` já obriga o OpenTofu a esperar o cluster. O `depends_on = [aws_eks_cluster.main]` (no add-on e no node group) não muda nada. Só use `depends_on` para ordens que **não** aparecem em referências (ponto 1).

### 3. `vpc-cni` fixado numa build velha

`v1.22.4-eksbuild.10` funciona, mas a padrão é a `-eksbuild.14` (correções de segurança na mesma versão). Prefira a padrão ou a mais nova testada.

### 4. `example.tfvars` com variáveis que não existem

`eks_endpoint_public_access`, `eks_enabled_cluster_log_types` e `eks_log_retention_in_days` não estão declaradas: o plan só avisa (`Value for undeclared variable`) e **ignora** os valores. É o mesmo erro corrigido em 2026-12-02 (doc 29). As certas já existem: `cluster_endpoint_access`, `cluster_log_types`, `cluster_log_retention_in_days`. E o `cluster_log_types` do exemplo perdeu o `audit`.

### 5. Sem `resolve_conflicts_on_update`

Se alguém mexer à mão num add-on (`kubectl edit daemonset aws-node`), o próximo upgrade pelo OpenTofu pode falhar por conflito. `resolve_conflicts_on_update = "OVERWRITE"` deixa claro que o código manda.

### 6. `provider "kubernetes"` no mesmo root module do cluster

O código em andamento (`eks_storage_class.tofu`, StorageClass `gp3` do CSI driver) configura o provider com dados do cluster criado **no mesmo** `apply`:

```hcl
provider "kubernetes" {
  host                   = aws_eks_cluster.main.endpoint
  cluster_ca_certificate = base64decode(aws_eks_cluster.main.certificate_authority[0].data)
  token                  = data.aws_eks_cluster_auth.main.token
}
```

Funciona no apply feliz, mas quebra quando o cluster **não existe**: foi o que impediu o `tofu import` ([desfecho](#o-desfecho-destroy-órfãos-e-import-com-blocos)). Também quebra ao recriar o cluster. Saídas comuns: aplicar em duas etapas (`-target=aws_eks_cluster.main` primeiro) ou, melhor, separar os recursos `kubernetes_*` num **outro root module/state** que lê o cluster com `data "aws_eks_cluster"` (camadas, doc 10).

### 7. Próximos add-ons úteis

| Add-on | Para que | Precisa de |
|--------|----------|------------|
| `eks-pod-identity-agent` | Dar uma **role IAM a um pod** (ex.: o app de pedidos falar com o MSK, doc 28) | Nada extra |
| ✅ `metrics-server` | `kubectl top` e autoscaling de pods (HPA) | Nada extra (owner `community`, sem IAM): instalado no [doc 36](36-eks-addon-metrics-server.md) |
| ✅ `aws-ebs-csi-driver` | Volumes persistentes (EBS) para pods | Role IAM via IRSA: configurado no [doc 34](34-eks-ebs-csi-driver.md) |

Com o map, instalar um deles é só mais uma linha, como foi feito com o `metrics-server` (doc 36).

## Pegadinhas

- **Nome errado** (`aws-vpc-cni`, `CoreDNS`) → `InvalidParameterException`. Liste os nomes com `aws eks describe-addon-versions --query 'addons[].addonName'`.
- **Versão incompatível** com o Kubernetes do cluster → erro no apply. Sempre consulte com `--kubernetes-version`.
- **Apagar o `vpc-cni`** de um cluster com `bootstrap_self_managed_addons = false` deixa os nodes sem rede de pod: nada novo sobe.
- **`DEGRADED` não é erro do OpenTofu**: é o EKS avisando que os pods do add-on não estão saudáveis. Leia `health.issues` no `describe-addon`.
- **Apply interrompido ou com timeout**: o recurso pode existir na AWS e não estar no state. O próximo apply falha com "already exists". Use `tofu import`.
