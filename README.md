# zero-trust

Lab com JumpServer e usuários do Active Directory (Samba). O usuário do AD
entra no JumpServer, que é o único caminho até a VM alvo. Na VM alvo o sudo
só funciona se a sessão SSH foi aberta por chave.

As senhas do `.env.example` são de laboratório. Não exponha essas VMs fora de
uma rede isolada.

## VMs

VMs construídas com Ubuntu 26.04 no VirtualBox:

| VM | IP padrão | O que roda |
|---|---|---|
| ad | 192.168.56.10 | Samba AD DC (EMPRESA.LOCAL) e LAM |
| manager | 192.168.56.11 | manager do Swarm, faz o deploy da stack |
| zero-trust | 192.168.56.12 | worker do Swarm: JumpServer, Postgres e Redis |
| teste | 192.168.56.13 | VM de serviço (asset do JumpServer) |

Do host só dá para acessar dois serviços, ambos em localhost:

- LAM: http://localhost:8081/lam (Administrator / `AD_DEFAULT_PASS`)
- JumpServer: http://localhost:8082 (admin / `JMS_ADMIN_PASS`)

## Requisitos

- VirtualBox
- Vagrant (usado com a 2.4.9)
- uns 10 GB de RAM livres

## Iniciando o laboratório

```bash
cp .env.example .env
vagrant up
```

Na primeira vez leva uns 30 minutos, a maior parte baixando a box e a imagem
do JumpServer. As VMs sobem nesta ordem e cada uma roda o seu
`scripts/provision-<vm>.sh`. Os arquivos que uma etapa precisa da anterior ficam
em `/vagrant` (a pasta do projeto dentro da VM) e estão no `.gitignore`:

1. ad: gera `keys/ca.pem` e `ldap.conf`
2. manager: gera `docker-swarm-token`
3. zero-trust: gera `keys/sudo.pub`
4. teste: usa o `sudo.pub`

Se um script de provisionamento falhar o `vagrant up` para ali. Depois de corrigir,
`vagrant up <vm>` continua de onde parou.

Os provisioners se chamam `base`, `hosts` e `provision`. `vagrant provision` sem
argumento roda todos de novo, então normalmente é melhor escolher:

```bash
vagrant up --provision-with base,hosts        # cria as VMs sem os scripts provision-*.sh
vagrant provision --provision-with provision  # roda só os scripts provision-*.sh
```

Para rodar um script de provisionamento na mão (todos podem ser repetidos):

```bash
vagrant ssh <vm> -c 'sudo /vagrant/scripts/provision-<vm>.sh'
```

Outros comandos:

```bash
vagrant halt        # desliga as VMs
vagrant destroy -f  # apaga as VMs
VAGRANT_GUI=true vagrant up manager       # sobe com a janela do console
VAGRANT_GUI=true vagrant reload manager   # abre o console de uma VM ja criada
```

## Configuração (.env)

O `.env` é obrigatório e não vai para o git. O `.env.example` é só o modelo,
nenhum script lê ele. Sem `.env` o `Vagrantfile` e os scripts param com erro,
e se faltar alguma variável o erro diz qual. Quando o `.env.example` ganhar
variável nova, copie para o seu `.env`.

| Variável | Uso |
|---|---|
| `IP_AD`, `IP_MANAGER`, `IP_ZERO_TRUST`, `IP_TESTE` | IPs das VMs |
| `AD_DEFAULT_PASS` | senha do Administrator do domínio e dos usuários criados no AD |
| `AD_HOST`, `AD_BIND_DN`, `AD_SEARCH_OU` | conexão LDAP do JumpServer |
| `AD_SSH_USER`, `AD_SUDO_USER` | usuários criados no AD (grupos `ssh-teste` e `sudo-teste`); o `AD_SSH_USER` também testa o login via AD |
| `LAM_PROFILE_PASS`, `LAM_MASTER_PASS` | senhas do perfil e da configuração geral do LAM |
| `JMS_ADMIN_USER`, `JMS_ADMIN_PASS` | admin local do JumpServer |
| `JMS_SECRET_KEY`, `JMS_BOOTSTRAP_TOKEN`, `JMS_DB_PASS`, `JMS_REDIS_PASS` | stack do JumpServer |
| `VM_SUPORTE_PASS` | senha do usuário `suporte` nas VMs |

Quem lê o `.env`:

- o `Vagrantfile` lê direto (IPs e senha do `suporte`);
- `provision-ad.sh`, `provision-manager.sh` e `provision-teste.sh` exportam as variáveis definidas no .env para
  os playbooks pegarem os valores com `lookup('env', ...)`. Rodar um playbook
  direto, sem o script de provisionamento, falha na primeira task;
- `jms-*.sh` e `provision-zero-trust.sh` carregam com `source`.

O `docker-compose.zero-trust.yml` tem `${JMS_*}` e `${IP_*}` no lugar dos
valores. O `manager.yml` faz a troca e grava o resultado em
`/opt/zero-trust/docker-compose.zero-trust.yml` com permissão 0600, porque o
arquivo fica com as senhas. Como os valores entram no YAML, evite espaço,
aspas, `#` e `$` neles.

Alguns valores só valem na primeira vez:

- `JMS_DB_PASS` e o `POSTGRES_DB` só são aplicados quando o Postgres inicializa
  o volume. Para trocar depois, apague `/opt/zero-trust/jumpserver/db`.
- `LAM_PROFILE_PASS` e `LAM_MASTER_PASS` só são usados ao criar o perfil do
  LAM. Depois disso, troque pela interface.

A senha do AD não pode ter pedaços do login ou do nome do usuário, a política
de complexidade recusa. Nada com "usuario", "ssh", "sudo" ou "acesso".

Para trocar um IP: altere no `.env` e rode `vagrant reload --provision`. O
`/etc/hosts` das VMs, o `extra_hosts` do compose e o `from=` do
`authorized_keys` da VM teste são gerados a partir dele.

## Acesso às VMs

- Para gerenciar: `vagrant ssh <vm>` e depois `sudo -i`.
- Console (com `VAGRANT_GUI=true`): usuário `suporte`, senha `VM_SUPORTE_PASS`.

SSH por senha está desligado em todas as VMs
(`/etc/ssh/sshd_config.d/00-lab-ssh.conf`). O arquivo começa com `00-` porque
o sshd fica com o primeiro valor que lê. A única exceção é o `suporte` na VM
teste. A VM teste recebe acesso ssh com senha somente a partir do JumpServer, por meio do asset `teste`.
De qualquer outra origem a senha não funciona.
No console a senha vale porque o login de console não passa pelo sshd.

## Autorização

Grupos no AD:

- `ssh-teste`: pode acessar a VM teste
- `sudo-teste`: tem sudo na VM teste

Usuários criados: `AD_SSH_USER` (ssh-teste) e `AD_SUDO_USER` (sudo-teste),
por padrão `usuario-ssh` e `usuario-sudo`, com a senha `AD_DEFAULT_PASS` e sem
expiração. Para adicionar alguém, edite a lista `ad_users` em `playbooks/ad-users.yml` e rode o
`provision-ad.sh` de novo.

O JumpServer importa os grupos como `AD ssh-teste` e `AD sudo-teste`, e a
mesma máquina aparece como dois assets:

| Asset | Conta | Autenticação | Grupo |
|---|---|---|---|
| teste | suporte | senha | AD ssh-teste |
| teste-sudo | suporte | chave ed25519 | AD sudo-teste |

São dois assets porque as regras do JumpServer escolhem a conta pelo
username, e com as duas contas `suporte` no mesmo asset não daria para
separar quem tem sudo.

O `jms-asset-integration.sh` gera o par de chaves. A privada vai só para o
cofre do JumpServer e a pública para `/vagrant/keys/sudo.pub`, que o
`provision-teste.sh` instala no `authorized_keys` do suporte com `from=`
limitando a origem. Esse arquivo e o `~/.ssh` pertencem ao root, assim o
usuário não consegue adicionar uma chave própria. Se a chave da conta ou a pública
sumirem, o script gera um par novo e atualiza a conta.

Assets, contas e regras ficam nos arrays `ASSETS`, `ACCOUNTS` e `PERMISSIONS`
no começo de `scripts/jms-asset-integration.sh`. O `provision-zero-trust.sh` lê
do `PERMISSIONS` quais grupos precisam existir antes de criar as regras.

A `manager` e a `zero-trust` não são assets de propósito: quem tivesse sessão
nelas teria acesso ao banco e ao cofre do JumpServer.

## Controle do sudo na VM teste

O `asset.yml` instala três scripts chamados pelo `pam_exec`:

1. `jms-auth-mark.sh`, na pilha auth do sshd logo depois do `common-auth`. Só
   roda em login por senha que deu certo, porque autenticação por chave não
   passa pela pilha auth. Soma 1 num contador por `usuario@origem` em
   `/run/jms-auth/conn`.
2. `jms-session-map.sh`, na pilha session do sshd. Consome o contador e grava
   as palavras `password` ou `publickey` em `/run/jms-auth/sess/<pid>`,
   onde o pid é o do `sshd [priv]` da conexão. O contador existe porque no
   OpenSSH 9.8+ auth e session rodam em processos diferentes.
3. `jms-sudo-gate.sh`, na pilha session do sudo como `required`. Sobe pelos
   processos pais (`/proc/<pid>/status`) até achar o `sshd [priv]` do suporte
   e lê o método gravado. Sem sshd na árvore, nega se o processo for do
   suporte e libera para os outros usuários.

Para o `suporte` fica assim:

| Origem | sudo |
|---|---|
| SSH por chave | liberado |
| SSH por senha | negado |
| console, cron, su, tmux/screen | negado |

Outros usuários, como o `vagrant`, não são afetados.

Detalhes:

- O Ubuntu 26.04 usa `sudo-rs`, que não roda a pilha session do PAM. O
  playbook troca para o sudo clássico com `update-alternatives`.
- O gate não usa `PAM_USER` porque no sudo ele é o usuário de destino (root).
- Os scripts usam caminhos absolutos porque o `pam_exec` pode rodar sem PATH.
- O gate roda com o uid de quem chamou o sudo, por isso `sess/` é legível
  (0755, arquivos 0644 do root). `conn/` é 0700 porque só o sshd usa.
- `/etc/tmpfiles.d/jms-auth.conf` recria os diretórios no boot.

Limitações:

- `su - suporte` a partir de uma sessão por chave de outro usuário herda o
  mapa dessa sessão.
- Se a conexão cair entre a autenticação e a abertura da sessão, sobra um
  contador e a próxima sessão do mesmo usuário e origem é tratada como senha.
  Contadores com mais de 5 minutos são apagados.
- O gate procura `sshd.*suporte.*[priv]` no cmdline do processo. Funciona no
  OpenSSH 7.2 e 9.8+, mas se esse nome mudar o sudo do suporte passa a ser
  negado sempre. Por isso o `provision-teste.sh` termina abrindo uma sessão por
  chave (com uma chave temporária aceita só de 127.0.0.1) e rodando
  `sudo -n true`.

## Notas de implementação

Vagrant

- A box é a `bento/ubuntu-26.04` porque a Canonical não publica mais boxes
  oficiais depois da 22.04. Ela já vem com Guest Additions, necessárias para
  o `/vagrant`.
- O plugin `vagrant-vbguest` 0.32 quebra no Ruby 3.3 e fica desligado.
- No `/etc/hosts` o FQDN vem antes do nome curto, porque o
  `hostname --fqdn` pega o primeiro nome da linha.
- Os redirecionamentos usam `host_ip: 127.0.0.1`, senão escutariam em todas as
  interfaces do host.
- A senha do `suporte` é aplicada com o `set -x` desligado para não aparecer
  no log.

Samba / AD

- O Samba roda direto na VM e não em container: no Swarm o
  `docker stack deploy` ignora `privileged` e `cap_add`.
- O IP do DC é descoberto resolvendo `ad.empresa.local`, e não `ad`, porque o
  nome curto também aponta para 127.0.1.1.
- `--host-ip` do `samba-tool domain provision` precisa ser IP. Sem ele o Samba
  pode registrar o IP da NAT (10.0.2.15).
- O realm do `krb5-config` é respondido via debconf antes do apt, senão a
  instalação fica esperando resposta.
- `smbd`, `nmbd` e `winbind` conflitam com o `samba-ad-dc` e ficam mascarados.
  O `smb.conf` padrão é apagado antes do provision, senão o `samba-tool` se
  recusa a rodar.
- O `systemd-resolved` ocupa a porta 53. O playbook desliga o stub listener e
  aponta o DNS para o próprio DC, só depois do Samba subir para a VM não
  ficar sem DNS no meio.
- O `ca.pem` só aparece alguns segundos depois do primeiro start do
  `samba-ad-dc`, por isso o `wait_for`.
- O Samba recusa bind simples sem TLS, então LAM e JumpServer usam
  `ldaps://ad.empresa.local:636`. Tem que ser o FQDN por causa do CN do
  certificado.
- Os hashes do LAM 9 têm o formato `{CRYPT-SHA512}<hash> <base64 do salt>` e
  são gerados com `openssl passwd -6` (o módulo `crypt` saiu do Python 3.13).
- O perfil do LAM é criado uma vez, mas a `ServerURL` é corrigida em toda
  execução.
- A senha dos usuários do AD só é trocada se o bind com ela falhar (o lockout
  do domínio está desligado). A não expiração é o bit `0x10000`
  (DONT_EXPIRE_PASSWD) do `userAccountControl`. Os usuários são criados com
  `--use-username-as-cn` para o DN ficar `CN=<login>,CN=Users,...`.

JumpServer

- A senha padrão `ChangeMe` do admin é recusada no login. Os scripts gravam
  um hash pbkdf2 direto na tabela `users_user`.
- A API é dada como pronta quando a sonda de login responde 400 ou 401. Ela
  só sobe depois das migrations.
- A configuração LDAP vai pela API
  (`PUT /api/v1/settings/setting/?category=ldap`), não por SQL, porque a senha
  de bind é cifrada com a `SECRET_KEY`.
- Depois de gravar a configuração é preciso reiniciar o core
  (`supervisorctl restart core`), senão os outros workers ficam com as opções
  TLS antigas e o login dá `certificate verify failed`.
- A CA configurada pela interface não é aplicada nessa imagem. O compose usa
  `LDAPTLS_CACERT` e monta a CA no container.
- O Samba devolve referrals e o python-ldap tenta segui-los sem timeout,
  travando o login. O `ldap.conf` montado em `/etc/ldap/ldap.conf` tem
  `REFERRALS off`.
- A busca de usuários usa `CN=Users,dc=empresa,dc=local`. Na raiz do domínio
  cada login leva uns 48 s.
- O atributo `memberOf` vira grupo `AD <CN>` no JumpServer. O sync roda a
  cada 5 minutos.
- `DOMAINS` tem que listar todos os endereços usados para abrir a interface,
  senão o JMS v4 bloqueia o login.
- `REDIS_PASSWORD` vazio não desliga a autenticação nessa imagem, então o
  Redis roda com senha.
- O container não enxerga o `/etc/hosts` da VM, por isso os nomes vão em
  `extra_hosts`. O SSH do JumpServer até a VM teste sai do container por NAT,
  então chega com o IP da zero-trust.
- Não existe endpoint REST para forçar o sync LDAP. O `provision-zero-trust.sh`
  chama a task do Celery direto:

  ```bash
  docker exec <container> sh -c "cd /opt/jumpserver/apps && \
    /opt/jumpserver/.venv/bin/python3 /opt/py3/bin/celery \
    -A ops call settings.tasks.ldap.import_ldap_user"
  ```

  Se não der, o script espera o crontab (até 10 min). `manage.py shell -c`
  não serve para isso porque o processo não termina.
- O filtro `?name=` da API é exato (`?name=teste` não retorna `teste-sudo`).
- O filtro `name=` do `docker ps` casa por substring e pode trazer mais de uma
  linha durante um restart, por isso o `head -1` em `jms_container`.

Docker / Swarm

- `docker swarm init --advertise-addr` não aceita hostname, então é usada a
  interface da rede interna (`eth1`; a `eth0` é a NAT do Vagrant).
- A imagem do JumpServer é baixada antes do worker entrar no Swarm. Antes
  disso o download competia com o tempo de espera da API.
- `/opt/zero-trust/jumpserver/db` é criado antes do join, porque o Postgres
  sobe assim que o nó entra no Swarm.
- Se a origem de um bind mount não existir, o Docker cria um diretório no
  lugar. Por isso o `ldap.conf` precisa existir antes do deploy.

## Problemas comuns

JumpServer não responde (`JumpServer nao respondeu em 20 min`):

```bash
docker ps | grep jumpserver                 # na zero-trust
docker service ps empresa_stack_jumpserver  # no manager; Preparing = baixando a imagem
docker logs $(docker ps -q -f name=empresa_stack_jumpserver | head -1) | tail -30
```

Grupos do AD não aparecem no JumpServer:

```bash
docker exec <container> tail -50 /opt/jumpserver/data/logs/celery_combine.log
vagrant ssh ad -c 'sudo samba-tool group list'
```

Login do usuário de teste falha no fim do `jms-ldap-integration.sh`: confira
se o `ad-users.yml` rodou (é ele que cria o `AD_SSH_USER`).

`provision-teste.sh` reclama que falta `/vagrant/keys/sudo.pub`: rode antes o
`provision-zero-trust.sh` na VM zero-trust.

`provision-teste.sh` falha em `sudo negado ao suporte na sessao por chave`: o gate
não achou o `sshd [priv]`. Veja o nome do processo com
`ps -eo pid,args | grep 'sshd.*suporte'`.

Ubuntu 16.04 como VM de serviço: o ansible do apt é velho demais. Use
`sudo ANSIBLE_VIA_PIP=1 ./scripts/provision-teste.sh`.

Se `/opt/zero-trust/jumpserver/db` já existir sem a base `jumpserver`, crie
com `createdb`.

Tempos aproximados de cada provisionamento com cache: ad ~95 s, manager ~145 s,
zero-trust ~6 min (quase tudo é o pull da imagem), teste ~135 s.

## Estrutura

```
Vagrantfile                      VMs, rede e provisionamento
docker-compose.zero-trust.yml    stack do JumpServer (Swarm)
.env.example                     modelo do .env
playbooks/
  ad.yml                         Samba AD DC e LAM
  ad-users.yml                   usuários e grupos do domínio
  manager.yml                    manager do Swarm e deploy da stack
  zero-trust.yml                 worker do Swarm
  asset.yml                      controle do sudo via PAM
scripts/
  provision-ad.sh                VM ad
  provision-manager.sh           VM manager
  provision-zero-trust.sh        VM zero-trust
  provision-teste.sh             VM teste
  jms-ldap-integration.sh        JumpServer <-> AD pela API
  jms-asset-integration.sh       assets, contas e regras pela API
  lib-jms.sh                     funções comuns (API, senha do admin, token)
```
