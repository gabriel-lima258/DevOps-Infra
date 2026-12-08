# 32. EKS: o managed node group (onde os pods rodam)

> 📦 **Atualização (doc 40):** este código agora vive em `modules/eks/`; na raiz fica só a chamada `module "eks"` e os endereços ganharam o prefixo `module.eks.`. Ver [40-modulos-eks-acm.md](40-modulos-eks-acm.md).

Visão geral: [ARQUITETURA.md](ARQUITETURA.md) · Control plane: [30-eks.md](30-eks.md) · Loops: [13-loops-for-each-e-for.md](13-loops-for-each-e-for.md) · Lifecycle: [25-lifecycle.md](25-lifecycle.md) · Comandos: [31-comandos.md](31-comandos.md#eks-node-group-doc-32)

> 💲 Os nodes são **EC2 normais** cobradas por hora, **somadas** aos US$ 0,10/h do cluster e ao NAT. Suba, teste e destrua no mesmo dia (ver [custos](#custos)).

## Para que serve

O doc 30 criou só o **control plane** (o "cérebro"). Sem máquinas, qualquer pod fica `Pending` com `no nodes available to schedule pods`. Este doc adiciona os **nodes**: as EC2 onde os containers rodam de verdade.

Analogia da cozinha (doc 30): o gerente já existia; agora chegaram os **fogões**.

Existem 3 jeitos de dar nodes a um EKS:

| Opção | Quem cuida das EC2 | Quando usar |
|-------|--------------------|-------------|
| **Managed node group** (o do projeto) | A AWS cria um Auto Scaling Group, escolhe a AMI, troca os nodes no upgrade | Padrão para começar: você só diz tipo, quantidade e AMI |
| Fargate | Ninguém vê EC2: um pod = uma micro-VM | Cargas pequenas e isoladas; sem DaemonSet |
| Auto Mode | A AWS escolhe até o tipo de instância | Menos controle, mais caro por node |

## O que foi criado

Arquivo novo na raiz, ao lado do `eks.tofu` (ainda sem módulo, ver [doc 30, ponto 2](30-eks.md#2-eks-fora-de-um-módulo)):

```
eks_nodegroup.tofu
├── aws_iam_role.node_group                       ← a "identidade" das EC2 dos nodes
├── aws_iam_role_policy_attachment.node_group_role_attachment  (for_each × 3 policies)
└── aws_eks_node_group.default                    ← o grupo de nodes (ASG gerenciado)

variables.tofu  ← + 9 variáveis eks_node_* (nome, escala, tipos, SPOT, AMI, disco, labels, policies)
example.tfvars  ← + os mesmos valores (dev/prod.tfvars também, fora do git)
k8s/whoami.yaml ← app de teste (Deployment 2 réplicas + Service) para provar que os nodes funcionam
```

São **5 recursos** (1 role + 3 attachments + 1 node group). Ordem de criação:

```
aws_iam_role.node_group ──► attachments (×3) ──(depends_on)──┐
aws_eks_cluster.main (doc 30) ──(name)───────────────────────┼──► aws_eks_node_group.default
module.vpc (subnets cluster) ──(ids)─────────────────────────┘
```

## Passo 1: a IAM role dos nodes

```hcl
resource "aws_iam_role" "node_group" {
  name = "${var.environment}-${var.cluster_name}-ng-role"   # development-algadelivery-ng-role

  assume_role_policy = jsonencode({
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
    Version = "2012-10-17"
  })
}

resource "aws_iam_role_policy_attachment" "node_group_role_attachment" {
  for_each   = toset(var.eks_node_role_policy_arns)
  policy_arn = each.value
  role       = aws_iam_role.node_group.name
}
```

| Peça | O que faz | Por quê |
|------|-----------|---------|
| `Principal = ec2.amazonaws.com` | Quem "veste" a role: as **EC2** | Diferente do doc 30 (lá era `eks.amazonaws.com`): aqui quem age são as máquinas |
| `AmazonEKSWorkerNodePolicy` | Deixa o kubelet se registrar no cluster e descrever EC2 | Sem ela o node sobe mas nunca aparece no `kubectl get nodes` |
| `AmazonEKS_CNI_Policy` | Deixa o plugin de rede (VPC CNI) criar ENIs e pegar IPs da VPC | No EKS **cada pod ganha um IP da subnet**: quem distribui é o CNI |
| `AmazonEC2ContainerRegistryReadOnly` | Ler imagens do ECR | Para baixar imagens privadas e as do próprio EKS (addons) |
| `for_each = toset(...)` | Um attachment por ARN da lista | A chave é o próprio ARN: tirar um da lista apaga só aquele (doc 13) |

## Passo 2: o node group

```hcl
resource "aws_eks_node_group" "default" {
  cluster_name    = aws_eks_cluster.main.name
  node_group_name = var.eks_node_group_name              # algadelivery-ng-default
  node_role_arn   = aws_iam_role.node_group.arn
  subnet_ids      = module.vpc.subnet_pvt_ids["cluster"]

  capacity_type  = var.eks_node_group_capacity_type      # ON_DEMAND (era SPOT)
  instance_types = var.eks_node_group_instance_types     # ["c7i-flex.large"] (era t3.medium, ver ponto 7)
  ami_type       = var.eks_node_group_ami_type           # BOTTLEROCKET_x86_64
  disk_size      = var.eks_node_group_disk_size          # 40

  scaling_config {
    desired_size = var.eks_node_group_scaling.desired_size   # 1
    max_size     = var.eks_node_group_scaling.max_size       # 2
    min_size     = var.eks_node_group_scaling.min_size       # 1
  }

  update_config {
    max_unavailable = var.eks_node_group_max_unavailable     # 1
  }

  labels = var.eks_node_group_labels

  tags = merge(local.common_tags, {
    "Name" = "${var.environment}-${var.cluster_name}-node-group"
  })

  depends_on = [aws_iam_role_policy_attachment.node_group_role_attachment]
}
```

| Argumento | O que faz | Detalhe |
|-----------|-----------|---------|
| `cluster_name` | Em qual cluster os nodes entram | Referência ao `aws_eks_cluster.main`: o node group só é criado depois do cluster `ACTIVE` |
| `subnet_ids` | Onde as EC2 nascem | As 3 subnets **cluster** (privadas, a/b/c). Para baixar imagens elas saem pelo **NAT** (doc 15): sem NAT, os nodes ficam `NotReady`/`ImagePullBackOff` |
| `capacity_type` | `ON_DEMAND` ou `SPOT` | **SPOT** = capacidade ociosa da AWS com ~60–70% de desconto, mas a AWS pode tomar a máquina com 2 min de aviso. Ótimo para estudo e dev |
| `instance_types` | Tipos de EC2 aceitos | `c7i-flex.large` (2 vCPU, 4 GiB; antes `t3.medium`, recusado no Free Plan, [ponto 7](#7-conta-no-free-plan-só-tipos-free-tier-eligible)). Lista: com SPOT, quanto mais tipos, menor a chance de faltar capacidade (ver [ponto 5](#5-spot-com-um-tipo-só)) |
| `ami_type` | O sistema operacional dos nodes | `BOTTLEROCKET_x86_64`: SO da AWS feito **só para containers** (mínimo, sem SSH/pacotes, sistema read-only, atualiza por imagem). Outras opções: `AL2023_x86_64_STANDARD`, `AL2023_ARM_64_STANDARD`, `BOTTLEROCKET_ARM_64` |
| `disk_size` | Disco (GiB) de cada node | 40 GiB: guarda as imagens dos containers. Só funciona **sem** launch template |
| `scaling_config` | Mínimo, desejado e máximo de nodes | O ASG mantém `desired_size`. `max_size` é o teto para um autoscaler futuro (Cluster Autoscaler/Karpenter); hoje nada sobe sozinho |
| `update_config.max_unavailable` | Quantos nodes podem sair ao mesmo tempo num update (troca de AMI/versão) | 1: troca um por vez (os pods migram para o outro) |
| `labels` | Labels **do Kubernetes** em cada node | Viram `kubectl get nodes --show-labels`; servem para `nodeSelector`/afinidade nos pods. Não confundir com `tags` (AWS) |
| `tags` | Tags **da AWS** no node group | `common_tags` + `Name` (doc 18, `merge`) |
| `depends_on` | Policies anexadas **antes** de criar e retiradas **depois** de apagar | Sem isso o destroy pode tirar a permissão primeiro, e o EKS não consegue apagar as EC2 e as ENIs dos pods (ficam órfãs) |

## Passo 3: as variáveis

| Variável | Tipo | Default | No `.tfvars` |
|----------|------|---------|--------------|
| `eks_node_group_name` | `string` | `algadelivery-ng-default` | ✅ igual |
| `eks_node_group_scaling` | `object({desired_size, max_size, min_size})` | `1 / 2 / 1` | ✅ igual |
| `eks_node_group_max_unavailable` | `number` | `1` | ✅ |
| `eks_node_group_instance_types` | `list(string)` | `["c7i-flex.large"]` (era `t3.medium`) | ✅ |
| `eks_node_group_capacity_type` | `string` | `ON_DEMAND` (era `SPOT`) | ✅ |
| `eks_node_group_ami_type` | `string` | `BOTTLEROCKET_x86_64` | ✅ |
| `eks_node_group_disk_size` | `number` | `40` | ✅ |
| `eks_node_group_labels` | `map(string)` | `environment = development`, `team = delivery` | ✅ (⚠️ também no `prod.tfvars`, ver [ponto 3](#3-label-environment--development-fixo)) |
| `eks_node_role_policy_arns` | `list(string)` | as 3 policies do passo 1 | ✅ |

`eks_node_group_scaling` é um `object` (doc 06): as três quantidades só fazem sentido juntas (`min ≤ desired ≤ max`).

## O plan real (dev)

Só rede + cluster + node group, com `-target` (o node group puxa o cluster e a role pelas dependências):

```bash
tofu plan -var-file=dev.tfvars -target=module.vpc -target=aws_eks_node_group.default -out=eks.tfplan
```

```
  # aws_eks_node_group.default will be created
  # aws_iam_role.node_group will be created
  # aws_iam_role_policy_attachment.node_group_role_attachment["arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"] will be created
  # aws_iam_role_policy_attachment.node_group_role_attachment["arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"] will be created
  # aws_iam_role_policy_attachment.node_group_role_attachment["arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"] will be created
  # aws_eks_cluster.main will be created
  ...
Plan: 39 to add, 0 to change, 0 to destroy.
```

39 = 34 (VPC + cluster, com o state vazio) + **5 do node group**. Plan rodado em 2026-12-05; **não aplicado**.

## Como testar

```bash
tofu apply eks.tfplan                      # cluster ~12 min + node group ~3–5 min

source .env
aws eks update-kubeconfig --region us-east-1 --name development-algadelivery-cluster
kubectl get nodes -o wide                  # 1 node Ready, OS-IMAGE "Bottlerocket OS ...", IP 172.25.x (subnet cluster)
kubectl get nodes --show-labels            # environment=development, team=delivery, eks.amazonaws.com/capacityType=SPOT
```

Rodando o app de teste (`k8s/whoami.yaml`: 2 réplicas do `traefik/whoami`, que responde com o nome do pod e os IPs):

```bash
kubectl apply -f k8s/whoami.yaml
kubectl get pods -o wide                   # 2 pods Running, cada um com um IP da VPC (CNI)
kubectl port-forward svc/whoami 8080:80    # o Service é ClusterIP: só acessível de dentro → túnel
curl localhost:8080                        # (outro terminal) Hostname: whoami-xxxx, IP: 172.25.x.x (o port-forward fixa um pod só)
kubectl delete -f k8s/whoami.yaml
```

Na AWS:

```bash
aws eks describe-nodegroup --cluster-name development-algadelivery-cluster \
  --nodegroup-name algadelivery-ng-default \
  --query 'nodegroup.{status:status,capacity:capacityType,ami:amiType,scaling:scalingConfig,release:releaseVersion}'
```

> Sem os **add-ons** (`vpc-cni`, `kube-proxy`, `coredns`) os nodes não ficam `Ready` e o DNS não funciona: ver [doc 33](33-eks-addons.md).

> `k8s/TUTORIAL.md` é o tutorial do **Kind** (cluster local no Docker, aulas 5.04–5.09). Não vale para o EKS: lá os nodes se chamam `algadelivery-worker`; aqui são `ip-172-25-x-x.ec2.internal`. Ele cita um `kind-config.yaml` que **não está** no repositório.

## Custos

Preços em `us-east-1`:

| Item | Preço |
|------|-------|
| Cluster EKS (doc 30) | US$ 0,10/h |
| **`c7i-flex.large` on-demand** (atual) | ~US$ 0,085/h |
| `t3.medium` on-demand | US$ 0,0416/h |
| `t3.medium` **SPOT** | ~US$ 0,012–0,016/h (varia por AZ e hora) |
| EBS gp3 40 GiB por node | ~US$ 3,20/mês (~US$ 0,0044/h) |
| NAT Gateway | ~US$ 0,045/h + dados |

```
teste de 1 hora (cluster + 1 node SPOT + NAT): ~US$ 0,17
mês inteiro com 1 node SPOT:                  ~US$ 73 + ~11 + ~3 + NAT ~33 ≈ US$ 120
```

## Validação

| Checagem | Resultado |
|----------|-----------|
| `tofu fmt -check -recursive` | ✅ |
| `tofu validate` | ✅ |
| `tofu plan` (dev, `-target=module.vpc -target=aws_eks_node_group.default`) | ✅ 39 to add (5 do node group) |
| `tofu apply` | ⏸️ não aplicado |

## ⚠️ Pontos de atenção

### 1. ✅ ~~Nome da role fixo~~

Era `eks-node-group-example`, igual em dev e prod (nomes de IAM role são **únicos na conta**: o segundo ambiente falharia com `EntityAlreadyExists`). Corrigido em 2026-12-05 para `${var.environment}-${var.cluster_name}-ng-role`. Ainda falta `tags = local.common_tags` na role.

### 2. Nome do node group sem ambiente

`algadelivery-ng-default` só precisa ser único **dentro do cluster** (e cada ambiente tem o seu), então não quebra. Mas no console e nos logs fica impossível saber de qual ambiente é; o padrão do projeto é `${var.environment}-...`.

### 3. Label `environment = "development"` fixo

Está no default **e** no `prod.tfvars`: os nodes de produção sairiam com `environment=development`. Melhor montar no código:

```hcl
labels = merge(var.eks_node_group_labels, { environment = var.environment })
```

### 4. Descrição do `ami_type` desatualizada

A `description` lista `AL2_x86_64`, `AL2_ARM_64`... mas o default é Bottlerocket, e as AMIs **AL2** não existem para Kubernetes ≥ 1.33 (o cluster é 1.37). Trocar o texto por `AL2023_*` / `BOTTLEROCKET_*` (e, se quiser, um bloco `validation`, doc 06).

### 5. SPOT com um tipo só

Com só `t3.medium`, se faltar capacidade SPOT desse tipo nas 3 AZs, o node não sobe. Com SPOT, liste tipos parecidos:

```hcl
eks_node_group_instance_types = ["t3.medium", "t3a.medium", "t3.large"]
```

### 6. `desired_size` x autoscaler

Hoje nada muda o número de nodes sozinho. Se um Cluster Autoscaler/Karpenter entrar, ele altera o `desired_size` e o próximo `plan` tenta voltar para 1. Solução: `lifecycle { ignore_changes = [scaling_config[0].desired_size] }` (doc 25).

### 7. Conta no Free Plan: só tipos free-tier eligible

Descoberto em 2026-12-06 (doc 36): a conta está no **plano gratuito** da AWS, e o Auto Scaling recusa `t3.medium` com `The specified instance type is not eligible for Free Tier`. O node group fica em `CREATING` sem nenhuma EC2, e os testes anteriores deste doc nunca tinham chegado a ter nodes. Tipos aceitos: `c7i-flex.large`, `m7i-flex.large`, `t3.micro/small`, `t4g.micro/small`... A troca foi para `c7i-flex.large` ON_DEMAND. Saindo do Free Plan (upgrade da conta no console), o `t3.medium` SPOT volta a funcionar.

## Pegadinhas

- **Mudanças que recriam o node group:** `ami_type`, `capacity_type`, `instance_types`, `disk_size`, `subnet_ids` e `node_group_name` → `must be replaced` (todos os nodes caem e voltam). Já `scaling_config`, `labels` e `tags` mudam in-place.
- **`-target=aws_eks_node_group.default` sem `-target=module.vpc`** cria as subnets mas **não** o NAT nem as route tables: os nodes não baixam imagens e o node group falha com `NodeCreationFailure` (~20 min de espera).
- **Pod `Pending` com `Insufficient cpu`**: um `t3.medium` aceita poucos pods (limite de ~17 IPs/pods por ENI do CNI). Aumente `desired_size` (até `max_size`).
- **SPOT interrompido**: o node some, o ASG cria outro e os pods voltam sozinhos (por isso o whoami tem 2 réplicas).
- **Bottlerocket não tem SSH**: debug é com `kubectl debug node/<nome>` ou SSM, não com o bastion.
