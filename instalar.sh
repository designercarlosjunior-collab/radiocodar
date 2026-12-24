#!/bin/bash
# Radiocodar: um comando só, que descobre onde está rodando.
#   Cloud Shell da Oracle -> cria o servidor grátis e instala a rádio nele
#   Servidor Ubuntu       -> instala ou atualiza a rádio
#   Mac ou Linux de mesa  -> instala para rodar no próprio computador
# Opções (variáveis): RADIOCODAR_MODO=oracle|servidor|pc   RADIOCODAR_DOMINIO=radio.exemplo.com   RADIOCODAR_NOVA_SENHA=1   RADIOCODAR_MAQUINA=menor (Oracle: a máquina grátis menor)
set -euo pipefail
BASE="${RADIOCODAR_BASE:-https://raw.githubusercontent.com/designercarlosjunior-collab/radiocodar/main}"; PACOTE_SHA="3dc3f1a6b2e31c740906b53de6de750bf1fd3a21565aeb88a142cfdb673fdde5"
NODE_V=22.24.0; FF=https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1

diz() { printf '\n\033[1m%s\033[0m\n' "$*"; }
para() { printf '\n%s\n' "$*" >&2; exit 1; }
sha() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
baixa() { # endereço, destino, assinatura
  curl -fsSL --retry 5 --retry-delay 3 --connect-timeout 20 -o "$2" "$1" || para "Não consegui baixar $1. Confira a internet e rode de novo."
  [ "$(sha "$2")" = "$3" ] || { rm -f "$2"; para "O arquivo $1 veio diferente do esperado. Nada foi instalado; tente de novo."; }
}
sorteia() { (set +o pipefail; head -c 512 /dev/urandom | LC_ALL=C tr -dc 'A-HJ-NP-Za-km-z2-9' | cut -c1-14); }

# ---------- Cloud Shell da Oracle ----------
oracle() {
  command -v oci >/dev/null || para "Este modo roda no Cloud Shell, o terminal dentro do site da Oracle."
  local T="${OCI_TENANCY:-}" NOME=radiocodar FORMA=VM.Standard.A1.Flex CPUS=1 MEM=6 TAM ERRO; ERRO=$(mktemp)
  case "${RADIOCODAR_MAQUINA:-maior}" in maior) TAM=(--no-retry --shape-config "{\"ocpus\":$CPUS,\"memoryInGBs\":$MEM}");; menor) FORMA=VM.Standard.E2.1.Micro; TAM=(--no-retry);; *) para "RADIOCODAR_MAQUINA precisa ser maior ou menor.";; esac
  [ -n "$T" ] || para "Não achei a sua conta. Abra o Cloud Shell pelo site da Oracle e cole o comando lá."
  q() { local r; r=$(oci "$@" --raw-output 2>"$ERRO") || return 1; [ "$r" = null ] && r=""; printf '%s' "$r"; }
  falha() { echo; cat "$ERRO" >&2; para "A Oracle recusou esta etapa: $1. A mensagem dela está acima."; }
  cria() { local d="$1"; shift; q "$@" || falha "$d"; }

  diz "[1/4] Conferindo a conta"
  OCI_CLI_REGION=$(q iam region-subscription list --tenancy-id "$T" --query 'data[?"is-home-region"]|[0]."region-name"') || falha "ler a região da conta"
  export OCI_CLI_REGION; echo "Região: $OCI_CLI_REGION"
  local VIVAS="\"lifecycle-state\"!='TERMINATED' && \"lifecycle-state\"!='TERMINATING'" ID
  ID=$(q compute instance list -c "$T" --all --query "data[?\"display-name\"=='$NOME' && $VIVAS]|[0].id") || falha "listar os servidores"
  if [ -n "$ID" ]; then
    echo "Já existe um servidor chamado $NOME nesta conta, então não criei outro."
    mostra_ip "$T" "$ID"; echo "Endereço: https://${IP//./-}.sslip.io"
    echo "Para atualizar a rádio: ssh -i ~/.ssh/radiocodar ubuntu@$IP e cole o mesmo comando lá dentro."; return
  fi
  local USO
  if [ "$FORMA" = VM.Standard.E2.1.Micro ]; then
    USO=$(q compute instance list -c "$T" --all --query "length(data[?shape=='$FORMA' && $VIVAS])") || falha "conferir o uso grátis"
    [ "${USO:-0}" -lt 2 ] || para "Esta conta já tem as 2 máquinas menores do plano grátis, então parei aqui."
  else
    USO=$(q compute instance list -c "$T" --all --query "data[?shape=='$FORMA' && $VIVAS].\"shape-config\".ocpus") || falha "conferir o uso grátis"
    USO=$(printf '%s' "$USO" | python3 -c 'import sys,json;print(sum(x or 0 for x in json.loads(sys.stdin.read().strip() or "[]")))')
    if awk "BEGIN{exit !(${USO:-0}+$CPUS>2)}"; then para "Esta conta já usa ${USO} processadores A1. Criar mais um passaria do limite grátis da Oracle, então parei aqui."; fi
  fi

  # O disco grátis soma 200 GB na conta inteira
  local DISCO; DISCO=$( { q bv boot-volume list -c "$T" --all --query "data[?$VIVAS].\"size-in-gbs\"" && echo && q bv volume list -c "$T" --all --query "data[?$VIVAS].\"size-in-gbs\""; } ) || falha "conferir o disco grátis"
  DISCO=$(printf '%s' "$DISCO" | python3 -c 'import sys,re;print(sum(int(x) for x in re.findall(r"\d+",sys.stdin.read())))')
  [ $((DISCO+50)) -le 200 ] || para "Esta conta já usa $DISCO GB de disco. Mais 50 GB passariam dos 200 GB grátis da Oracle, então parei aqui."

  diz "[2/4] Preparando a rede"
  # Tudo aqui é próprio da rádio (sub-rede, rota e portas): redes que já existem na conta não são alteradas
  local VCN IGW RT SL NET="" FAIXA P R="" LISTA
  VCN=$(q network vcn list -c "$T" --display-name "$NOME" --lifecycle-state AVAILABLE --query 'data[0].id') || falha "ler as redes"
  if [ -z "$VCN" ] && ! VCN=$(q network vcn create -c "$T" --display-name "$NOME" --cidr-block 10.0.0.0/16 --wait-for-state AVAILABLE --query data.id); then
    grep -q LimitExceeded "$ERRO" || falha "criar a rede"
    LISTA=$(q network vcn list -c "$T" --all --lifecycle-state AVAILABLE --query 'data[].id') || falha "ler as redes"
    LISTA=$(printf '%s\n' "$LISTA" | tr ',' '\n' | tr -d '[]" ' | sed '/^$/d')
    [ -n "$LISTA" ] || para "Sua conta chegou ao limite de redes, mas não achei nenhuma que eu possa usar. Veja em Networking, Virtual cloud networks."
    for VCN in $LISTA; do NET=$(q network subnet list -c "$T" --vcn-id "$VCN" --display-name "$NOME" --lifecycle-state AVAILABLE --query 'data[0].id') || NET=""; [ -z "$NET" ] || break; done
    [ -n "$NET" ] || VCN=$(printf '%s\n' "$LISTA" | head -n 1)
    echo "Sua conta já está no limite de redes. Vou usar uma que já existe, num espaço só da rádio."
  fi
  [ -n "$NET" ] || NET=$(q network subnet list -c "$T" --vcn-id "$VCN" --display-name "$NOME" --lifecycle-state AVAILABLE --query 'data[0].id') || falha "ler a sub-rede"
  if [ -z "$NET" ]; then
    FAIXA=$( { cria "ler a rede" network vcn get --vcn-id "$VCN" --query 'data."cidr-blocks"'; echo "|"; cria "ler as sub-redes" network subnet list -c "$T" --vcn-id "$VCN" --all --query 'data[]."cidr-block"'; } | python3 -c '
import sys,json,ipaddress as i
a,b=[json.loads(x.strip() or "[]") or [] for x in sys.stdin.read().split("|")]
u=[i.ip_network(x) for x in b]
print(next((str(s) for t in (24,26,28) for c in map(i.ip_network,a) if c.prefixlen<=t for s in c.subnets(new_prefix=t) if not any(s.overlaps(x) for x in u)),""))') || para "Não consegui ler os espaços da rede."
    [ -n "$FAIXA" ] || para "A rede que já existe na conta está cheia. Apague uma rede sem uso em Networking, Virtual cloud networks, e rode de novo."
    IGW=$(q network internet-gateway list -c "$T" --vcn-id "$VCN" --query 'data[?"is-enabled"]|[0].id') || falha "ler a saída para a internet"
    [ -n "$IGW" ] || IGW=$(cria "criar a saída para a internet" network internet-gateway create -c "$T" --vcn-id "$VCN" --is-enabled true --display-name "$NOME" --wait-for-state AVAILABLE --query data.id)
    RT=$(q network route-table list -c "$T" --vcn-id "$VCN" --display-name "$NOME" --lifecycle-state AVAILABLE --query 'data[0].id') || falha "ler a rota"
    [ -n "$RT" ] || RT=$(cria "criar a rota" network route-table create -c "$T" --vcn-id "$VCN" --display-name "$NOME" --route-rules "[{\"destination\":\"0.0.0.0/0\",\"destinationType\":\"CIDR_BLOCK\",\"networkEntityId\":\"$IGW\"}]" --wait-for-state AVAILABLE --query data.id)
    SL=$(q network security-list list -c "$T" --vcn-id "$VCN" --display-name "$NOME" --lifecycle-state AVAILABLE --query 'data[0].id') || falha "ler as portas"
    if [ -z "$SL" ]; then
      for P in 22 80 443 8000; do R="$R${R:+,}{\"protocol\":\"6\",\"source\":\"0.0.0.0/0\",\"isStateless\":false,\"tcpOptions\":{\"destinationPortRange\":{\"min\":$P,\"max\":$P}}}"; done
      SL=$(cria "abrir as portas" network security-list create -c "$T" --vcn-id "$VCN" --display-name "$NOME" --ingress-security-rules "[$R]" --egress-security-rules '[{"protocol":"all","destination":"0.0.0.0/0","isStateless":false}]' --wait-for-state AVAILABLE --query data.id)
    fi
    NET=$(cria "criar a sub-rede" network subnet create -c "$T" --vcn-id "$VCN" --display-name "$NOME" --cidr-block "$FAIXA" --route-table-id "$RT" --security-list-ids "[\"$SL\"]" --wait-for-state AVAILABLE --query data.id)
  fi

  diz "[3/4] Criando o servidor grátis"
  local IMG ADS AD SENHA HASH UD CH="$HOME/.ssh/radiocodar" N=0
  IMG=$(cria "achar o Ubuntu" compute image list -c "$T" --operating-system "Canonical Ubuntu" --operating-system-version 24.04 --shape "$FORMA" --sort-by TIMECREATED --sort-order DESC --query 'data[0].id')
  [ -n "$IMG" ] || para "A Oracle não ofereceu o Ubuntu 24.04 nesta região."
  ADS=$(cria "ler os datacenters" iam availability-domain list -c "$T" --query "join(' ',data[].name)")
  # Nem todo datacenter oferece a máquina menor
  if [ "$FORMA" = VM.Standard.E2.1.Micro ]; then
    local COM=""; for AD in $ADS; do [ -z "$(cria "ver as máquinas do datacenter" compute shape list -c "$T" --availability-domain "$AD" --all --query "data[?shape=='$FORMA'].shape|[0]")" ] || COM="$COM $AD"; done
    ADS="$COM"; [ -n "$ADS" ] || para "A Oracle não oferece a máquina menor nesta região."
  fi
  mkdir -p "$HOME/.ssh"; chmod 700 "$HOME/.ssh"; [ -f "$CH" ] || ssh-keygen -q -t rsa -b 3072 -N "" -C radiocodar -f "$CH" || para "Não consegui criar a chave de acesso do servidor."
  # O servidor recebe só a senha embaralhada; a senha em si aparece apenas nesta tela
  SENHA=$(sorteia)
  HASH=$(printf '%s' "$SENHA" | python3 -c 'import sys,os,hashlib;s=os.urandom(16).hex();print("scrypt:"+s+":"+hashlib.scrypt(sys.stdin.buffer.read(),salt=s.encode(),n=16384,r=8,p=1,dklen=64).hex())' 2>/dev/null) || para "Não consegui preparar a senha neste terminal."
  UD=$(mktemp)
  cat > "$UD" <<U
#!/bin/bash
exec >>/var/log/radiocodar-instalacao.log 2>&1
export HOME=/root RADIOCODAR_MODO=servidor RADIOCODAR_BASE='$BASE' RADIOCODAR_DOMINIO='${RADIOCODAR_DOMINIO:-}' RADIOCODAR_HASH='$HASH'
for i in \$(seq 20); do curl -fsSL "\$RADIOCODAR_BASE/instalar.sh" -o /root/instalar.sh && bash /root/instalar.sh && break; sleep 20; done
U
  echo "Pedindo a máquina à Oracle…"
  while :; do
    for AD in $ADS; do
      if ID=$(q compute instance launch -c "$T" --availability-domain "$AD" --display-name "$NOME" --shape "$FORMA" "${TAM[@]}" --image-id "$IMG" --subnet-id "$NET" --assign-public-ip true --boot-volume-size-in-gbs 50 --ssh-authorized-keys-file "$CH.pub" --user-data-file "$UD" --query data.id) && [ -n "$ID" ]; then break 2; fi
      grep -qiE 'out of (host )?capacity|TooManyRequests|"status": 429' "$ERRO" || { rm -f "$UD"; falha "criar o servidor"; }
    done
    N=$((N+1)); [ $N -eq 1 ] && echo "A Oracle está sem máquina grátis livre agora. Isso é comum: vou tentar de novo a cada 2 minutos. Deixe esta aba aberta."
    printf '\r%s  tentativa %s ' "$(date +%H:%M)" "$N"; sleep "${RADIOCODAR_ESPERA:-120}"
  done
  rm -f "$UD"; echo "Servidor criado. Anote a senha do painel: $SENHA"
  for N in $(seq 60); do [ "$(q compute instance get --instance-id "$ID" --query 'data."lifecycle-state"' || true)" = RUNNING ] && break; sleep "${RADIOCODAR_PAUSA:-5}"; done
  mostra_ip "$T" "$ID"
  local DOM="${RADIOCODAR_DOMINIO:-${IP//./-}.sslip.io}" WEB=""
  diz "[4/4] O servidor está instalando a rádio sozinho (de 5 a 10 minutos)"
  for N in $(seq 80); do curl -fsS -m 5 "https://$DOM/api/publico" >/dev/null 2>&1 && WEB=1 && break; printf .; sleep "${RADIOCODAR_PAUSA:-10}"; done
  final "https://$DOM" "$SENHA" "http://$IP:8000/stream" "$([ -n "$WEB" ] || echo "Servidor criado, instalação em andamento")"
  [ -n "$WEB" ] || echo "Ainda não consegui abrir o endereço por aqui. Espere alguns minutos e abra no navegador. Se não abrir, veja o que aconteceu com:
  ssh -i ~/.ssh/radiocodar ubuntu@$IP sudo tail -n 40 /var/log/radiocodar-instalacao.log"
}
mostra_ip() {
  IP=""; local n; for n in $(seq 24); do
    IP=$(q compute instance list-vnics --instance-id "$2" --query 'data[0]."public-ip"' || true); [ -n "$IP" ] && return; sleep "${RADIOCODAR_PAUSA:-5}"; done
  para "O servidor existe, mas a Oracle ainda não informou o endereço dele. Rode o comando de novo em alguns minutos."
}
final() {
  diz "${4:-Radiocodar pronto}"
  echo "Player do ouvinte:  $1"; echo "Transmissão:        $1/stream"; [ -z "${3:-}" ] || echo "Padrão antigo:      $3"
  echo "Painel:             $1/painel"; [ -z "$2" ] || echo "Senha do painel:    $2   (anote agora e troque em Ajustes)"
}

# ---------- Servidor Ubuntu ----------
servidor() {
  if [ "$(id -u)" != 0 ]; then
    sudo -n true 2>/dev/null || para "Preciso de um usuário com permissão de administrador (sudo)."
    local eu; eu=$(mktemp); curl -fsSL "$BASE/instalar.sh" -o "$eu" || para "Não consegui baixar o instalador."
    exec sudo RADIOCODAR_MODO=servidor RADIOCODAR_BASE="$BASE" RADIOCODAR_DOMINIO="${RADIOCODAR_DOMINIO:-}" RADIOCODAR_NOVA_SENHA="${RADIOCODAR_NOVA_SENHA:-}" bash "$eu"
  fi
  command -v apt-get >/dev/null || para "O modo servidor funciona em Ubuntu ou Debian."
  local APP=/opt/radiocodar DADOS=/var/lib/radiocodar IP DOMINIO SENHA="" TMP P OK="" WEB=""; TMP=$(mktemp -d)
  export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
  local APT=(apt-get -o DPkg::Lock::Timeout=600 -yq)
  IP=$(curl -4fsS -m 15 https://api.ipify.org || curl -4fsS -m 15 https://checkip.amazonaws.com) || para "O servidor está sem internet."
  DOMINIO="${RADIOCODAR_DOMINIO:-}"
  [ -n "$DOMINIO" ] || { [ -f "$DADOS/dominio" ] && DOMINIO=$(cat "$DADOS/dominio"); } || true
  DOMINIO="${DOMINIO:-${IP//./-}.sslip.io}"; [[ "$DOMINIO" =~ ^[A-Za-z0-9.-]+$ ]] || para "Domínio inválido: $DOMINIO"

  diz "[1/5] Programas do servidor"
  # Máquinas com pouca memória ganham 2 GB de folga no disco
  if [ "$(awk '/^MemTotal/{print $2}' /proc/meminfo)" -lt 1800000 ] && [ -z "$(swapon --show --noheadings)" ] && [ ! -e /swap-radiocodar ]; then
    fallocate -l 2G /swap-radiocodar && chmod 600 /swap-radiocodar && mkswap /swap-radiocodar >/dev/null && swapon /swap-radiocodar && echo '/swap-radiocodar none swap sw 0 0' >> /etc/fstab || echo "Não consegui criar a folga de memória; sigo sem ela."
  fi
  "${APT[@]}" update >/dev/null; "${APT[@]}" install ffmpeg curl gpg ca-certificates iptables >/dev/null
  if ! command -v node >/dev/null || [ "$(node -p 'process.versions.node.split(".")[0]')" -lt 22 ]; then
    curl -fsSL https://deb.nodesource.com/gpgkey/nodesource.gpg.key | gpg --dearmor --yes -o /usr/share/keyrings/nodesource.gpg
    echo "deb [signed-by=/usr/share/keyrings/nodesource.gpg] https://deb.nodesource.com/node_22.x nodistro main" > /etc/apt/sources.list.d/nodesource.list
    "${APT[@]}" update >/dev/null; "${APT[@]}" install nodejs >/dev/null
  fi
  if ! command -v caddy >/dev/null; then
    curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/gpg.key | gpg --dearmor --yes -o /usr/share/keyrings/caddy.gpg
    echo "deb [signed-by=/usr/share/keyrings/caddy.gpg] https://dl.cloudsmith.io/public/caddy/stable/deb/debian any-version main" > /etc/apt/sources.list.d/caddy.list
    "${APT[@]}" update >/dev/null; "${APT[@]}" install caddy >/dev/null
  fi

  diz "[2/5] Arquivos da rádio"
  baixa "$BASE/radiocodar.tar.gz" "$TMP/r.tgz" "$PACOTE_SHA"
  id radiocodar >/dev/null 2>&1 || useradd --system --home "$DADOS" --shell /usr/sbin/nologin radiocodar
  install -d -o radiocodar -g radiocodar -m 750 "$DADOS"
  rm -rf "$APP.novo"; mkdir -p "$APP.novo"; tar -xzf "$TMP/r.tgz" -C "$APP.novo" --no-same-owner; chmod -R a+rX "$APP.novo"; rm -rf "$TMP"
  systemctl stop radiocodar 2>/dev/null || true
  rm -rf "$APP"; mv "$APP.novo" "$APP"
  if [ ! -f "$DADOS/radio.json" ] || [ -n "${RADIOCODAR_NOVA_SENHA:-}" ]; then
    local ENTRADA="${RADIOCODAR_HASH:-}"; [ -n "$ENTRADA" ] || { SENHA=$(sorteia); ENTRADA="$SENHA"; }
    printf '%s' "$ENTRADA" | runuser -u radiocodar -- env RADIO_DATA="$DADOS" "$(command -v node)" "$APP/server.js" definir-senha >/dev/null
  fi
  echo "$DOMINIO" > "$DADOS/dominio"

  diz "[3/5] Funcionamento 24 horas"
  cat > /etc/systemd/system/radiocodar.service <<U
[Unit]
Description=Radiocodar
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0
[Service]
User=radiocodar
WorkingDirectory=$APP
Environment=TZ=America/Sao_Paulo RADIO_DATA=$DADOS HOST=127.0.0.1 PORT=4800 RADIO_PORTA_ICECAST=8000
ExecStart=$(command -v node) $APP/server.js
Restart=always
RestartSec=3
LimitNOFILE=65536
Nice=-5
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ReadWritePaths=$DADOS
[Install]
WantedBy=multi-user.target
U
  # As portas são liberadas a cada partida, sem mexer nas outras regras do servidor
  cat > /etc/systemd/system/radiocodar-portas.service <<'U'
[Unit]
Description=Portas do Radiocodar
After=network-pre.target netfilter-persistent.service
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'for P in 80 443 8000; do iptables -C INPUT -p tcp --dport $$P -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -p tcp --dport $$P -j ACCEPT; done'
[Install]
WantedBy=multi-user.target
U
  systemctl daemon-reload; systemctl enable radiocodar radiocodar-portas >/dev/null 2>&1; systemctl restart radiocodar-portas radiocodar

  diz "[4/5] Endereço seguro"
  [ ! -f /etc/caddy/Caddyfile ] || grep -q Radiocodar /etc/caddy/Caddyfile || cp /etc/caddy/Caddyfile /etc/caddy/Caddyfile.antes-do-radiocodar
  cat > /etc/caddy/Caddyfile <<C
# Radiocodar
$DOMINIO {
	@texto not path /stream /stream.mp3 /ao-vivo /ao-vivo.mp3
	encode @texto gzip
	reverse_proxy 127.0.0.1:4800 {
		flush_interval -1
	}
}
# Endereço no padrão antigo dos servidores de rádio: só o áudio, nunca o painel
http://:8000 {
	@audio path /stream /stream.mp3 /; /stream.m3u /listen.m3u /stream.pls /listen.pls /status-json.xsl
	handle @audio {
		reverse_proxy 127.0.0.1:4800 {
			flush_interval -1
		}
	}
	handle {
		redir https://$DOMINIO
	}
}
C
  caddy validate --config /etc/caddy/Caddyfile >/dev/null 2>&1 || para "A configuração do endereço seguro não foi aceita pelo Caddy."
  systemctl enable caddy >/dev/null 2>&1; systemctl restart caddy

  diz "[5/5] Conferindo"
  for _ in $(seq 20); do curl -fsS -m 3 http://127.0.0.1:4800/api/publico >/dev/null 2>&1 && OK=1 && break; sleep 1; done
  [ -n "$OK" ] || { journalctl -u radiocodar -n 30 --no-pager; para "A rádio não iniciou. Os detalhes estão acima."; }
  for _ in $(seq 25); do curl -fsS -m 5 "https://$DOMINIO/api/publico" >/dev/null 2>&1 && WEB=1 && break; sleep 2; done
  final "https://$DOMINIO" "$SENHA" "http://$IP:8000/stream" "$([ -n "$WEB" ] || echo "Rádio instalada, falta abrir o endereço")"
  [ -n "$WEB" ] || echo "ATENÇÃO: a rádio está ligada, mas o endereço ainda não abre. Confira se as portas 80 e 443 estão liberadas na Oracle."
}

# ---------- Computador próprio (Mac ou Linux) ----------
pc() {
  local CASA="${RADIOCODAR_PASTA:-$HOME/Radiocodar}" S A TMP NS MS PS b SENHA="" L; TMP=$(mktemp -d)
  case "$(uname -s)" in Darwin) S=darwin;; Linux) S=linux;; *) para "No Windows, use o comando do PowerShell que está no guia.";; esac
  case "$(uname -m)" in arm64|aarch64) A=arm64;; x86_64) A=x64;; *) para "Este processador não é aceito.";; esac
  case "$S-$A" in
    darwin-arm64) NS=3c50870c74752340f1413be9b5005f1b1d71dbbe8e1a890a9425568614a75b5b; MS=8923876afa8db5585022d7860ec7e589af192f441c56793971276d450ed3bbfa; PS=d986a8ec7b030899fe66a8a288ed809a3543338705a3ce178cfb85869c5d80be;;
    darwin-x64) NS=c31d8e8e0312aa534472f9bbc08745cc00df11ec32038a29a52c34a486478741; MS=929b375c1182d956c51f7ac25e0b2b0411fb01f6f407aa15c9758efeb4242106; PS=d4da574d6e2e197bd259b47d69cf262df9e312af24ad960444f6d806d3d4c186;;
    linux-arm64) NS=c43161714546e5d65752727747aa2cec49248b03429bc26d406a8c1b097cee85; MS=754a678672298bc68156adff58aa7385a592c2b30b1d0ae8750c45c915c4bac0; PS=2ab6aba60ee84412dff9188720703376cb4e7aaf7e0b5e43aa8249f2acae5bf8;;
    linux-x64) NS=041b90ba23e6cdf953295aa9eb437e4eba1e161eb492d52b63c1860ae428a463; MS=bfe8a8fc511530457b528c48d77b5737527b504a3797a9bc4866aeca69c2dffa; PS=25d9b6ccb05e3d9de9e04e31e2506d8dd7f9f0418981965ac6df12e8d3afd067;;
  esac
  if curl -fsS -m 2 http://127.0.0.1:4800/api/publico >/dev/null 2>&1; then para "A rádio já está ligada neste computador. Feche a janela dela e rode o comando de novo para atualizar."; fi
  mkdir -p "$CASA/programas" "$CASA/dados"; chmod 700 "$CASA/dados"
  diz "[1/3] Programas (uns 100 MB, tudo dentro de $CASA)"
  if [ "$("$CASA/programas/node" --version 2>/dev/null || true)" != "v$NODE_V" ]; then
    baixa "https://nodejs.org/dist/v$NODE_V/node-v$NODE_V-$S-$A.tar.gz" "$TMP/node.tgz" "$NS"
    tar -xzf "$TMP/node.tgz" -C "$TMP"; cp "$TMP/node-v$NODE_V-$S-$A/bin/node" "$CASA/programas/node"
  fi
  for b in ffmpeg ffprobe; do
    "$CASA/programas/$b" -version >/dev/null 2>&1 && continue
    baixa "$FF/$b-$S-$A.gz" "$TMP/$b.gz" "$([ $b = ffmpeg ] && echo $MS || echo $PS)"
    gunzip -c "$TMP/$b.gz" > "$CASA/programas/$b"; chmod +x "$CASA/programas/$b"
  done
  diz "[2/3] Arquivos da rádio"
  baixa "$BASE/radiocodar.tar.gz" "$TMP/r.tgz" "$PACOTE_SHA"
  rm -rf "$CASA/app.novo"; mkdir "$CASA/app.novo"; tar -xzf "$TMP/r.tgz" -C "$CASA/app.novo"; rm -rf "$CASA/app"; mv "$CASA/app.novo" "$CASA/app"; rm -rf "$TMP"
  if [ ! -f "$CASA/dados/radio.json" ] || [ -n "${RADIOCODAR_NOVA_SENHA:-}" ]; then SENHA=$(sorteia); printf '%s' "$SENHA" | RADIO_DATA="$CASA/dados" "$CASA/programas/node" "$CASA/app/server.js" definir-senha >/dev/null; fi
  diz "[3/3] Botão de ligar"
  L="$CASA/Ligar Radiocodar.$([ $S = darwin ] && echo command || echo sh)"
  cat > "$L" <<'U'
#!/bin/bash
# Liga a rádio neste computador. Fechar esta janela desliga a rádio.
cd "$(dirname "$(readlink "$0" || echo "$0")")" || exit 1; export PATH="$PWD/programas:$PATH" RADIO_DATA="$PWD/dados" HOST=0.0.0.0 PORT=4800
abre() { for _ in 1 2 3 4 5 6 7 8 9 10; do sleep 1; curl -fsS -m 2 http://localhost:4800/api/publico >/dev/null 2>&1 && break; done; if command -v open >/dev/null; then open http://localhost:4800/painel/; else xdg-open http://localhost:4800/painel/ >/dev/null 2>&1; fi; }
IP=$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || hostname -I 2>/dev/null | cut -d' ' -f1)
echo "Painel:              http://localhost:4800/painel"
[ -z "$IP" ] || echo "Ouvir na mesma rede: http://$IP:4800   (transmissão: http://$IP:4800/stream)"
echo "Deixe esta janela aberta. Fechar desliga a rádio."; echo
[ -n "$RADIOCODAR_SEM_NAVEGADOR" ] || abre &
if command -v caffeinate >/dev/null; then exec caffeinate -i node app/server.js; else exec node app/server.js; fi
U
  chmod +x "$L"
  if [ -d "$HOME/Desktop" ] && [ -z "${RADIOCODAR_PASTA:-}" ]; then ln -sf "$L" "$HOME/Desktop/$(basename "$L")"; fi
  final "http://localhost:4800" "$SENHA"
  echo; echo "Para ligar: abra “$(basename "$L")”, na Mesa ou na pasta $CASA."
}

principal() {
  local M="${RADIOCODAR_MODO:-}"
  if [ -z "$M" ]; then
    if [ -n "${OCI_TENANCY:-}" ] && command -v oci >/dev/null; then M=oracle
    elif [ "$(uname -s)" = Darwin ] || [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then M=pc
    else M=servidor; fi
  fi
  case "$M" in oracle|servidor|pc) "$M" </dev/null;; *) para "RADIOCODAR_MODO precisa ser oracle, servidor ou pc.";; esac
}
principal
