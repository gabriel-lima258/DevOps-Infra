# Arquitetura atual

> Diagrama vivo: atualizado a cada mudança no código. **Última atualização: 2026-12-05**, com o **EBS CSI driver** (IRSA + StorageClass gp3, doc 34), os **add-ons do EKS** (`eks_addons.tofu`: `vpc-cni`, `kube-proxy`, `coredns`) e o **node group** (`eks_nodegroup.tofu`: nodes SPOT Bottlerocket nas subnets cluster). Antes: EKS control plane e o código de volta à **raiz** com `dev.tfvars`/`prod.tfvars`.
> O diagrama mostra o ambiente **dev** (`-var-file=dev.tfvars`). O prod é idêntico, com a VPC `172.26.0.0/16` (ver [Ambientes](#ambientes)).
> State do dev: `s3://algadelivery-tfstate-devops/algadelivery/development/remote.tfstate` · Região: `us-east-1`
> **Situação:** o dev foi **destruído** (state vazio; na AWS não há VPC, NAT nem EKS do projeto → custo zero). Antes, VPC + EKS foram aplicados com `-target` (24 recursos, cluster em 11m37s), testados com `kubectl` e destruídos (36 recursos, já com as sobras antigas do state). O código descreve **72 recursos** (2 do deploy da aplicação + 3 do ACM/Cloudflare + 4 do AWS Load Balancer Controller + 29 `module.vpc` + 6 `module.bastion` + 4 `module.database` + 2 `module.elasticache` + 2 `module.msk` + 5 EKS + 5 node group + 4 add-ons + 4 CSI/IRSA + 2 Kubernetes). Último teste: 2026-12-06, EKS aplicado com `-target` (47 recursos), metrics-server provado, **47 destroyed**.
> 💤 **2026-12-05:** depois de um apply parcial do EKS (sem `-target=module.vpc`), o dev foi **destruído**. 10 recursos da VPC estavam fora do state (`DependencyViolation`); foram trazidos com blocos `import` e apagados (11 destroyed). State vazio, nada do projeto na AWS, custo zero ([doc 33](33-eks-addons.md#o-desfecho-destroy-órfãos-e-import-com-blocos)). Prod: nunca aplicado.

## Ambientes

| Ambiente | Valores | State (S3) | VPC | Status |
|----------|---------|------------|-----|--------|
| development | `dev.tfvars` | `algadelivery/development/remote.tfstate` | `172.25.0.0/16` · `development-algadelivery-vpc` | 💤 destruído em 2026-12-05 (state vazio, custo zero), depois do apply parcial do EKS (doc 33) · 2026-12-06: EKS + metrics-server aplicado, testado e destruído (doc 36) · código: 72 recursos |
| production | `prod.tfvars` | `algadelivery/production/remote.tfstate` | `172.26.0.0/16` · `production-algadelivery-vpc` | ⏸️ nunca aplicado (`tofu init -reconfigure -var-file=prod.tfvars`) |

Um só código na raiz (`*.tofu`) + os módulos (`modules/vpc`, `ec2`, `rds`, `elasticache`, `msk`). O `-var-file` escolhe os valores **e** o state. Os CIDRs não se sobrepõem. Detalhes em [29-ambientes-com-tfvars.md](29-ambientes-com-tfvars.md) (a fase `envs/` está no [24](24-multiplos-ambientes.md)).

## Diagrama

```mermaid
flowchart TB
    internet(("Internet"))
    igw["Internet Gateway<br/>algadelivery-igw"]
    rtNat["Route table do NAT<br/>(criada pela AWS)<br/>0.0.0.0/0 → IGW"]
    rtPub["Route table pública<br/>algadelivery-rt-public<br/>local + 0.0.0.0/0 → IGW"]
    rtPvt["Route table privada<br/>algadelivery-rt-private<br/>local + 0.0.0.0/0 → NAT"]

    subgraph mod["module.vpc (modules/vpc)"]
    subgraph vpc["VPC development-algadelivery-vpc · 172.25.0.0/16 · DNS hostnames ✅"]
        ngw["NAT Gateway REGIONAL<br/>algadelivery-ngw<br/>cobre todas as AZs"]
        sgB["module.bastion · SG bastion-sg<br/>in: 22 do SEU IP /32 · 80, 443 da VPC<br/>out: tudo (+80)"]

        subgraph aza["AZ us-east-1a"]
            pubA["pub-public-a<br/>172.25.1.0/24"]
            ec2B["module.bastion · EC2 bastion<br/>Ubuntu 22.04 · t3.micro<br/>key development-algadelivery-bastion"]
            eip["Elastic IP (bastion)"]
            mgmtA["pvt-management-a<br/>172.25.4.0/24"]
            clA["pvt-cluster-a<br/>172.25.7.0/24"]
            dbA["pvt-database-a<br/>172.25.10.0/24"]
        end
        subgraph azb["AZ us-east-1b"]
            pubB["pub-public-b<br/>172.25.2.0/24"]
            mgmtB["pvt-management-b<br/>172.25.5.0/24"]
            msk[["module.msk · MSK Serverless (Kafka)<br/>development-algadelivery-msk<br/>auth IAM · porta 9098 · 💲💲 US$ 0,75/h<br/>endpoints nas 3 subnets management"]]
            valkey[("module.elasticache · Valkey Serverless 8<br/>development-algadelivery-valkey<br/>1–5 GB · 1000–5000 ECPU/s · porta 6379 (TLS)<br/>endpoints nas 3 subnets management")]
            clB["pvt-cluster-b<br/>172.25.8.0/24"]
            dbB["pvt-database-b<br/>172.25.11.0/24"]
            rds[("module.database · RDS PostgreSQL 18<br/>development-algadelivery-db<br/>db.t4g.micro · 20 GB · porta 5432<br/>backup 10d · manutenção seg 03-04 UTC")]
        end
        subgraph azc["AZ us-east-1c"]
            pubC["pub-public-c<br/>172.25.3.0/24"]
            mgmtC["pvt-management-c<br/>172.25.6.0/24"]
            clC["pvt-cluster-c<br/>172.25.9.0/24"]
            eks[["EKS control plane (eks.tofu)<br/>development-algadelivery-cluster · k8s 1.37<br/>ENIs nas 3 subnets cluster · API 443<br/>💲 US$ 0,10/h"]]
            ng["EKS node group (eks_nodegroup.tofu)<br/>algadelivery-ng-default · 1–2 × c7i-flex.large ON_DEMAND<br/>Bottlerocket · 40 GiB · nas 3 subnets cluster"]
            addons["EKS add-ons (eks_addons.tofu)<br/>vpc-cni · kube-proxy · coredns · metrics-server · aws-ebs-csi-driver<br/>pods no kube-system dos nodes"]
            ebs[("EBS gp3 (criado pelo CSI driver)<br/>StorageClass gp3 default · WaitForFirstConsumer<br/>role IRSA via OIDC · 💲 US$ 0,08/GB-mês")]
            dbC["pvt-database-c<br/>172.25.12.0/24"]
        end
    end
    end

    internet <--> igw
    ngw --> rtNat --> igw

    pubA --> rtPub
    pubB --> rtPub
    pubC --> rtPub
    rtPub <--> igw

    mgmtA --> rtPvt
    mgmtB --> rtPvt
    mgmtC --> rtPvt
    clA --> rtPvt
    clB --> rtPvt
    clC --> rtPvt
    dbA --> rtPvt
    dbB --> rtPvt
    dbC --> rtPvt
    rtPvt --> ngw

    ec2B --- pubA
    rds --- dbA
    rds --- dbB
    rds --- dbC
    valkey --- mgmtA
    valkey --- mgmtB
    valkey --- mgmtC
    ec2B -.->|"6379 TLS (túnel SSH)"| valkey
    msk --- mgmtA
    msk --- mgmtB
    msk --- mgmtC
    ec2B -.->|"9098 IAM (precisa de role)"| msk
    ec2B -.->|"5432 (túnel SSH)"| rds
    eks --- clA
    eks --- clB
    eks --- clC
    internet -.->|"kubectl · API pública 443"| eks
    ng --- clA
    ng --- clB
    ng --- clC
    ng <-->|"kubelet ↔ API (endpoint privado)"| eks
    eks --- addons
    addons -.->|"rodam nos nodes"| ng
    addons -.->|"CreateVolume/Attach (IRSA)"| ebs
    ebs -.-|"montado no pod"| ng
    lbc["AWS Load Balancer Controller (helm_release)<br/>chart eks/aws-load-balancer-controller 3.6.2 · role IRSA<br/>Ingress → ALB · Service LoadBalancer → NLB (criados sob demanda, fora do state)"]
    eks --- lbc
    lbc -.->|"rodam nos nodes"| ng
    internet -.->|"ALB (quando houver Ingress, subnets públicas)"| lbc
    eip --- ec2B
    sgB -.- ec2B

    classDef pub fill:#dbeafe,stroke:#2563eb,color:#111
    classDef mgmt fill:#fef3c7,stroke:#d97706,color:#111
    classDef cluster fill:#ede9fe,stroke:#7c3aed,color:#111
    classDef gw fill:#dcfce7,stroke:#16a34a,color:#111
    classDef rt fill:#f1f5f9,stroke:#475569,color:#111
    classDef sg fill:#ffe4e6,stroke:#e11d48,color:#111
    classDef db fill:#fce7f3,stroke:#db2777,color:#111
    classDef rdsc fill:#e0f2fe,stroke:#0369a1,color:#111,stroke-width:2px
    classDef ec2 fill:#fff7ed,stroke:#ea580c,color:#111,stroke-width:2px
    classDef cachec fill:#fee2e2,stroke:#b91c1c,color:#111,stroke-width:2px
    classDef mskc fill:#ecfccb,stroke:#4d7c0f,color:#111,stroke-width:2px
    classDef eksc fill:#ede9fe,stroke:#5b21b6,color:#111,stroke-width:2px

    class pubA,pubB,pubC pub
    class mgmtA,mgmtB,mgmtC mgmt
    class clA,clB,clC cluster
    class dbA,dbB,dbC db
    class igw,ngw gw
    class rtPub,rtPvt,rtNat rt
    class sgB sg
    class ec2B,eip ec2
    class rds rdsc
    class valkey cachec
    class msk mskc
    class eks,ng,addons,ebs,lbc eksc
    style mod fill:transparent,stroke:#64748b,stroke-dasharray:6 4
```

**Legenda:** 🟦 pública · 🟨 privada de gerenciamento · 🟪 privada do cluster · 🌸 privada database · 🟩 gateways · ⬜ route tables · 🟥 security groups · 🟧 EC2/Elastic IP · 🟥 (borda grossa) ElastiCache Valkey · 🟩 (borda grossa) MSK Kafka · 🟪 (borda grossa) EKS · moldura tracejada = módulo `vpc` (o bastion, o SG e o EIP ficam na raiz, mas aparecem dentro da VPC porque moram nela). Seta de mão dupla = entrada e saída; seta simples = só saída. Linha pontilhada = SG aplicado à EC2; linha cheia EC2—subnet = "mora nesta subnet".

> Para ver o diagrama renderizado: GitHub, ou no VS Code com uma extensão de Mermaid (ex.: *Markdown Preview Mermaid Support*).

## Versão texto (para o terminal)

```
                                   Internet
                                      │ ▲
                            ┌─────────▼─┴───────┐
                            │ Internet Gateway  │ algadelivery-igw
                            └──▲─────────────▲──┘
                               │             │ rt do NAT (AWS): 0.0.0.0/0 → igw
 rt-public: 0.0.0.0/0 → igw    │             │
┌──────────────────────────────┼─────────────┼────────────────────────────────┐
│ VPC 172.25.0.0/16            │   ┌─────────┴────────────┐                   │
│                              │   │ NAT Gateway REGIONAL │ algadelivery-ngw  │
│                              │   └─────────▲────────────┘                   │
│                              │             │ rt-private: 0.0.0.0/0 → nat    │
│                              │             │                                │
│    us-east-1a           us-east-1b                 us-east-1c               │
│  ┌──────────────────┐  ┌──────────────────┐   ┌──────────────────┐          │
│  │ pub-a     .1/24  │  │ pub-b     .2/24  │   │ pub-c     .3/24  │ → rt-public
│  │ mgmt-a    .4/24  │  │ mgmt-b    .5/24  │   │ mgmt-c    .6/24  │ → rt-private
│  │ cluster-a .7/24  │  │ cluster-b .8/24  │   │ cluster-c .9/24  │ → rt-private
│  │ database-a .10/24│  │ database-b .11/24│   │ database-c .12/24│ → rt-private
│  └──────────────────┘  └──────────────────┘   └──────────────────┘          │
│                                                                             │
│  module.bastion: EC2 bastion (pub-a) + EIP + SG bastion-sg + key/.pem      │
│  (module.rancher está comentado)                                            │
│  SGs: in 22 do SEU IP · 80/443 da VPC · out tudo                            │
│  module.database: RDS PostgreSQL 18 no subnet group database (a,b,c),       │
│                   SG db-sg: in 5432 da VPC · senha no Secrets Manager       │
│  module.elasticache: Valkey Serverless 8 nas subnets management (a,b,c),   │
│                   SG valkey-sg: in 6379 da VPC · TLS obrigatório            │
│  module.msk: MSK Serverless (Kafka) nas subnets management (a,b,c),        │
│                   SG msk-sg: in 9098 da VPC · auth IAM · 💲💲 US$ 0,75/h    │
│  EKS (eks.tofu): control plane k8s 1.37, ENIs nas subnets cluster (a,b,c), │
│                   SG eks-sg: in 443 da VPC · API pública · 💲               │
│  node group (eks_nodegroup.tofu): 1–2 c7i-flex.large ON_DEMAND Bottlerocket│
│                   subnets cluster (a,b,c) · role com 3 policies de node    │
│  add-ons (eks_addons.tofu): vpc-cni · kube-proxy · coredns (gerenciados) │
│  + aws-ebs-csi-driver (role IRSA via OIDC) · StorageClass gp3 default    │
│  AWS Load Balancer Controller (helm_release, role IRSA): Ingress → ALB    │
│        você ──SSH──► Elastic IP ──► bastion                                 │
│        você ──kubectl (443)──► API do EKS                                   │
└─────────────────────────────────────────────────────────────────────────────┘
```

## Recursos (no código)

| Recurso | Endereço no OpenTofu | Detalhe | Qtd |
|---------|----------------------|---------|-----|
| VPC | `module.vpc.aws_vpc.main` | `172.25.0.0/16` | 1 |
| Subnets públicas (grupo `public`) | `module.vpc.aws_subnet.public["pub_a\|b\|c"]` | `172.25.1-3.0/24` · `algadelivery-pub-public-{a,b,c}` | 3 |
| Subnets privadas (grupos `management`, `cluster`, `database`) | `module.vpc.aws_subnet.private["pvt_mgmt_*"\|"pvt_cluster_*"\|"pvt_db_*"]` | `172.25.4-12.0/24` · `algadelivery-pvt-<grupo>-{a,b,c}` | 9 |
| Internet Gateway | `module.vpc.aws_internet_gateway.main` | `algadelivery-igw` | 1 |
| NAT Gateway (regional) | `module.vpc.aws_nat_gateway.main` | `algadelivery-ngw` · 💲 por hora | 1 |
| Route table pública | `module.vpc.aws_route_table.public` | `0.0.0.0/0 → IGW` | 1 |
| Route table privada | `module.vpc.aws_route_table.private` | `0.0.0.0/0 → NAT` (`nat_gateway_id` ✅) | 1 |
| Associations públicas | `module.vpc.aws_route_table_association.public[...]` | 3 subnets → rt-public | 3 |
| Associations privadas | `module.vpc.aws_route_table_association.private[...]` | 9 subnets → rt-private | 9 |
| **module.bastion** (`modules/ec2`) | `module.bastion.aws_instance.main` · `.aws_eip.main[0]` · `.aws_security_group.main` · `.aws_key_pair.main` · `.tls_private_key.main` · `.local_sensitive_file.private_key` | EC2 `bastion` (pub-a, `t3.micro`) · SG `bastion-sg` · key `development-algadelivery-bastion` · `./development-algadelivery-bastion.pem` (raiz) · 💲 | 6 |
| **module.database** (`modules/rds`) | `module.database.aws_db_instance.main` · `.aws_db_subnet_group.main` · `.aws_db_parameter_group.main` · `.aws_security_group.main` | RDS `development-algadelivery-db` (PostgreSQL 18, `db.t4g.micro`, 20 GB) · subnet group nas 3 subnets database · parameter group `postgres18` · SG 5432 · backup 10 dias (02-03 UTC) · manutenção Mon 03-04 UTC · 💲 | 4 |
| **module.elasticache** (`modules/elasticache`) | `module.elasticache.aws_elasticache_serverless_cache.main` · `.aws_security_group.main` | Valkey Serverless `development-algadelivery-valkey` (major 8, 1–5 GB, 1000–5000 ECPU/s, snapshots desligados) nas 3 subnets management · SG `development-algadelivery-valkey-sg` 6379 · `prevent_destroy = true` · 💲 | 2 |
| **module.msk** (`modules/msk`) | `module.msk.aws_msk_serverless_cluster.main` · `.aws_security_group.main` (+ `data.aws_msk_bootstrap_brokers.main`) | Kafka Serverless `development-algadelivery-msk` nas 3 subnets management · auth IAM · SG `development-algadelivery-msk-sg` 9098 · `prevent_destroy = true` · 💲💲 | 2 |
| **EKS** (`modules/eks`) | `module.eks.aws_eks_cluster.main` · `module.eks.aws_iam_role.cluster` · `module.eks.aws_iam_role_policy_attachment.cluster` · `module.eks.aws_security_group.cluster` · `module.eks.aws_cloudwatch_log_group.cluster` | Cluster `development-algadelivery-cluster` (k8s 1.37, `API_AND_CONFIG_MAP`, endpoint público + privado, upgrade `STANDARD`) nas 3 subnets cluster · role `development-algadelivery-cluster-role` (`AmazonEKSClusterPolicy`) · SG 443 da VPC · logs `api`/`audit`/`authenticator` em `/aws/eks/development-algadelivery-cluster/cluster` (7 dias) · 💲 | 5 |
| **EKS node group** (`modules/eks`) | `module.eks.aws_eks_node_group.default` · `module.eks.aws_iam_role.node_group` · `module.eks.aws_iam_role_policy_attachment.node_group_role_attachment["<arn>"]` (×3) | Node group `algadelivery-ng-default` (ON_DEMAND, `c7i-flex.large`: a conta Free Plan recusa `t3.medium`, `BOTTLEROCKET_x86_64`, 40 GiB, 1/1/2, `max_unavailable = 1`, labels `environment`/`team`) nas 3 subnets cluster · role `development-algadelivery-ng-role` (`AmazonEKSWorkerNodePolicy`, `AmazonEKS_CNI_Policy`, `AmazonEC2ContainerRegistryReadOnly`) · 💲 | 5 |
| **EKS add-ons** (`modules/eks`) | `module.eks.aws_eks_addon.main["vpc-cni"\|"kube-proxy"\|"coredns"\|"metrics-server"]` | Add-ons gerenciados (`bootstrap_self_managed_addons = false` no cluster) · `vpc-cni` fixo `v1.22.4-eksbuild.10`, os outros na versão padrão do k8s 1.37 | 4 |
| **EBS CSI driver + IRSA** (`modules/eks`) | `module.eks.aws_eks_addon.csi_driver` · `module.eks.aws_iam_openid_connect_provider.eks` · `module.eks.aws_iam_role.eks_addon_csi_driver` · `module.eks.aws_iam_role_policy_attachment.eks_addon_csi_driver` (+ `data.tls_certificate.oidc`) | Add-on `aws-ebs-csi-driver` `v1.67.2-eksbuild.1` · OIDC do cluster · role `development-algadelivery-addon-aws-ebs-csi-driver-role` (só o SA `kube-system:ebs-csi-controller-sa`) · `AmazonEBSCSIDriverPolicyV2` | 4 |
| **Kubernetes** (`modules/eks`) | `module.eks.kubernetes_storage_class_v1.gp3` · `module.eks.kubernetes_annotations.gp2_not_default` | StorageClass `gp3` (default, `ebs.csi.aws.com`, `WaitForFirstConsumer`, `Delete`, criptografada, expansível) · gp2 sem default · ⚠️ os EBS dos PVCs **não** estão no state | 2 |
| **AWS Load Balancer Controller** (`modules/eks`) | `module.eks.aws_iam_policy.alb_controller` · `module.eks.aws_iam_role.alb_controller` · `module.eks.aws_iam_role_policy_attachment.alb_controller` · `module.eks.helm_release.alb_controller` | Chart `aws-load-balancer-controller` 3.6.2 (`eks-charts`) no `kube-system`, 2 réplicas · role `development-algadelivery-alb-controller-role` (SA `kube-system:aws-load-balancer-controller`) · policy `AWSLoadBalancerControllerIAMPolicy` do `policy/iam_policy.json` · ⚠️ ALB/NLB criados pelo controller **não** estão no state | 4 |
| **Certificado HTTPS** (`modules/acm`, providers aws + `cloudflare` 5.29.0) | `module.acm.aws_acm_certificate.main` · `module.acm.cloudflare_dns_record.validation["*.dev.algadelivery.com.br"]` · `module.acm.aws_acm_certificate_validation.main` | `*.dev.algadelivery.com.br`, validação DNS (CNAME na zona do Cloudflare, DNS only) · usado pelo listener 443 do ALB via `certificate-arn` | 3 |
| **Deploy da aplicação** (`deploy.tofu`, providers kubernetes + helm) | `kubernetes_namespace_v1.delivery_tracking` · `helm_release.delivery_tracking` (+ `data.aws_secretsmanager_secret_version.db_master`) | Chart local `k8s/helm/delivery-tracking` 1.1.0, imagem `algaworks/delivery-tracking:1.0.3`, namespace `delivery-tracking`, `DB_URL` = endpoint do RDS, senha do Secrets Manager via `set_sensitive` | 2 |
| **Total (dev)** | | | **72** (no código) |

`module.rancher` está comentado em `ec2.tofu`.

Data sources (leituras, não contam como recursos): `data.http.my_public_ip` e `data.aws_ami.ubuntu`.

Os IDs (`vpc-…`, `igw-…`, `rtb-…`) mudam a cada `destroy`/`apply`; consulte com `tofu output` (inclui `route_table_public_id` e `route_table_private_id`).

## Mapa de CIDRs

```
172.25.0.0/16
├── 172.25.0.0/24        livre
├── 172.25.1-3.0/24      públicas            (a, b, c)  → rt-public
├── 172.25.4-6.0/24      privadas management (a, b, c)  → rt-private
├── 172.25.7-9.0/24      privadas cluster    (a, b, c)  → rt-private
├── 172.25.10-12.0/24    privadas database   (a, b, c)  → rt-private
└── 172.25.13.0 … .255   livre (~243 blocos /24)
```

## Fluxos de tráfego (após o `apply`)

| Fluxo | Caminho | Funciona? |
|-------|---------|-----------|
| Subnet privada → internet (só saída) | subnet privada → rt-private → NAT → rt do NAT → IGW → Internet | ✅ (`nat_gateway_id` corrigido no módulo) |
| Subnet pública → internet | subnet pública → rt-public → IGW → Internet | ✅ se o recurso tiver IP público |
| Internet → recurso público (ex.: ALB) | Internet → IGW → rt-public → subnet pública | ✅ se o recurso tiver IP público + security group liberando |
| Domínio → app no EKS | navegador → DNS Cloudflare (CNAME → `…elb.amazonaws.com`, proxy) → ALB (subnet pública) → IP do pod | ⏸️ manifestos prontos (doc 38); falta tag de subnet e Service `rastreio` |
| HTTPS | navegador → (CNAME DNS only) → ALB :443 com certificado ACM `*.dev` → HTTP → pod · `:80` responde 301 → https | ⏸️ código pronto (doc 39); ARN do YAML precisa ser o da sua conta |
| Internet → subnet privada | não existe, **por design** | 🔒 bloqueado, como deve ser |
| Entre subnets da VPC | rota `local` automática em todas as tabelas | ✅ (rota) · a porta depende do SG de destino |
| Você → API do EKS | Seu IP → internet → endpoint público do EKS (`public_access_cidrs = 0.0.0.0/0`) + **credencial IAM** admin (quem criou o cluster) | ✅ `aws eks update-kubeconfig` + `kubectl` (doc 30) |
| VPC → API do EKS | recurso da VPC → endpoint privado (ENIs nas subnets cluster, `eks-sg`: 443 de `172.25.0.0/16`) | ✅ (os nodes do node group usam este caminho) |
| Bastion/app → MSK | recurso da VPC → rota `local` → VPC endpoint do cluster (`msk-sg`: 9098 de `172.25.0.0/16`) + **credencial IAM** com `kafka-cluster:*` | ❌ hoje ninguém conecta: não há role/instance profile (doc 28) |
| Bastion/app → Valkey | recurso da VPC → rota `local` → endpoint do cache (`valkey-sg`: 6379 de `172.25.0.0/16`) | ⏳ após o apply · sempre com TLS (`redis-cli --tls`, `rediss://`) · da sua máquina: túnel pelo bastion (doc 27) |
| Bastion/app → RDS | recurso da VPC → rota `local` → RDS (`db-sg`: 5432 de `172.25.0.0/16`) | ⏳ após o apply · da sua máquina: túnel `ssh -L 5432:<endpoint>:5432` pelo bastion (doc 26) |
| SSH: você → bastion | Seu IP → IGW → rt-public → Elastic IP → EC2 bastion (`bastion_sg`: 22 só do seu IP `/32`) | ✅ (na raiz) `ssh -i development-algadelivery-bastion.pem ubuntu@ELASTIC_IP` |
| SSH: bastion → VM privada | — | ⏸️ a VM privada saiu do código |

## Pendências

> Data sources (`data.http.my_public_ip`, `data.aws_ami.ubuntu`) não aparecem no diagrama: não são recursos, só leituras.

0. 🔴 **RDS: nomes sem o ambiente** (`algadelivery-db-subnet-group` e `algadelivery-db-parameter-group` são únicos por conta/região): o apply do 2º ambiente falha. Prefixe com `${var.environment}` ([doc 26](26-modulo-rds.md#1--nomes-sem-o-ambiente-o-prod-vai-colidir-com-o-dev)). Também: tag `Name` do banco = nome do parameter group; `storage_encrypted`/`deletion_protection` ausentes; `db_multi_az`, `db_port` e o provider `random` (só no dev) sem uso; as subnets database saem pelo NAT.
1. ⏸️ **Prod:** nunca aplicado. `tofu init -reconfigure -var-file=prod.tfvars` antes do primeiro plan.
2. ⚠️ **Esquecer o `-var-file`:** valem os defaults (development). O backend acusa a troca de ambiente, mas valores que só existem no `.tfvars` somem do plan ([doc 29](29-ambientes-com-tfvars.md#1-esquecer-o--var-file)).
3. ✅ ~~Envs divergentes~~: código único na raiz; rancher comentado corrigido (`./modules/ec2`, `instance_type` e key pair no lugar certo).
4. Commitar a reorganização (`envs/` apagado + `.tofu` na raiz + `example.tfvars` + docs 29–31).
4a. 🟠 **EKS** ([doc 30](30-eks.md), [doc 32](32-eks-node-group.md)): ✅ ~~sem nodes~~ (node group); ✅ ~~role com nome fixo~~; ✅ ~~dev com apply parcial~~ (limpo com `import` + destroy, [doc 33](33-eks-addons.md#o-desfecho-destroy-órfãos-e-import-com-blocos)); `provider "kubernetes"` lendo o cluster do mesmo root (quebra import/plan sem cluster); CSI: policy attachment fora do `-target` e add-on sem esperar nodes, versão `v1.67.2` (padrão `v1.69.0`), `gp2_not_default` pode falhar se a gp2 não existir, **EBS de PVCs ficam órfãos** se o cluster for destruído antes (doc 34); `coredns` sem dependência do node group; `vpc-cni` em build antiga; `example.tfvars` com 3 variáveis não declaradas; label `environment = development` também no prod; descrição do `ami_type` cita AL2; SPOT com um tipo só; fora de módulo (quebra o padrão dos outros); API pública para `0.0.0.0/0`; admin = só quem rodou o apply; `bootstrap_cluster_creator_admin_permissions` recria o cluster se mudar. **LBC** ([doc 37](37-aws-load-balancer-controller-helm.md)): subnets sem `kubernetes.io/role/elb`/`internal-elb` (Ingress não acha subnet); `helm_release` sem esperar o node group; ALB/SGs `k8s-*` órfãos se destruir com Ingress vivo; webhook de Services; `policyName` fixo (colide entre ambientes).
5. Módulo `ec2`: `associate_public_ip_address = true` fixo; `key_name` via variável + `depends_on`; inputs sem `description`. ✅ AMI nova não recria mais (`ignore_changes = [ami]`).
5a. ✅ ~~`prevent_destroy` bloqueando o destroy~~: hoje está `false` no módulo (o dev foi destruído). Para proteger só o prod, use uma variável ([doc 25](25-lifecycle.md#prevent_destroy-por-ambiente-com-variável)).
5c. ⚠️ **RDS backup/manutenção:** janelas em **UTC** (backup 02–03 UTC = 23–00h Brasília); os **defaults do módulo se sobrepõem** (backup 03–04 dentro de Mon 02–04); `db_backup_retention_period` como `string`; dev e prod com os mesmos valores; com `skip_final_snapshot = true` os backups somem no destroy ([doc 26](26-modulo-rds.md#passo-4b-backup-automático-e-janela-de-manutenção)).
5d. 🔴 **ElastiCache** ([doc 27](27-modulo-elasticache.md)): `prevent_destroy = true` fixo → o `tofu destroy` do dev **volta a falhar**; os **mínimos** (1 GB + 1000 ECPU/s) são cobrados sempre (~US$ 67/mês por ambiente); default do módulo `"9"` x env `"8"`; sem `user_group_id` (sem senha, só a rede protege); SG da VPC inteira + egress sem uso; mesmos valores em dev e prod.
5e. 🔴💲 **MSK** ([doc 28](28-modulo-msk.md)): ~**US$ 547/mês** por ambiente só por existir; `prevent_destroy = true` fixo; autenticação IAM sem nenhuma role/policy no projeto; data source `aws_msk_bootstrap_brokers` redundante; `kafka:ListClustersV2` retornou `SubscriptionRequiredException` (a conta pode não ter o MSK habilitado).
5b. ⚠️ **`create_before_destroy` no SG com `name` fixo** (agora nos 4 módulos com SG): uma substituição criaria dois SGs com o mesmo nome (`InvalidGroup.Duplicate`). Use `name_prefix` (doc 25). ✅ `tofu fmt -recursive` aplicado (raiz e módulos limpos).
6. Chaves de subnets precisam ser únicas entre grupos (`validation`, doc 22). Grupo `database` fora dos outputs; as subnets database saem pelo NAT.
7. Regras do SG: entrada 80/443 da VPC sem uso; saída 80 redundante (doc 20). O SSH usa o IP de quem roda o tofu (doc 18).
8. 💲 Custos **por ambiente**: NAT (~US$ 0,045/h) + `t3.micro` + Elastic IP. + RDS `db.t4g.micro` (~US$ 0,016/h) + Secrets Manager + **Valkey Serverless** (~US$ 0,09/h com os mínimos atuais; ~US$ 6/mês sem mínimos) + **MSK Serverless** (US$ 0,75/h ≈ US$ 547/mês, o maior de todos) + **EKS** (US$ 0,10/h ≈ US$ 73/mês) + **nodes** (`c7i-flex.large` ON_DEMAND ~US$ 0,085/h cada, descontado dos créditos do Free Plan + EBS 40 GiB). Subir o prod dobra. `tofu destroy -var-file=<env>.tfvars` ao terminar (o do ec2 foi liberado, mas o `prevent_destroy` do ElastiCache e do MSK bloqueia de novo, ver 5d/5e).

## Histórico da arquitetura

| Data | Mudança |
|------|---------|
| 2026-12-02 | **Código de volta à raiz** com `dev.tfvars`/`prod.tfvars` (`envs/` removido, mesma key de state) · **EKS** (`eks.tofu`: cluster 1.37 nas subnets cluster, IAM role, SG 443, log group 7 dias) · aplicado com `-target` (VPC + EKS), testado e destruído |
| 2026-12-09 | **Deploy pelo OpenTofu** (`deploy.tofu`): `helm_release` do chart local + namespace + senha do RDS via Secrets Manager; chart 1.1.0 com `database.url` (correção); não aplicado (doc 42) |
| 2026-12-09 | **Helm chart do delivery-tracking** (`k8s/helm/delivery-tracking`) + override do Postgres (`values-eks.yaml`): instalado no EKS (namespace `algadelivery`), health UP, Flyway no `deliverydb`, HPA 3%/80%, upgrade/rollback; HTTPS pendente (nameservers de `ffadv.net.br` ainda no registro.br); ambiente destruído (doc 41) |
| 2026-12-08 | **Modularização**: EKS → `modules/eks` (24 recursos + 1 data), ACM → `modules/acm` (3); raiz só com `eks.tofu`/`acm.tofu`; providers kubernetes/helm leem `module.eks.*`; mesmos nomes/tags/chaves (comparação de plans) · caminho A, nada aplicado (doc 40) |
| 2026-12-08 | **ACM** `*.dev.algadelivery.com.br` validado no **Cloudflare** pelo OpenTofu (provider `cloudflare` 5.29.0) + Ingress com listener **HTTPS** e redirect · não aplicado (doc 39) |
| 2026-12-08 | **Ingress** por host (`hellojava.dev.algadelivery.com.br`) e por caminho (`/hello`, `/rastreio`) em `k8s/`; domínio no **Cloudflare** (CNAME para o ALB) · não aplicado (doc 38) |
| 2026-12-08 | **AWS Load Balancer Controller** via provider `helm` 3.3.0 (`helm_release` do chart 3.6.2, role IRSA reaproveitando o OIDC, policy oficial do JSON) · não aplicado · subnets sem as tags `kubernetes.io/role/elb` (doc 37) |
| 2026-12-06 | **Metrics Server** (`aws_eks_addon.main["metrics-server"]`, `v0.9.1-eksbuild.2`, community, sem IRSA) · node group `t3.medium` SPOT → `c7i-flex.large` ON_DEMAND (Free Plan) · EKS aplicado, provado (`kubectl top`, HPA 2→4) e destruído (doc 36) |
| 2026-12-06 | **Helm chart** `k8s/helm/postgres` (Secret + Service headless + StatefulSet com PVC gp3) · fora do OpenTofu, não instalado · `template/` → `templates/` (antes renderizava zero manifestos) |
| 2026-12-05 | **EBS CSI driver** (add-on + OIDC provider + role IRSA + `AmazonEBSCSIDriverPolicyV2`) · provider `kubernetes` · StorageClass `gp3` default · `k8s/pvc-demo.yaml` · plan 47 to add (não aplicado) |
| 2026-12-05 | **EKS add-ons** (`eks_addons.tofu`: `vpc-cni`, `kube-proxy`, `coredns` gerenciados; `bootstrap_self_managed_addons = false`) · cluster renomeado para `aws_eks_cluster.main` · apply parcial no dev, depois import dos órfãos + destroy (11), state vazio (doc 33) |
| 2026-12-05 | **EKS node group** (`eks_nodegroup.tofu`: role + 3 policies + `aws_eks_node_group` SPOT Bottlerocket nas subnets cluster) · `k8s/whoami.yaml` de teste · `plan` = 39 to add (não aplicado) |
| 2026-10-19 | VPC `172.25.0.0/16` |
| 2026-10-19 | 3 subnets públicas |
| 2026-10-20 | Subnets via `for_each` · Internet Gateway |
| 2026-10-20 | 6 subnets privadas (management + cluster) · NAT Gateway regional · tags `Environment`/`ManagedBy` |
| 2026-10-20 | Route tables pública (→ IGW) e privada (→ NAT) + 9 associations: rede básica completa |
| 2026-10-20 | Security Groups `bastion_sg` e `vm_private_sg` (SSH) · outputs dos IDs das route tables |
| 2026-10-20 | Data source `http` (seu IP) → SSH do bastion só do seu IP `/32` · tags via `merge(local.common_tags, …)` · provider `http` |
| 2026-10-20 | EC2 bastion (pub-a) e VM privada (mgmt-a) · AMI Ubuntu via `data.aws_ami` · chave SSH gerada (`tls` + `aws_key_pair` + `.pem` local) · providers `tls` e `local` |
| 2026-10-23 | Módulo **`modules/msk`**: `module.msk` (Kafka Serverless, auth IAM 9098, subnets management) · VPC com `enable_dns_hostnames` · ⏳ não aplicado (plan 43) |
| 2026-10-23 | Módulo **`modules/elasticache`**: `module.elasticache` (Valkey Serverless 8, limites 1–5 GB / 1000–5000 ECPU/s, subnets management, SG 6379) · ⏳ não aplicado (plan 41) |
| 2026-10-23 | RDS com **backup automático** (10 dias, janela 02–03 UTC) e **janela de manutenção** (Mon 03–04 UTC) · dev destruído (`prevent_destroy = false`) |
| 2026-10-23 | Módulo **`modules/rds`**: `module.database` (PostgreSQL 18, subnet group nas subnets database, parameter group com `dynamic`, SG 5432, senha no Secrets Manager) · ⏳ não aplicado |
| 2026-10-23 | `lifecycle` no módulo `ec2`: instância com `ignore_changes = [ami]` + `prevent_destroy`; SG com `create_before_destroy` |
| 2026-10-22 | **Ambientes**: root module movido para `envs/dev` e `envs/prod` (mesmos módulos, states `algadelivery/<env>/remote.tfstate`, VPCs `172.25` / `172.26`) · dev aplicado do zero · rancher comentado |
| 2026-10-22 | Módulo **`modules/ec2`** (chave, key pair, `.pem`, SG com dynamic, EC2, EIP com `count`) chamado 2×: `bastion` e `rancher` · conflitos de nome corrigidos · `security_group.tofu` da raiz removido |
| 2026-10-22 | Subnets em grupos (`map(map(object))`, achatadas com `merge([for ...]...)`) · `aws_subnet.private` único · grupo **database** (`172.25.10-12.0/24`) · outputs agrupados · tags `pub-public-*` / `pvt-<grupo>-*` |
| 2026-10-20 | Rede movida para o **módulo `modules/vpc`** (`vpc.tofu` chama; outputs repassados) · `nat_gateway_id` corrigido · tag da VPC → `algadelivery-vpc` · outputs de bastion/SG/EIP/key pair |
| 2026-10-20 | Regras do SG do bastion via `dynamic` blocks (listas em variável + padrões no local) · Elastic IP no bastion · VM privada e `vm_private_sg` removidas · `*.pem` no `.gitignore` |

Detalhes de cada mudança: [CHANGELOG.md](CHANGELOG.md).
