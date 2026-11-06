#!/bin/bash
# cria no JumpServer os assets, contas e regras de acesso
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
if [ ! -f "$REPO_DIR/.env" ]; then
    echo "ERRO: $REPO_DIR/.env nao encontrado. Rode: cp .env.example .env" >&2
    exit 1
fi
source "$REPO_DIR/.env"
source "$(dirname "$0")/lib-jms.sh"

if [ "$(id -u)" -ne 0 ]; then
    echo "ERRO: rode como root (sudo $0)" >&2
    exit 1
fi

TMPD=$(mktemp -d)
trap 'rm -rf "$TMPD"' EXIT

KEYS_DIR="/vagrant/keys"

# nome|endereco|comentario
ASSETS=(
  "teste|teste|VM teste - acesso padrao (senha)"
  "teste-sudo|teste|VM teste - acesso sudo (chave ssh)"
)

# asset|nome|username|tipo|privilegiada|chave
# tipo: password ou ssh_key;
# chave: nome do par em $KEYS_DIR
ACCOUNTS=(
  "teste|suporte|suporte|password|false|"
  "teste-sudo|suporte-sudo|suporte|ssh_key|true|sudo"
)

# nome|grupo|asset|conta|actions
PERMISSIONS=(
  "ssh-teste -> teste (senha)|AD ssh-teste|teste|suporte|connect"
  "sudo-teste -> teste-sudo (chave)|AD sudo-teste|teste-sudo|suporte|connect"
)

echo "aguardando a API do JumpServer"
jms_wait_api || fail "JumpServer nao respondeu em 20 a 40 min"
jms_set_admin_pass || fail "nao foi possivel gravar a senha do admin no banco"
TOKEN=$(jms_token) || fail "login do admin falhou"

api_get()  { curl -s --max-time 30 -H "Authorization: Bearer $TOKEN" "$API$1"; }
api_post() {
    curl -s --max-time 30 -X POST -H "Authorization: Bearer $TOKEN" \
    -H 'Content-Type: application/json' -d "$2" "$API$1";
}
api_patch(){
    curl -s --max-time 30 -X PATCH -H "Authorization: Bearer $TOKEN" \
    -H 'Content-Type: application/json' -d "$2" "$API$1";
}
first_id() {
    python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
    r = d if isinstance(d, list) else d.get("results", [])
    print(r[0]["id"] if r else "")
except Exception:
    print("")
';
}
url_encode() {
    python3 -c "
import urllib.parse, sys
print(urllib.parse.quote(sys.argv[1]))
" "$1";
}

PLATFORM_ID=$(api_get "/assets/platforms/?name=Linux" | first_id)
[ -n "$PLATFORM_ID" ] || fail "plataforma Linux nao encontrada"

declare -A ASSET_ID
for entry in "${ASSETS[@]}"; do
    IFS='|' read -r name address comment <<< "$entry"
    id=$(api_get "/assets/hosts/?name=$(url_encode "$name")" | first_id)
    if [ -z "$id" ]; then
        resp=$(api_post "/assets/hosts/" "{\"name\": \"$name\", \"address\": \"$address\", \"platform\": \"$PLATFORM_ID\", \"comment\": \"$comment\", \"protocols\": [{\"name\": \"ssh\", \"port\": 22}]}")
        id=$(echo "$resp" | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
    print(d.get("id", ""))
except Exception:
    print("")
        ')
        [ -n "$id" ] || fail "criando asset $name: $resp"
        echo "asset $name criado"
    fi
    ASSET_ID[$name]=$id
done

# gera um par novo se faltar a publica ou a conta
declare -A KEY_GEN
for entry in "${ACCOUNTS[@]}"; do
    IFS='|' read -r asset_name account_name username secret_type priv key_name <<< "$entry"
    [ "$secret_type" = "ssh_key" ] || continue
    pub="$KEYS_DIR/$key_name.pub"
    priv="$TMPD/jms-$key_name"
    asset_id=${ASSET_ID[$asset_name]}
    account_id=$(api_get "/accounts/accounts/?asset=$asset_id&name=$(url_encode "$account_name")" | first_id)
    if [ -n "$account_id" ] && [ -s "$pub" ]; then
        KEY_GEN[$key_name]=""
        continue
    fi
    rm -f "$priv" "$pub"
    ssh-keygen -q -t ed25519 -N "" -C "jms-$key_name" -f "$priv" || fail "gerando par de chaves $key_name"
    mkdir -p "$KEYS_DIR"
    cp "$priv.pub" "$pub"
    KEY_GEN[$key_name]=1
    echo "par de chaves $key_name gerado"
done

for entry in "${ACCOUNTS[@]}"; do
    IFS='|' read -r asset_name account_name username secret_type priv_flag key_name <<< "$entry"
    asset_id=${ASSET_ID[$asset_name]}
    account_id=$(api_get "/accounts/accounts/?asset=$asset_id&name=$(url_encode "$account_name")" | first_id)

    if [ -z "$account_id" ]; then
        if [ "$secret_type" = "ssh_key" ]; then
            secret=$(python3 -c "import sys; print(open(sys.argv[1]).read())" "$TMPD/jms-$key_name")
        else
            secret="$VM_SUPORTE_PASS"
        fi
        payload=$(SECRET="$secret" NAME="$account_name" USER="$username" ASSET="$asset_id" \
                  SECRET_TYPE="$secret_type" PRIV="$priv_flag" python3 - <<'PYEOF'
import json, os
print(json.dumps({
    "name": os.environ["NAME"],
    "username": os.environ["USER"],
    "asset": os.environ["ASSET"],
    "secret_type": os.environ["SECRET_TYPE"],
    "secret": os.environ["SECRET"],
    "privileged": os.environ["PRIV"] == "true",
}))
PYEOF
)
        resp=$(api_post "/accounts/accounts/" "$payload")
        id=$(echo "$resp" | python3 -c '
import sys,json
try:
    d = json.load(sys.stdin)
    print(d.get("id", ""))
except Exception:
    print("")
        ')
        [ -n "$id" ] || fail "criando conta $account_name no asset $asset_name: $resp"
        echo "conta $account_name criada no asset $asset_name"
        [ "$secret_type" = "ssh_key" ] && rm -f "$TMPD/jms-$key_name"
    # o teste do tipo vem antes porque key_name vazio como indice da erro
    elif [ "$secret_type" = "ssh_key" ] && [ "${KEY_GEN[$key_name]:-}" = "1" ]; then
        secret=$(python3 -c "import sys; print(open(sys.argv[1]).read())" "$TMPD/jms-$key_name")
        payload=$(SECRET="$secret" python3 -c 'import json,os
print(json.dumps({"secret": os.environ["SECRET"]}))')
        resp=$(api_patch "/accounts/accounts/$account_id/" "$payload")
        echo "$resp" | grep -q '"id"' || fail "atualizando a chave da conta $account_name: $resp"
        rm -f "$TMPD/jms-$key_name"
        echo "chave da conta $account_name atualizada"
    fi
done

for entry in "${PERMISSIONS[@]}"; do
    IFS='|' read -r name group asset account actions <<< "$entry"
    perm_id=$(api_get "/perms/asset-permissions/?name=$(url_encode "$name")" | first_id)
    [ -z "$perm_id" ] || continue
    group_id=$(api_get "/users/groups/?name=$(url_encode "$group")" | first_id)
    [ -n "$group_id" ] || fail "grupo $group nao encontrado no JumpServer"
    asset_id=${ASSET_ID[$asset]}
    payload=$(PERM_NAME="$name" GID="$group_id" AID="$asset_id" ACCOUNT="$account" ACT="$actions" python3 - <<'PYEOF'
import json, os
print(json.dumps({
    "name": os.environ["PERM_NAME"],
    "user_groups": [os.environ["GID"]],
    "assets": [os.environ["AID"]],
    "accounts": [os.environ["ACCOUNT"]],
    "actions": os.environ["ACT"].split(","),
    "is_active": True,
}))
PYEOF
)
    resp=$(api_post "/perms/asset-permissions/" "$payload")
    ok=$(echo "$resp" | python3 -c '
import sys,json
try:
    d = json.load(sys.stdin)
    print("1" if d.get("id") else "")
except Exception:
    print("")
    ')
    [ -n "$ok" ] || fail "criando regra $name: $resp"
    echo "regra $name criada"
done
