# 42. Deploy do delivery-tracking pelo OpenTofu (`helm_release` + RDS)

Visão geral: [ARQUITETURA.md](ARQUITETURA.md) · O chart: [41-helm-chart-delivery-tracking.md](41-helm-chart-delivery-tracking.md) · Provider `helm`: [37](37-aws-load-balancer-controller-helm.md) · RDS: [26-modulo-rds.md](26-modulo-rds.md) · ACM: [39](39-acm-https-cloudflare.md) · Comandos: [31-comandos.md](31-comandos.md#deploy-pelo-opentofu-doc-42)

> 💲 Este deploy puxa **tudo**: VPC + NAT, EKS + node, RDS `db.t4g.micro` (~US$ 0,016/h + 20 GiB), ACM e o ALB criado pelo Ingress: ~US$ 0,30/h no total. Destrua ao terminar.

## Para que serve

No doc 41, o delivery-tracking subiu com o **Helm CLI**, e o banco era o Postgres **dentro do cluster** (chart da 6.09, senha gerada à mão e passada nas duas releases). Agora o mesmo chart é instalado **pelo OpenTofu**, e o banco é o **RDS** gerenciado (doc 26).

| | Doc 41 (CLI) | Doc 42 (OpenTofu) |
|--|--------------|-------------------|
| Quem instala | `helm install` na mão | `helm_release.delivery_tracking` no `tofu apply` |
| Banco | StatefulSet `postgres` no cluster | `module.database` (RDS) |
| Senha | `openssl rand` + `--set-string` nas duas releases | o RDS **gera e guarda** no Secrets Manager; o OpenTofu lê e repassa |
| ARN do certificado | `$(tofu output -raw acm_certificate_arn)` | `module.acm.certificate_arn` por referência |
| Ordem banco → app | `rollout status` antes do segundo install | `depends_on` + o grafo do OpenTofu |
| Upgrade | `helm upgrade` | mudar values/version + `tofu apply` |

Analogia da cozinha: no doc 41, o cozinheiro montava o prato e buscava o tempero na despensa com as próprias mãos. Agora o **pedido** (o código) diz "prato X, com o tempero que está no cofre (Secrets Manager)", e a cozinha (o OpenTofu) busca, monta e serve na ordem certa.

## O que foi criado

```
deploy.tofu (novo)
├── kubernetes_namespace_v1.delivery_tracking      namespace "delivery-tracking"
├── data.aws_secretsmanager_secret_version.db_master   lê usuário/senha do RDS
├── locals: db_credentials (jsondecode), delivery_tracking_db_url
└── helm_release.delivery_tracking                 chart local k8s/helm/delivery-tracking (1.1.0)
variables.tofu  ← + delivery_tracking_helm_values (namespace, image_repository, image_tag, ingress_host)
k8s/helm/delivery-tracking/  ← chart 1.1.0: aceita database.url (correção, ver abaixo)
```

São **2 recursos + 1 data source** novos na raiz.

## O fluxo da senha: do RDS ao Pod

```
module.database (aws_db_instance, manage_master_user_password = true)
   └─ o RDS gera a senha e guarda num secret do Secrets Manager
        ARN: module.database.db_password_secret_arn
              │
data "aws_secretsmanager_secret_version" "db_master"
   └─ secret_string = '{"username":"postgres","password":"..."}'
              │ jsondecode
local.db_credentials.username / .password
              │
helm_release: values (username) + set_sensitive (password)
              │
Secret "delivery-tracking-secret" no namespace (DB_PASSWORD)
              │ envFrom
Pod: o Spring lê DB_PASSWORD e conecta no RDS
```

Ninguém digita, vê ou commita a senha.

## Peça por peça

### O namespace

```hcl
resource "kubernetes_namespace_v1" "delivery_tracking" {
  metadata {
    name = var.delivery_tracking_helm_values.namespace   # "delivery-tracking"
  }
  depends_on = [module.eks]
}
```

| Peça | Por quê |
|------|---------|
| Namespace como recurso, e não `create_namespace = true` no release | O OpenTofu é **dono** do namespace: o `destroy` apaga, e outros recursos (quotas, secrets) podem referenciar. Com `create_namespace`, o Helm cria e **não apaga** no uninstall |
| `depends_on = [module.eks]` | O provider kubernetes precisa do cluster pronto. Depender do **módulo inteiro** inclui o node group e os add-ons |

### Ler a senha do RDS

```hcl
data "aws_secretsmanager_secret_version" "db_master" {
  secret_id  = module.database.db_password_secret_arn
  depends_on = [module.database]
}

locals {
  db_credentials           = jsondecode(data.aws_secretsmanager_secret_version.db_master.secret_string)
  delivery_tracking_db_url = "jdbc:postgresql://${module.database.db_endpoint}/${var.db_name}"
}
```

| Peça | O que faz | Detalhe |
|------|-----------|---------|
| `manage_master_user_password = true` (doc 26) | O RDS gera a senha do master e guarda no Secrets Manager | A senha nunca aparece no código |
| `data "aws_secretsmanager_secret_version"` | Lê a versão **atual** do secret | O `secret_string` é um JSON com `username` e `password` |
| `jsondecode(...)` | JSON → objeto HCL | `local.db_credentials.password` |
| `module.database.db_endpoint` | `host:5432` (o `endpoint` do RDS já traz a porta) | Por isso a URL fica `jdbc:postgresql://<endpoint>/<db_name>`, sem `:5432` a mais |
| `var.db_name` | `"delivery"` (o default) | ⚠️ não é `deliverydb` como no doc 41: o Flyway cria as tabelas no banco que a URL apontar |
| `depends_on = [module.database]` | Lê só depois do RDS existir | Num apply do zero, o data source vira `(known after apply)` e é lido durante o apply |

### O `helm_release`

```hcl
resource "helm_release" "delivery_tracking" {
  name      = var.delivery_tracking_helm_values.namespace        # "delivery-tracking"
  namespace = kubernetes_namespace_v1.delivery_tracking.metadata[0].name
  chart     = "${path.module}/k8s/helm/${var.delivery_tracking_helm_values.namespace}"

  values = [yamlencode({
    image    = { repository = ..., tag = ... }                  # algaworks/delivery-tracking:1.0.3
    database = { url = local.delivery_tracking_db_url, username = local.db_credentials.username }
    ingress  = {
      host        = var.delivery_tracking_helm_values.ingress_host
      annotations = { "alb.ingress.kubernetes.io/certificate-arn" = module.acm.certificate_arn }
    }
  })]

  set_sensitive = [{ name = "database.password", value = local.db_credentials.password }]

  wait    = true
  timeout = "300"
  depends_on = [module.database, module.acm, kubernetes_namespace_v1.delivery_tracking]
}
```

| Argumento | Equivale no CLI (doc 41) | Por quê |
|-----------|--------------------------|---------|
| `chart = "${path.module}/k8s/helm/..."` | `helm install ... k8s/helm/delivery-tracking` | Chart **local**, a mesma pasta da 6.16 |
| `values = [yamlencode({...})]` | `-f values-dev.yaml` | Valores do ambiente, montados com referências (RDS, ACM) |
| `set_sensitive` | `--set-string database.password=...` | O valor aparece como `(sensitive value)` no plan e nos logs |
| `wait = true` | `--wait` | O apply só termina quando os pods estão Ready: se a app não conectar no banco, o apply **falha** |
| `timeout = "300"` | `--timeout 5m` | A app leva ~30 s para subir (doc 41) + o pull da imagem |
| `depends_on` | a ordem "banco antes" | O RDS e o certificado prontos antes do install |

Plan real (state vazio, `-target=helm_release.delivery_tracking`):

```
  + resource "helm_release" "delivery_tracking" {
      + chart         = "./k8s/helm/delivery-tracking"
      + name          = "delivery-tracking"
      + namespace     = "delivery-tracking"
      + set_sensitive = [{ name = "database.password", value = (sensitive value) }]
      + timeout       = 300
      + values        = [ (sensitive value) ]
      + version       = "1.1.0"
      + wait          = true
    }
Plan: 43 to add, 0 to change, 0 to destroy.
```

- **`values = [(sensitive value)]`**: o values inteiro ficou sensível porque contém `local.db_credentials.username`, derivado de um data source com segredo. O OpenTofu propaga a sensibilidade.
- **43 to add**: o `-target` puxa tudo de que o release depende: VPC, EKS, ACM, RDS, namespace.

## O bug que foi corrigido: `database.url`

O `deploy.tofu` passa `database.url`, mas o chart da 6.16 **não tinha** esse value. O `secret.yaml` montava a URL só com `host/port/name`:

```yaml
DB_URL: {{ printf "jdbc:postgresql://%s:%v/%s" .Values.database.host .Values.database.port .Values.database.name | quote }}
```

Com os defaults (`postgres-0.postgres:5432/deliverydb`), o `url` do RDS seria **ignorado em silêncio** (o Helm não reclama de value desconhecido). A app tentaria um Postgres que não existe, o Flyway falharia, e o pod entraria em CrashLoop. O `wait = true` esperaria 300 s, e o apply falharia com `context deadline exceeded`.

A correção, no chart:

```yaml
# templates/secret.yaml
DB_URL: {{ .Values.database.url | default (printf "jdbc:postgresql://%s:%v/%s" .Values.database.host .Values.database.port .Values.database.name) | quote }}
```

```yaml
# values.yaml
database:
  url: ""        # JDBC completo; se preenchido, ignora host/port/name
```

- `url` preenchido (OpenTofu + RDS) → vale ele;
- vazio (CLI + Postgres no cluster, doc 41) → monta como antes. A 6.16 não quebra.

`Chart.yaml` subiu de `1.0.0` para **`1.1.0`**. Com chart **local**, o `helm_release` compara a `version` do chart: template mudou sem subir a versão = o plan não vê diferença e o cluster fica com o template antigo.

Conferido com `helm template` e os mesmos values do `deploy.tofu`:

```
com url:  DB_URL: "jdbc:postgresql://development-algadelivery-db.abc.us-east-1.rds.amazonaws.com:5432/delivery"
          image: "algaworks/delivery-tracking:1.0.3"
sem url:  DB_URL: "jdbc:postgresql://postgres-0.postgres:5432/deliverydb"
```

## Como aplicar e testar

> ⏸️ Não aplicado: o DNS de `ffadv.net.br` ainda não foi delegado ao Cloudflare (doc 41), então o ACM não valida e o `depends_on = [module.acm]` travaria o release.

```bash
source .env
dig +short NS ffadv.net.br                         # precisa mostrar *.ns.cloudflare.com

tofu apply -var-file=dev.tfvars -target=helm_release.delivery_tracking    # ~35 min do zero
# se falhar com Unauthorized (token do provider expirou na criação do cluster, doc 41): rode de novo

aws eks update-kubeconfig --region us-east-1 --name development-algadelivery-cluster
helm list -n delivery-tracking                     # delivery-tracking  deployed  delivery-tracking-1.1.0
kubectl get pods,hpa,ingress -n delivery-tracking
kubectl logs -n delivery-tracking deploy/delivery-tracking | grep -E "Flyway|Started"
#   Database: jdbc:postgresql://development-...rds.amazonaws.com:5432/delivery (PostgreSQL 17.x)

# tabelas do Flyway no RDS (um pod com psql dentro da VPC)
kubectl run psql -n delivery-tracking --rm -it --restart=Never --image=postgres:17 -- \
  psql "postgresql://postgres:<senha>@<endpoint>/delivery" -c '\dt'

# HTTPS (com as subnets resolvidas, ver ponto 1, e o CNAME DNS only)
curl https://delivery-tracking.dev.ffadv.net.br/actuator/health
```

Limpeza: `tofu destroy -var-file=dev.tfvars`. O `helm_release` é desinstalado (o Ingress sai e o LBC apaga o ALB **enquanto o controller ainda existe**: o grafo destrói o release antes do `module.eks`), depois o namespace, depois o RDS e o resto.

## ⚠️ Pontos de atenção

### 1. Sem subnets, sem ALB

O `deploy.tofu` não usa o `values-dev.yaml` (doc 41), então não passa a anotação `alb.ingress.kubernetes.io/subnets`. As subnets públicas continuam **sem** a tag `kubernetes.io/role/elb` (doc 37, ponto 1). O release fica `deployed` (o `wait` não espera Ingress), mas o Ingress **não ganha ALB**. Saídas: a tag no `modules/vpc` (o certo), ou `"alb.ingress.kubernetes.io/subnets" = join(",", module.vpc.subnet_pub_ids["public"])` nas `annotations`.

### 2. O certificado entra por `annotations`

O chart tem `ingress.certificateArn` para isso. Funciona pelas `annotations`, mas se alguém preencher os dois, a chave sai **duplicada** no YAML do Ingress. Prefira `ingress = { certificateArn = module.acm.certificate_arn }`.

### 3. Namespace e nome derivados da mesma variável

- `name`, `namespace` e a **pasta do chart** saem de `var.delivery_tracking_helm_values.namespace`. Trocar o namespace para `algadelivery` (o da 6.16) faria o OpenTofu procurar o chart em `k8s/helm/algadelivery`, que não existe. Campos separados (`release_name`, `namespace`, `chart_path`) evitam o acoplamento.
- E o namespace aqui é `delivery-tracking`, não o `algadelivery` do doc 41.

### 4. A senha vai para o state

O data source guarda o `secret_string` no state, e o `helm_release` guarda os values. O `set_sensitive` só **esconde** do plan/log, não do state. O state no S3 precisa ser tratado como segredo (criptografia, acesso restrito), o que já vale para o resto do projeto.

### 5. Rotação de senha = upgrade

O secret gerenciado pelo RDS pode ser **rotacionado** (padrão: a cada 7 dias). A senha nova aparece no próximo plan como mudança no `helm_release`. O apply atualiza o Secret, e o `checksum/secret` (doc 41) faz rollout dos pods com a senha nova. Bom: a app acompanha. Mas: entre a rotação e o próximo `tofu apply`, pods que reiniciarem usam a senha **antiga** do Secret do k8s e falham.

### 6. Chart local × `version`

Mudou template, suba a `version` do `Chart.yaml`. Sem isso, o plan diz "No changes" e o cluster fica com o template antigo (foi o que levou ao `1.1.0`).

### 7. `domain_name` no `example.tfvars`

Está `"ffadv.net.br"`. Um certificado só para o domínio raiz **não cobre** `delivery-tracking.dev.ffadv.net.br`. Para o Ingress, o certo é `"*.dev.ffadv.net.br"` (doc 39, tabela do curinga).

### 8. `depends_on = [module.acm]` amarra a app ao DNS

Se o certificado não validar (como no doc 41), o release **nem começa**, mesmo que a aplicação pudesse subir sem HTTPS. É uma escolha: sem certificado, não publica.

## Pegadinhas

- **Value desconhecido não dá erro no Helm**: `database.url` num chart que não o usa é ignorado em silêncio. O `helm template` com os mesmos values é a forma de conferir.
- **`endpoint` × `address` do RDS**: `endpoint` = `host:porta`; `address` = só o host. Misturar dá `host:5432:5432`.
- **`timeout = "300"` é em segundos** (no CLI, `--timeout` usa duração: `5m`).
- **`wait = true` não espera o ALB**: só Deployments/StatefulSets/Services prontos. O `kubectl get ingress` mostra o ADDRESS depois.
