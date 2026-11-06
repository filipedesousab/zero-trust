#!/bin/bash
# funcoes usadas pelos scripts que acessam a API do JumpServer

JMS_URL="http://localhost"
API="$JMS_URL/api/v1"
ADMIN_USER="$JMS_ADMIN_USER"
ADMIN_PASS="$JMS_ADMIN_PASS"

fail() { echo "ERRO: $*" >&2; exit 1; }

jms_container() {
    docker ps -q -f "name=empresa_stack_$1" | head -1
}

# $1: tentativas, de 5 em 5 segundos
jms_wait_api() {
    local code i
    for i in $(seq 1 "${1:-240}"); do
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 \
            -X POST "$API/authentication/auth/" \
            -H 'Content-Type: application/json' \
            -d '{"username":"__probe__","password":"__probe__"}' 2>/dev/null || echo 000)
        if [ "$code" = "400" ] || [ "$code" = "401" ]; then return 0; fi
        sleep 5
    done
    return 1
}

jms_set_admin_pass() {
    local dbc hash
    dbc=$(jms_container db)
    [ -n "$dbc" ] || return 1
    hash=$(ADMIN_PASS="$ADMIN_PASS" python3 - <<'PYEOF'
import base64, hashlib, os, secrets, string

# formato do PBKDF2PasswordHasher do Django: algoritmo$iteracoes$salt$hash
ALGORITHM = "pbkdf2_sha256"
ITERATIONS = 1_000_000
SALT_CHARS = string.ascii_letters + string.digits
SALT_LENGTH = 18

password = os.environ["ADMIN_PASS"]
salt = "".join(secrets.choice(SALT_CHARS) for _ in range(SALT_LENGTH))
digest = hashlib.pbkdf2_hmac("sha256", password.encode(), salt.encode(), ITERATIONS)
encoded = base64.b64encode(digest).decode("ascii")

print(f"{ALGORITHM}${ITERATIONS}${salt}${encoded}")
PYEOF
)
    docker exec -i "$dbc" psql -U postgres -d jumpserver \
        -v ON_ERROR_STOP=1 -v hash="$hash" >/dev/null <<'SQL'
UPDATE users_user
SET password = :'hash', need_update_password = false, date_password_last_updated = now()
WHERE username = 'admin';
SQL
}

jms_token() {
    curl -s --max-time 20 -X POST "$API/authentication/auth/" \
        -H 'Content-Type: application/json' \
        -d "{\"username\":\"$ADMIN_USER\",\"password\":\"$ADMIN_PASS\"}" \
        | python3 -c 'import sys,json; print(json.load(sys.stdin)["token"])'
}
