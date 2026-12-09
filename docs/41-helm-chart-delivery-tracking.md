# 41. Desafio: Helm chart do delivery-tracking no EKS

Visão geral: [ARQUITETURA.md](ARQUITETURA.md) · Helm (chart, values, release): [35-helm-chart-values-release.md](35-helm-chart-values-release.md) · Ingress/ALB: [37](37-aws-load-balancer-controller-helm.md), [38](38-ingress-host-path-cloudflare.md) · ACM: [39](39-acm-https-cloudflare.md) · Módulos: [40](40-modulos-eks-acm.md) · Comandos: [31-comandos.md](31-comandos.md#helm-delivery-tracking-doc-41)

> 💲 O chart é grátis. O que custa é o ambiente onde ele roda: EKS + NAT + node + ALB, ~US$ 0,25/h. O volume do Postgres (gp3, 2 GiB) custa ~US$ 0,16/mês **e não é apagado pelo `helm uninstall`** (ver [limpeza](#limpeza)).

## Para que serve

No Kind (aula 5.22), o delivery-tracking eram **seis YAML soltos com tudo fixo**: porta, imagem `delivery-tracking:v1.0.0` (carregada com `kind load`), senha `postgres`, Ingress do Traefik com host `.test`. Para levar ao EKS, seria preciso editar os seis arquivos, e de novo para prod.

O chart separa as duas coisas:
- **template** (estrutura): "o Deployment tem um container, com esta porta, estas probes...";
- **values** (ambiente): "a porta é 8080, o host é `delivery-tracking.dev...`, a senha é X".

Analogia da cozinha (docs 30–40): o chart é a **ficha técnica** do prato, com os ingredientes em branco. Cada filial (dev, prod) preenche as quantidades e a apresentação, mas o prato é sempre o mesmo. A **release** é o prato servido numa mesa específica (`delivery-tracking` no namespace `algadelivery`).

## Kind × EKS: o que virou value

| Manifesto da 5.22 | No Kind | No EKS (chart) | Value |
|-------------------|---------|----------------|-------|
| Imagem | `delivery-tracking:v1.0.0` (local, `kind load`) | `gabriel58221/delivery-tracking:1.2.0` (Docker Hub, publicada pelo pipeline do GitLab) | `image.repository`, `image.tag` (vazio = `appVersion`) |
| Porta | `8080` em **4 lugares** (ConfigMap, `containerPort`, 3 probes) + `targetPort` | **um lugar só** | `containerPort` |
| Senha | `postgres` no Secret | **sem padrão**: o install falha sem ela | `database.password` + `required` |
| Banco | `jdbc:postgresql://postgres-0.postgres:5432/deliverydb` fixo | montado de partes | `database.host/port/name/username` |
| Kafka | `kafka-0.kafka:9092` (havia Kafka no Kind) | não há Kafka; a app sobe sem ele | `config.SPRING_KAFKA_ADMIN_AUTOCREATE: "false"` |
| Ingress | `traefik`, nome `algadelivery`, host `.algashop.test` | `alb`, nome **`delivery-tracking`**, HTTPS com ACM, `group.name: algadelivery` | `ingress.*` |
| Réplicas | `replicas: 2` **e** HPA | sem `replicas` quando o HPA está ligado | `autoscaling.*`, `replicaCount` |
| Recursos, probes, JVM | fixos | iguais, mas ajustáveis | `resources`, `probes`, `javaToolOptions` |

## O que foi criado

```
k8s/helm/delivery-tracking/
├── Chart.yaml            name delivery-tracking · version 1.0.0 · appVersion 1.2.0
├── values.yaml           estrutura e padrões seguros (sem senha, sem host)
├── values-dev.yaml       override do ambiente dev: host + subnets
└── templates/
    ├── _helpers.tpl      nome, labels padrão e o selector "app: delivery-tracking"
    ├── configmap.yaml    SERVER_PORT (do containerPort) + range do mapa config
    ├── secret.yaml       DB_URL montado, DB_PASSWORD com required
    ├── deployment.yaml   sem replicas com HPA, checksum/config e checksum/secret, porta nomeada http
    ├── service.yaml      porta 80 → targetPort: http
    ├── ingress.yaml      ALB, HTTPS, group.name, certificate-arn opcional, anotações extras
    └── hpa.yaml          se autoscaling.enabled
k8s/helm/postgres/values-eks.yaml   override do chart da 6.09 (imagem), SEM mexer no chart
```

## Os templates, peça por peça

### A porta num lugar só

```yaml
# values.yaml
containerPort: 8080
```

| Onde a porta é usada | Como o chart resolve |
|----------------------|----------------------|
| `SERVER_PORT` (o Spring escuta nela) | `configmap.yaml`: `SERVER_PORT: {{ .Values.containerPort \| quote }}` |
| `containerPort` | `deployment.yaml`: `containerPort: {{ .Values.containerPort }}` com `name: http` |
| As 3 probes | `port: http`: pelo **nome**, não pelo número |
| Service | `targetPort: http` |
| Ingress | `port: { name: http }` (a porta 80 do Service, também nomeada) |

Mudou para 9090? Uma linha no values. A porta **nomeada** é o truque: depois de declarada uma vez no container, todo o resto aponta para o nome.

### Senha obrigatória: `required`

```yaml
# templates/secret.yaml
DB_PASSWORD: {{ required "database.password é obrigatório: passe --set-string database.password=<a mesma senha do chart postgres>" .Values.database.password | quote }}
```

`required` interrompe a renderização se o valor estiver vazio. Sem a senha, nem o `helm template` nem o `helm install` passam:

```
$ helm template delivery-tracking k8s/helm/delivery-tracking -f k8s/helm/delivery-tracking/values-dev.yaml
Error: execution error at (delivery-tracking/templates/secret.yaml:11:18): database.password é obrigatório: passe --set-string database.password=<a mesma senha do chart postgres>
```

O `helm lint` sem a senha só avisa (`level=WARN msg="missing required values"`), porque ele valida a estrutura e não o ambiente. O `ingress.host` também usa `required`.

### ConfigMap a partir de um mapa: `range` + `quote`

```yaml
data:
  SERVER_PORT: {{ .Values.containerPort | quote }}
  {{- range $key, $value := .Values.config }}
  {{ $key }}: {{ $value | quote }}
  {{- end }}
```

Variável nova no ambiente = uma chave nova em `config:`, sem mexer no template. O `| quote` é obrigatório: no ConfigMap **todo valor é string**, e um `false` ou `8080` sem aspas seria rejeitado pela API (`cannot unmarshal bool into ... string`).

### Sem `replicas` quando há HPA

```yaml
spec:
  {{- if not .Values.autoscaling.enabled }}
  replicas: {{ .Values.replicaCount }}
  {{- end }}
```

Se o Deployment tivesse `replicas: 2` e o HPA tivesse escalado para 4, cada `helm upgrade` reaplicaria `replicas: 2`, derrubando 2 pods no meio do pico até o HPA reagir de novo. Sem o campo, quem manda nas réplicas é só o HPA. Conferido: `grep -c replicas:` no Deployment renderizado = **0**.

### `checksum/config`: reiniciar quando a config muda

```yaml
template:
  metadata:
    annotations:
      checksum/config: {{ include (print $.Template.BasePath "/configmap.yaml") . | sha256sum }}
      checksum/secret: {{ include (print $.Template.BasePath "/secret.yaml") . | sha256sum }}
```

Variável de ambiente só é lida quando o container **sobe**. Um `helm upgrade` que muda só o ConfigMap atualiza o objeto, mas os pods continuam com o valor antigo. Com o hash do ConfigMap como anotação **do pod**, a config muda → o hash muda → o pod template muda → o Deployment faz rollout.

### O Ingress

```yaml
metadata:
  name: delivery-tracking                     # NÃO "algadelivery"
  annotations:
    alb.ingress.kubernetes.io/scheme: internet-facing
    alb.ingress.kubernetes.io/target-type: ip
    alb.ingress.kubernetes.io/listen-ports: '[{"HTTP": 80}, {"HTTPS": 443}]'
    alb.ingress.kubernetes.io/ssl-redirect: "443"
    alb.ingress.kubernetes.io/healthcheck-path: /actuator/health/readiness
    alb.ingress.kubernetes.io/group.name: algadelivery
    alb.ingress.kubernetes.io/certificate-arn: <se ingress.certificateArn tiver valor>
```

- **Nome próprio**: no Kind os três Ingress se chamavam `algadelivery` de propósito (cada `apply` substituía o anterior). No ALB, quem junta Ingress é o `group.name`. Reusar o **nome** de outro Ingress substitui a regra dele, e o `kubectl apply` responde só `configured`, sem avisar.
- **`healthcheck-path: /actuator/health/readiness`**: o target group só manda tráfego para o pod que o Spring considera pronto.
- **`certificate-arn` opcional** (`{{- with }}`): vazio, o LBC procura sozinho um certificado do ACM que cubra o host (doc 39).

## O Postgres: o chart da 6.09 sem alteração

A armadilha está no `values.yaml` dele:

```yaml
image:
  repository: algadelivery
  tag: "v1.0.0"
```

Essa imagem **não existe** no Docker Hub (era uma imagem local da aula). O pod ficaria em `ImagePullBackOff`. A correção é um **override**, sem tocar no chart:

```yaml
# k8s/helm/postgres/values-eks.yaml
image:
  repository: postgres
  tag: "17.5"           # o appVersion do chart
```

A senha também vem de fora (`--set-string credential.password=...`): o `values.yaml` do chart tem uma senha fixa commitada, e o override **não** a repete.

## Como subir

```bash
source .env
aws eks update-kubeconfig --region us-east-1 --name development-algadelivery-cluster

PG_PASS=$(openssl rand -hex 16)        # guarde: a MESMA senha vai nas duas releases

# 1) banco primeiro
helm install postgres k8s/helm/postgres -n algadelivery --create-namespace \
  -f k8s/helm/postgres/values-eks.yaml \
  --set-string credential.password=$PG_PASS
kubectl rollout status statefulset/postgres -n algadelivery

# 2) a aplicação
helm install delivery-tracking k8s/helm/delivery-tracking -n algadelivery \
  -f k8s/helm/delivery-tracking/values-dev.yaml \
  --set-string database.password=$PG_PASS \
  --set-string ingress.certificateArn=$(tofu output -raw acm_certificate_arn)
kubectl rollout status deploy/delivery-tracking -n algadelivery
```

Para passar uma **anotação** por `--set`, os pontos da chave precisam de escape:

```bash
--set-string 'ingress.annotations.alb\.ingress\.kubernetes\.io/subnets=subnet-a\,subnet-b'
```

(a vírgula também, senão o Helm a lê como separador de valores). Por isso as subnets ficaram no `values-dev.yaml`.

### Por que o banco antes

O Flyway roda **no boot** da aplicação. Sem o Postgres pronto, a conexão falha, o Spring não sobe, a `startupProbe` estoura e o pod entra em `CrashLoopBackOff`. O `rollout status` do StatefulSet antes do segundo install evita isso.

### Por que a senha tem que bater

A imagem do Postgres só lê `POSTGRES_PASSWORD` no **primeiro boot com o volume vazio**: ela cria o usuário e grava a senha **dentro do volume**. Depois disso:
- mudar a senha no Secret (ou no `--set`) **não muda o banco**;
- o delivery-tracking com a senha nova recebe `FATAL: password authentication failed`.

E o PVC sobrevive ao `helm uninstall` (abaixo): um install futuro com outra senha encontra o volume antigo, com a senha **antiga**.

## Provas (saídas reais)

```
$ helm list -n algadelivery
NAME             	NAMESPACE   	REVISION	STATUS  	CHART                  	APP VERSION
delivery-tracking	algadelivery	1       	deployed	delivery-tracking-0.1.0	1.2.0
postgres         	algadelivery	1       	deployed	postgres-aw-1.0.0      	17.5

$ kubectl get hpa -n algadelivery
NAME                REFERENCE                      TARGETS       MINPODS   MAXPODS   REPLICAS
delivery-tracking   Deployment/delivery-tracking   cpu: 3%/80%   2         4         2
```

A aplicação foi instalada com `--set ingress.enabled=false` (ver [HTTPS pendente](#https-pelo-alb-️-pendente)); a prova de saúde foi feita de dentro do cluster.

O HPA mostrou `cpu: <unknown>/80%` no primeiro minuto (o metrics-server ainda não tinha amostras) e depois `3%/80%`: 3% de **250m** (o `requests.cpu`), ou seja, ~4m por pod (`kubectl top`: 4m).

```
$ kubectl exec -n algadelivery postgres-0 -- psql -U postgres -d deliverydb -c '\dt'
 public | delivery              | table | postgres
 public | flyway_schema_history | table | postgres
 public | item                  | table | postgres

$ ... -c 'select version, description, success from flyway_schema_history'
 1       | Create delivery tables | t
```

Nos logs: `Flyway ... Database: jdbc:postgresql://postgres-0.postgres:5432/deliverydb (PostgreSQL 17.5)`, `Tomcat started on port 8080`, `Started DeliveryTrackingApplication in 29.506 seconds`, e **nenhuma tentativa de conexão ao Kafka** no boot.

```
$ kubectl run curl-test -n algadelivery --rm -i --restart=Never --image=curlimages/curl -- \
    curl -s http://delivery-tracking/actuator/health
{"status":"UP","groups":["liveness","readiness"]}
```

### HTTPS pelo ALB: ⏸️ pendente

A prova `curl https://delivery-tracking.dev.<dominio>/actuator/health` pelo ALB **não foi feita**:
- o domínio usado foi `ffadv.net.br`. O `cloudflare_zone_id` do `dev.tfvars` é dessa zona, então o apply rodou com `-var 'domain_name=*.dev.ffadv.net.br'`;
- o módulo ACM criou o certificado e o CNAME de validação na zona do Cloudflare, mas os **nameservers do domínio ainda eram os do registro.br** (`b.sec.dns.br`, `c.sec.dns.br`). A AWS consulta o DNS público, nunca achou o CNAME, e o `aws_acm_certificate_validation` estourou o timeout de 10 min (`last state: 'PENDING_VALIDATION'`);
- a troca de nameservers para o Cloudflare foi feita no registro.br durante o teste, mas a publicação no `.br` (TTL de 3600 s) não aconteceu a tempo. A prova foi adiada e o ambiente destruído.

**Lição**: zona criada no Cloudflare ≠ domínio servido pelo Cloudflare. Confira antes com `dig +short NS <dominio>`: tem que aparecer `*.ns.cloudflare.com`.

Para refazer: com a delegação valendo, `tofu apply` (o ACM valida em 1–3 min), o install com `ingress.enabled=true` e o CNAME `delivery-tracking.dev` → ADDRESS do Ingress em **DNS only**.


## Desafio extra: upgrade e rollback

Duas rodadas, porque a primeira trouxe uma lição a mais.

### Rodada 1: a versão do chart mudou junto

Entre o install e o upgrade, o `Chart.yaml` passou de `0.1.0` para `1.0.0` (preparando a aula 6.17). O `helm upgrade --reuse-values --set autoscaling.minReplicas=3` levou as duas mudanças juntas, e o diff dos manifests (`helm get manifest`) mostrou:

- `helm.sh/chart: delivery-tracking-0.1.0 → 1.0.0` em **todos** os objetos, inclusive nos **labels do pod template**;
- `checksum/config` e `checksum/secret` **diferentes**, porque o ConfigMap e o Secret também carregam esse label;
- `minReplicas: 2 → 3`.

O pod template mudou, então **os pods foram recriados**. O rollback para a rev 1 voltou o label para `0.1.0` e recriou os pods de novo.

**Lição**: label com a versão do chart (`helm.sh/chart`) dentro do pod template faz qualquer bump de versão do chart reiniciar a aplicação, mesmo sem mudança real. Charts maduros deixam esse label só nos metadados dos objetos, não no `template.metadata.labels`.

### Rodada 2: só o `minReplicas`

Com o chart fixo em `1.0.0`:

| Revisão | Comando | O que mudou no manifest | Pods |
|---------|---------|-------------------------|------|
| 4 | `helm upgrade --reuse-values` | (sobe o chart 1.0.0) | recriados (os mesmos 2 a partir daqui: `...-6ksbw`, `...-rfp88`) |
| 5 | `--set autoscaling.minReplicas=3` | **só** `minReplicas: 2 → 3` no HPA | os 2 **continuam** (mesmo nome e horário); o HPA **adiciona** um 3º |
| 6 | `helm rollback delivery-tracking 4` | manifest idêntico à rev 4 | os 2 continuam; o HPA remove o pod a mais |

```
REVISION	STATUS    	CHART                  	DESCRIPTION
1       	superseded	delivery-tracking-0.1.0	Install complete
2       	superseded	delivery-tracking-1.0.0	Upgrade complete
3       	superseded	delivery-tracking-0.1.0	Rollback to 1
4       	superseded	delivery-tracking-1.0.0	Upgrade complete
5       	superseded	delivery-tracking-1.0.0	Upgrade complete
6       	deployed  	delivery-tracking-1.0.0	Rollback to 4
```

**Por que os pods não reiniciaram na rev 5 e na 6?** O `minReplicas` vive no **HPA**, não no Deployment. O pod template e os checksums ficaram iguais, então o Deployment não teve motivo para rollout. Só o número de pods variou, por decisão do HPA. Repare que o rollback **não volta no tempo**: ele cria uma revisão **nova** (6) com o conteúdo de uma antiga (4).

## Limpeza

```bash
helm uninstall delivery-tracking -n algadelivery      # o LBC apaga a regra (e o ALB, se for o último do grupo)
helm uninstall postgres -n algadelivery
kubectl get pvc -n algadelivery                       # dados-postgres-0 CONTINUA lá
kubectl delete pvc -l app=postgres -n algadelivery    # o label que o chart da 6.09 põe no volumeClaimTemplate
kubectl delete namespace algadelivery
```

O `helm uninstall` não apaga PVC: volumes criados por `volumeClaimTemplates` pertencem ao StatefulSet, não à release, de propósito (dado de banco não deve sumir num uninstall). Esquecido, ele continua cobrando e guarda a senha antiga para o próximo install.

Saída real:

```
release "delivery-tracking" uninstalled
release "postgres" uninstalled
$ kubectl get pvc -n algadelivery
dados-postgres-0   Bound    pvc-3a5dc57a-...   2Gi   RWO   gp3      ← sobreviveu ao uninstall
persistentvolumeclaim "dados-postgres-0" deleted
namespace "algadelivery" deleted
```

Depois, `tofu destroy` do ambiente inteiro (o certificado `PENDING_VALIDATION` e o CNAME de validação no Cloudflare incluídos).

## ⚠️ Pontos de atenção

1. **Subnets sem tag** (doc 37, ponto 1): sem `kubernetes.io/role/elb` nas públicas, o LBC não acha onde pôr o ALB. Contornado no `values-dev.yaml` com `alb.ingress.kubernetes.io/subnets` (IDs mudam a cada destroy). A correção certa é a tag no `modules/vpc`.
2. **Token do Cloudflare no `dev.tfvars`**: funciona, mas o doc 39 recomenda o `.env` (`TF_VAR_cloudflare_api_token`). O `dev.tfvars` está no `.gitignore`, então não vaza pelo Git.
3. **Kafka**: a app sobe sem ele, mas qualquer endpoint que **publique evento** (`DeliveryPlacedEvent` etc.) vai falhar ou travar no envio. O health fica UP porque o Spring Boot não tem health indicator de Kafka por padrão.
4. **Labels com a versão do chart no pod template** (rodada 1 do extra): bump do chart = restart.
5. **Senha fixa no `values.yaml` do chart postgres**: continua commitada no chart da 6.09; o override não a usa, mas ela está no Git.
6. **`postgres-0.postgres` no `database.host`**: aponta para o pod 0 do StatefulSet via Service headless. Funciona com 1 réplica; com réplicas de leitura seria preciso um Service para o primário.

## Próximo passo: pelo OpenTofu

O mesmo chart, instalado por `helm_release` e com o banco no RDS: [doc 42](42-deploy-helm-opentofu.md). Para isso o chart ganhou `database.url` (versão 1.1.0).

## Pegadinhas

- **`--set` × `--set-string`**: `--set database.password=0123` vira **número** 123 e perde o zero; senha, ARN e anotação sempre com `--set-string`.
- **`--reuse-values` no upgrade**: sem ele, o upgrade usa só os values do comando atual, e a senha (que não está em arquivo) sumiria. Com `required`, o upgrade falharia, o que é melhor do que subir com senha vazia.
- **`helm lint` passa sem senha** (só WARN): quem garante a senha é o `required` no `template`/`install`.
- **`kubectl run ... --rm -i`** pode avisar `couldn't attach to pod` em pods de vida curta: a saída vem pelos logs mesmo.
