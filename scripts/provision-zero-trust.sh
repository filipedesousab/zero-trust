#!/bin/bash
set -e

if [ "$(id -u)" -ne 0 ]; then
    echo "ERRO: rode como root (sudo $0)" >&2
    exit 1
fi

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"

if [ ! -f "$REPO_DIR/.env" ]; then
    echo "ERRO: $REPO_DIR/.env nao encontrado. Rode: cp .env.example .env" >&2
    exit 1
fi
source "$REPO_DIR/.env"

SCRIPTS_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPTS_DIR/lib-jms.sh"
cd "$SCRIPTS_DIR/.."

if ! command -v ansible-playbook >/dev/null; then
    apt-get update -y
    apt-get install -y ansible git
fi
ansible-playbook -i "localhost," -c local playbooks/zero-trust.yml

"$SCRIPTS_DIR/jms-ldap-integration.sh"

jms_set_admin_pass || fail "nao foi possivel gravar a senha do admin no banco"
TOKEN=$(jms_token) || fail "login do admin falhou"
[ -n "$TOKEN" ] || fail "login do admin nao devolveu token"

# grupos usados no PERMISSIONS do jms-asset-integration.sh
AD_GROUPS=$(sed -n '/^PERMISSIONS=(/,/^)/p' "$SCRIPTS_DIR/jms-asset-integration.sh" \
            | sed -n 's/^[[:space:]]*"[^|]*|\([^|]*\)|.*/\1/p' | sort -u)
[ -n "$AD_GROUPS" ] || fail "nenhum grupo encontrado no PERMISSIONS de jms-asset-integration.sh"

# nao existe endpoint para forcar o sync LDAP, entao chama a task do celery
JSC=$(jms_container jumpserver)
CELERY_PY="/opt/jumpserver/.venv/bin/python3"
CELERY_BIN="/opt/py3/bin/celery"
TASK="settings.tasks.ldap.import_ldap_user"

if [ -n "$JSC" ] && docker exec "$JSC" sh -c \
        "cd /opt/jumpserver/apps && $CELERY_PY $CELERY_BIN -A ops call $TASK" \
        >/dev/null 2>&1; then
    echo "sync LDAP disparado"
    attempts=24; interval=5
else
    echo "nao deu para disparar o sync, esperando o crontab (ate 10 min)" >&2
    attempts=40; interval=15
fi

# retorna 0 se o grupo $1 existe no JumpServer
group_exists() {
    local encoded_name total
    encoded_name=$(python3 -c 'import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1]))' "$1")
    total=$(curl -s --max-time 15 -H "Authorization: Bearer $TOKEN" \
        "$API/users/groups/?name=$encoded_name" \
        | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
    r = d if isinstance(d, list) else d.get("results", [])
    print(len(r))
except Exception:
    print(0)')
    [ "$total" -ge 1 ] 2>/dev/null
}

# imprime, um por linha, os grupos de $AD_GROUPS que ainda nao existem
missing_groups() {
    local g
    while IFS= read -r g; do
        [ -n "$g" ] || continue
        group_exists "$g" || echo "$g"
    done <<< "$AD_GROUPS"
}

echo "aguardando os grupos do AD no JumpServer"
for i in $(seq 1 "$attempts"); do
    missing=$(missing_groups)
    [ -z "$missing" ] && break
    sleep "$interval"
done

[ -z "$missing" ] || fail "grupos nao encontrados no JumpServer: ${missing//$'\n'/, }"

"$SCRIPTS_DIR/jms-asset-integration.sh"
