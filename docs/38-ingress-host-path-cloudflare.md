# 38. Ingress por host e por caminho (ALB) + domínio no Cloudflare

Visão geral: [ARQUITETURA.md](ARQUITETURA.md) · O controller que cria os ALBs: [37-aws-load-balancer-controller-helm.md](37-aws-load-balancer-controller-helm.md) · Subnets: [15-subnets-privadas-e-nat-gateway.md](15-subnets-privadas-e-nat-gateway.md) · Comandos: [31-comandos.md](31-comandos.md#ingress-e-dns-doc-38)

> 💲 Cada **grupo** de Ingress vira **um ALB** (~US$ 16/mês parado). Os dois arquivos de Ingress deste doc têm `group.name` diferentes, então aplicar os dois cria **2 ALBs** (~US$ 32/mês). O Cloudflare (DNS, proxy e certificado Universal) é grátis.

## Para que serve

O doc 37 instalou o **AWS Load Balancer Controller** (LBC), o "maître" que transforma um Ingress num ALB. Este doc usa o LBC de verdade: publica uma aplicação para a internet de **dois jeitos** e aponta um **domínio do Cloudflare** para ela.

Na analogia da cozinha:
- **Roteamento por host**: a **placa na fachada** diz qual restaurante é. O cliente que pede `hellojava.dev.algadelivery.com.br` vai para o restaurante "hellojava".
- **Roteamento por caminho**: dentro de **um só** restaurante, cada balcão atende um pedido. `/hello` vai ao balcão do hellojava, `/rastreio` ao do rastreio.

## Os 3 arquivos

| Arquivo | Cria | Aplicar quando |
|---------|------|----------------|
| `k8s/apps.yaml` | Deployment `hellojava` (2 réplicas) + Service `hellojava` (ClusterIP) | **Primeiro**: é o que vai responder |
| `k8s/ingress-host.yaml` | Ingress `algadelivery-host`: `hellojava.dev.algadelivery.com.br` → `hellojava` | Para publicar **com domínio** |
| `k8s/ingress-path.yaml` | Ingress `algashop-path`: `/hello` → `hellojava`, `/rastreio` → `rastreio` | Para estudar o roteamento **por caminho** (exige um Service `rastreio`, ver [ponto 1](#1-o-service-rastreio-não-existe)) |

Ordem: `apps.yaml` → um dos Ingress → esperar o ALB → **CNAME no Cloudflare**.

```
navegador ──DNS──► Cloudflare (algadelivery.com.br)
    │                 CNAME hellojava.dev → k8s-algadeli-xxxx.us-east-1.elb.amazonaws.com
    ▼
[proxy laranja: borda do Cloudflare] ──HTTP :80──► ALB (subnets públicas)
                                                    │ regra: host = hellojava.dev... → target group
                                                    ▼
                                       pods hellojava (172.25.x.x, target-type ip)
```

## `apps.yaml`: a aplicação

```yaml
containers:
  - name: whoami
    image: traefik/whoami:v1.10.2
    args: ["--name=hellojava"]
    readinessProbe:
      httpGet: { path: /health, port: 80 }
    resources:
      requests: { cpu: 50m, memory: 32Mi }
      limits:   { memory: 64Mi }
```

| Peça | O que faz | Por quê |
|------|-----------|---------|
| `traefik/whoami` com `--name=hellojava` | Responde com os dados da requisição: `Name: hellojava`, `Hostname: <nome do pod>`, IP, headers | Uma imagem só, várias "apps": o `Name` diz **qual app** respondeu, o `Hostname` diz **qual pod** |
| `replicas: 2` | Dois pods | Fazendo `curl` repetido, o `Hostname` alterna: é o ALB balanceando |
| `readinessProbe` em `/health` | O pod só fica `Ready` quando `/health` responde 200 | Com `target-type ip`, o LBC registra o pod no target group, e o ALB só manda tráfego quando **o health check dele** também passa |
| `requests`/`limits` | Reserva de CPU/memória | O HPA (doc 36) precisa de `requests.cpu`; o limite de memória evita que um pod derrube o node |
| Service `ClusterIP` | IP interno para os pods | Com `target-type ip` o ALB fala direto com o **IP do pod**: não precisa de `NodePort`. O Service serve só para o LBC descobrir quais pods registrar |

## `ingress-host.yaml`: roteamento por **host**

```yaml
metadata:
  name: algadelivery-host
  annotations:
    alb.ingress.kubernetes.io/scheme: internet-facing
    alb.ingress.kubernetes.io/target-type: ip
    alb.ingress.kubernetes.io/listen-ports: '[{"HTTP": 80}]'
    alb.ingress.kubernetes.io/healthcheck-path: /health
    alb.ingress.kubernetes.io/group.name: algadelivery
spec:
  ingressClassName: alb
  rules:
    - host: hellojava.dev.algadelivery.com.br
      http:
        paths:
          - path: /
            pathType: Prefix
            backend: { service: { name: hellojava, port: { number: 80 } } }
```

- A regra `host:` compara o **header `Host`** da requisição HTTP. O navegador manda esse header com o nome que foi digitado.
- O LBC cria no listener `:80` uma **regra `host-header`**: `hellojava.dev.algadelivery.com.br` → target group do `hellojava`.
- Quem chega **sem** esse Host (por exemplo, acessando o DNS do ALB direto) cai na **regra padrão** do listener: **404**.
- Para testar antes de configurar o DNS, finja o header: `curl -H 'Host: hellojava.dev.algadelivery.com.br' http://<dns-do-alb>/`.
- O caminho é `/`: tudo o que chega com aquele host vai para o hellojava, sem prefixo. É o jeito comum de publicar aplicações reais: **um nome por serviço**.

## `ingress-path.yaml`: roteamento por **caminho**

```yaml
metadata:
  name: algashop-path
  annotations:
    # ...as mesmas, com group.name: algashop
spec:
  ingressClassName: alb
  rules:
    - http:                      # sem host: vale para qualquer nome (inclusive o DNS do ALB)
        paths:
          - path: /hello
            pathType: Prefix
            backend: { service: { name: hellojava, port: { number: 80 } } }
          - path: /rastreio
            pathType: Prefix
            backend: { service: { name: rastreio, port: { number: 80 } } }
```

- **Um ALB, um endereço, dois serviços**: o listener ganha regras `path-pattern` (`/hello`, `/hello/*` → hellojava; `/rastreio`, `/rastreio/*` → rastreio).
- `pathType: Prefix` casa por **segmento**: `/hello` e `/hello/x` sim, `/helloworld` não.
- **O prefixo chega intacto** na aplicação: `GET /hello/pedidos` chega ao pod como `/hello/pedidos`. O ALB **não reescreve** caminho (diferente do nginx com `rewrite-target`). O whoami responde qualquer caminho, então funciona; uma aplicação real precisaria servir sob `/hello` (por exemplo, o `server.servlet.context-path` do Spring) ou responderia 404.
- Sem `host:`, dá para testar direto no DNS do ALB: `curl http://<dns-do-alb>/hello`.

## As anotações, peça por peça

| Anotação | Valor nos arquivos | Vira no ALB |
|----------|-------------------|-------------|
| `scheme` | `internet-facing` | ALB nas subnets **públicas**, com IP público (o padrão `internal` ficaria só na VPC) |
| `target-type` | `ip` | Target group do tipo **IP**: os IPs dos pods (o vpc-cni dá IP da VPC a cada pod) |
| `listen-ports` | `[{"HTTP": 80}]` | Um **listener HTTP :80** (sem HTTPS por enquanto) |
| `healthcheck-path` | `/health` | Health check do target group em `GET /health` (o padrão seria `/`) |
| `group.name` | `algadelivery` / `algashop` | Em qual **ALB compartilhado** este Ingress entra |
| `ingressClassName: alb` | (no `spec`) | "Este Ingress é do LBC" (a IngressClass criada pelo chart, doc 37) |

### IngressGroup: quantos ALBs?

| Situação | Resultado |
|----------|-----------|
| Ingress **sem** `group.name` | 1 ALB **por Ingress** |
| Vários Ingress com o **mesmo** `group.name` | **1 ALB** para todos: as regras se somam (a ordem entre eles é controlada por `group.order`) |
| `group.name` **diferentes** (o caso atual: `algadelivery` × `algashop`) | **1 ALB por grupo** → 2 ALBs |

Para juntar os dois arquivos num ALB só, use o **mesmo** `group.name` nos dois. As regras não conflitam: uma é por host, a outra por caminho.

## O domínio no Cloudflare

O domínio `algadelivery.com.br` está no Cloudflare: os **nameservers** do registro.br apontam para o Cloudflare, e é lá que se criam os registros DNS.

### 1. O registro: CNAME para o DNS do ALB

```bash
kubectl get ingress algadelivery-host
# NAME                CLASS   HOSTS                               ADDRESS                                                      PORTS
# algadelivery-host   alb     hellojava.dev.algadelivery.com.br   k8s-algadeli-xxxx-1234567890.us-east-1.elb.amazonaws.com     80
```

No painel do Cloudflare → **DNS → Records → Add record**:

| Campo | Valor |
|-------|-------|
| Type | **CNAME** |
| Name | `hellojava.dev` (o Cloudflare completa com `.algadelivery.com.br`) |
| Target | o `ADDRESS` acima (`k8s-algadeli-xxxx...elb.amazonaws.com`) |
| Proxy status | laranja (Proxied) ou cinza (DNS only), ver abaixo |

**Sempre CNAME, nunca A com IP.** O ALB não tem IP fixo: a AWS troca os IPs dele conforme escala. O nome `...elb.amazonaws.com` é o que é estável.

### 2. Proxy laranja × DNS only cinza

| | ☁️ **Proxied** (laranja) | **DNS only** (cinza) |
|--|------------------------|----------------------|
| O DNS responde | IPs do **Cloudflare** | O nome/IPs do **ALB** |
| Caminho do tráfego | navegador → borda do Cloudflare → ALB | navegador → ALB direto |
| HTTPS para o usuário | ✅ certificado do Cloudflare (Universal SSL), mesmo com o ALB só em HTTP | ❌ só HTTP (o ALB não tem listener 443) |
| Cache, WAF, proteção DDoS | ✅ | ❌ |
| Header `Host` | Preservado: `hellojava.dev.algadelivery.com.br` (a regra do ALB casa) | Preservado |
| Como reconhecer | `curl -I` mostra `server: cloudflare` e `cf-ray` | `server: awselb/2.0` ou o da app |

### 3. O modo SSL/TLS do Cloudflare × ALB só em HTTP

Em **SSL/TLS → Overview**, o Cloudflare decide como fala com a **origem** (o ALB):

| Modo | Navegador → Cloudflare | Cloudflare → ALB | Com o ALB de hoje (só :80) |
|------|------------------------|------------------|----------------------------|
| Off | HTTP | HTTP | Funciona, sem HTTPS |
| **Flexible** | **HTTPS** | **HTTP :80** | ✅ **Funciona** (o trecho até a AWS vai sem criptografia) |
| Full | HTTPS | HTTPS :443 (qualquer certificado) | ❌ **521/522**: o ALB não escuta 443 |
| Full (strict) | HTTPS | HTTPS :443 (certificado válido) | ❌ idem |

Para usar **Full (strict)**, o caminho certo: um certificado do **ACM** (grátis, validado por um CNAME no próprio Cloudflare) e no Ingress:

```yaml
alb.ingress.kubernetes.io/listen-ports: '[{"HTTP": 80}, {"HTTPS": 443}]'
alb.ingress.kubernetes.io/certificate-arn: arn:aws:acm:us-east-1:<conta>:certificate/<id>
alb.ingress.kubernetes.io/ssl-redirect: '443'
```

### 4. Subdomínio de 2º nível e o certificado Universal

O certificado **Universal SSL** (grátis) do Cloudflare cobre `algadelivery.com.br` e `*.algadelivery.com.br`: o curinga vale para **um** nível só.

| Nome | Coberto pelo Universal? |
|------|-------------------------|
| `hellojava.algadelivery.com.br` | ✅ |
| `hellojava-dev.algadelivery.com.br` | ✅ |
| **`hellojava.dev.algadelivery.com.br`** (o do Ingress) | ❌ **dois níveis** |

Com o proxy laranja, o HTTPS em `hellojava.dev...` falha no navegador (`ERR_SSL_VERSION_OR_CIPHER_MISMATCH`). Saídas:
1. **Trocar o nome** para um nível: `hellojava-dev.algadelivery.com.br` (no Ingress **e** no CNAME). Grátis.
2. **Advanced Certificate Manager** (pago, ~US$ 10/mês): certificado com `*.dev.algadelivery.com.br`.
3. Usar **DNS only** + HTTPS no próprio ALB com certificado do ACM (que aceita `*.dev.algadelivery.com.br`).

Em HTTP puro (`http://hellojava.dev...`) funciona em qualquer caso: o problema é só o certificado.

### 5. O DNS do ALB muda

Apagar e recriar o Ingress (ou o `tofu destroy` + apply) cria um **ALB novo, com nome novo**. O CNAME antigo fica apontando para o vazio. Hoje: atualizar o CNAME à mão. Automatizado: o **external-dns** (outro chart) lê os `host:` dos Ingress e cria/atualiza os registros no Cloudflare via API, com um token de permissão `Zone:DNS:Edit`.

## Como testar

Pré-requisitos: cluster e node group no ar, LBC rodando (doc 37) e **as tags de subnet** (`kubernetes.io/role/elb = 1` nas públicas, [doc 37, ponto 1](37-aws-load-balancer-controller-helm.md#1-faltam-as-tags-de-descoberta-nas-subnets)).

```bash
source .env
aws eks update-kubeconfig --region us-east-1 --name development-algadelivery-cluster

# 1) a aplicação
kubectl apply -f k8s/apps.yaml
kubectl get pods -l app=hellojava          # 2/2 Running, READY 1/1

# 2) o Ingress por host
kubectl apply -f k8s/ingress-host.yaml
kubectl get ingress algadelivery-host -w   # ADDRESS aparece em ~1 min; o ALB fica active em ~2–3 min
kubectl describe ingress algadelivery-host # Events: "Successfully reconciled"

ALB=$(kubectl get ingress algadelivery-host -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
curl -s http://$ALB/ -o /dev/null -w '%{http_code}\n'                     # 404: sem o Host certo
curl -s -H 'Host: hellojava.dev.algadelivery.com.br' http://$ALB/ | grep -E 'Name|Hostname'
#   Name: hellojava
#   Hostname: hellojava-xxxx-aaaa   ← repita: alterna entre os 2 pods

# 3) as regras e a saúde dos alvos
LB_ARN=$(aws elbv2 describe-load-balancers --query "LoadBalancers[?DNSName=='$ALB'].LoadBalancerArn" --output text)
L_ARN=$(aws elbv2 describe-listeners --load-balancer-arn $LB_ARN --query 'Listeners[0].ListenerArn' --output text)
aws elbv2 describe-rules --listener-arn $L_ARN --query 'Rules[].Conditions[].Values' --output text
TG_ARN=$(aws elbv2 describe-target-groups --load-balancer-arn $LB_ARN --query 'TargetGroups[0].TargetGroupArn' --output text)
aws elbv2 describe-target-health --target-group-arn $TG_ARN --query 'TargetHealthDescriptions[].[Target.Id,TargetHealth.State]' --output table

# 4) o domínio (depois do CNAME no Cloudflare)
dig +short hellojava.dev.algadelivery.com.br       # proxied: IPs do Cloudflare (104.x/172.x)
curl -sI http://hellojava.dev.algadelivery.com.br | grep -iE 'server|cf-ray'
curl -s http://hellojava.dev.algadelivery.com.br | grep Name

# 5) por caminho (exige um Service "rastreio", ver ponto 1)
kubectl apply -f k8s/ingress-path.yaml
ALB2=$(kubectl get ingress algashop-path -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
curl -s http://$ALB2/hello/qualquer | grep -E 'Name|GET'   # GET /hello/qualquer: o prefixo chegou intacto
```

### Limpeza (antes do `tofu destroy`)

```bash
kubectl delete -f k8s/ingress-path.yaml -f k8s/ingress-host.yaml   # o LBC apaga os ALBs, target groups e SGs
aws elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerName'   # []
kubectl delete -f k8s/apps.yaml
# no Cloudflare: apague (ou deixe de lado) o CNAME hellojava.dev, que agora aponta para um ALB que não existe
tofu destroy -var-file=dev.tfvars
```

## Custos

| Item | Preço |
|------|-------|
| ALB por **grupo** | ~US$ 0,0225/h + LCU → **~US$ 16/mês** cada; os 2 arquivos atuais = 2 ALBs |
| Cloudflare Free | DNS, proxy, Universal SSL: **grátis** |
| Certificado ACM | Grátis (só funciona em ALB/CloudFront) |
| Advanced Certificate Manager (Cloudflare) | ~US$ 10/mês (só se quiser `*.dev.algadelivery.com.br` no proxy) |

```
teste de 1 h com os dois Ingress: 2 ALBs × US$ 0,0225 ≈ US$ 0,05
esquecer os dois ALBs no ar um mês: ≈ US$ 32 (e o CNAME continua "funcionando" até o destroy)
```

## Validação

| Checagem | Resultado |
|----------|-----------|
| YAML válido (parse dos 3 arquivos) | ✅ `Deployment/Service hellojava`, `Ingress algadelivery-host`, `Ingress algashop-path` |
| Service `rastreio` existe? | ❌ não está em nenhum arquivo ([ponto 1](#1-o-service-rastreio-não-existe)) |
| Tags de subnet para o ALB | ❌ ainda ausentes ([ponto 3](#3-sem-as-tags-de-subnet-não-há-alb)) |
| Aplicado no cluster | ⏸️ não (o dev está destruído) |

## ⚠️ Pontos de atenção

### 1. O Service `rastreio` não existe

O `ingress-path.yaml` aponta `/rastreio` para o Service `rastreio`, que não está no `apps.yaml` nem em outro arquivo. O LBC monta o ALB de um **grupo inteiro** de uma vez: com um backend faltando, a reconciliação do grupo `algashop` falha (`kubectl describe ingress algashop-path` → `Failed build model ... service "rastreio" not found`) e **nem o `/hello` funciona**. Saídas: acrescentar um segundo Deployment + Service `rastreio` no `apps.yaml` (mesma imagem com `--name=rastreio`), ou tirar a regra `/rastreio`.

### 2. `group.name` diferentes → 2 ALBs

O comentário do `ingress-path.yaml` diz que dois Ingress com o mesmo grupo viram um ALB só, e é verdade. Mas os arquivos usam `algadelivery` e `algashop`: aplicando os dois, são **2 ALBs**, o dobro do custo. Para um ALB só, use o mesmo `group.name` nos dois.

### 3. Sem as tags de subnet não há ALB

O `modules/vpc` ainda não marca as subnets públicas com `kubernetes.io/role/elb = 1` ([doc 37, ponto 1](37-aws-load-balancer-controller-helm.md#1-faltam-as-tags-de-descoberta-nas-subnets)). Sem isso, os dois Ingress ficam sem `ADDRESS`, com o evento `couldn't auto-discover subnets`. É o **primeiro** ajuste a fazer antes de testar.

### 4. Universal SSL não cobre `hellojava.dev.algadelivery.com.br`

> ✅ Resolvido com um certificado ACM `*.dev.algadelivery.com.br` no ALB e o CNAME em DNS only: [doc 39](39-acm-https-cloudflare.md).

Ver [seção 4](#4-subdomínio-de-2º-nível-e-o-certificado-universal). Com o proxy laranja e HTTPS, o navegador recusa a conexão. O mais simples é usar `hellojava-dev.algadelivery.com.br`.

### 5. Só HTTP até o ALB

> ✅ Listener HTTPS :443 com certificado ACM e redirect 80 → 443: [doc 39](39-acm-https-cloudflare.md).

Com **Flexible**, o usuário vê o cadeado, mas o trecho Cloudflare → AWS vai em **texto puro** pela internet. Para estudo é aceitável; para dados reais, HTTPS no ALB (ACM) + modo **Full (strict)**. Com **DNS only**, nem o cadeado existe.

### 6. O ALB aceita qualquer origem

O SG criado pelo LBC libera a porta 80 para `0.0.0.0/0`: dá para **pular o Cloudflare** acessando o DNS do ALB direto (o `ingress-path` aceita qualquer host). Com o proxy laranja, restrinja às faixas do Cloudflare (`https://www.cloudflare.com/ips-v4`) com `alb.ingress.kubernetes.io/inbound-cidrs: 173.245.48.0/20,103.21.244.0/22,...`.

### 7. Comentário desatualizado no `apps.yaml`

O cabeçalho diz "Duas aplicações, a MESMA imagem", mas o arquivo só tem a `hellojava`: provavelmente a `rastreio` ficou de fora (o que também explica o ponto 1).

### 8. CNAME "pendurado" depois do destroy

O CNAME no Cloudflare não é gerenciado pelo OpenTofu nem pelo LBC. Depois do destroy ele aponta para um nome `elb.amazonaws.com` que não existe mais (com proxy, o Cloudflare devolve **530/1016**). No próximo apply, o ALB nasce com **outro nome**: atualize o CNAME. Para automatizar: external-dns, ou o provider `cloudflare/cloudflare` do OpenTofu.

## Pegadinhas

- **404 do ALB ≠ 404 da app.** Página com `server: awselb/2.0` = nenhuma regra casou (host errado, caminho errado). Página do whoami = a regra casou.
- **502/503 no ALB**: alvos `unhealthy` ou nenhum alvo. Confira `describe-target-health` e se `/health` responde no pod.
- **`/hello` funciona mas `/helloworld` não**: `Prefix` casa por segmento, não por texto.
- **Mudou só o CNAME e nada aconteceu**: cache de DNS. Com proxy, o Cloudflare atualiza em segundos; sem proxy, respeite o TTL.
- **Erro 1000/1014 no Cloudflare**: geralmente CNAME apontando para outro domínio proxied ou para o próprio Cloudflare; o alvo deve ser o `...elb.amazonaws.com`.
- **`kubectl delete ingress` antes do `tofu destroy`**: sempre (doc 37, ponto 3).
