# 36. Desafio: EKS add-on Metrics Server (métricas para o HPA)

> 📦 **Atualização (doc 40):** este código agora vive em `modules/eks/`; na raiz fica só a chamada `module "eks"` e os endereços ganharam o prefixo `module.eks.`. Ver [40-modulos-eks-acm.md](40-modulos-eks-acm.md).

Visão geral: [ARQUITETURA.md](ARQUITETURA.md) · Add-ons: [33-eks-addons.md](33-eks-addons.md) · CSI e IRSA: [34-eks-ebs-csi-driver.md](34-eks-ebs-csi-driver.md) · Nodes: [32-eks-node-group.md](32-eks-node-group.md) · Comandos: [31-comandos.md](31-comandos.md#metrics-server-e-hpa-doc-36)

> 💲 O add-on é grátis: roda como um pod pequeno nos seus nodes. O teste deste doc subiu a stack EKS (18:00–18:45 UTC, em 2026-12-06) e destruiu tudo no fim. Na conta **Free Plan**, o node group precisou de `c7i-flex.large` ([ver abaixo](#️-bloqueio-encontrado-conta-no-free-plan)).

## Para que serve

O **HPA** (Horizontal Pod Autoscaler) aumenta e diminui o número de réplicas de um Deployment conforme o uso de CPU ou memória. Para isso, ele precisa **saber quanto cada pod está usando**. Quem mede é o **Metrics Server**.

Sem ele:

```
$ kubectl top nodes
error: Metrics API not available

$ kubectl get hpa
NAME     REFERENCE           TARGETS              MINPODS   MAXPODS   REPLICAS
whoami   Deployment/whoami   cpu: <unknown>/50%   2         4         2        ← nunca escala
```

Analogia da cozinha (docs 30–35): o HPA é o gerente que chama mais cozinheiros quando a cozinha aperta. O Metrics Server é o **termômetro** em cada bancada. Sem termômetro, o gerente não sabe se está apertado e não chama ninguém.

## Como funciona

```
kubelet (em cada node) ──/metrics/resource (10250)──► metrics-server (Deployment no kube-system)
                                                          │ guarda só o último valor, em memória
                                                          ▼
                       API do Kubernetes: APIService v1beta1.metrics.k8s.io → metrics-server
                                                          │
                    ┌─────────────────────────────────────┴───────────────┐
                    ▼                                                     ▼
         kubectl top nodes / pods                           HPA (consulta a cada ~15 s)
```

- O Metrics Server **não guarda histórico**: é a foto do último minuto. Para gráficos e alertas existe o Prometheus/CloudWatch (outra história).
- A **APIService** é um "ramal" registrado na API do Kubernetes: quem pergunta por `metrics.k8s.io` é encaminhado ao Service do metrics-server.

## Passo 1: descobrir o add-on

```bash
aws eks describe-addon-versions --addon-name metrics-server --kubernetes-version 1.37 \
  --query 'addons[].{owner:owner,publisher:publisher,type:type,versions:addonVersions[:3].[addonVersion,compatibilities[0].defaultVersion,requiresIamPermissions]}'
```

Consultado em 2026-12-06:

| Add-on | `owner` | `publisher` | `type` | Versão padrão (k8s 1.37) | `requiresIamPermissions` |
|--------|---------|-------------|--------|--------------------------|--------------------------|
| **`metrics-server`** | **`community`** | `eks` | `observability` | **`v0.9.1-eksbuild.2`** | `false` |
| `vpc-cni` | `aws` | `eks` | `networking` | `v1.22.4-eksbuild.14` | `true` |
| `coredns` | `aws` | `eks` | `networking` | `v1.14.7-eksbuild.35` | `false` |
| `aws-ebs-csi-driver` | `aws` | `eks` | `storage` | `v1.69.0-eksbuild.1` | `true` |

O que muda com **`owner: community`**:

| | `aws` | `community` |
|--|-------|-------------|
| De quem é o software | Da AWS (vpc-cni, ebs-csi) ou empacotado e mantido por ela (coredns, kube-proxy) | De um projeto open source (aqui, o `kubernetes-sigs/metrics-server`) |
| O que a AWS faz | Desenvolve, testa, dá suporte | **Empacota, testa a compatibilidade e entrega** a versão como add-on |
| Suporte AWS | Completo | Da instalação/compatibilidade; bugs do software são do projeto |
| Como instala | `aws_eks_addon` | **Igual**: `aws_eks_addon` |

## Passo 2: precisa de IRSA? Não

A IRSA (doc 34) existe para que um **pod chame uma API da AWS** com uma role própria. A pergunta certa é: **para onde o Metrics Server manda requisições?**

| Componente | Fala com | Precisa de IAM? |
|------------|----------|-----------------|
| EBS CSI driver | **API do EC2** (`CreateVolume`, `AttachVolume`) | ✅ Sim: role IRSA + `AmazonEBSCSIDriverPolicyV2` |
| **Metrics Server** | O **kubelet** de cada node (dentro da VPC) e a **API do Kubernetes** | ❌ Não: tudo é dentro do cluster, autorizado pelo **RBAC do Kubernetes** (o add-on já cria o ServiceAccount, o ClusterRole e o ClusterRoleBinding) |

A própria AWS confirma: `requiresIamPermissions: false`. Por isso, **zero** recursos IAM: nem OIDC novo, nem role, nem attachment.

## Passo 3: instalar (uma linha)

O `eks_addons.tofu` já tem um `for_each` sobre o map `var.eks_addons` (doc 33). Um add-on que só precisa de **nome e versão** cabe ali:

```hcl
# variables.tofu
variable "eks_addons" {
  type = map(object({
    version = optional(string)
  }))
  default = {
    vpc-cni = {
      version = "v1.22.4-eksbuild.10"
    }
    kube-proxy = {}
    coredns    = {}
    metrics-server = {
      version = "v0.9.1-eksbuild.2"     # ← a única mudança
    }
  }
}
```

O `for_each` cria `aws_eks_addon.main["metrics-server"]` sozinho. Por que **não** um `resource "aws_eks_addon" "metrics_server"` separado?

| Separado | No map |
|----------|--------|
| Copia `cluster_name`, `tags`, `depends_on` do `main` | Reaproveita tudo |
| Funciona, mas é código duplicado | Uma linha |
| Faz sentido quando o add-on precisa de algo a mais (como o CSI: `service_account_role_arn`) | Faz sentido quando é só nome + versão |

### Versão: fixar e conferir compatibilidade

A versão foi **fixada** (como o `vpc-cni`). Ela precisa ser **compatível com o Kubernetes do cluster**: o `plan` não consulta a AWS sobre isso e passa sem reclamar. Uma versão que existe mas não é compatível só falha no **apply**, na API do EKS:

```
Error: creating EKS Add-On (...:metrics-server): InvalidParameterException:
Addon version specified is not supported
```

Por isso o passo 1 usa `--kubernetes-version 1.37`.

## O plan e o apply reais (dev, 2026-12-06)

Para o plan mostrar **só** o add-on novo, a base da aula 6.08 foi aplicada antes, e as duas etapas usaram os mesmos `-target` (só a parte EKS, sem bastion, RDS, Valkey e MSK):

```bash
T="-target=module.vpc -target=aws_eks_node_group.default -target=aws_eks_addon.main \
   -target=aws_eks_addon.csi_driver -target=aws_iam_role_policy_attachment.eks_addon_csi_driver"
```

**Etapa A: a base (sem metrics-server)**

```
$ tofu plan -var-file=dev.tfvars $T
Plan: 46 to add, 0 to change, 0 to destroy.

$ tofu apply ...
# 1ª tentativa (t3.medium SPOT):
aws_eks_cluster.main: Creation complete after 11m20s
aws_eks_addon.main["vpc-cni"]: Creation complete after 9s
aws_eks_addon.main["kube-proxy"]: Creation complete after 9s
aws_eks_node_group.default: Still creating... [17m10s elapsed]       ← nenhuma EC2 subiu
Error: waiting for EKS Add-On (...:coredns) create: timeout ... (last state: 'DEGRADED', timeout: 20m0s)
# CloudTrail: RunInstances → InvalidParameterCombination:
#   The specified instance type is not eligible for Free Tier.

# 2ª tentativa (c7i-flex.large ON_DEMAND, recursos tainted substituídos):
aws_eks_node_group.default: Destruction complete after 4m14s
aws_eks_node_group.default: Creation complete after 1m9s
aws_eks_addon.main["coredns"]: Creation complete after 6m49s
aws_eks_addon.csi_driver: Creation complete after 8m3s
Apply complete! Resources: 3 added, 0 changed, 3 destroyed.

$ kubectl top nodes
error: Metrics API not available
```

**Etapa B: + metrics-server**

```
$ tofu fmt -check -recursive && tofu validate -var-file=dev.tfvars
Success! The configuration is valid.      (fmt -check: nenhum arquivo listado, exit 0)

$ tofu plan -var-file=dev.tfvars $T
  # aws_eks_addon.main["metrics-server"] will be created
  + resource "aws_eks_addon" "main" {
      + addon_name    = "metrics-server"
      + addon_version = "v0.9.1-eksbuild.2"
      + cluster_name  = "development-algadelivery-cluster"
      + tags          = { "Name" = "development-algadelivery-addon-metrics-server", ... }
    }

Plan: 1 to add, 0 to change, 0 to destroy.

$ tofu apply ...
aws_eks_addon.main["metrics-server"]: Creation complete after 36s
Apply complete! Resources: 1 added, 0 changed, 0 destroyed.
```

O plan não mexeu em `vpc-cni`, `kube-proxy` e `coredns`: nenhum `update` ou `replace`. Se aparecesse, algo além do metrics-server teria mudado no código.

## ⚠️ Bloqueio encontrado: conta no Free Plan

A primeira tentativa travou com o node group em `CREATING` por 17 minutos e **nenhuma EC2**. Sem nodes, o `coredns` e o CSI ficaram `DEGRADED` até o timeout de 20 min. O motivo estava no **CloudTrail**, não no OpenTofu:

```
ec2:RunInstances (AWSServiceRoleForAutoScaling) → Client.InvalidParameterCombination
The specified instance type is not eligible for Free Tier.
```

A conta está no **plano gratuito da AWS** (`GetAccountPlanState`: `accountPlanType = FREE`, com créditos). Nesse plano, só tipos **free-tier eligible** sobem:

```bash
aws ec2 describe-instance-types --filters Name=free-tier-eligible,Values=true \
  --query 'InstanceTypes[].[InstanceType,VCpuInfo.DefaultVCpus,MemoryInfo.SizeInMiB]' --output table
# c7i-flex.large 2 vCPU 4 GiB · m7i-flex.large 2/8 · t3.micro · t3.small · t4g.micro/small · t8i/t9g micro/small
```

O `t3.medium` não está na lista. A correção foi trocar no `dev.tfvars`, no `example.tfvars` e nos defaults:

```hcl
eks_node_group_instance_types = ["c7i-flex.large"]   # 2 vCPU, 4 GiB: o mesmo porte do t3.medium
eks_node_group_capacity_type  = "ON_DEMAND"          # ~US$ 0,085/h, descontado dos créditos
```

Como a troca foi feita no meio do caminho:
1. **Um único Ctrl+C** no apply: o OpenTofu parou e gravou o state. O node group, o `coredns` e o CSI ficaram **`tainted`**, sem órfãos (diferente do doc 33).
2. O plan seguinte mostrou `3 to add, 3 to destroy`: substituir só os tainted.
3. O node group antigo levou 4m14s para ser apagado (ainda estava em `CREATING`); o novo subiu em **1m09s**.

> Lição de diagnóstico: quando um node group fica em `CREATING` sem nenhuma instância, olhe as **atividades do Auto Scaling Group** e o **CloudTrail** (`RunInstances` com erro). O OpenTofu só vê "ainda criando".

## Provas, na ordem

**1. O add-on está `ACTIVE`, com a versão fixada:**

```
$ tofu state list | grep metrics
aws_eks_addon.main["metrics-server"]

$ aws eks describe-addon --cluster-name development-algadelivery-cluster --addon-name metrics-server \
    --query 'addon.{name:addonName,status:status,version:addonVersion,issues:health.issues}'
{ "name": "metrics-server", "status": "ACTIVE", "version": "v0.9.1-eksbuild.2", "issues": [] }
```

**2. O Deployment está rodando no `kube-system`:**

```
$ kubectl get deploy metrics-server -n kube-system
NAME             READY   UP-TO-DATE   AVAILABLE   AGE
metrics-server   2/2     2            2           38s

$ kubectl get pods -n kube-system -l app.kubernetes.io/name=metrics-server -o wide
metrics-server-6887bf65b6-glmcj   1/1   Running   0   39s   172.25.7.128   ip-172-25-7-236.ec2.internal
metrics-server-6887bf65b6-xd89f   1/1   Running   0   39s   172.25.7.50    ip-172-25-7-236.ec2.internal
```

**3. A APIService está registrada e disponível:**

```
$ kubectl get apiservice v1beta1.metrics.k8s.io
NAME                     SERVICE                      AVAILABLE   AGE
v1beta1.metrics.k8s.io   kube-system/metrics-server   True        41s
```

**4. `kubectl top` devolve números:**

```
$ kubectl top nodes
NAME                           CPU(cores)   CPU(%)   MEMORY(bytes)   MEMORY(%)
ip-172-25-7-236.ec2.internal   55m          2%       587Mi           18%

$ kubectl top pods -A
NAMESPACE     NAME                                 CPU(cores)   MEMORY(bytes)
kube-system   aws-node-59chp                       8m           36Mi
kube-system   coredns-5cc864d5d8-6z557             1m           10Mi
kube-system   coredns-5cc864d5d8-cxnqq             1m           10Mi
kube-system   ebs-csi-controller-c59c65695-sncls   4m           61Mi
kube-system   ebs-csi-controller-c59c65695-xw8bb   5m           62Mi
kube-system   ebs-csi-node-z4fhb                   1m           24Mi
kube-system   kube-proxy-wh2d6                     3m           12Mi
kube-system   metrics-server-6887bf65b6-glmcj      6m           16Mi
kube-system   metrics-server-6887bf65b6-xd89f      3m           14Mi
```

> O add-on fica `ACTIVE` **antes** da primeira coleta. Um `kubectl top` logo depois do apply ainda pode dar `error: metrics not available yet`; espere de 15 a 60 segundos.

## Fechando o ciclo: HPA no `whoami`

```bash
kubectl apply -f k8s/whoami.yaml
kubectl autoscale deployment whoami --cpu-percent=50 --min=2 --max=4   # kubectl novo: avisa que --cpu-percent está obsoleto; use --cpu=50%
kubectl get hpa whoami
```

```
NAME     REFERENCE           TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
whoami   Deployment/whoami   cpu: 0%/50%   2         4         2          46s

# com carga (4 loops de wget em http://whoami), ~1 min depois:
NAME     REFERENCE           TARGETS         MINPODS   MAXPODS   REPLICAS   AGE
whoami   Deployment/whoami   cpu: 159%/50%   2         4         4          3m42s

$ kubectl describe hpa whoami   (Events)
Warning  FailedGetResourceMetric  3m44s  ... no metrics returned from resource metrics API   ← primeiros segundos
Normal   SuccessfulRescale        2m29s  New size: 4; reason: cpu resource utilization (percentage of request) above target

$ kubectl top pods -l app=whoami
whoami-56bdfcb858-2hz7c   79m   7Mi
whoami-56bdfcb858-8rggm   77m   7Mi
whoami-56bdfcb858-rb8gl   81m   6Mi
whoami-56bdfcb858-zjskf   82m   7Mi
```

### 50% de quê?

Do **`requests.cpu`** do container, não do node e não do limit. O `k8s/whoami.yaml` declara:

```yaml
resources:
  requests:
    cpu: 50m        # 50 milicores = 5% de 1 vCPU
    memory: 32Mi
  limits:
    memory: 64Mi
```

- **Alvo de 50%** = **25m** de CPU, em média, por pod.
- O HPA calcula: `réplicas desejadas = ceil(réplicas atuais × uso médio / alvo)`. Com 2 pods a 100% do request (50m cada): `ceil(2 × 100 / 50) = 4` → escala para 4 (o máximo).
- **Sem `requests.cpu`, não existe base** para o percentual: o HPA fica com `<unknown>` mesmo com o Metrics Server funcionando. Esse é o segundo motivo mais comum de `<unknown>`.

Na prova acima, cada pod chegou a ~80m: `80 / 50 = 160%` do request (o `159%` do HPA). A conta deu `ceil(2 × 159 / 50) = 7`, limitada pelo `max = 4`.

Para repetir o teste de carga:

```bash
kubectl run carga --image=busybox:1.36 --restart=Never -- \
  sh -c 'for i in 1 2 3 4; do (while true; do wget -q -O- http://whoami >/dev/null; done) & done; wait'
kubectl get hpa whoami -w       # o percentual sobe e REPLICAS vai para 3, 4
kubectl delete pod carga
```

## Diagnóstico: `kubectl top` não responde

Sempre nesta ordem:

```bash
# 1. o add-on
aws eks describe-addon --cluster-name development-algadelivery-cluster --addon-name metrics-server \
  --query 'addon.{status:status,issues:health.issues}'
# 2. o pod
kubectl get pods -n kube-system -l app.kubernetes.io/name=metrics-server
kubectl logs -n kube-system deploy/metrics-server
# 3. a APIService (quando está False, ela diz o motivo)
kubectl describe apiservice v1beta1.metrics.k8s.io
```

| Sintoma | Causa provável |
|---------|----------------|
| Add-on `DEGRADED`, pod `Pending` | Sem nodes (o mesmo problema do coredns no doc 33) |
| APIService `False (MissingEndpoints)` | Pod ainda subindo ou em crash |
| APIService `False (FailedDiscoveryCheck)` | O control plane não alcança o pod (SG/rede) |
| `metrics not available yet` | Primeira coleta ainda não aconteceu: espere 15–60 s |
| HPA `<unknown>` com `kubectl top` funcionando | O container não declara `requests.cpu` |

## Desafio extra: versão fixa × sem versão

O `vpc-cni` e o `metrics-server` fixam a versão; o `kube-proxy` e o `coredns` não (`version = null`).

| Momento | **Sem versão** (`null`) | **Versão fixa** |
|---------|-------------------------|-----------------|
| Primeiro apply | A AWS instala a **default** daquele dia para o k8s do cluster | Instala exatamente a do código |
| A AWS publica uma default nova | **Nada muda**: o add-on não se atualiza sozinho. Um cluster novo, criado depois, pega a versão nova → dev e prod podem ficar diferentes sem ninguém ter mudado o código | Nada muda |
| Upgrade do k8s (1.37 → 1.38) | O plan não mostra nada para o add-on; ele continua na versão antiga até você mexer, e pode ficar **incompatível** com o k8s novo | O plan também não mostra nada. Você troca a versão no código para uma compatível com 1.38, revisa no plan e aplica |
| Reprodutível? | ❌ depende do dia em que foi criado | ✅ o código diz o que está rodando |

**Em produção: fixar a versão.** O código passa a ser a fonte da verdade, dev e prod rodam o mesmo, e cada upgrade aparece num diff e num plan (`addon_version: "v0.9.1-eksbuild.2" -> "v0.9.2-eksbuild.1"`), revisado e testado no dev antes. O custo é lembrar de atualizar: um `describe-addon-versions` a cada upgrade do cluster resolve.

## Limpeza

```bash
kubectl delete hpa whoami
kubectl delete -f k8s/whoami.yaml
kubectl get pvc -A                      # vazio: nada de EBS órfão (doc 34)
tofu destroy -var-file=dev.tfvars
```

```
$ kubectl get pvc -A
No resources found

$ tofu destroy -var-file=dev.tfvars
module.vpc.aws_nat_gateway.main: Destruction complete after 1m15s
aws_eks_cluster.main: Destruction complete after 5m31s
Apply complete! Resources: 0 added, 0 changed, 47 destroyed.
```

Depois: state vazio e, na AWS, nenhuma VPC, NAT, Elastic IP, EC2, volume EBS, cluster, role ou OIDC provider do projeto.

## Validação (critérios de aceitação)

| Critério | Resultado |
|----------|-----------|
| `tofu fmt -check -recursive` | ✅ |
| `tofu validate` | ✅ |
| Plan só com o metrics-server, sem alterar os outros | ✅ `1 to add, 0 to change, 0 to destroy` |
| Add-on `ACTIVE` com a versão fixada | ✅ `ACTIVE`, `v0.9.1-eksbuild.2` |
| `kubectl get apiservice v1beta1.metrics.k8s.io` → `True` | ✅ `True` |
| `kubectl top nodes` com CPU e memória | ✅ `55m 2% · 587Mi 18%` |
| Resposta da IRSA justificada | ✅ [passo 2](#passo-2-precisa-de-irsa-não) |
| (Opcional) HPA com percentual em `TARGETS` | ✅ `cpu: 0%/50%` → com carga `159%/50%`, 2 → 4 réplicas |

## ⚠️ Pontos de atenção

### 1. Também depende de nodes

Como o `coredns`, o metrics-server é um Deployment. Ele está no mesmo `for_each`, que só depende do cluster: num apply do zero, fica `DEGRADED` até os nodes subirem. Aqui não houve problema porque os nodes já existiam (etapa A). A correção de ordem do [doc 33, ponto 1](33-eks-addons.md#1-coredns-criado-antes-dos-nodes) vale para ele também.

### 2. `kubectl top` logo após o apply

`ACTIVE` não significa "com métricas". A primeira coleta leva de 15 a 60 segundos.

### 3. Free Plan e tipos de instância

Em conta no plano gratuito, qualquer tipo fora da lista free-tier eligible falha **em silêncio** para o OpenTofu (fica `CREATING`). Ao mudar o tipo de instância, consulte a lista primeiro.

### 4. Não é monitoramento

Guarda só o valor atual, em memória. Reiniciou o pod, perdeu tudo. Para histórico: Prometheus, CloudWatch Container Insights.
