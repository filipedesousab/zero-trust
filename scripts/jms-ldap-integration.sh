#!/bin/bash
# configura o LDAP do JumpServer apontando para o AD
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

AD_LDAP="ldaps://$AD_HOST:636"
AD_FILTER="(sAMAccountName=%(user)s)"

echo "aguardando a API do JumpServer"
jms_wait_api || fail "JumpServer nao respondeu em 20 min"

jms_set_admin_pass || fail "nao foi possivel gravar a senha do admin no banco"
TOKEN=$(jms_token) || fail "login do admin falhou"

CACERT=$(cat /vagrant/keys/ca.pem 2>/dev/null || true)
[ -n "$CACERT" ] || fail "/vagrant/keys/ca.pem nao encontrado, rode o provision-ad.sh antes"
[ -s /vagrant/ldap.conf ] || fail "/vagrant/ldap.conf nao encontrado, rode o provision-ad.sh antes"

echo "gravando a configuracao LDAP"
CACERT="$CACERT" AD_LDAP="$AD_LDAP" AD_BIND_DN="$AD_BIND_DN" AD_BIND_PASS="$AD_DEFAULT_PASS" \
AD_BASE="$AD_SEARCH_OU" AD_FILTER="$AD_FILTER" python3 - <<'PYEOF' > "$TMPD/ldap.json"
import json, os
cfg = {
    "AUTH_LDAP": True,
    "AUTH_LDAP_SERVER_URI": os.environ["AD_LDAP"],
    "AUTH_LDAP_BIND_DN": os.environ["AD_BIND_DN"],
    "AUTH_LDAP_BIND_PASSWORD": os.environ["AD_BIND_PASS"],
    "AUTH_LDAP_SEARCH_OU": os.environ["AD_BASE"],
    "AUTH_LDAP_SEARCH_FILTER": os.environ["AD_FILTER"],
    "AUTH_LDAP_USER_ATTR_MAP": {
        "username": "sAMAccountName",
        "name": "displayName",
        "email": "mail",
        "groups": "memberOf",
    },
    "AUTH_LDAP_START_TLS": False,
    "AUTH_LDAP_CACERT_CONTENT": os.environ["CACERT"],
    "AUTH_LDAP_SYNC_IS_PERIODIC": True,
    "AUTH_LDAP_SYNC_CRONTAB": "*/5 * * * *",
    "AUTH_LDAP_CONNECT_TIMEOUT": 10,
}
print(json.dumps(cfg))
PYEOF
http=$(curl -s -o "$TMPD/resp.json" -w '%{http_code}' --max-time 30 \
    -X PUT "$API/settings/setting/?category=ldap" \
    -H "Authorization: Bearer $TOKEN" \
    -H 'Content-Type: application/json' \
    -d @"$TMPD/ldap.json")
[ "$http" = "200" ] || fail "PUT da config LDAP retornou HTTP $http: $(cat "$TMPD/resp.json")"

# sem o restart os outros workers continuam com as opcoes TLS antigas
echo "reiniciando o core"
JSC=$(jms_container jumpserver)
[ -n "$JSC" ] || fail "container do JumpServer nao encontrado"
docker exec "$JSC" supervisorctl restart core >/dev/null 2>&1 || fail "falha ao reiniciar o core"
jms_wait_api 40 || fail "core nao voltou depois do restart"

echo "testando login de $AD_SSH_USER"
resp=""
for i in 1 2 3; do
    resp=$(curl -s --max-time 60 -X POST "$API/authentication/auth/" \
        -H 'Content-Type: application/json' \
        -d "{\"username\":\"$AD_SSH_USER\",\"password\":\"$AD_DEFAULT_PASS\"}" || true)
    echo "$resp" | grep -q '"token"' && break
    sleep 10
done
if ! echo "$resp" | grep -q '"token"'; then
    echo "ERRO: login de $AD_SSH_USER falhou: $resp" >&2
    exit 2
fi
echo "ok"
