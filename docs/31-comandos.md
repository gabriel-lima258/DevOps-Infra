# 31. Cheat sheet de comandos

> Endereços com `for_each` levam aspas e colchetes: use aspas simples no terminal, ex.: `tofu state show 'aws_subnet.public["public_a"]'`.

Visão geral do ciclo em [04-fluxo-de-trabalho.md](04-fluxo-de-trabalho.md).

Antes de tudo, fique na **raiz** do projeto e carregue as credenciais: `source .env`. O ambiente é escolhido pelo `-var-file` (doc 29): **todo** `init`, `plan`, `apply`, `destroy`, `console` e `import` leva `-var-file=dev.tfvars` (ou `prod.tfvars`).

## Básicos

| Comando | O que faz | Acessa a AWS? |
|---------|-----------|---------------|
| `tofu init` | Baixa providers, cria o lock | Não |
| `tofu init -upgrade` | Atualiza providers dentro da restrição de versão | Não |
| `tofu fmt` | Formata os arquivos `.tofu`/`.tf` | Não |
| `tofu fmt -check -diff` | Só mostra o que estaria fora do padrão | Não |
| `tofu validate` | Valida sintaxe e tipos | Não |
| `tofu plan` | Mostra o que vai mudar | Lê |
| `tofu apply` | Aplica as mudanças (pede `yes`) | **Escreve** |
| `tofu show` | Mostra o state de forma legível | Não |
| `tofu destroy` | Apaga tudo que o projeto gerencia | **Escreve** |

## Plan salvo (o que você vê é o que será aplicado)

```bash
tofu plan -out=plano.tfplan
tofu apply plano.tfplan     # não pede confirmação: já foi revisado
```

## State

Detalhes em [08-state.md](08-state.md).

```bash
tofu state list                    # recursos no state
tofu state show <endereço>         # atributos de um recurso
tofu show                          # state inteiro, legível
tofu plan -refresh-only            # detecta drift (mudanças feitas fora do tofu)
tofu apply -refresh-only           # grava o drift no state, sem alterar a AWS
tofu state rm <endereço>           # "esquece" um recurso (não apaga na AWS)
tofu state mv <antigo> <novo>      # renomeia o endereço sem recriar o recurso
tofu state pull                    # JSON bruto do state
tofu import <endereço> <id>        # adota um recurso criado fora do tofu
```

## Backend e ambientes

Detalhes em [09-backend-remoto-s3.md](09-backend-remoto-s3.md).

```bash
tofu init -migrate-state                            # move o state para o backend novo (copia)
tofu init -reconfigure -var-file=homolog.tfvars     # troca de ambiente (não copia)
tofu init -backend-config="key=dev/app.tfstate"     # sobrescreve um argumento do backend
tofu state pull                                     # baixa e mostra o state remoto
tofu workspace list                                 # workspaces (este projeto usa "default")
```

## Conferir a rede na AWS (só leitura)

```bash
# route tables da VPC: rotas e subnets associadas (ver doc 16)
aws ec2 describe-route-tables --filters "Name=vpc-id,Values=$(tofu output -raw vpc_id)"

# security groups da VPC: regras de entrada e saída (ver doc 17)
aws ec2 describe-security-groups --filters "Name=vpc-id,Values=$(tofu output -raw vpc_id)"
```

## SSH nas EC2 (doc 19)

```bash
tofu state show aws_eip.bastion | grep -E '^\s+public_ip '          # IP fixo do bastion (Elastic IP)
ssh -i algadelivery-iac.pem ubuntu@IP_BASTION                         # entrar no bastion
ssh-add algadelivery-iac.pem                                          # chave no agente SSH
ssh -J ubuntu@IP_BASTION ubuntu@IP_PRIVADO                            # pular para uma VM privada (quando houver)
chmod 400 algadelivery-iac.pem                                        # se o ssh reclamar da permissão
```

## Ver as regras geradas por dynamic blocks (doc 20)

```bash
echo 'local.bastion_ingress_rules' | tofu console    # lista final de regras de entrada
```

## Testar functions e expressões

```bash
tofu console                         # REPL; lê o state (data sources aparecem após um plan/apply)
> merge({ a = 1 }, { b = 2 })
> trimspace("  203.0.113.10\n")
> format("%s-%s", "algadelivery", "igw")
```

Adicionou um provider (ex.: `hashicorp/http`)? Rode `tofu init` antes do `plan` (doc 18).

## Módulos (doc 21)

```bash
tofu init                                              # obrigatório após adicionar/mudar um módulo (source)
tofu fmt -recursive                                    # formata também modules/
tofu state list | grep '^module\.'                      # recursos dentro de módulos
tofu state show 'module.vpc.aws_subnet.public["public_a"]'
tofu state mv 'aws_vpc.algadelivery' 'module.vpc.aws_vpc.main'   # alternativa ao bloco moved
```

## Coleções e expressions (doc 22 e types_expression.md)

```bash
echo 'keys(var.subnet_pvt_config)' | tofu console               # grupos de subnets privadas
echo 'type(["texto", 42, true])' | tofu console                 # ver o tipo de um valor
tofu output -json | python3 -m json.tool                        # outputs agrupados por grupo
```

## Ambientes (doc 29)

```bash
source .env                                          # na raiz, sempre
tofu init -reconfigure -var-file=dev.tfvars          # aponta o backend para algadelivery/development/...
tofu plan  -var-file=dev.tfvars
tofu apply -var-file=dev.tfvars

tofu init -reconfigure -var-file=prod.tfvars         # trocar para prod (não copia state)
tofu plan  -var-file=prod.tfvars

grep -E '"key"' .terraform/terraform.tfstate         # qual state está ligado agora?
diff dev.tfvars prod.tfvars                          # o que muda entre os ambientes
cp example.tfvars dev.tfvars                         # primeira vez num clone novo (tfvars fora do Git)
```

## Módulo EC2 (doc 23)

```bash
tofu state list | grep -E '^module\.(bastion|rancher)'     # recursos de cada servidor
tofu output bastion_public_ip                               # IP do bastion (Elastic IP)
ssh -i algadelivery-bastion.pem ubuntu@IP_BASTION           # cada servidor tem seu .pem
ssh -i algadelivery-rancher.pem ubuntu@IP_RANCHER
```

## Lifecycle (doc 25)

```bash
tofu plan -destroy                                        # simula o destroy (mostra se prevent_destroy bloqueia)
tofu apply -replace='module.bastion.aws_instance.main'    # força a recriação (ex.: pegar a AMI nova)
```

## RDS (doc 26)

```bash
aws secretsmanager get-secret-value --secret-id "$(tofu output -raw db_password_secret_arn)" \
  --query SecretString --output text                                   # senha do banco
ssh -i development-algadelivery-bastion.pem -N \
  -L 5432:$(tofu output -raw db_endpoint | cut -d: -f1):5432 \
  ubuntu@$(tofu output -raw bastion_public_ip)                          # túnel pelo bastion
psql -h localhost -p 5432 -U postgres -d delivery                       # em outro terminal
aws rds describe-db-instances --db-instance-identifier development-algadelivery-db \
  --query 'DBInstances[0].DBInstanceStatus'                             # status (creating, available…)
aws rds reboot-db-instance --db-instance-identifier development-algadelivery-db   # aplica pending-reboot
aws rds describe-db-snapshots --db-instance-identifier development-algadelivery-db \
  --snapshot-type automated                                             # backups automáticos
aws rds restore-db-instance-to-point-in-time \
  --source-db-instance-identifier development-algadelivery-db \
  --target-db-instance-identifier development-algadelivery-db-restore \
  --restore-time 2026-10-23T12:00:00Z                                   # restore cria OUTRA instância
```

## ElastiCache Valkey (doc 27)

```bash
tofu output -raw elasticache_endpoint_address                           # endpoint do cache
aws elasticache describe-serverless-caches \
  --serverless-cache-name development-algadelivery-valkey \
  --query 'ServerlessCaches[0].[Status,Endpoint.Address]'               # status (creating, available…)
aws elasticache describe-cache-engine-versions --engine valkey \
  --query 'CacheEngineVersions[].EngineVersion'                         # versões disponíveis
ssh -i development-algadelivery-bastion.pem -N \
  -L 6379:$(tofu output -raw elasticache_endpoint_address):6379 \
  ubuntu@$(tofu output -raw bastion_public_ip)                          # túnel pelo bastion
redis-cli --tls --insecure -h localhost -p 6379 PING                    # em outro terminal → PONG (TLS obrigatório)
```

## MSK Serverless (doc 28)

```bash
tofu output -raw msk_bootstrap_brokers_sasl_iam                         # endereço boot-…:9098
aws kafka list-clusters-v2 --cluster-type-filter SERVERLESS \
  --query 'ClusterInfoList[].[ClusterName,State]'                       # clusters e estado
aws kafka get-bootstrap-brokers --cluster-arn "$(tofu output -raw msk_arn)"   # brokers (IAM)
# no bastion, com role IAM + aws-msk-iam-auth + client.properties (doc 28):
./kafka-topics.sh --bootstrap-server $BOOT --command-config ~/client.properties --list
./kafka-topics.sh --bootstrap-server $BOOT --command-config ~/client.properties \
  --create --topic pedidos --partitions 3
```

## EKS (doc 30)

```bash
# subir só a rede + o cluster (sem RDS, Valkey, MSK, bastion)
tofu plan  -var-file=dev.tfvars -target=module.vpc -target=aws_eks_cluster.main -out=eks.tfplan
tofu apply eks.tfplan                                                  # ~10 min

# kubeconfig + testes
aws eks update-kubeconfig --region us-east-1 --name development-algadelivery-cluster
kubectl cluster-info
kubectl get svc                     # o Service "kubernetes" (a própria API)
kubectl get ns                      # default, kube-system, kube-public, kube-node-lease
kubectl get nodes                   # "No resources found": o projeto ainda não tem node group
kubectl auth whoami                 # quem você é para o Kubernetes

# consultas na AWS (só leitura)
aws eks describe-cluster --name development-algadelivery-cluster \
  --query 'cluster.{status:status,version:version,endpoint:endpoint,auth:accessConfig.authenticationMode}'
aws eks list-access-entries --cluster-name development-algadelivery-cluster
aws logs describe-log-groups --log-group-name-prefix /aws/eks/development-algadelivery-cluster \
  --query 'logGroups[].{name:logGroupName,retention:retentionInDays}'
aws eks describe-cluster-versions --query 'clusterVersions[].[clusterVersion,status]' --output table

# destruir (o destroy completo também limpa a VPC)
tofu destroy -var-file=dev.tfvars
kubectl config delete-context arn:aws:eks:us-east-1:<conta>:cluster/development-algadelivery-cluster
```

## EKS node group (doc 32)

```bash
# rede + cluster + node group (o node group puxa o cluster pela dependência)
tofu plan  -var-file=dev.tfvars -target=module.vpc -target=aws_eks_node_group.default -target=aws_eks_addon.main -out=eks.tfplan
tofu apply eks.tfplan                                                  # ~15 min (cluster + nodes)

aws eks update-kubeconfig --region us-east-1 --name development-algadelivery-cluster
kubectl get nodes -o wide            # nodes Ready, Bottlerocket, IP 172.25.x
kubectl get nodes --show-labels      # environment, team, capacityType=SPOT

# app de teste
kubectl apply -f k8s/whoami.yaml
kubectl get pods -o wide
kubectl port-forward svc/whoami 8080:80          # outro terminal: curl localhost:8080
kubectl delete -f k8s/whoami.yaml

# na AWS (só leitura)
aws eks describe-nodegroup --cluster-name development-algadelivery-cluster \
  --nodegroup-name algadelivery-ng-default \
  --query 'nodegroup.{status:status,capacity:capacityType,ami:amiType,scaling:scalingConfig}'

tofu destroy -var-file=dev.tfvars
```

## EKS add-ons (doc 33)

```bash
# versões compatíveis (e qual é a padrão) para o k8s do cluster
aws eks describe-addon-versions --kubernetes-version 1.37 --addon-name vpc-cni \
  --query 'addons[].addonVersions[].[addonVersion, compatibilities[0].defaultVersion]' --output table
aws eks describe-addon-versions --query 'addons[].addonName'        # nomes válidos

# status e saúde
aws eks list-addons --cluster-name development-algadelivery-cluster
aws eks describe-addon --cluster-name development-algadelivery-cluster --addon-name coredns \
  --query 'addon.{status:status,version:addonVersion,issues:health.issues}'

# no cluster
kubectl get daemonset -n kube-system            # aws-node (vpc-cni) e kube-proxy
kubectl get deployment coredns -n kube-system   # READY 2/2
kubectl run dns-test --rm -it --image=busybox:1.36 --restart=Never -- nslookup whoami

# existe na AWS mas não no state (apply interrompido)
tofu import -var-file=dev.tfvars 'aws_eks_addon.main["coredns"]' development-algadelivery-cluster:coredns
tofu import -var-file=dev.tfvars aws_eks_node_group.default development-algadelivery-cluster:algadelivery-ng-default
```

## EBS CSI driver e volumes (doc 34)

```bash
# versões do add-on
aws eks describe-addon-versions --kubernetes-version 1.37 --addon-name aws-ebs-csi-driver \
  --query 'addons[].addonVersions[].[addonVersion, compatibilities[0].defaultVersion]' --output table

# driver, identidade (IRSA) e StorageClass
kubectl get pods -n kube-system -l app.kubernetes.io/name=aws-ebs-csi-driver
kubectl describe sa ebs-csi-controller-sa -n kube-system | grep role-arn
kubectl get sc                                   # gp3 (default)

# volume de teste
kubectl apply -f k8s/pvc-demo.yaml
kubectl get pvc,pv
kubectl exec dados-demo -- cat /dados/registro.txt
kubectl delete -f k8s/pvc-demo.yaml

# EBS criados pelo driver (devem sumir antes do destroy)
aws ec2 describe-volumes --filters Name=tag:ebs.csi.aws.com/cluster,Values=true \
  --query 'Volumes[].[VolumeId,AvailabilityZone,Size,State]' --output table
kubectl delete pvc --all -A                      # ANTES do tofu destroy
```

## Recurso existe na AWS mas não no state (doc 33)

```bash
# 1) arquivo temporário com um bloco por recurso órfão
cat > zz_import_tmp.tofu <<'HCL'
import {
  to = module.vpc.aws_nat_gateway.main
  id = "nat-xxxxxxxx"
}
HCL
# 2) -target só nos endereços importados: o plan deve dizer "N to import, 0 to add, 0 to destroy"
tofu plan -var-file=dev.tfvars -target=module.vpc.aws_nat_gateway.main -out=import.tfplan
tofu apply import.tfplan
rm zz_import_tmp.tofu
# alternativa via CLI (falha se algum provider depender de recurso que não existe)
tofu import -var-file=dev.tfvars module.vpc.aws_nat_gateway.main nat-xxxxxxxx
```

## Deploy pelo OpenTofu (doc 42)

```bash
tofu plan  -var-file=dev.tfvars -target=helm_release.delivery_tracking   # puxa VPC, EKS, ACM, RDS
tofu apply -var-file=dev.tfvars -target=helm_release.delivery_tracking
helm list -n delivery-tracking ; kubectl get pods,hpa,ingress -n delivery-tracking
helm get values delivery-tracking -n delivery-tracking          # values que o OpenTofu passou (a senha aparece!)
aws secretsmanager get-secret-value --secret-id $(tofu output -raw db_password_secret_arn) --query SecretString --output text
helm template delivery-tracking k8s/helm/delivery-tracking --set-string database.url=jdbc:postgresql://x:5432/delivery \
  --set-string database.password=x --set ingress.host=h | grep DB_URL                  # conferir antes do apply
```

## Helm delivery-tracking (doc 41)

```bash
helm lint k8s/helm/delivery-tracking
helm template delivery-tracking k8s/helm/delivery-tracking -f k8s/helm/delivery-tracking/values-dev.yaml   # sem senha: erro do required
PG_PASS=$(openssl rand -hex 16)
helm install postgres k8s/helm/postgres -n algadelivery --create-namespace -f k8s/helm/postgres/values-eks.yaml --set-string credential.password=$PG_PASS
helm install delivery-tracking k8s/helm/delivery-tracking -n algadelivery -f k8s/helm/delivery-tracking/values-dev.yaml \
  --set-string database.password=$PG_PASS --set-string ingress.certificateArn=$(tofu output -raw acm_certificate_arn)
helm list -n algadelivery ; kubectl get hpa -n algadelivery
helm upgrade delivery-tracking k8s/helm/delivery-tracking -n algadelivery --reuse-values --set autoscaling.minReplicas=3
helm history delivery-tracking -n algadelivery ; helm rollback delivery-tracking <rev> -n algadelivery
helm get manifest delivery-tracking -n algadelivery          # o que a revisão aplicou (para diff entre revisões)
helm uninstall delivery-tracking -n algadelivery ; helm uninstall postgres -n algadelivery
kubectl delete pvc -l app=postgres -n algadelivery ; kubectl delete ns algadelivery
```

## Migrar recursos para um módulo (doc 40)

```bash
tofu state pull > backup.tfstate                      # backup ANTES de mexer
tofu state list | grep -vE '^(module\.|data\.)'      # o que ainda está na raiz
tofu state mv aws_eks_addon.main module.eks.aws_eks_addon.main   # for_each inteiro, sem a chave
tofu plan -var-file=dev.tfvars -target=module.eks -target=module.acm   # tem que dar "No changes"
tofu state push -force backup.tfstate                 # desfaz (só antes de qualquer apply)

# alternativa declarativa: bloco moved { from = ... to = ... } e o plan mostra "has moved to"
tofu output -raw acm_certificate_arn                  # ARN para o Ingress HTTPS
```

## ACM e Cloudflare (doc 39)

```bash
export TF_VAR_cloudflare_api_token="..."          # no .env, nunca em tfvars versionado
tofu init -upgrade -var-file=dev.tfvars            # instala cloudflare/cloudflare
tofu apply -var-file=dev.tfvars -target=aws_acm_certificate_validation.main   # só o certificado

aws acm list-certificates --query 'CertificateSummaryList[].[DomainName,Status,CertificateArn]' --output table
aws acm describe-certificate --certificate-arn <arn> --query 'Certificate.DomainValidationOptions[].ResourceRecord'

kubectl apply -f k8s/ingress-https.yaml            # listener 443 + redirect
curl -sI http://hellojava.dev.algadelivery.com.br | grep -iE '^HTTP|location'      # 301
curl -sv https://hellojava.dev.algadelivery.com.br 2>&1 | grep -E 'subject:|issuer:'
openssl s_client -connect hellojava.dev.algadelivery.com.br:443 -servername hellojava.dev.algadelivery.com.br </dev/null | openssl x509 -noout -subject -dates
```

## Ingress e DNS (doc 38)

```bash
kubectl apply -f k8s/apps.yaml
kubectl apply -f k8s/ingress-host.yaml            # host: hellojava.dev.algadelivery.com.br
kubectl apply -f k8s/ingress-path.yaml            # /hello e /rastreio (exige Service rastreio)
kubectl get ingress -w                            # ADDRESS = DNS do ALB (CNAME no Cloudflare)
kubectl describe ingress algadelivery-host        # Events

ALB=$(kubectl get ingress algadelivery-host -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
curl -s -H 'Host: hellojava.dev.algadelivery.com.br' http://$ALB/ | grep -E 'Name|Hostname'   # testar sem DNS
aws elbv2 describe-target-health --target-group-arn <tg-arn>

dig +short hellojava.dev.algadelivery.com.br      # proxied: IPs do Cloudflare
curl -sI http://hellojava.dev.algadelivery.com.br | grep -iE 'server|cf-ray'

kubectl delete -f k8s/ingress-path.yaml -f k8s/ingress-host.yaml   # ANTES do tofu destroy
```

## AWS Load Balancer Controller (doc 37)

```bash
# chart e versões disponíveis
helm show chart aws-load-balancer-controller --repo https://aws.github.io/eks-charts --version 3.6.2
helm template aws-load-balancer-controller aws-load-balancer-controller \
  --repo https://aws.github.io/eks-charts --version 3.6.2 -n kube-system -f values.yaml   # o que o chart cria

# no cluster
helm list -n kube-system
kubectl get deploy -n kube-system aws-load-balancer-controller
kubectl get ingressclass
kubectl logs -n kube-system deploy/aws-load-balancer-controller | tail
kubectl get ingress -A                                  # ADDRESS = DNS do ALB
kubectl describe ingress whoami                         # eventos (ex.: couldn't auto-discover subnets)

# na AWS
aws elbv2 describe-load-balancers --query 'LoadBalancers[].[LoadBalancerName,State.Code,Scheme,DNSName]' --output table
aws ec2 describe-subnets --filters Name=tag:kubernetes.io/role/elb,Values=1 --query 'Subnets[].SubnetId'

# ANTES do tofu destroy: o LBC apaga os ALB/NLB que criou
kubectl delete ingress --all -A
kubectl get svc -A --field-selector spec.type=LoadBalancer
```

## Metrics Server e HPA (doc 36)

```bash
aws eks describe-addon-versions --addon-name metrics-server --kubernetes-version 1.37 \
  --query 'addons[].{owner:owner,v:addonVersions[:3].[addonVersion,compatibilities[0].defaultVersion]}'
aws eks describe-addon --cluster-name development-algadelivery-cluster --addon-name metrics-server \
  --query 'addon.{status:status,version:addonVersion,issues:health.issues}'
kubectl get deploy metrics-server -n kube-system
kubectl get apiservice v1beta1.metrics.k8s.io           # AVAILABLE True
kubectl describe apiservice v1beta1.metrics.k8s.io      # o motivo, quando False
kubectl top nodes
kubectl top pods -A

# HPA
kubectl autoscale deployment whoami --cpu=50% --min=2 --max=4
kubectl get hpa whoami -w
kubectl describe hpa whoami                             # eventos de escala

# conta Free Plan: tipos de EC2 aceitos
aws ec2 describe-instance-types --filters Name=free-tier-eligible,Values=true --query 'InstanceTypes[].InstanceType'
```

## Helm (doc 35)

```bash
# sem cluster: conferir e renderizar
helm lint k8s/helm/postgres
helm template db k8s/helm/postgres                              # todos os manifestos
helm template db k8s/helm/postgres -s templates/postgres.secret.yaml
helm template db k8s/helm/postgres --set storage.size=5Gi | kubectl apply --dry-run=client -f -

# release: instalar, atualizar, histórico, voltar, remover
helm install db k8s/helm/postgres --set credential.password="$PG_PASS"
helm upgrade db k8s/helm/postgres --reuse-values --set storage.size=3Gi
helm upgrade --install db k8s/helm/postgres -f values-dev.yaml   # instala ou atualiza
helm list -A
helm history db
helm rollback db 1
helm get values db --all            # values em uso
helm get manifest db                # manifestos aplicados
helm uninstall db && kubectl delete pvc -l app=postgres   # o PVC não sai sozinho
```

## Outputs

Detalhes em [07-outputs.md](07-outputs.md).

```bash
tofu output                    # todos os outputs do state
tofu output -raw bucket_name   # valor puro, para scripts
tofu output -json              # tudo em JSON
```

## Mirar em um recurso específico

```bash
tofu plan    -target=aws_vpc.algadelivery
tofu destroy -target=aws_vpc.algadelivery
```

> `-target` é para emergências/estudo; no dia a dia, rode o projeto inteiro.

## Flags úteis

| Flag | Uso |
|------|-----|
| `-auto-approve` | Pula o `yes` (apply/destroy). Cuidado |
| `-no-color` | Saída sem cores (logs, CI) |

## Variáveis

Detalhes e precedência em [06-variaveis.md](06-variaveis.md).

```bash
tofu plan -var 'environment=Production'        # uma variável
tofu plan -var-file=dev.tfvars                 # arquivo de valores
export TF_VAR_bucket_name=meu-bucket-teste     # via ambiente
tofu console                                   # REPL: digite var.bucket_name para ver o valor
```

## Ajuda

```bash
tofu -help
tofu plan -help
```
