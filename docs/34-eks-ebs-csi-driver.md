# 34. EKS: EBS CSI Driver, IRSA e StorageClass (volumes persistentes)

> 📦 **Atualização (doc 40):** este código agora vive em `modules/eks/`; na raiz fica só a chamada `module "eks"` e os endereços ganharam o prefixo `module.eks.`. Ver [40-modulos-eks-acm.md](40-modulos-eks-acm.md).

Visão geral: [ARQUITETURA.md](ARQUITETURA.md) · Cluster: [30-eks.md](30-eks.md) · Nodes: [32-eks-node-group.md](32-eks-node-group.md) · Add-ons: [33-eks-addons.md](33-eks-addons.md) · Comandos: [31-comandos.md](31-comandos.md#ebs-csi-driver-e-volumes-doc-34)

> 💲 O add-on e o OIDC provider são grátis. Paga-se o **EBS** de cada volume criado (gp3: US$ 0,08/GB-mês). Volumes esquecidos continuam cobrando **depois** do destroy do cluster (ver [ponto 5](#5-ebs-órfãos-no-destroy)).

## Para que serve

Um pod é **descartável**: quando ele morre (deploy novo, node SPOT tomado, `kubectl delete`), tudo o que gravou no próprio disco some junto. Para um banco, uma fila ou uploads, isso não serve.

A solução é um **volume persistente**: um disco **EBS** que existe fora do pod e é "plugado" no node onde o pod estiver rodando.

Analogia da cozinha (docs 30–33): o cozinheiro (pod) pode ser trocado a qualquer hora, mas a **geladeira** (EBS) continua lá com o estoque. Quem busca a geladeira certa e a liga na bancada do cozinheiro novo é o **CSI driver**.

## Os conceitos em cadeia

| Peça | O que é | Analogia | Quem cria |
|------|---------|----------|-----------|
| **PVC** (PersistentVolumeClaim) | O **pedido**: "quero 1 GiB, leitura e escrita por um node" | O pedido no balcão | Você (`k8s/pvc-demo.yaml`) |
| **StorageClass** | O **cardápio**: tipo de disco, criptografia, quando criar, o que fazer ao apagar | O cardápio da casa | O OpenTofu (`kubernetes_storage_class_v1.gp3`) |
| **CSI driver** | O programa que conversa com a **API do EC2** para criar, anexar e apagar EBS | O garçom que vai à cozinha | Add-on `aws-ebs-csi-driver` |
| **PV** (PersistentVolume) | O **volume real** já criado (um `vol-...` na AWS), ligado ao PVC | O prato pronto | O CSI driver, automaticamente |

```
kubectl apply -f k8s/pvc-demo.yaml
        │
        ▼
PVC "dados-demo" (1Gi, storageClassName: gp3) ── Pending (espera o pod: WaitForFirstConsumer)
        │  o Pod "dados-demo" é agendado no node da AZ us-east-1b
        ▼
StorageClass gp3 ──► CSI controller (pod no kube-system, com a role IAM)
                          │ ec2:CreateVolume (gp3, 1 GiB, criptografado, us-east-1b)
                          │ ec2:AttachVolume (no node do pod)
                          ▼
                     PV pvc-xxxx ◄──► vol-0abc... (EBS)
                          │
                          ▼  CSI node (DaemonSet) formata ext4 e monta
                     Pod: /dados/registro.txt
```

O driver tem duas partes: o **controller** (Deployment, fala com a API da AWS) e o **node** (DaemonSet `ebs-csi-node`, formata e monta o disco em cada node).

## Por que o driver precisa de IAM (e o que é IRSA)

Quem chama `ec2:CreateVolume` é um **pod**. Pods não têm credencial AWS. Três opções:

| Opção | Como | Problema |
|-------|------|----------|
| Usar a role do **node** (doc 32) | Dar `ec2:CreateVolume` à role das EC2 | **Todo** pod do node herdaria a permissão de criar e apagar discos |
| **IRSA** (IAM Roles for Service Accounts), o do projeto | Uma role que **só** o service account `ebs-csi-controller-sa` consegue assumir | Exige um OIDC provider no IAM |
| **Pod Identity** (`eks-pod-identity-agent`) | O mesmo resultado, mais novo, sem OIDC | Exige mais um add-on |

O IRSA funciona assim:

```
1. O cluster EKS tem um emissor OIDC (https://oidc.eks.us-east-1.amazonaws.com/id/ABC123)
   que assina tokens para cada service account.

2. aws_iam_openid_connect_provider.eks   → o IAM passa a CONFIAR nesse emissor

3. aws_iam_role.eks_addon_csi_driver     → "quem pode me assumir": só tokens desse emissor
     sub = system:serviceaccount:kube-system:ebs-csi-controller-sa       (QUEM)
     aud = sts.amazonaws.com                                             (PARA QUÊ)

4. aws_eks_addon.csi_driver (service_account_role_arn) → o EKS anota o service account:
     eks.amazonaws.com/role-arn: arn:aws:iam::<conta>:role/development-algadelivery-addon-aws-ebs-csi-driver-role

5. O pod do controller troca o token do Kubernetes por credenciais temporárias:
     sts:AssumeRoleWithWebIdentity → AccessKey/SecretKey/SessionToken (~1 h, renovadas sozinhas)
```

## O que foi criado

```
eks_addons.tofu (+)
├── data.tls_certificate.oidc                       ← lê o certificado do emissor OIDC
├── aws_iam_openid_connect_provider.eks             ← o IAM confia no OIDC do cluster
├── aws_iam_role.eks_addon_csi_driver               ← a role que só o SA do driver assume
├── aws_iam_role_policy_attachment.eks_addon_csi_driver   ← AmazonEBSCSIDriverPolicyV2
└── aws_eks_addon.csi_driver                        ← o add-on aws-ebs-csi-driver

eks_storage_class.tofu (novo)
├── kubernetes_storage_class_v1.gp3                 ← StorageClass gp3 (default do cluster)
└── kubernetes_annotations.gp2_not_default          ← tira a gp2 de default

providers.tofu ← + provider hashicorp/kubernetes ~> 3.5 (conectado ao cluster)
data.tofu      ← + data.aws_eks_cluster_auth.main (token para o provider kubernetes)
local.tofu     ← + oidc_issuer_url (o emissor sem "https://")
variables.tofu ← + eks_addon_csi_driver (object)
k8s/pvc-demo.yaml ← PVC 1Gi na gp3 + Pod que grava em /dados
```

São **4 recursos AWS** + **2 recursos Kubernetes** + 2 data sources.

## Passo 1: a variável `eks_addon_csi_driver`

```hcl
variable "eks_addon_csi_driver" {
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
```

| Campo | Valor | Onde é usado |
|-------|-------|--------------|
| `version` | `v1.67.2-eksbuild.1` | `addon_version` (ver [ponto 2](#2-versão-fixa-antiga)) |
| `name` | `aws-ebs-csi-driver` | `addon_name` e o nome da role |
| `serviceaccount` | `ebs-csi-controller-sa` | Condição `sub` da role: **tem que ser** o nome que o add-on cria |
| `namespace` | `kube-system` | Condição `sub` da role |
| `iam_policy_arn` | `AmazonEBSCSIDriverPolicyV2` | Policy anexada à role (passo 3) |

Um `object` agrupa o que só faz sentido junto (doc 06): trocar o nome do service account sem trocar a condição da role quebraria o IRSA.

## Passo 2: o OIDC provider e a role (IRSA)

```hcl
data "tls_certificate" "oidc" {
  url = aws_eks_cluster.main.identity[0].oidc[0].issuer
}

resource "aws_iam_openid_connect_provider" "eks" {
  url             = aws_eks_cluster.main.identity[0].oidc[0].issuer
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = [data.tls_certificate.oidc.certificates[0].sha1_fingerprint]
}

# local.tofu
oidc_issuer_url = replace(aws_eks_cluster.main.identity[0].oidc[0].issuer, "https://", "")

resource "aws_iam_role" "eks_addon_csi_driver" {
  name = "${var.environment}-${var.cluster_name}-addon-${var.eks_addon_csi_driver.name}-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.eks.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.oidc_issuer_url}:sub" = "system:serviceaccount:kube-system:ebs-csi-controller-sa"
          "${local.oidc_issuer_url}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
}
```

| Peça | O que faz | Por quê |
|------|-----------|---------|
| `identity[0].oidc[0].issuer` | A URL do emissor OIDC do cluster | Todo cluster EKS tem um; é único por cluster |
| `data "tls_certificate"` | Baixa o certificado HTTPS do emissor | Fornece o `sha1_fingerprint` para o `thumbprint_list` |
| `client_id_list = ["sts.amazonaws.com"]` | Quem pode usar os tokens do emissor | O STS é quem troca o token por credencial |
| `Principal.Federated` | A role confia no **OIDC provider**, não num serviço AWS | Diferente das roles dos docs 30 e 32 (`Service = ...`) |
| `sts:AssumeRoleWithWebIdentity` | Assumir a role com um token web (JWT) | É o que o SDK do pod faz sozinho |
| `:sub` | **Qual** service account pode assumir | Sem isso, **qualquer** pod do cluster assumiria a role |
| `:aud` | Para qual público o token foi emitido | Defesa extra: só tokens feitos para o STS |
| `replace(..., "https://", "")` | `oidc.eks.us-east-1.amazonaws.com/id/ABC123` | As chaves de condição do IAM usam o emissor **sem** o esquema |
| `"${...}:sub"` como **chave** | Chave de map calculada | Em HCL, uma chave com interpolação precisa estar entre aspas |

## Passo 3: a policy e o add-on

```hcl
resource "aws_iam_role_policy_attachment" "eks_addon_csi_driver" {
  role       = aws_iam_role.eks_addon_csi_driver.name
  policy_arn = var.eks_addon_csi_driver.iam_policy_arn
}

resource "aws_eks_addon" "csi_driver" {
  cluster_name             = aws_eks_cluster.main.name
  addon_name               = var.eks_addon_csi_driver.name
  addon_version            = var.eks_addon_csi_driver.version
  service_account_role_arn = aws_iam_role.eks_addon_csi_driver.arn
}
```

| Policy | Escopo | Quando usar |
|--------|--------|-------------|
| **`AmazonEBSCSIDriverPolicyV2`** (a do projeto) | Só mexe em volumes e snapshots com a tag **`ebs.csi.aws.com/cluster = true`** (que o próprio driver coloca), mais volumes antigos do plugin in-tree | Recomendado: o driver não consegue apagar um EBS que não criou |
| `service-role/AmazonEBSCSIDriverPolicy` (clássica) | Mais ampla | Clusters antigos ou volumes criados por fora |

`service_account_role_arn` faz o EKS anotar o service account `ebs-csi-controller-sa` com a role. Sem isso, o driver sobe mas cada `CreateVolume` falha com `UnauthorizedOperation`.

## Passo 4: o provider kubernetes

A StorageClass é um objeto **do Kubernetes**, não da AWS. Para criá-la pelo OpenTofu é preciso um segundo provider, que fala com a API do cluster:

```hcl
# providers.tofu
kubernetes = {
  source  = "hashicorp/kubernetes"
  version = "~> 3.5"
}

provider "kubernetes" {
  host                   = aws_eks_cluster.main.endpoint
  cluster_ca_certificate = base64decode(aws_eks_cluster.main.certificate_authority[0].data)
  token                  = data.aws_eks_cluster_auth.main.token
}

# data.tofu
data "aws_eks_cluster_auth" "main" {
  name = aws_eks_cluster.main.name
}
```

| Argumento | O que é | Detalhe |
|-----------|---------|---------|
| `host` | URL da API do cluster | O mesmo endpoint do `kubectl` |
| `cluster_ca_certificate` | O certificado da CA do cluster | Vem em base64 da AWS → `base64decode` |
| `token` | Token de acesso, gerado com **as suas credenciais IAM** (`.env`) | Vale ~15 min. Você é admin porque criou o cluster (doc 30) |

> Provider novo = `tofu init -upgrade -var-file=dev.tfvars` (sem isso: `Inconsistent dependency lock file`, doc 33).

## Passo 5: a StorageClass gp3

```hcl
resource "kubernetes_storage_class_v1" "gp3" {
  metadata {
    name        = "gp3"
    annotations = { "storageclass.kubernetes.io/is-default-class" = "true" }
  }
  storage_provisioner    = "ebs.csi.aws.com"
  volume_binding_mode    = "WaitForFirstConsumer"
  reclaim_policy         = "Delete"
  allow_volume_expansion = true
  parameters = {
    type      = "gp3"
    encrypted = "true"
    fsType    = "ext4"
  }
  depends_on = [aws_eks_addon.csi_driver]
}

resource "kubernetes_annotations" "gp2_not_default" {
  api_version = "storage.k8s.io/v1"
  kind        = "StorageClass"
  force       = true
  metadata { name = "gp2" }
  annotations = { "storageclass.kubernetes.io/is-default-class" = "false" }
}
```

| Argumento | Valor | Por quê |
|-----------|-------|---------|
| `is-default-class = "true"` | gp3 é a padrão | Um PVC **sem** `storageClassName` usa a gp3. Só pode haver **uma** default |
| `storage_provisioner` | `ebs.csi.aws.com` | Quem atende os pedidos: o CSI driver. A antiga gp2 usa `kubernetes.io/aws-ebs` (plugin in-tree, descontinuado) |
| `volume_binding_mode` | `WaitForFirstConsumer` | Um EBS vive em **uma AZ**. Esperar o pod ser agendado garante que o disco nasça na AZ do node. Com `Immediate`, o disco podia nascer em `1a` e o pod em `1c`: nunca montaria |
| `reclaim_policy` | `Delete` | Apagou o PVC → o EBS é apagado. `Retain` guarda o disco (seguro para produção, mas fica órfão e cobrando) |
| `allow_volume_expansion` | `true` | Aumentar o PVC (1Gi → 5Gi) aumenta o EBS sem recriar. Diminuir nunca |
| `type = gp3` | Disco SSD de uso geral | Mais barato que o gp2 (US$ 0,08 × 0,10/GB-mês) e com 3000 IOPS fixos, mesmo em disco pequeno |
| `encrypted = "true"` | Criptografado com a chave `aws/ebs` | Sem custo extra; boa prática |
| `fsType = ext4` | Sistema de arquivos | O driver formata na primeira montagem |
| `kubernetes_annotations` + `force` | Edita **só uma anotação** de um objeto que o OpenTofu não criou | `force = true` assume a posse desse campo, mesmo que outro "dono" (o EKS) o tenha escrito |

## O plan real (dev)

```bash
tofu plan -var-file=dev.tfvars -target=module.vpc -target=aws_eks_node_group.default \
  -target=aws_eks_addon.main -target=aws_eks_addon.csi_driver \
  -target=kubernetes_storage_class_v1.gp3 -target=kubernetes_annotations.gp2_not_default
```

```
  # data.tls_certificate.oidc will be read during apply
  # aws_eks_addon.csi_driver will be created
  # aws_iam_openid_connect_provider.eks will be created
  # aws_iam_role.eks_addon_csi_driver will be created
  # kubernetes_annotations.gp2_not_default will be created
  # kubernetes_storage_class_v1.gp3 will be created
  ...
Plan: 47 to add, 0 to change, 0 to destroy.
```

47 = 42 do doc 33 + 5. Falta um: **o `aws_iam_role_policy_attachment.eks_addon_csi_driver` não está no plan**. O `-target` puxa o que o alvo **referencia** (o add-on referencia a role), mas o attachment referencia a role, não o contrário: ninguém depende dele. Com esse comando, a role nasceria **sem policy** e o driver falharia em todo `CreateVolume`. Ver [ponto 1](#1-o-attachment-fica-de-fora-com--target-e-o-add-on-não-espera-os-nodes). Sem `-target`, ele entra normalmente. Plan rodado em 2026-12-05, **não aplicado**.

## Como testar

```bash
source .env
aws eks update-kubeconfig --region us-east-1 --name development-algadelivery-cluster

# o driver e a identidade
kubectl get pods -n kube-system -l app.kubernetes.io/name=aws-ebs-csi-driver   # ebs-csi-controller (2) + ebs-csi-node (1 por node)
kubectl describe sa ebs-csi-controller-sa -n kube-system | grep role-arn      # eks.amazonaws.com/role-arn: ...csi-driver-role
kubectl get sc                                                                  # gp3 (default) ebs.csi.aws.com · WaitForFirstConsumer

# volume de ponta a ponta
kubectl apply -f k8s/pvc-demo.yaml
kubectl get pvc dados-demo -w        # Pending → Bound (quando o pod é agendado)
kubectl get pv                       # pvc-xxxx  1Gi  RWO  Delete  Bound  default/dados-demo  gp3
kubectl exec dados-demo -- cat /dados/registro.txt

# o dado sobrevive ao pod
kubectl delete pod dados-demo
kubectl apply -f k8s/pvc-demo.yaml   # recria só o pod (o PVC já existe)
kubectl exec dados-demo -- cat /dados/registro.txt   # 2 linhas: a antiga e a nova

# na AWS
aws ec2 describe-volumes --filters Name=tag:ebs.csi.aws.com/cluster,Values=true \
  --query 'Volumes[].{id:VolumeId,az:AvailabilityZone,size:Size,type:VolumeType,state:State,enc:Encrypted}'

# limpeza (Delete: o EBS some junto)
kubectl delete -f k8s/pvc-demo.yaml
```

## Custos

| Item | Preço (`us-east-1`) |
|------|---------------------|
| Add-on, OIDC provider, role | Grátis |
| EBS **gp3** | US$ 0,08/GB-mês (3000 IOPS e 125 MB/s inclusos) |
| EBS gp2 (comparação) | US$ 0,10/GB-mês, IOPS proporcional ao tamanho |
| Snapshots | US$ 0,05/GB-mês |

```
PVC de 1 GiB do teste por 1 hora:  ~US$ 0,0001
PVC de 20 GiB esquecido o mês todo: US$ 1,60 (e continua depois do destroy, ponto 5)
```

## Validação

| Checagem | Resultado |
|----------|-----------|
| `tofu validate -var-file=dev.tfvars` | ✅ |
| `tofu fmt -check -recursive` | ❌ `eks_addons.tofu`, `local.tofu`, `variables.tofu` (alinhamento; `tofu fmt -recursive` resolve) |
| `tofu plan` com `-target` | ✅ 47 to add · ⚠️ sem o policy attachment (ponto 1) |
| Versões (`DescribeAddonVersions`, k8s 1.37) | `v1.67.2-eksbuild.1` existe; padrão `v1.69.0-eksbuild.1` |
| `AmazonEBSCSIDriverPolicyV2` (`GetPolicy`) | ✅ existe; limitada à tag `ebs.csi.aws.com/cluster` |
| `apply` | ⏸️ não aplicado |

## ⚠️ Pontos de atenção

### 1. O attachment fica de fora com `-target`, e o add-on não espera os nodes

Duas ordens que nada no código declara:
- a **policy** precisa estar anexada antes do driver tentar criar volumes;
- o **controller** é um Deployment: sem nodes, o add-on fica `DEGRADED`, igual ao `coredns` (doc 33).

```hcl
resource "aws_eks_addon" "csi_driver" {
  ...
  depends_on = [
    aws_iam_role_policy_attachment.eks_addon_csi_driver,   # puxa o attachment até com -target
    aws_eks_node_group.default,                            # só instala com nodes
  ]
}
```

O `depends_on = [aws_iam_role.eks_addon_csi_driver]` do attachment é redundante: o `role = ...name` já cria essa dependência.

### 2. Versão fixa antiga

`v1.67.2-eksbuild.1` funciona no 1.37, mas a padrão é `v1.69.0-eksbuild.1`. O driver recebe correções com frequência; prefira a padrão.

### 3. Provider kubernetes no mesmo root module

O mesmo problema do [doc 33, ponto 6](33-eks-addons.md#6-provider-kubernetes-no-mesmo-root-module-do-cluster). Num apply do zero, o OpenTofu cria o cluster e, **na mesma execução**, tenta criar a StorageClass com um provider que só agora tem endpoint e token. Normalmente funciona, mas:
- o token vale ~15 min, e o cluster leva ~12 para subir;
- sem o cluster, `import` e alguns `plan` quebram;
- se o cluster for recriado, o provider aponta para o antigo durante o plan.

O mais seguro é aplicar em duas etapas (`-target=aws_eks_cluster.main` primeiro) ou mover os `kubernetes_*` para outro root module.

### 4. A gp2 pode nem existir

Em clusters EKS criados a partir do Kubernetes 1.30, a AWS **não marca mais** a gp2 como default. E com `bootstrap_self_managed_addons = false` (doc 33), a StorageClass gp2 pode nem ser criada. O `kubernetes_annotations` falha se o objeto não existir. Confira no primeiro apply:

```bash
kubectl get sc
```

Se a gp2 não aparecer ou já não for `(default)`, o recurso `gp2_not_default` pode ser removido.

### 5. EBS órfãos no destroy

Os volumes são criados pelo **driver**, não pelo OpenTofu. O state não sabe deles. Se o `tofu destroy` apagar o cluster com PVCs vivos, o driver morre antes de apagar os discos, e os EBS ficam na conta cobrando. Antes de destruir:

```bash
kubectl delete pvc --all -A           # o driver apaga os EBS (reclaim Delete)
aws ec2 describe-volumes --filters Name=tag:ebs.csi.aws.com/cluster,Values=true   # deve voltar vazio
tofu destroy -var-file=dev.tfvars
```

### 6. `fmt` pendente

`tofu fmt -recursive` antes do commit (alinhamento de `=` em `eks_addons.tofu`, `local.tofu` e `variables.tofu`).

### 7. Nomes e tags fora do padrão

A role se chama `development-algadelivery-addon-aws-ebs-csi-driver-role`, mas a tag `Name` é `development-role-eks-addon-aws-ebs-csi-driver`. O padrão do projeto é tag `Name` = nome do recurso.

### 8. Thumbprint do OIDC

Para os emissores OIDC do EKS, o IAM valida o certificado pela própria lista de CAs e **ignora** o thumbprint. O `data "tls_certificate"` fica por compatibilidade (e o argumento é opcional no provider aws 6.x).

## Pegadinhas

- **PVC `Pending`** com `WaitForFirstConsumer` é **normal** até um pod usá-lo. `kubectl describe pvc` mostra `waiting for first consumer to be created before binding`.
- **EBS é de uma AZ só.** Se o pod for reagendado num node de outra AZ (o SPOT do doc 32 pode tirar o único node de `1b` e criar outro em `1c`), ele fica `Pending` com `volume node affinity conflict`. Com 1 node, isso acontece; com nodes em todas as AZs, o scheduler acha um na AZ certa.
- **`ReadWriteOnce`** = um **node** por vez. Dois pods em nodes diferentes não montam o mesmo EBS (para isso existe o EFS, com o driver `aws-efs-csi-driver`).
- **`UnauthorizedOperation` no `kubectl describe pvc`** = a role sem policy (ponto 1) ou o service account sem a anotação.
- **Nome do service account**: o add-on cria `ebs-csi-controller-sa`. Se a condição `sub` da role tiver outro nome, o `AssumeRoleWithWebIdentity` falha com `AccessDenied`.
