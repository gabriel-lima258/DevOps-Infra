# 39. Certificado ACM validado no Cloudflare + listener HTTPS no ALB

> 📦 **Atualização (doc 40):** este código agora vive em `modules/acm/`; na raiz fica só a chamada `module "acm"` e os endereços ganharam o prefixo `module.acm.`. Ver [40-modulos-eks-acm.md](40-modulos-eks-acm.md).

Visão geral: [ARQUITETURA.md](ARQUITETURA.md) · Ingress e Cloudflare: [38-ingress-host-path-cloudflare.md](38-ingress-host-path-cloudflare.md) · LBC: [37-aws-load-balancer-controller-helm.md](37-aws-load-balancer-controller-helm.md) · Comandos: [31-comandos.md](31-comandos.md#acm-e-cloudflare-doc-39)

> 💲 Certificado **público** do ACM: **grátis**, com renovação automática. O listener 443 também não custa nada a mais: quem cobra é o ALB (~US$ 16/mês, doc 38).

## Para que serve

No doc 38, o ALB só escutava **HTTP :80**. HTTPS dependia do Cloudflare (modo Flexible), e o trecho Cloudflare → AWS ia em texto puro. Agora o próprio ALB fala HTTPS, com um certificado emitido pela AWS.

Analogia da cozinha: o certificado é o **selo da vigilância sanitária** na porta do restaurante. O cliente só confia (cadeado no navegador) se o selo for de um órgão reconhecido **e** tiver o nome deste endereço. Para emitir o selo, a AWS exige uma prova de que o endereço é seu: você precisa pendurar um **bilhete combinado** (um registro CNAME) no quadro de avisos da rua (o DNS, que está no Cloudflare). O inspetor confere o bilhete e entrega o selo.

## Como as peças se encaixam

```
tofu apply
  │
  ├─► aws_acm_certificate.main  "*.dev.algadelivery.com.br"   status: PENDING_VALIDATION
  │       └─ domain_validation_options: "crie o CNAME _abc123.dev.algadelivery.com.br → _def456.xyz.acm-validations.aws"
  │
  ├─► cloudflare_dns_record.validation  (o OpenTofu cria o CNAME na zona do Cloudflare, proxied = false)
  │
  ├─► ACM consulta o DNS público, acha o CNAME ──► status: ISSUED
  │
  └─► aws_acm_certificate_validation.main  (só ESPERA o ISSUED; não cria nada na AWS)

depois, no cluster:
  Ingress (certificate-arn: <ARN>, listen-ports 80 + 443)
     └─► LBC cria no ALB: listener :443 com o certificado + listener :80 que redireciona (301) para https
```

## O que foi criado

```
providers.tofu  ← + provider cloudflare/cloudflare 5.29.0 (api_token)
variables.tofu  ← + cloudflare_api_token, cloudflare_zone_id, cloudflare_dns_ttl, cloudflare_validation_timeout, domain_name
example.tfvars  ← + domain_name = "*.dev.algadelivery.com.br", cloudflare_zone_id, token vazio
acm.tofu (novo)
├── aws_acm_certificate.main
├── cloudflare_dns_record.validation      (for_each: 1 registro por domínio a validar)
└── aws_acm_certificate_validation.main
k8s/ingress-https.yaml (novo)  ← o Ingress do doc 38 com listener 443 + redirect
```

São **3 recursos** no state. Nenhum deles depende do cluster: dá para criar o certificado antes de subir o EKS.

## Passo 0: o provider `cloudflare`

```hcl
cloudflare = {
  source  = "cloudflare/cloudflare"
  version = "5.29.0"
}

provider "cloudflare" {
  api_token = var.cloudflare_api_token
}
```

| Peça | O que é | Detalhe |
|------|---------|---------|
| `cloudflare/cloudflare` 5.x | Gerencia zona, DNS, regras etc. do Cloudflare | No **v5** o recurso é `cloudflare_dns_record` e o valor vai em `content`. No **v4** era `cloudflare_record` com `value`: exemplos antigos da internet dão erro |
| `api_token` | A "chave" da API | Crie em **My Profile → API Tokens → Create Token → template "Edit zone DNS"**, restrito à zona `algadelivery.com.br`. Não use a Global API Key: ela pode tudo na conta |
| Zone ID | O identificador da zona | Painel do Cloudflare → o domínio → **Overview**, coluna da direita, "Zone ID" |

**O token nunca vai para um arquivo commitado.** O jeito do projeto (doc 01) é o `.env`, que está no `.gitignore`:

```bash
# .env
export TF_VAR_cloudflare_api_token="..."   # o OpenTofu lê TF_VAR_<nome> como var.<nome>
```

E vale marcar a variável como sensível, para ela não aparecer no `plan`:

```hcl
variable "cloudflare_api_token" {
  type      = string
  sensitive = true
}
```

Provider novo exige `tofu init -upgrade -var-file=dev.tfvars` (doc 33). Neste projeto o `.terraform.lock.hcl` está no `.gitignore`, então ele não vai para o commit.

## Passo 1: as variáveis

| Variável | Valor | Para que |
|----------|-------|----------|
| `cloudflare_api_token` | (no `.env`) | Autenticar no Cloudflare |
| `cloudflare_zone_id` | o Zone ID de `algadelivery.com.br` | Em qual zona criar o CNAME de validação |
| `cloudflare_dns_ttl` | `300` | TTL do registro (5 min) |
| `cloudflare_validation_timeout` | `"10m"` | Quanto esperar o ACM emitir |
| `domain_name` | `"*.dev.algadelivery.com.br"` | O nome no certificado |

## Passo 2: o certificado

```hcl
resource "aws_acm_certificate" "main" {
  domain_name       = var.domain_name          # "*.dev.algadelivery.com.br"
  validation_method = "DNS"
}
```

| Peça | O que faz | Por quê |
|------|-----------|---------|
| ACM | Emite certificados TLS **públicos** de graça, assinados pela Amazon | Navegadores confiam; renovação automática |
| `validation_method = "DNS"` | Prova de posse por um registro CNAME | A alternativa `EMAIL` manda e-mail para `admin@...` e exige clique manual: não dá para automatizar |
| O curinga `*.dev.` | Vale para **qualquer nome de um nível** abaixo de `dev.algadelivery.com.br` | Um certificado serve para todos os serviços do ambiente |

| Nome | `*.dev.algadelivery.com.br` cobre? |
|------|------------------------------------|
| `hellojava.dev.algadelivery.com.br` | ✅ |
| `rastreio.dev.algadelivery.com.br` | ✅ |
| `dev.algadelivery.com.br` (a raiz) | ❌ precisaria de `subject_alternative_names = ["dev.algadelivery.com.br"]` |
| `a.b.dev.algadelivery.com.br` | ❌ dois níveis |

Isso **resolve o problema do doc 38, ponto 4**: o Universal SSL do Cloudflare só cobre `*.algadelivery.com.br`, mas este certificado cobre exatamente `*.dev.algadelivery.com.br`. A condição é o navegador falar **direto com o ALB** (ver [Cloudflare + HTTPS](#cloudflare--https-quem-mostra-o-certificado)).

A renovação é automática (60 dias antes de vencer) **enquanto o CNAME de validação existir** e o certificado estiver em uso.

## Passo 3: o CNAME de validação no Cloudflare

```hcl
resource "cloudflare_dns_record" "validation" {
  for_each = {
    for dvo in aws_acm_certificate.main.domain_validation_options :
    dvo.domain_name => {
      name    = dvo.resource_record_name     # valores: podem chegar só no apply
      type    = dvo.resource_record_type
      content = dvo.resource_record_value
    }
  }

  zone_id = var.cloudflare_zone_id
  name    = trimsuffix(each.value.name, ".")
  type    = each.value.type
  content = trimsuffix(each.value.content, ".")
  ttl     = var.cloudflare_dns_ttl
  proxied = false
}
```

| Peça | O que faz | Por quê |
|------|-----------|---------|
| `domain_validation_options` | Um **set** com o que o ACM pede: nome, tipo (`CNAME`) e valor do registro | Um item por domínio do certificado |
| `for ... : dvo.domain_name => {...}` | Transforma o set em **map** | `for_each` exige map (ou set de strings) com **chaves conhecidas no plan** (doc 19) |
| A chave `dvo.domain_name` | `"*.dev.algadelivery.com.br"` | Vem do **seu código**: o OpenTofu já sabe no `plan` quantos registros e com que nome |
| Os valores (`resource_record_*`) | `_abc123...` | Inventados pela AWS na criação: aparecem como `(known after apply)` no plan. Por isso o comentário: chaves conhecidas, valores só no apply. Se a **chave** dependesse disso, o plan falharia com "for_each value depends on resource attributes that cannot be determined" |
| `trimsuffix(..., ".")` | Tira o ponto final | O ACM devolve nomes "absolutos" (`_abc.dev.algadelivery.com.br.`); o Cloudflare guarda sem o ponto, e com ele o plan mostraria diferença a cada execução |
| `proxied = false` | Registro **cinza** (DNS only) | O ACM precisa ver o CNAME de verdade. Proxied não funciona para CNAME de validação |

Curiosidade: o curinga `*.dev...` e a raiz `dev...` geram **o mesmo** CNAME de validação. Se um dia entrarem os dois no certificado, o `for_each` vai tentar criar o mesmo registro duas vezes; a saída é deduplicar a chave pelo `resource_record_name`.

## Passo 4: esperar o ISSUED

```hcl
resource "aws_acm_certificate_validation" "main" {
  certificate_arn         = aws_acm_certificate.main.arn
  validation_record_fqdns = [for record in cloudflare_dns_record.validation : record.name]

  timeouts {
    create = var.cloudflare_validation_timeout   # 10m
  }
}
```

- É um **recurso de espera**: não existe nada chamado "validation" na AWS. Ele só trava o apply até o certificado ficar `ISSUED`.
- `validation_record_fqdns` amarra a dependência: ele só começa depois dos registros existirem no Cloudflare.
- Quem precisa do certificado **pronto** deve referenciar `aws_acm_certificate_validation.main.certificate_arn`, e não `aws_acm_certificate.main.arn`: assim ninguém usa um certificado ainda pendente.
- Normalmente fica pronto em 1–3 min. Se passar de 10 min: o CNAME errado, proxied, ou um CAA bloqueando (ver [pegadinhas](#pegadinhas)).

Para levar o ARN ao Ingress sem copiar do console, vale um output:

```hcl
output "acm_certificate_arn" {
  value = aws_acm_certificate_validation.main.certificate_arn
}
```

## Passo 5: o Ingress com HTTPS (`k8s/ingress-https.yaml`)

É o `ingress-host.yaml` do doc 38 com três anotações a mais:

```yaml
alb.ingress.kubernetes.io/listen-ports: '[{"HTTP": 80}, {"HTTPS": 443}]'
alb.ingress.kubernetes.io/certificate-arn: arn:aws:acm:us-east-1:<conta>:certificate/<id>
alb.ingress.kubernetes.io/ssl-redirect: '443'
```

| Anotação | Vira no ALB |
|----------|-------------|
| `listen-ports` com HTTP e HTTPS | Dois listeners: `:80` e `:443` |
| `certificate-arn` | O certificado do listener `:443`. O ALB faz o **TLS termination**: descriptografa e manda HTTP para o pod (porta 80) |
| `ssl-redirect: '443'` | O listener `:80` passa a responder **301 → `https://`** em todas as regras |

### Alternativa: sem ARN fixo

Se o Ingress tem `listen-ports` com HTTPS e **não** tem `certificate-arn`, o LBC **procura sozinho** no ACM um certificado `ISSUED` que cubra o `host:` da regra (`hellojava.dev...` → acha o `*.dev...`). Isso elimina o ARN do YAML: o certificado pode ser recriado à vontade (ver [ponto 1](#1-o-arn-do-ingress-é-de-outra-conta)). A policy do LBC (doc 37) já permite `acm:ListCertificates` e `acm:DescribeCertificate` para isso.

## Cloudflare + HTTPS: quem mostra o certificado?

| Registro `hellojava.dev` | O navegador vê o certificado de | Resultado |
|--------------------------|--------------------------------|-----------|
| **DNS only (cinza)** → ALB | **ACM** `*.dev.algadelivery.com.br` | ✅ cadeado; HTTPS de ponta a ponta |
| Proxied (laranja) → ALB | **Cloudflare** (Universal: `*.algadelivery.com.br`) | ❌ 2º nível não coberto (doc 38, ponto 4). O ACM só seria usado no trecho Cloudflare → ALB |
| Proxied, com o nome de 1 nível (`hellojava-dev.algadelivery.com.br`) | Cloudflare na borda, ACM na origem | ✅ funciona, mas o ACM `*.dev...` **não** cobre `hellojava-dev...` → modo **Full** (aceita qualquer certificado), não Full (strict) |

Para este projeto, o caminho mais simples: o CNAME `hellojava.dev` em **DNS only**, com o certificado ACM no ALB.

## Ordem de criação

```
var.domain_name ─► aws_acm_certificate ─► cloudflare_dns_record (for_each) ─► aws_acm_certificate_validation
                                                                                     │ ARN (manual ou output)
cluster + node group + LBC (docs 30–37) ─────────────────────────────────────────────┴─► kubectl apply ingress-https.yaml
```

## Como aplicar e testar

```bash
# 1) credenciais e zona
echo 'export TF_VAR_cloudflare_api_token="<token>"' >> .env     # .env está no .gitignore
# no dev.tfvars: cloudflare_zone_id = "<zone id de algadelivery.com.br>"
source .env

# 2) provider novo
tofu init -upgrade -var-file=dev.tfvars
tofu fmt -recursive && tofu validate -var-file=dev.tfvars

# 3) só o certificado (não precisa do cluster)
tofu plan  -var-file=dev.tfvars -target=aws_acm_certificate_validation.main    # 3 to add
tofu apply -var-file=dev.tfvars -target=aws_acm_certificate_validation.main    # ~1–3 min

aws acm list-certificates --query 'CertificateSummaryList[].[DomainName,Status,CertificateArn]' --output table
dig +short CNAME $(aws acm describe-certificate --certificate-arn <arn> \
  --query 'Certificate.DomainValidationOptions[0].ResourceRecord.Name' --output text)   # → ..acm-validations.aws.

# 4) com o cluster e o LBC no ar: troque o ARN no YAML (ou remova a anotação, ver "Alternativa")
kubectl apply -f k8s/apps.yaml -f k8s/ingress-https.yaml
kubectl get ingress algadelivery-host -w           # PORTS: 80, 443
# no Cloudflare: CNAME hellojava.dev → ADDRESS do Ingress, DNS only

curl -sI http://hellojava.dev.algadelivery.com.br | grep -iE '^HTTP|location'   # 301 → https://
curl -sv https://hellojava.dev.algadelivery.com.br 2>&1 | grep -E 'subject:|issuer:|Name:'
#   subject: CN=*.dev.algadelivery.com.br
#   issuer: C=US; O=Amazon; CN=Amazon RSA 2048 M0x
#   Name: hellojava
openssl s_client -connect hellojava.dev.algadelivery.com.br:443 -servername hellojava.dev.algadelivery.com.br </dev/null 2>/dev/null | openssl x509 -noout -subject -dates

# 5) limpeza: Ingress ANTES do destroy (o certificado em uso não pode ser apagado)
kubectl delete -f k8s/ingress-https.yaml
tofu destroy -var-file=dev.tfvars
```

## Custos

| Item | Preço |
|------|-------|
| Certificado público ACM | **Grátis** (só pode ser usado em serviços AWS integrados: ALB, CloudFront, API Gateway) |
| Listener 443 no ALB | Grátis (o ALB já é cobrado: ~US$ 16/mês) |
| Registro DNS no Cloudflare | Grátis |

## Validação

| Checagem | Resultado |
|----------|-----------|
| `tofu fmt -check -recursive` | ❌ `acm.tofu`, `example.tfvars`, `dev.tfvars` (espaçamento; `tofu fmt -recursive` corrige) |
| `tofu validate` | ⏸️ precisa de `tofu init -upgrade` (provider cloudflare não instalado) |
| `*.dev.algadelivery.com.br` cobre `hellojava.dev.algadelivery.com.br` | ✅ |
| Certificado na conta / ALB | ⏸️ nenhum (não aplicado) |
| ARN do `ingress-https.yaml` | ❌ é de outra conta AWS ([ponto 1](#1-o-arn-do-ingress-é-de-outra-conta)) |

## ⚠️ Pontos de atenção

### 1. O ARN do Ingress é de outra conta

O `certificate-arn` do `k8s/ingress-https.yaml` tem a conta `870769090724`, que **não é a sua** (confira com `aws sts get-caller-identity`). Provavelmente veio do material de estudo. Com ele, o LBC falha ao criar o listener (`CertificateNotFound`) e o ALB nem sobe. Troque pelo ARN que o **seu** apply gerar, ou remova a anotação e deixe o LBC descobrir o certificado pelo host ([alternativa](#alternativa-sem-arn-fixo)). E lembre: a cada destroy + apply o certificado é **novo, com ARN novo**, então um ARN fixo no YAML vai ficar errado de novo.

### 2. `fmt` falhando e lock file

O `tofu fmt -check` reprova três arquivos (um comentário com espaços a mais em `acm.tofu` e o alinhamento do `=` nos tfvars): `tofu fmt -recursive` corrige. E o provider novo só funciona depois de `tofu init -upgrade`. O `.terraform.lock.hcl` está no `.gitignore` aqui; a recomendação oficial é versioná-lo, para todos usarem as mesmas versões e checksums dos providers.

### 3. O token do Cloudflare

- **Nunca** em um tfvars versionado. O `example.tfvars` está certo com `""`; o real vai no `.env` (`TF_VAR_cloudflare_api_token`).
- Sem `sensitive = true`, o valor pode aparecer em saídas do OpenTofu.
- Com o default `""`, o provider é configurado com um token vazio: o `plan`/`apply` que tocar o Cloudflare falha com erro de autenticação. Melhor **sem default**, para o OpenTofu pedir o valor.
- Escopo mínimo: `Zone → DNS → Edit` só na zona `algadelivery.com.br`.

### 4. `cloudflare_zone_id` ainda é placeholder

O `dev.tfvars` está com `"value-to-be-set"`. O apply cria o certificado e depois falha no `cloudflare_dns_record` (zona inválida). O certificado fica `PENDING_VALIDATION` até expirar (72 h) ou ser apagado.

### 5. Dois arquivos, o mesmo Ingress

`ingress-host.yaml` (doc 38) e `ingress-https.yaml` têm o **mesmo** `metadata.name: algadelivery-host`. São duas versões do mesmo objeto: o último `kubectl apply` vence. Use um **ou** outro (o HTTPS substitui o HTTP).

### 6. Proxy laranja não aproveita o certificado ACM

Com `hellojava.dev` proxied, o navegador vê o certificado do **Cloudflare**, que não cobre o 2º nível. Para o certificado ACM aparecer, o CNAME fica **DNS only** (ver [tabela](#cloudflare--https-quem-mostra-o-certificado)).

### 7. Destroy com o certificado em uso

O ALB usa o certificado. Se o `tofu destroy` tentar apagá-lo com o Ingress ainda vivo: `ResourceInUseException: Certificate ... is in use`. Ordem certa: `kubectl delete ingress` → esperar o ALB sumir → `tofu destroy`. É o mesmo cuidado do doc 37, ponto 3.

### 8. Mais um provider no mesmo root

Agora o root module tem aws, kubernetes, helm, http, tls **e** cloudflare. Todo `plan` e `destroy` precisa do token do Cloudflare, mesmo para mexer só na VPC. Em projetos maiores, DNS e certificados costumam ficar num root separado.

## Pegadinhas

- **Região**: certificado para ALB tem que estar na **mesma região** do ALB (`us-east-1`). Só o CloudFront exige `us-east-1` sempre.
- **O curinga não cobre a raiz**: `*.dev.algadelivery.com.br` não vale para `dev.algadelivery.com.br`.
- **CNAME de validação proxied** nunca valida: tem que ser cinza.
- **Registro CAA**: se a zona tiver CAA restringindo emissores, inclua `amazon.com`, senão o ACM recusa (`CAA_ERROR`).
- **`ssl-redirect` sem listener 443** não faz nada útil: as duas anotações andam juntas.
- **v4 × v5 do provider cloudflare**: `cloudflare_record`/`value` (v4) × `cloudflare_dns_record`/`content` (v5).
