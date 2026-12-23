#!/bin/bash
# Radiocodar: apaga redes vazias da conta Oracle (Cloud Shell). Pergunta antes de cada uma e nunca toca em rede com algo ligado.
set -uo pipefail
principal() {
  command -v oci >/dev/null && [ -n "${OCI_TENANCY:-}" ] || { echo "Rode este comando no Cloud Shell, dentro do site da Oracle."; exit 1; }
  local T="$OCI_TENANCY" ERRO TELA="${RADIOCODAR_TELA:-/dev/tty}" C V N S USO R X D ACHEI=0; ERRO=$(mktemp)
  exec 3<"$TELA" || { echo "Não consegui ler o teclado."; exit 1; }
  # lista: uma linha por item; devolve erro se a Oracle recusar a consulta
  lista() { local r; r=$(oci "$@" --all 2>"$ERRO") || return 1; printf '%s\n' "$r" | tr ',' '\n' | tr -d '[]" ' | sed '/^$/d;/^null$/d'; }
  recusou() { echo "  A Oracle recusou: $1. Parei nesta rede."; grep -E '"(code|message)"' "$ERRO" | cut -c1-300; }
  local REG; REG=$(oci iam region-subscription list --tenancy-id "$T" --query 'data[?"is-home-region"]|[0]."region-name"' --raw-output 2>"$ERRO") || { cat "$ERRO"; exit 1; }
  export OCI_CLI_REGION="$REG"; echo "Procurando redes em $REG…"
  local CS; CS=$(lista iam compartment list -c "$T" --compartment-id-in-subtree true --lifecycle-state ACTIVE --query 'data[].id') || { cat "$ERRO"; exit 1; }
  for C in "$T" $CS; do
    local VS; VS=$(lista network vcn list -c "$C" --lifecycle-state AVAILABLE --query 'data[].id') || { recusou "listar redes"; continue; }
    for V in $VS; do
      ACHEI=$((ACHEI+1)); N=$(oci network vcn get --vcn-id "$V" --query 'data."display-name"' --raw-output 2>"$ERRO") || { recusou "ler a rede"; continue; }
      echo; echo "Rede: $N"
      local SUBS; SUBS=$(lista network subnet list -c "$C" --vcn-id "$V" --query 'data[].id') || { recusou "ler as sub-redes"; continue; }
      USO=0
      for S in $SUBS; do R=$(lista network private-ip list --subnet-id "$S" --query 'data[].id') || { USO=-1; break; }; [ -z "$R" ] || USO=$((USO+$(printf '%s\n' "$R" | wc -l))); done
      if [ "$USO" = -1 ]; then recusou "conferir se está vazia"; continue; fi
      if [ "$USO" -gt 0 ]; then echo "  EM USO: $USO endereço(s) ligado(s), de servidor ou outro serviço. Não vou apagar."; continue; fi
      printf '  Vazia. Apagar esta rede? Não tem volta. [s/N] '; R=""; read -r R <&3 || true; [ "$TELA" = /dev/tty ] || echo "$R"
      case "$R" in s|S|sim|Sim|SIM) ;; *) echo "  Mantida."; continue;; esac
      apaga "$C" "$V" && echo "  Rede $N apagada."
    done
  done
  [ $ACHEI -gt 0 ] || echo "Nenhuma rede encontrada."
  echo; echo "Fim. Agora cole de novo o comando de instalação da rádio."
}
# As sub-redes vão primeiro: se alguma ainda tiver uso, a Oracle recusa e o resto fica como está
apaga() {
  local C="$1" V="$2" X L DR DS DD TIPO OPC
  L=$(lista network subnet list -c "$C" --vcn-id "$V" --query 'data[].id') || { recusou "ler as sub-redes"; return 1; }
  for X in $L; do oci network subnet delete --subnet-id "$X" --force --wait-for-state TERMINATED >/dev/null 2>"$ERRO" || { recusou "apagar uma sub-rede"; return 1; }; done
  DR=$(oci network vcn get --vcn-id "$V" --query 'data."default-route-table-id"' --raw-output 2>"$ERRO") && DS=$(oci network vcn get --vcn-id "$V" --query 'data."default-security-list-id"' --raw-output 2>"$ERRO") && DD=$(oci network vcn get --vcn-id "$V" --query 'data."default-dhcp-options-id"' --raw-output 2>"$ERRO") || { recusou "ler a rede"; return 1; }
  L=$(lista network route-table list -c "$C" --vcn-id "$V" --query 'data[].id') || { recusou "ler as rotas"; return 1; }
  for X in $L; do oci network route-table update --rt-id "$X" --route-rules '[]' --force >/dev/null 2>"$ERRO" || { recusou "limpar uma rota"; return 1; }; done
  for TIPO in "route-table:rt-id" "security-list:security-list-id" "nsg:nsg-id" "internet-gateway:ig-id" "nat-gateway:nat-gateway-id" "service-gateway:service-gateway-id" "local-peering-gateway:local-peering-gateway-id" "dhcp-options:dhcp-id"; do
    OPC="${TIPO#*:}"; TIPO="${TIPO%%:*}"
    L=$(lista network "$TIPO" list -c "$C" --vcn-id "$V" --query 'data[].id') || { recusou "ler $TIPO"; return 1; }
    for X in $L; do case "$X" in "$DR"|"$DS"|"$DD") continue;; esac
      oci network "$TIPO" delete "--$OPC" "$X" --force --wait-for-state TERMINATED >/dev/null 2>"$ERRO" || { recusou "apagar $TIPO"; return 1; }; done
  done
  oci network vcn delete --vcn-id "$V" --force --wait-for-state TERMINATED >/dev/null 2>"$ERRO" || { recusou "apagar a rede"; return 1; }
}
principal
