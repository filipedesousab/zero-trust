#!/bin/bash
set -e

if [ "$(id -u)" -ne 0 ]; then
    echo "ERRO: rode como root (sudo $0)" >&2
    exit 1
fi

if [ "${ANSIBLE_VIA_PIP:-0}" = "1" ]; then
    command -v ansible-playbook >/dev/null || pip3 install ansible-core
elif ! command -v ansible-playbook >/dev/null; then
    apt-get update -y
    apt-get install -y ansible
fi

cd "$(dirname "$0")/.."

if [ ! -f .env ]; then
    echo "ERRO: .env nao encontrado. Rode: cp .env.example .env" >&2
    exit 1
fi
set -a; source ./.env; set +a

ansible-playbook -i "localhost," -c local playbooks/asset.yml

# sudo do suporte numa sessao por chave tem que passar
echo "testando sudo do suporte via chave"
TMPD=$(mktemp -d)
AK=/home/suporte/.ssh/authorized_keys
cp -p "$AK" "$TMPD/authorized_keys"
trap 'cp -p "$TMPD/authorized_keys" "$AK"; rm -rf "$TMPD"' EXIT
ssh-keygen -q -t ed25519 -N "" -C "provision-teste" -f "$TMPD/k"
echo "from=\"127.0.0.1\" $(cat "$TMPD/k.pub")" >> "$AK"
if ! ssh -n -i "$TMPD/k" -o IdentitiesOnly=yes -o BatchMode=yes \
       -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
       -o LogLevel=ERROR suporte@127.0.0.1 sudo -n true; then
    echo "ERRO: sudo negado ao suporte na sessao por chave" >&2
    exit 1
fi
echo "ok"
