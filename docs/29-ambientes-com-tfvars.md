# 29. Ambientes com `.tfvars`: um root module, vários ambientes

Visão geral: [ARQUITETURA.md](ARQUITETURA.md) · Antes: [24-multiplos-ambientes.md](24-multiplos-ambientes.md) (pastas `envs/`) · Variáveis: [06-variaveis.md](06-variaveis.md) · Backend: [09-backend-remoto-s3.md](09-backend-remoto-s3.md)

## O que mudou

No doc 24 o projeto tinha **uma pasta por ambiente** (`envs/dev`, `envs/prod`), cada uma com uma cópia de todos os `.tofu`. O próprio doc 24 já apontava o problema (ponto 2): as cópias **divergiram** (nome do bastion, key pair, `[0]` x `["0"]`, rancher comentado diferente).

Agora o código voltou para a **raiz** e existe uma só vez. O que muda entre os ambientes são só os **valores**, que ficam num arquivo `.tfvars` por ambiente:

```
ANTES (doc 24)                          AGORA
envs/dev/  vpc.tofu  ec2.tofu ...       devops/
envs/prod/ vpc.tofu  ec2.tofu ...       ├── vpc.tofu, ec2.tofu, rds.tofu, eks.tofu ...   ← lógica (1 cópia)
           (2 cópias da lógica)         ├── variables.tofu                               ← declarações + defaults
                                        ├── dev.tfvars                                    ← valores de dev   (fora do Git)
                                        ├── prod.tfvars                                   ← valores de prod  (fora do Git)
                                        └── example.tfvars                                ← modelo versionado
```

É a linha **"Uma pasta + `-var-file`"** da tabela de abordagens do doc 24:

| | Pastas por env (antes) | **Uma pasta + `-var-file`** (agora) |
|---|---|---|
| Lógica | duplicada | **uma cópia** |
| Diferença entre ambientes | espalhada pelos `.tofu` | concentrada nos `.tfvars` (`diff dev.tfvars prod.tfvars`) |
| Escolher o ambiente | `cd envs/<env>` | `-var-file=<env>.tfvars` em **todo** comando |
| Risco principal | esquecer de copiar uma mudança | esquecer o `-var-file` (ver [ponto 1](#1-esquecer-o--var-file)) |

## Como o ambiente escolhe o state

O backend continua com variável na key (recurso do OpenTofu ≥ 1.8, **avaliação antecipada**: variáveis e locals podem ser usados no bloco `backend` desde que sejam conhecidos no `init`):

```hcl
# providers.tofu
backend "s3" {
  bucket = "algadelivery-tfstate-devops"
  key    = "algadelivery/${var.environment}/remote.tfstate"
  region = var.aws_region
}
```

```
dev.tfvars:  environment = "development"  →  s3://algadelivery-tfstate-devops/algadelivery/development/remote.tfstate
prod.tfvars: environment = "production"   →  s3://algadelivery-tfstate-devops/algadelivery/production/remote.tfstate
```

Por isso o **`init` também precisa do `-var-file`**: é nele que a key do backend é calculada e gravada em `.terraform/terraform.tfstate`.

```bash
grep '"key"' .terraform/terraform.tfstate
#            "key": "algadelivery/development/remote.tfstate",
```

> 💡 A key é **a mesma** que o `envs/dev` usava. Por isso a migração não perdeu nada: o state do dev continuou no mesmo arquivo do S3 e o `plan` reconheceu a VPC que já existia.

## Como rodar

Sempre na **raiz** do projeto:

```bash
source .env

# dev
tofu init -reconfigure -var-file=dev.tfvars
tofu plan  -var-file=dev.tfvars
tofu apply -var-file=dev.tfvars

# trocar para prod
tofu init -reconfigure -var-file=prod.tfvars
tofu plan  -var-file=prod.tfvars
```

| Flag do `init` | O que faz | Quando |
|----------------|-----------|--------|
| `-reconfigure` | Usa a config **atual** do backend, sem copiar o state anterior | **Sempre que trocar de ambiente** |
| `-migrate-state` | Copia o state do backend anterior para o novo | ❌ Nunca para trocar de ambiente: copiaria o dev para dentro do prod |

## Os arquivos de valores

| Arquivo | No Git? | Para quê |
|---------|---------|----------|
| `variables.tofu` | ✅ | **Declara** cada variável (tipo, descrição) com um default seguro (o de dev) |
| `example.tfvars` | ✅ | **Modelo** comentado: `cp example.tfvars dev.tfvars` num clone novo |
| `dev.tfvars` | ❌ (`*.tfvars` no `.gitignore`) | Valores de development (`172.25.0.0/16`) |
| `prod.tfvars` | ❌ | Valores de production (`172.26.0.0/16`) |

O `.gitignore` ignora `*.tfvars` (proteção contra segredo vazado) e libera só o modelo:

```gitignore
*.tfvars
*.tfvars.json
!*.example.tfvars
!example.tfvars      ← novo: o padrão acima não casa "example.tfvars" (falta algo antes do ".example")
```

> Segredo **nunca** vai em `.tfvars`: use `TF_VAR_<nome>` no terminal (doc 06) ou o Secrets Manager (como a senha do RDS, doc 26).

### dev x prod hoje

| Item | `dev.tfvars` | `prod.tfvars` |
|------|--------------|---------------|
| `environment` | `development` | `production` |
| VPC | `172.25.0.0/16` | `172.26.0.0/16` |
| Subnets | `172.25.1-12.0/24` | `172.26.1-12.0/24` |
| RDS, Valkey, EKS | iguais | iguais |

Os nomes dos recursos já levam o ambiente (`development-algadelivery-vpc`, `production-algadelivery-cluster`...), então os dois podem coexistir na mesma conta.

## O que foi corrigido na migração

| # | Problema encontrado | Correção |
|---|---------------------|----------|
| 1 | `prod.tfvars` com `172.25.x` (o mesmo CIDR do dev; antes, no `envs/prod`, era `172.26.x`) | Voltou para `172.26.x`. Os CIDRs não podem se sobrepor se um dia as VPCs forem conectadas (doc 11) |
| 2 | `eks_endpoint_public_access`, `eks_enabled_cluster_log_types`, `eks_log_retention_in_days` nos `.tfvars`, mas as variáveis se chamam `cluster_*` | Renomeados para `cluster_endpoint_access` (objeto `{public, private}`), `cluster_log_types`, `cluster_log_retention_in_days` |
| 3 | Cabeçalho dos `.tfvars` dizia "pode ir para o Git" e mandava copiar um `example.tfvars` que não existia; o do prod dizia "desenvolvimento" | `example.tfvars` criado e versionado; cabeçalhos corrigidos |
| 4 | Rancher comentado com `source = "../../modules/ec2"` e `instance_type`/`keypair_name` trocados (o bug do doc 24, ponto 4) | `./modules/ec2`, `var.instance_type` e key pair com o ambiente |
| 5 | `variable "aws_region"` sem `type` nem `description` | Adicionados |

O item 2 é traiçoeiro: valor em `.tfvars` para variável **não declarada** não é erro, é só um **warning** (`Value for undeclared variable`). O plan roda, e o valor é **ignorado em silêncio**: os logs do EKS ficariam com o default (`api`, `authenticator`) em vez de `api`, `audit`, `authenticator`.

```
Warning: Value for undeclared variable

The root module does not declare a variable named "eks_log_retention_in_days"
but a value was found in file "dev.tfvars".
```

## ⚠️ Pontos de atenção

### 1. Esquecer o `-var-file`

Sem `-var-file`, valem os **defaults** de `variables.tofu`, que são os de **development**. Os cenários:

| Situação | O que acontece |
|----------|----------------|
| `init` com `dev.tfvars`, `plan` sem `-var-file` | Roda com os defaults de dev. Hoje os defaults batem com o `dev.tfvars`, então dá o mesmo resultado, mas qualquer valor que só exista no tfvars (ex.: `cluster_log_types` com `audit`) some do plan |
| `init` com `prod.tfvars`, `plan` sem `-var-file` | A key calculada (`development`) é diferente da gravada no `init` (`production`): `Error: Backend initialization required: please run "tofu init"` · `Reason: Backend configuration block has changed`. Ele **não** aplica dev em cima do state de prod (testado) |
| `init` com `prod.tfvars`, `plan -var-file=dev.tfvars` | Mesmo caso: backend mudou → pede `init` |

Proteções simples:

```bash
# sempre confira qual state está ligado antes do apply
grep '"key"' .terraform/terraform.tfstate

# e o nome dos recursos no plan
tofu plan -var-file=prod.tfvars | grep -m3 'production-'
```

Opcional: remover o default de `environment` (variável obrigatória). Aí, sem `-var-file`, o OpenTofu **pergunta** o valor em vez de assumir `development`.

### 2. Um `.terraform/` e um lock para todos os ambientes

Antes cada pasta tinha o seu `.terraform/` e `.terraform.lock.hcl`. Agora é um só na raiz: trocar de ambiente é só `init -reconfigure` (os providers não são baixados de novo). O `.terraform.lock.hcl` continua no `.gitignore`; o recomendado é **versioná-lo**, para todos usarem as mesmas versões de provider.

### 3. O `.pem` do bastion mudou de lugar

O módulo `ec2` grava a chave em `path.root`. Com o root na raiz do projeto, o arquivo agora é `./development-algadelivery-bastion.pem` (ou `production-...`). Continua fora do Git (`**.pem`).

### 4. Os `.tfvars` ficam fora do Git

Decisão do projeto: quem clonar precisa criar os seus a partir do `example.tfvars`. O custo é manter o `example.tfvars` atualizado quando uma variável nova entrar (hoje: as `cluster_*` do EKS).

### 5. Mudanças valem para os dois ambientes

Como antes (doc 24), mas agora sem nem a chance de "esquecer de copiar": mudar um `.tofu` muda dev **e** prod no próximo `plan`. Teste sempre em dev primeiro.

## Pegadinhas

- **`-var-file` no `init` também.** Sem ele, a key do backend vira `algadelivery/development/...`.
- **`-reconfigure` ao trocar de ambiente**, nunca `-migrate-state`.
- **Variável não declarada no `.tfvars` é só warning**: leia os warnings do plan.
- **O caminho é relativo à raiz**: `source .env` (não mais `../../.env`), `source = "./modules/..."`.
- **`tofu console -var-file=dev.tfvars`** para ver os valores do ambiente certo.
