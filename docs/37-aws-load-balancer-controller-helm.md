# 37. AWS Load Balancer Controller (instalado pelo provider `helm`)

> 📦 **Atualização (doc 40):** este código agora vive em `modules/eks/`; na raiz fica só a chamada `module "eks"` e os endereços ganharam o prefixo `module.eks.`. Ver [40-modulos-eks-acm.md](40-modulos-eks-acm.md).

Visão geral: [ARQUITETURA.md](ARQUITETURA.md) · IRSA e OIDC: [34-eks-ebs-csi-driver.md](34-eks-ebs-csi-driver.md) · Helm (chart, values, release): [35-helm-chart-values-release.md](35-helm-chart-values-release.md) · Add-ons: [33-eks-addons.md](33-eks-addons.md) · Subnets: [15-subnets-privadas-e-nat-gateway.md](15-subnets-privadas-e-nat-gateway.md) · Comandos: [31-comandos.md](31-comandos.md#aws-load-balancer-controller-doc-37)

> 💲 O controller é grátis (dois pods no cluster). Quem cobra é o que **ele cria**: cada **ALB** custa ~US$ 0,0225/h + uso (LCU), **~US$ 16/mês parado**. E esses ALBs **não estão no state do OpenTofu** (ver [ponto 3](#3-destroy-com-alb-vivo-deixa-órfãos)).

## Para que serve

Até aqui, os apps do cluster só são acessíveis **de dentro**: o `whoami` (doc 32) tem um Service `ClusterIP`, e para testar usamos `kubectl port-forward`. Um cliente na internet não tem como chegar nele.

| Tipo de exposição | Quem acessa | Como | Na AWS |
|-------------------|-------------|------|--------|
| Service `ClusterIP` | Só pods do cluster | IP virtual interno (`10.100.x.x`) | Nada |
| Service `NodePort` | Quem alcança os nodes | Porta 30000–32767 em **todos** os nodes | Nada (os nodes estão em subnet privada: ninguém de fora alcança) |
| Service `LoadBalancer` | Internet ou VPC | Um balanceador **L4** (TCP/UDP) por Service | **NLB** |
| **Ingress** | Internet ou VPC | Um balanceador **L7** (HTTP/HTTPS) com regras por **host** e **caminho** | **ALB** |

Quem traduz "Ingress" e "Service LoadBalancer" em balanceadores reais da AWS é o **AWS Load Balancer Controller** (LBC).

Analogia da cozinha (docs 30–36): o LBC é o **maître** na porta do restaurante. O cliente chega da rua (internet), o maître olha o pedido ("quero `/pedidos`") e leva à mesa certa (o Service e os pods). Sem maître, a porta da rua fica fechada.

## O que o controller faz

```
você: kubectl apply -f ingress.yaml   (ingressClassName: alb)
              │
              ▼
LBC (Deployment no kube-system, 2 réplicas) ── vê o Ingress novo
              │  com a role IRSA (policy/iam_policy.json)
              ▼
API da AWS: elasticloadbalancing:CreateLoadBalancer, CreateTargetGroup, CreateListener,
            ec2:CreateSecurityGroup, AuthorizeSecurityGroupIngress ...
              │
              ▼
ALB "k8s-default-whoami-xxxx" nas subnets PÚBLICAS ──► listener :80 ──► regra "/" ──► target group
                                                                                         │
              target-type ip:       o IP de cada pod (172.25.7.x, graças ao vpc-cni) ◄────┘
              target-type instance: a NodePort de cada node
```

Ele também **acompanha** as mudanças: escalou o Deployment? Registra os pods novos no target group. Apagou o Ingress? Apaga o ALB.

## Por que Helm, e não um EKS add-on?

O metrics-server (doc 36) e o CSI (doc 34) vieram do catálogo de add-ons do EKS. O LBC **não está nesse catálogo**: a forma oficial de instalação é o **chart Helm** `aws-load-balancer-controller` do repositório `eks-charts` da AWS.

| Jeito | Quem guarda o estado | Como atualiza | Usado para |
|-------|---------------------|---------------|-----------|
| `aws_eks_addon` | A API do EKS | Troca `addon_version` | vpc-cni, coredns, metrics-server, CSI |
| `helm install` na linha de comando | O Secret da release no cluster | `helm upgrade` à mão | O chart do Postgres (doc 35) |
| **`helm_release` (provider `helm`)** | O Secret da release **+ o state do OpenTofu** | Troca `version`/`values` e `tofu apply` | **O LBC** |

Usar o provider `helm` deixa o LBC no mesmo `plan`/`apply` que o resto da infraestrutura, com a role IAM e o chart amarrados por referência.

## O que foi criado

```
providers.tofu  ← + provider hashicorp/helm 3.3.0 (conectado ao cluster)
variables.tofu  ← + alb_controller (object)
policy/iam_policy.json  ← a policy oficial do LBC (16 statements, 80 ações)
eks_alb_controller.tofu (novo)
├── aws_iam_policy.alb_controller                ← a policy, lida do JSON
├── aws_iam_role.alb_controller                  ← role IRSA (só o SA do LBC assume)
├── aws_iam_role_policy_attachment.alb_controller
└── helm_release.alb_controller                  ← o chart eks/aws-load-balancer-controller 3.6.2
```

São **4 recursos** no state. Dentro do cluster, o chart cria mais de uma dúzia de objetos (ver [passo 4](#passo-4-o-helm_release)).

## Passo 0: o provider `helm`

```hcl
# providers.tofu
helm = {
  source  = "hashicorp/helm"
  version = "3.3.0"
}

provider "helm" {
  kubernetes = {
    host                   = aws_eks_cluster.main.endpoint
    cluster_ca_certificate = base64decode(aws_eks_cluster.main.certificate_authority[0].data)
    token                  = data.aws_eks_cluster_auth.main.token
  }
}
```

| Peça | O que é | Detalhe |
|------|---------|---------|
| O provider `helm` | O `helm install/upgrade/uninstall` (doc 35) dentro do OpenTofu | Não precisa do binário `helm` instalado: a biblioteca vem embutida no provider |
| `kubernetes = { ... }` | Como chegar no cluster | **A mesma** conexão do provider `kubernetes` (doc 34): endpoint, CA, token de ~15 min |
| `kubernetes = {` com `=` | É um **atributo** (objeto) | Sintaxe do provider helm **3.x**. No 2.x era um **bloco**: `kubernetes { ... }` sem `=`. Exemplos antigos da internet usam o bloco e dão erro no 3.x |
| `version = "3.3.0"` | Versão **exata** | Os outros providers usam `~>` (doc 03). Exata é mais previsível; `~> 3.3` aceitaria correções |

Provider novo exige `tofu init -upgrade -var-file=dev.tfvars` (doc 33).

## Passo 1: a variável `alb_controller`

```hcl
variable "alb_controller" {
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
```

| Campo | Valor | Usado em |
|-------|-------|----------|
| `name` | `aws-load-balancer-controller` | Nome da **release** Helm (`helm list -n kube-system`) |
| `serviceaccount` | `aws-load-balancer-controller` | Nome do SA criado pelo chart **e** condição `sub` da role: os dois têm que bater |
| `repository` | `https://aws.github.io/eks-charts` | O "repositório de pacotes" (como um `helm repo add eks ...`) |
| `chart` | `aws-load-balancer-controller` | Qual chart do repositório |
| `chart_version` | `3.6.2` | Versão do **chart** (aqui igual à do app: `v3.6.2`) |
| `namespace` | `kube-system` | Onde os pods do LBC rodam; também entra no `sub` |
| `policyName` | `AWSLoadBalancerControllerIAMPolicy` | Nome da policy IAM (ver [ponto 5](#5-nome-da-policy-fixo)) |

## Passo 2: a policy, de um arquivo JSON

```hcl
resource "aws_iam_policy" "alb_controller" {
  name        = var.alb_controller.policyName
  description = "IAM policy for ALB Ingress Controller"
  policy      = file("${path.module}/policy/iam_policy.json")
}
```

| Peça | O que faz | Por quê |
|------|-----------|---------|
| `aws_iam_policy` | Cria uma policy **gerenciada pelo cliente** | Diferente do CSI (doc 34), a AWS **não** oferece uma managed policy pronta para o LBC: ela publica o JSON no repositório do projeto |
| `file(...)` | Lê o arquivo como texto | O JSON tem ~9 KB: num `jsonencode` ficaria ilegível e difícil de atualizar |
| `path.module` | A pasta do módulo atual (aqui, a raiz) | O caminho funciona de onde quer que o `tofu` seja chamado |

O que a policy permite (16 statements, 80 ações):

| Grupo | Exemplos | Para que |
|-------|----------|----------|
| **ELB** | `CreateLoadBalancer`, `CreateTargetGroup`, `CreateListener`, `RegisterTargets`, `ModifyRule` | Criar e manter ALB/NLB |
| **EC2** | `CreateSecurityGroup`, `AuthorizeSecurityGroupIngress`, `DescribeSubnets`, `DescribeInstances` | O SG do ALB, liberar o tráfego até os pods, descobrir subnets |
| **ACM / IAM certs** | `acm:DescribeCertificate`, `iam:GetServerCertificate` | HTTPS com certificado |
| **WAFv2 / Shield** | `wafv2:AssociateWebACL`, `shield:CreateProtection` | Proteções opcionais no ALB |
| **Cognito** | `cognito-idp:DescribeUserPoolClient` | Login no ALB (opcional) |
| **IAM** | `iam:CreateServiceLinkedRole` (só para `elasticloadbalancing.amazonaws.com`) | Primeira vez que a conta usa ELB |

Várias ações têm `Condition` com a tag `elbv2.k8s.aws/cluster`: o LBC só **apaga** ou **modifica** o que ele mesmo criou e marcou, a mesma ideia da policy V2 do CSI.

> ✅ Conferido em 2026-12-08: o `policy/iam_policy.json` é **idêntico** ao `docs/install/iam_policy.json` da tag `v3.6.2` do projeto `kubernetes-sigs/aws-load-balancer-controller`. Ao subir a versão do chart, **baixe o JSON da mesma versão**: versões novas costumam pedir ações novas.

## Passo 3: a role IRSA

```hcl
resource "aws_iam_role" "alb_controller" {
  name = "${var.environment}-${var.cluster_name}-alb-controller-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.eks.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.oidc_issuer_url}:sub" = "system:serviceaccount:kube-system:aws-load-balancer-controller"
          "${local.oidc_issuer_url}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "alb_controller" {
  role       = aws_iam_role.alb_controller.name
  policy_arn = aws_iam_policy.alb_controller.arn
}
```

É **o mesmo padrão** do CSI driver (doc 34, passo 2), e reaproveita o que já existia:

| Peça | De onde vem |
|------|-------------|
| `aws_iam_openid_connect_provider.eks` | Criado no doc 34. **Um OIDC provider por cluster** serve para **N roles**: uma por componente que precisa falar com a AWS |
| `local.oidc_issuer_url` | `local.tofu`, doc 34 |
| A condição `sub` | Agora aponta para o SA **do LBC**. O SA do CSI não consegue assumir esta role, e vice-versa |

| Componente | Precisa falar com a AWS? | Role IRSA |
|------------|--------------------------|-----------|
| EBS CSI driver (doc 34) | Sim: EC2 (volumes) | `...-addon-aws-ebs-csi-driver-role` |
| metrics-server (doc 36) | Não | — |
| **LBC** | **Sim: ELB + EC2** | **`...-alb-controller-role`** |

## Passo 4: o `helm_release`

```hcl
resource "helm_release" "alb_controller" {
  name       = var.alb_controller.name            # release "aws-load-balancer-controller"
  namespace  = var.alb_controller.namespace       # kube-system
  repository = var.alb_controller.repository      # https://aws.github.io/eks-charts
  chart      = var.alb_controller.chart           # aws-load-balancer-controller
  version    = var.alb_controller.chart_version   # 3.6.2

  values = [
    yamlencode({
      clusterName = aws_eks_cluster.main.name
      region      = var.aws_region
      vpcId       = module.vpc.vpc_id
      serviceAccount = {
        create = true
        name   = var.alb_controller.serviceaccount
        annotations = {
          "eks.amazonaws.com/role-arn" = aws_iam_role.alb_controller.arn
        }
      }
    })
  ]
}
```

O paralelo com o doc 35:

| `helm_release` | Linha de comando (doc 35) |
|----------------|---------------------------|
| `name` + `chart` + `repository` + `version` | `helm install aws-load-balancer-controller aws-load-balancer-controller --repo https://aws.github.io/eks-charts --version 3.6.2` |
| `namespace` | `-n kube-system` |
| `values = [yamlencode({...})]` | `-f values.yaml` |
| Mudar `values`/`version` + `tofu apply` | `helm upgrade` |
| Remover o recurso + `tofu apply` | `helm uninstall` |

| Value | Para que |
|-------|----------|
| `clusterName` | O LBC marca tudo o que cria com a tag `elbv2.k8s.aws/cluster = <nome>` e descobre as subnets marcadas para este cluster. **Obrigatório** |
| `region` e `vpcId` | Sem eles, o LBC tenta descobrir pela **metadata da EC2** (IMDS). Passar explícito evita depender do IMDS (que pode estar limitado no node) |
| `serviceAccount.create = true` | O chart cria o SA `aws-load-balancer-controller` |
| `serviceAccount.annotations` | **A ligação com a IAM**: a anotação `eks.amazonaws.com/role-arn` faz o pod receber as credenciais da role. É o que o add-on do CSI fazia com `service_account_role_arn` |

### `yamlencode` × `set`

`yamlencode` transforma um objeto HCL em YAML: fica com a cara de um `values.yaml`, com tipos certos e chaves aninhadas naturais. A alternativa `set = [{ name = "serviceAccount.annotations.eks\\.amazonaws\\.com/role-arn", value = ... }]` exige escapar cada ponto da chave.

### O que o chart cria no cluster

Renderizado localmente com `helm template` (chart 3.6.2, os mesmos values):

| Objeto | Para que |
|--------|----------|
| **Deployment** `aws-load-balancer-controller` (**2 réplicas**) | O controller em si, com `--cluster-name`, `--aws-region`, `--aws-vpc-id` |
| **ServiceAccount** (com a anotação `role-arn`) | A identidade IRSA |
| ClusterRole/Binding, Role/Binding | Permissões **do Kubernetes** (RBAC): ler Ingress, Services, Pods... |
| **IngressClass `alb`** (controller `ingress.k8s.aws/alb`) + IngressClassParams | O nome que os Ingress usam: `ingressClassName: alb` |
| Mutating/ValidatingWebhookConfiguration + Service + Secret (certificado) | Webhooks que interceptam a criação de **Pods** e **Services** (ver [ponto 4](#4-o-webhook-intercepta-os-services)) |
| **7 CRDs** (`targetgroupbindings`, `ingressclassparams`, `globalaccelerators`, `*.gateway.k8s.aws`...) | Tipos novos da API. Ficam na pasta `crds/` do chart: o `helm install` aplica, o `helm template` só mostra com `--include-crds` |

Outros padrões do chart que valem saber: `defaultTargetType: instance`, `enableServiceMutatorWebhook: true`, `replicaCount: 2`.

## Ordem de criação

```
module.vpc ──(vpc_id)──────────────────────────────────────────┐
aws_eks_cluster.main ──► OIDC provider (doc 34) ──► role ──────┼──► helm_release.alb_controller
aws_iam_policy ─────────────────────────────► attachment ──────┘          │ (depends_on)
                                                                           ▼
                                              os pods precisam de NODES ── ✗ nada no código diz isso
```

O `helm_release` espera os pods ficarem prontos (`wait = true`, até 5 min). Num apply do zero, ele pode ser criado **antes** do node group ficar pronto (ver [ponto 2](#2-o-helm_release-não-espera-os-nodes)).

## Como usar e testar

Depois do apply (com nodes no ar):

```bash
source .env
aws eks update-kubeconfig --region us-east-1 --name development-algadelivery-cluster

helm list -n kube-system                                     # aws-load-balancer-controller  deployed  3.6.2
kubectl get deploy -n kube-system aws-load-balancer-controller   # READY 2/2
kubectl get ingressclass                                     # alb   ingress.k8s.aws/alb
kubectl describe sa -n kube-system aws-load-balancer-controller | grep role-arn
kubectl logs -n kube-system deploy/aws-load-balancer-controller | tail
```

Um Ingress para o `whoami` (exemplo, não está no repositório; os Ingress reais do projeto, por host e por caminho, estão no [doc 38](38-ingress-host-path-cloudflare.md)):

```yaml
# k8s/whoami-ingress.yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: whoami
  annotations:
    alb.ingress.kubernetes.io/scheme: internet-facing   # ALB público (padrão: internal)
    alb.ingress.kubernetes.io/target-type: ip           # manda direto para o IP do pod
spec:
  ingressClassName: alb
  rules:
    - http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: whoami
                port:
                  number: 80
```

```bash
kubectl apply -f k8s/whoami.yaml -f k8s/whoami-ingress.yaml
kubectl get ingress whoami -w        # ADDRESS: k8s-default-whoami-xxxx.us-east-1.elb.amazonaws.com (~2–3 min)
curl http://$(kubectl get ingress whoami -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
aws elbv2 describe-load-balancers --query 'LoadBalancers[].[LoadBalancerName,State.Code,Scheme,DNSName]' --output table

# limpeza: SEMPRE antes do tofu destroy
kubectl delete -f k8s/whoami-ingress.yaml    # o LBC apaga o ALB, o target group e os SGs
aws elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerName'   # vazio
```

| Anotação | Valores | Efeito |
|----------|---------|--------|
| `alb.ingress.kubernetes.io/scheme` | `internal` (padrão) · `internet-facing` | ALB nas subnets privadas (só VPC) ou públicas (internet) |
| `alb.ingress.kubernetes.io/target-type` | `instance` (padrão do chart) · `ip` | `instance`: ALB → NodePort do node → kube-proxy → pod. `ip`: ALB → IP do pod direto (menos saltos; possível porque o vpc-cni dá IP da VPC aos pods) |
| `alb.ingress.kubernetes.io/group.name` | um nome | Vários Ingress no **mesmo** ALB (sem isso: 1 Ingress = 1 ALB = 1 conta) |

## Custos

| Item | Preço (`us-east-1`) |
|------|---------------------|
| Controller, role, policy | Grátis |
| **ALB** | ~US$ 0,0225/h (**~US$ 16/mês** mesmo sem tráfego) + LCU (~US$ 0,008/LCU-h) |
| NLB (Service `LoadBalancer`) | ~US$ 0,0225/h + NLCU |

```
teste de 1 h com um Ingress: ~US$ 0,03
10 Ingress sem group.name, o mês todo: ~US$ 160 (10 ALBs)
```

## Validação

| Checagem | Resultado |
|----------|-----------|
| `tofu fmt -check -recursive` | ✅ |
| `tofu validate -var-file=dev.tfvars` | ✅ |
| `policy/iam_policy.json` × upstream `v3.6.2` | ✅ idêntico |
| Chart `3.6.2` (`helm show chart`) | ✅ `appVersion: v3.6.2`; o mais novo hoje é o `3.7.1` |
| `helm template` com os mesmos values | ✅ SA anotado, `--cluster-name/--aws-region/--aws-vpc-id`, IngressClass `alb`, 2 réplicas |
| Tags de descoberta nas subnets | ❌ ausentes ([ponto 1](#1-faltam-as-tags-de-descoberta-nas-subnets)) |
| `apply` | ⏸️ não aplicado |

## ⚠️ Pontos de atenção

### 1. Faltam as tags de descoberta nas subnets

Para saber **onde** colocar o ALB, o LBC procura subnets com tags:

| Tag | Em quais subnets | Para |
|-----|------------------|------|
| `kubernetes.io/role/elb = 1` | **Públicas** (`pub-public-a/b/c`) | ALB/NLB `internet-facing` |
| `kubernetes.io/role/internal-elb = 1` | **Privadas** (`pvt-cluster-a/b/c`) | ALB/NLB `internal` |

O `modules/vpc` hoje só põe `Name` + `common_tags`. Sem essas tags, o Ingress fica sem `ADDRESS` e o `kubectl describe ingress` mostra `couldn't auto-discover subnets: unable to resolve at least one subnet`. Duas saídas:

```hcl
# modules/vpc/main.tofu: subnets públicas
tags = merge(var.common_tags, {
  Name                     = "${var.context_name}-pub-${each.value.group}-${each.value.az}"
  "kubernetes.io/role/elb" = "1"
})
```

ou, por Ingress, `alb.ingress.kubernetes.io/subnets: subnet-aaa,subnet-bbb` (frágil: os IDs mudam a cada destroy).

### 2. O `helm_release` não espera os nodes

O provider helm instala e **espera** os pods ficarem prontos (`wait = true`, `timeout = 300` s). Sem nodes, os 2 pods ficam `Pending` e o apply falha com `context deadline exceeded`: o mesmo problema do coredns (doc 33) e do metrics-server (doc 36). A correção:

```hcl
depends_on = [aws_eks_node_group.default]   # e o vpc-cni pronto, para os pods terem IP
```

Os `depends_on` atuais (`attachment`, `role`, `policy`) são quase todos redundantes: a `role` já é referenciada nos values. Só o **attachment** precisa estar lá (ninguém o referencia; sem ele, o `-target` deixaria a role sem policy, doc 34, ponto 1).

### 3. Destroy com ALB vivo deixa órfãos

O ALB, os target groups e os SGs `k8s-*` são criados **pelo controller**, não pelo OpenTofu. Se o `tofu destroy` apagar o controller (ou o cluster) com um Ingress ainda existindo, ninguém apaga o ALB. Ele fica nas subnets públicas cobrando, e o SG dele **trava a exclusão da VPC**: o mesmo `DependencyViolation` do doc 33. Antes de destruir:

```bash
kubectl delete ingress --all -A
kubectl get svc -A --field-selector spec.type=LoadBalancer    # apague os que aparecerem
aws elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerName'   # vazio
tofu destroy -var-file=dev.tfvars
```

### 4. O webhook intercepta os Services

Com `enableServiceMutatorWebhook: true`, o LBC registra um webhook que é chamado em **toda criação de Service** do cluster. Se os pods do controller não estiverem rodando (sem nodes, crash), **qualquer** `kubectl apply` de Service falha com `failed calling webhook "mservice.elbv2.k8s.aws"`. Vale também na ordem do destroy: apagar o controller antes de outras coisas pode travar a remoção.

### 5. Nome da policy fixo

Nomes de policy IAM são **únicos na conta**. `AWSLoadBalancerControllerIAMPolicy` igual em dev e prod: o apply do segundo ambiente falha com `EntityAlreadyExists`. Prefixe: `"${var.environment}-${var.cluster_name}-alb-controller-policy"` (o padrão da role). E siga uma convenção nos nomes de campo: `policyName` (camelCase) destoa de `chart_version`, `serviceaccount`.

### 6. Versões andam juntas

O chart `3.6.2` e o `policy/iam_policy.json` da `v3.6.2` precisam subir **juntos** (o mais novo hoje é o `3.7.1`). E o provider helm está fixo em `3.3.0`, enquanto os outros usam `~>`.

### 7. Providers helm e kubernetes no mesmo root

O mesmo risco do [doc 33, ponto 6](33-eks-addons.md#6-provider-kubernetes-no-mesmo-root-module-do-cluster): os dois leem o endpoint e o token de um cluster criado na mesma execução. Sem cluster, `import` e alguns `plan` quebram; no apply do zero, o token pode expirar durante a criação do cluster.

### 8. Duas réplicas, um node

O chart sobe 2 réplicas para ter alta disponibilidade, mas o node group tem `desired_size = 1`: as duas ficam no mesmo node, e se ele cair, as duas caem juntas. E no Free Plan (doc 36), cada ALB criado consome créditos.

## Pegadinhas

- **`ingressClassName: alb`**, não a anotação antiga `kubernetes.io/ingress.class: alb` (descontinuada).
- **`scheme` padrão é `internal`**: sem a anotação `internet-facing`, o ALB nasce nas subnets privadas e o `curl` de casa não chega.
- **ALB leva 2–3 min** para ficar `active`, e o DNS dele mais um pouco para resolver. `kubectl get ingress -w`.
- **Health check**: o target group testa `/` na porta do pod. App que responde 404 em `/` fica `unhealthy` → `alb.ingress.kubernetes.io/healthcheck-path`.
- **Service `LoadBalancer`**: sem o LBC, quem atende é o controller antigo embutido no Kubernetes (Classic LB). Com o LBC e o webhook ligado (`enableServiceMutatorWebhook: true`), os Services `LoadBalancer` **novos** recebem `loadBalancerClass: service.k8s.aws/nlb` automaticamente e viram **NLB**. Services criados antes do LBC continuam com o controller antigo.
