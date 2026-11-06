#!/bin/bash
set -e

if [ "$(id -u)" -ne 0 ]; then
    echo "ERRO: rode como root (sudo $0)" >&2
    exit 1
fi

apt-get update -y
apt-get install -y ansible git

cd "$(dirname "$0")/.."

if [ ! -f .env ]; then
    echo "ERRO: .env nao encontrado. Rode: cp .env.example .env" >&2
    exit 1
fi
set -a; source ./.env; set +a

ansible-playbook -i "localhost," -c local playbooks/ad.yml
ansible-playbook -i "localhost," -c local playbooks/ad-users.yml
