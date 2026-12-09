# 35. Helm: chart, values e release

Visão geral: [ARQUITETURA.md](ARQUITETURA.md) · Cluster: [30-eks.md](30-eks.md) · Volumes e StorageClass gp3: [34-eks-ebs-csi-driver.md](34-eks-ebs-csi-driver.md) · Módulos (comparação): [21-modules.md](21-modules.md) · tfvars (comparação): [29-ambientes-com-tfvars.md](29-ambientes-com-tfvars.md) · Comandos: [31-comandos.md](31-comandos.md#helm-doc-35)

> O Helm em si é grátis. O que custa é o que o chart cria: aqui, um **PVC de 2 GiB na gp3** (um EBS, ~US$ 0,16/mês), que **não** some no `helm uninstall` (ver [ponto 5](#5-uninstall-não-apaga-o-pvc)).

## Para que serve

Até aqui, os manifestos do projeto são YAML puro: `k8s/whoami.yaml`, `k8s/pvc-demo.yaml`. Funcionam, mas:

- **Valores fixos:** para mudar a senha, o tamanho do disco ou a imagem, você edita o YAML. Para ter dev e prod, copia o arquivo e edita as duas cópias.
- **Sem versão:** o cluster não sabe que "o Postgres" é um conjunto de 3 objetos (Secret + Service + StatefulSet) que andam juntos.
- **Sem volta:** um `kubectl apply` errado não tem "desfazer".

O **Helm** resolve isso. Ele é o "gerenciador de pacotes" do Kubernetes, como o `apt` ou o `brew`.

Analogia da cozinha (docs 30–34): o **chart** é a **receita padronizada** do prato, com espaços em branco ("___ g de sal"). Os **values** são os **ingredientes do dia** que preenchem esses espaços. A **release** é o **prato servido na mesa 7**, com o registro de cada vez que ele foi refeito.

## Os 3 conceitos

| Conceito | O que é | Neste projeto | Paralelo no OpenTofu |
|----------|---------|---------------|----------------------|
| **Chart** | Um pacote: templates de YAML + valores padrão + metadados | `k8s/helm/postgres/` | Um **módulo** (`modules/rds/`) |
| **Values** | Os valores que preenchem os templates | `values.yaml` (padrão) + `-f`/`--set` | As **variáveis** e o `dev.tfvars` |
| **Release** | Uma **instalação** do chart no cluster, com nome, namespace e histórico de revisões | `helm install db k8s/helm/postgres` → release `db` | O **state** (o que está aplicado e em qual versão) |

```
 Chart (templates com {{ }})    Values (values.yaml + -f + --set)
              │                          │
              └──────────┬───────────────┘
                         ▼
            helm renderiza (Go templates)
                         │
                         ▼
          manifestos YAML prontos (Secret, Service, StatefulSet)
                         │  enviados à API do Kubernetes
                         ▼
   Release "db" · namespace default · revisão 1 · status deployed
   (o Helm guarda a release num Secret: sh.helm.release.v1.db.v1)
```

Um mesmo chart pode virar várias releases: `db-pedidos` e `db-entregas`, ou `db` no namespace `dev` e `db` no namespace `prod`. É como chamar o mesmo módulo duas vezes (doc 23, bastion/rancher).

## Anatomia do chart

```
k8s/helm/postgres/
├── Chart.yaml                 ← a "etiqueta" do pacote (nome, versões)
├── values.yaml                ← os valores padrão
└── templates/                 ← os YAML com {{ }} (nome OBRIGATÓRIO: "templates", no plural)
    ├── postgres.secret.yaml
    ├── postgres.headless.service.yaml
    └── postgres.statefulset.yaml
```

### `Chart.yaml`

```yaml
apiVersion: v2          # formato de chart do Helm 3+ (v1 era o Helm 2)
name: postgres-aw       # nome do chart (aparece em "helm list" e no "# Source:" do template)
description: A Helm chart for Kubernetes
type: application       # "application" instala coisas; "library" só oferece funções para outros charts
version: 1.0.0          # versão do CHART: suba a cada mudança nos templates/values
appVersion: "17.5"      # versão do APP empacotado (o PostgreSQL): só informativa
```

| Campo | Para que | Detalhe |
|-------|----------|---------|
| `version` | Versão **do pacote** | SemVer obrigatório. Mudou um template? `1.0.0` → `1.0.1` |
| `appVersion` | Versão **do que está dentro** | Texto livre, aparece em `helm list`. Pode ser usado no template como `{{ .Chart.AppVersion }}` |

### O bug que estava aqui: `template/` × `templates/`

O chart começou com a pasta **`template/`** (singular). O Helm só lê **`templates/`**, e o erro é silencioso:

```
$ helm lint k8s/helm/postgres
[WARNING] templates/: directory does not exist
1 chart(s) linted, 0 chart(s) failed        ← "passou"

$ helm template demo k8s/helm/postgres
                                              ← nada: zero manifestos
```

Um `helm install` assim cria uma release `deployed`... vazia. A pasta foi renomeada em 2026-12-06; agora o `helm template` gera os 3 objetos.

### Arquivos opcionais (ainda não usados)

| Arquivo | Para que |
|---------|----------|
| `templates/_helpers.tpl` | Funções reutilizáveis (nomes, labels). Arquivos com `_` não viram manifesto |
| `templates/NOTES.txt` | Mensagem impressa depois do `install` ("conecte com: kubectl exec ...") |
| `.helmignore` | Arquivos que não entram no pacote (como o `.gitignore`) |
| `charts/` + `dependencies:` no `Chart.yaml` | Charts dos quais este depende (subcharts) |
| `values.schema.json` | Valida os values (tipo, obrigatório), como o `validation` das variáveis (doc 06) |

## Os templates, passo a passo

Um template é o YAML normal com **marcadores `{{ }}`** da linguagem de templates do Go. O Helm troca cada marcador por um valor antes de enviar para o cluster.

```yaml
# templates/postgres.statefulset.yaml (trecho)
spec:
  replicas: {{ .Values.replicaCount }}                                 # → 1
  template:
    spec:
      containers:
      - name: postgres
        image: {{ .Values.image.repository }}:{{ .Values.image.tag }}  # → algadelivery:v1.0.0
        imagePullPolicy: {{ .Values.image.pullPolicy }}                # → IfNotPresent
```

| Objeto | De onde vem | Exemplo |
|--------|-------------|---------|
| `.Values` | `values.yaml` + `-f` + `--set` | `.Values.storage.size` → `2Gi` |
| `.Release.Name` | O nome que você deu no `install` | `db` |
| `.Release.Namespace` | O namespace da release | `default` |
| `.Release.Revision` | O número da revisão | `1`, `2`... |
| `.Chart.Name` / `.Chart.Version` / `.Chart.AppVersion` | O `Chart.yaml` | `postgres-aw` / `1.0.0` / `17.5` |

### Onde cada valor do `values.yaml` é usado

| Valor | Padrão | Usado em |
|-------|--------|----------|
| `replicaCount` | `1` | StatefulSet `spec.replicas` |
| `image.repository` / `image.tag` | `algadelivery` / `"v1.0.0"` | StatefulSet `image` |
| `image.pullPolicy` | `IfNotPresent` | StatefulSet `imagePullPolicy` |
| `port` | `5432` | Service `port` e StatefulSet `containerPort` (**um** valor, dois lugares: não divergem) |
| `storage.size` / `className` / `accessMode` | `2Gi` / `gp3` / `ReadWriteOnce` | `volumeClaimTemplates` (a gp3 do doc 34) |
| `storage.path` | `/var/lib/postgresql/data` | `mountPath` e `PGDATA` (`<path>/pgdata`) |
| `credential.username` / `password` / `database` | `postgres` / *(texto puro)* / `deliverydb` | Secret `stringData` → variáveis `POSTGRES_*` |

### Funções úteis (para a próxima versão do chart)

| Função | Exemplo | Para que |
|--------|---------|----------|
| `quote` | `{{ .Values.credential.password \| quote }}` | Garante que o valor vira **texto** no YAML (ver [ponto 4](#4-valores-sem-quote)) |
| `default` | `{{ .Values.image.tag \| default .Chart.AppVersion }}` | Valor de reserva se o value estiver vazio |
| `toYaml` + `nindent` | `{{- toYaml .Values.resources \| nindent 12 }}` | Copia um bloco inteiro do values (ex.: `resources`) com a indentação certa |
| `required` | `{{ required "defina credential.password" .Values.credential.password }}` | Falha a renderização se o valor não vier |

O `|` é um **pipe**: o valor da esquerda entra como último argumento da função da direita, como no shell.

## O que este chart cria

| Objeto | Nome | Para que |
|--------|------|----------|
| **Secret** | `postgres-cred` | Usuário, senha e banco. `stringData` aceita texto puro; o Kubernetes guarda em **base64** (codificado, **não** criptografado) |
| **Service headless** | `postgres` | `clusterIP: None`: não tem IP virtual. O DNS (coredns, doc 33) devolve o IP **de cada pod**: `postgres-0.postgres.default.svc.cluster.local` |
| **StatefulSet** | `postgres` | Como um Deployment, mas cada pod tem **nome fixo** (`postgres-0`, `postgres-1`) e **disco próprio**. `serviceName: postgres` liga os nomes DNS ao Service headless |
| **PVC** (gerado) | `dados-postgres-0` | Criado pelo `volumeClaimTemplates`: um PVC por pod, `<template>-<pod>`. O CSI driver (doc 34) cria o EBS gp3 de 2 GiB |

Por que StatefulSet e não Deployment? Num Deployment, os pods são intercambiáveis e um PVC `ReadWriteOnce` não pode ser compartilhado. No StatefulSet, o `postgres-0` que morre **volta com o mesmo nome e o mesmo disco**: o banco não perde os dados.

## Values e precedência

Os valores podem vir de três lugares. O mais à direita vence:

```
values.yaml do chart   <   -f arquivo1.yaml   <   -f arquivo2.yaml   <   --set chave=valor
   (padrão)                 (por ambiente)          (o último -f vence)     (linha de comando)
```

```bash
# usa só os padrões
helm install db k8s/helm/postgres

# arquivo por ambiente (fora do chart, como o dev.tfvars)
helm install db k8s/helm/postgres -f values-dev.yaml

# sobrescreve um valor pontual; chaves aninhadas com ponto
helm install db k8s/helm/postgres --set storage.size=5Gi --set replicaCount=1

# segredo sem gravar em arquivo
helm install db k8s/helm/postgres --set credential.password="$PG_PASS"

# o que a release está usando
helm get values db            # só o que você passou
helm get values db --all      # tudo, já mesclado com os padrões
```

Com o OpenTofu é igual: default da variável < `.tfvars` < `-var` (doc 06).

## A release: ciclo de vida

```bash
helm install db k8s/helm/postgres                       # revisão 1 · deployed
helm upgrade db k8s/helm/postgres --set storage.size=3Gi    # revisão 2 · deployed (a 1 vira superseded)
helm history db
# REVISION  STATUS      CHART             APP VERSION  DESCRIPTION
# 1         superseded  postgres-aw-1.0.0 17.5         Install complete
# 2         deployed    postgres-aw-1.0.0 17.5         Upgrade complete
helm rollback db 1                                      # cria a revisão 3 com o conteúdo da 1
helm uninstall db                                       # apaga os objetos e o histórico
```

| Comando | O que faz | Detalhe |
|---------|-----------|---------|
| `install <release> <chart>` | Primeira instalação | Falha se a release já existir |
| `upgrade <release> <chart>` | Aplica mudanças (chart ou values) | Cada upgrade = nova **revisão** |
| `upgrade --install` | Instala se não existir, atualiza se existir | O mais usado em CI/CD |
| `history` | Lista as revisões | Status: `deployed` (atual), `superseded` (antiga), `failed`, `pending-*` |
| `rollback <release> <rev>` | Volta ao conteúdo de uma revisão | **Não apaga** o histórico: cria uma revisão nova |
| `uninstall` | Remove a release | Não apaga PVCs de StatefulSet (ponto 5) |
| `--namespace X --create-namespace` | Instala em outro namespace | A release **pertence** ao namespace: `helm list` sem `-n` não a mostra |

Onde o Helm guarda a release? Num **Secret** no namespace da release, um por revisão:

```bash
kubectl get secret -l owner=helm
# sh.helm.release.v1.db.v1   helm.sh/release.v1   1   5m
# sh.helm.release.v1.db.v2   helm.sh/release.v1   1   1m
```

É o "state" do Helm: o chart, os values e os manifestos de cada revisão, comprimidos. Apagar esses Secrets faz o Helm "esquecer" a release, mas os objetos continuam no cluster (como os órfãos do doc 33).

## Ver antes de aplicar (o "plan" do Helm)

| Comando | Precisa de cluster? | O que mostra |
|---------|---------------------|--------------|
| `helm lint k8s/helm/postgres` | Não | Erros de estrutura e de template |
| `helm template db k8s/helm/postgres` | Não | Os manifestos renderizados, exatamente como iriam para o cluster |
| `helm template ... -s templates/postgres.secret.yaml` | Não | Só um arquivo |
| `helm install db ... --dry-run=server` | Sim | Renderiza **e** valida na API do cluster, sem criar nada |
| `helm diff upgrade db ...` (plugin `helm-diff`) | Sim | O que muda entre a release atual e a nova: o mais próximo de um `tofu plan` |

### Testado aqui (2026-12-06, Helm v4.3.2, sem cluster)

```
$ helm lint k8s/helm/postgres
[INFO] Chart.yaml: icon is recommended
1 chart(s) linted, 0 chart(s) failed

$ helm template demo k8s/helm/postgres | grep "^kind:"
kind: Secret
kind: Service
kind: StatefulSet

$ helm template demo k8s/helm/postgres | kubectl apply --dry-run=client -f -
secret/postgres-cred created (dry run)
service/postgres created (dry run)
statefulset.apps/postgres created (dry run)
```

## Como testar no cluster

No EKS (docs 30–34, com o CSI driver e a gp3) ou no Kind (`k8s/TUTORIAL.md`, trocando `storage.className` para `standard`):

```bash
helm install db k8s/helm/postgres --set credential.password="$PG_PASS"
helm list
kubectl get sts,svc,secret,pvc -l app=postgres
kubectl get pod postgres-0 -w                          # Running

# conectar no banco
kubectl exec -it postgres-0 -- psql -U postgres -d deliverydb -c 'select version();'

# upgrade + histórico + rollback
helm upgrade db k8s/helm/postgres --reuse-values --set image.pullPolicy=Always
helm history db
helm rollback db 1

# limpeza (o PVC fica: apague à mão)
helm uninstall db
kubectl delete pvc -l app=postgres
```

## ⚠️ Pontos de atenção

### 1. A senha está no `values.yaml`

O `values.yaml` vai para o Git com a senha em texto puro, e o Secret no cluster só guarda em base64. Opções, da mais simples à mais robusta:

| Opção | Como |
|-------|------|
| Valor fora do Git | Tirar a senha do `values.yaml` e passar `--set credential.password="$PG_PASS"` ou `-f secrets-dev.yaml` (no `.gitignore`), como o `.env` e o `dev.tfvars` |
| Falhar sem senha | `{{ required "defina credential.password" .Values.credential.password }}` |
| Secret existente | O chart recebe o nome de um Secret criado por fora (`existingSecret`) |
| Gerenciador de segredos | External Secrets Operator lendo do **Secrets Manager** (onde o RDS do doc 26 já guarda a senha) |

E troque a senha atual: ela já está no disco e iria para o histórico do Git.

### 2. Nomes fixos

`postgres`, `postgres-cred` e o label `app: postgres` estão escritos à mão. Duas releases no mesmo namespace (`db-pedidos` e `db-entregas`) tentariam criar os mesmos objetos, e o Helm recusa com `... exists and cannot be imported into the current release`. O padrão é usar o nome da release:

```yaml
metadata:
  name: {{ .Release.Name }}-postgres
```

(normalmente dentro de uma função no `_helpers.tpl`, como o `helm create` gera).

### 3. A imagem `algadelivery:v1.0.0`

Não é a imagem oficial do PostgreSQL, embora o `appVersion` diga `17.5`. No Kind ela funciona depois de um `kind load docker-image ... --name algadelivery`. No EKS, o node tenta baixar `docker.io/library/algadelivery` e o pod fica em `ImagePullBackOff`. Para o EKS, use `postgres:17.5` ou publique a imagem num **ECR** (os nodes já podem ler o ECR: `AmazonEC2ContainerRegistryReadOnly`, doc 32).

### 4. Valores sem `quote`

`{{ .Values.credential.password }}` é colado como está. Se a senha (ou a tag) tiver só dígitos, como `12345`, o YAML entende **número**, e o `stringData` do Secret exige texto: a API pode recusar o objeto. `| quote` resolve:

```yaml
POSTGRES_PASSWORD: {{ .Values.credential.password | quote }}
```

### 5. `uninstall` não apaga o PVC

O PVC `dados-postgres-0` é criado pelo **StatefulSet**, não pelo Helm. O `helm uninstall` apaga o StatefulSet, mas o Kubernetes mantém o PVC de propósito (para não perder dados). O EBS de 2 GiB **continua cobrando**, inclusive depois de um `tofu destroy` do cluster (doc 34, ponto 5). Sempre:

```bash
helm uninstall db && kubectl delete pvc -l app=postgres
```

### 6. Falta o básico de produção

Sem `resources` (requests/limits de CPU e memória), sem `readinessProbe`/`livenessProbe` (o Kubernetes não sabe se o Postgres está pronto) e sem as labels padrão `app.kubernetes.io/name`, `app.kubernetes.io/instance`.

### 7. Nome do chart × nome da pasta

O chart se chama `postgres-aw`, mas a pasta é `postgres`. Funciona, mas confunde: `helm list` mostra `postgres-aw-1.0.0`. O comum é usar o mesmo nome.

### 8. Helm 4

A versão instalada é a **v4.3.2**. Os comandos deste doc são iguais no Helm 3; muitos tutoriais e charts públicos ainda falam do 3.

## Um chart de aplicação de verdade

O desafio do [doc 41](41-helm-chart-delivery-tracking.md) aplica tudo isto ao delivery-tracking: `required`, `range`, `checksum/config`, HPA sem `replicas`, override do chart do Postgres e upgrade/rollback medidos no EKS.

## Helm pelo OpenTofu

Tudo o que este doc faz com o `helm` na linha de comando também pode ser feito pelo **provider `helm`** do OpenTofu: `helm_release` = `install`/`upgrade`, `values = [yamlencode(...)]` = `-f`. Foi assim que o AWS Load Balancer Controller entrou no projeto: [doc 37](37-aws-load-balancer-controller-helm.md).

## Pegadinhas

- **`templates/` no plural**: com outro nome, o chart instala **nada** e não dá erro.
- **`helm upgrade` sem `-f`/`--set`** volta aos valores **padrão** do chart. Use os mesmos `-f` do install ou `--reuse-values` (que reaproveita os values da última revisão, mas ignora values **novos** do chart).
- **`--set` com tipos:** `--set image.tag=1.0` vira número `1`; use `--set-string image.tag=1.0`. Listas: `--set 'lista={a,b}'`.
- **Indentação:** template gera texto, não objeto. Um `{{ }}` mal indentado vira YAML inválido. O `nindent` existe para isso.
- **A release é do namespace:** `helm list` mostra só o namespace atual; `helm list -A` mostra todos.
- **`kubectl edit` num objeto do Helm:** a mudança some no próximo `upgrade` (como mexer no console num recurso do OpenTofu).
