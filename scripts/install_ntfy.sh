#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Zero-Downtime Self-Hosted ntfy + Caddy HTTPS Installer for Running GCE VM
# - Installs lightweight native Debian packages (~30-40 MB RAM total, no Docker)
# - Automatic Apple-trusted Let's Encrypt HTTPS via <external-ip>.sslip.io
# - Configured for iOS APNs instant push (upstream-base-url: https://ntfy.sh)
# - Locked down with auth-default-access: deny-all + Access Token (tk_...)
#
# Usage:
#   sudo bash install_ntfy.sh                   # Uses <external-ip>.sslip.io
#   sudo bash install_ntfy.sh ntfy.arqzin.com   # Uses custom domain
# ==============================================================================

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
  echo "Erro: execute como root (ex: sudo bash install_ntfy.sh)"
  exit 1
fi

CUSTOM_DOMAIN="${1:-}"
NTFY_PORT="${NTFY_PORT:-8080}"
NTFY_USER="${NTFY_USER:-arqzin}"
NTFY_TOPIC="${NTFY_TOPIC:-arqzin-alerts-62b81cdb8dd1fc1efd6ee436}"

echo "==> [1/6] Detectando IPs da VM GCE..."
EXTERNAL_IP=$(curl -fsS -H "Metadata-Flavor: Google" \
  "http://metadata.google.internal/computeMetadata/v1/instance/network-interfaces/0/access-configs/0/external-ip" 2>/dev/null \
  || curl -fsS https://api.ipify.org)

INTERNAL_IP=$(curl -fsS -H "Metadata-Flavor: Google" \
  "http://metadata.google.internal/computeMetadata/v1/instance/network-interfaces/0/ip" 2>/dev/null \
  || hostname -I | awk '{print $1}')

if [ -n "$CUSTOM_DOMAIN" ]; then
  NTFY_DOMAIN="$CUSTOM_DOMAIN"
else
  NTFY_DOMAIN="${EXTERNAL_IP//./-}.sslip.io"
fi

echo "    IP Interno : ${INTERNAL_IP}"
echo "    IP Externo : ${EXTERNAL_IP}"
echo "    Domínio TLS: ${NTFY_DOMAIN}"

echo "==> [2/6] Instalando repositórios oficiais (ntfy + Caddy)..."
apt-get update -y
apt-get install -y curl gnupg lsb-release apt-transport-https openssl

mkdir -p /etc/apt/keyrings
curl -fsSL -o /etc/apt/keyrings/ntfy.gpg https://archive.ntfy.sh/apt/keyring.gpg
echo "deb [signed-by=/etc/apt/keyrings/ntfy.gpg] https://archive.ntfy.sh/apt stable main" \
  > /etc/apt/sources.list.d/ntfy.list

curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' \
  | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' \
  > /etc/apt/sources.list.d/caddy-stable.list

apt-get update -y
apt-get install -y ntfy caddy

echo "==> [3/6] Configurando /etc/ntfy/server.yml (com suporte iOS APNs + auth deny-all)..."
mkdir -p /var/cache/ntfy /var/lib/ntfy
chown -R ntfy:ntfy /var/cache/ntfy /var/lib/ntfy

cat <<EOF > /etc/ntfy/server.yml
base-url: "https://${NTFY_DOMAIN}"
listen-http: ":${NTFY_PORT}"
upstream-base-url: "https://ntfy.sh"
behind-proxy: true
cache-file: "/var/cache/ntfy/cache.db"
cache-duration: "24h"
auth-file: "/var/lib/ntfy/user.db"
auth-default-access: "deny-all"
enable-login: true
EOF

echo "==> [4/6] Configurando /etc/caddy/Caddyfile (HTTPS automático via Let's Encrypt)..."
cat <<EOF > /etc/caddy/Caddyfile
${NTFY_DOMAIN} {
    reverse_proxy 127.0.0.1:${NTFY_PORT} {
        flush_interval -1
        header_up X-Forwarded-For {remote_host}
        header_up X-Forwarded-Proto {scheme}
    }
}
EOF

echo "==> [5/6] Iniciando serviços ntfy e Caddy..."
systemctl enable ntfy caddy
systemctl restart ntfy caddy

for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
  [ -f /var/lib/ntfy/user.db ] && break
  sleep 1
done

echo "==> [6/6] Criando usuário admin e Access Token..."
GENERATED_PASS=""
if ! ntfy user list 2>/dev/null | grep -q "^user ${NTFY_USER} "; then
  GENERATED_PASS=$(openssl rand -base64 18 | tr -d '/+=' | head -c 20)
  NTFY_PASSWORD="${GENERATED_PASS}" ntfy user add --role=admin "${NTFY_USER}"
else
  echo "    Usuário '${NTFY_USER}' já existe (mantendo senha atual)."
fi

TOKEN_OUTPUT=$(ntfy token add --label="arqzin-backend-prod" "${NTFY_USER}" 2>&1)
ACCESS_TOKEN=$(echo "${TOKEN_OUTPUT}" | grep -oE 'tk_[A-Za-z0-9]+' | head -n 1 || true)

# Ensure ntfy service user owns SQLite DB files created by CLI
chown -R ntfy:ntfy /var/lib/ntfy /var/cache/ntfy
systemctl restart ntfy

sleep 1
echo ""
echo "Health check local:"
curl -fsS "http://127.0.0.1:${NTFY_PORT}/v1/health" || true
echo ""
echo ""
echo "=============================================================================="
echo "  INSTALAÇÃO DO NTFY SELF-HOSTED CONCLUÍDA COM SUCESSO!"
echo "=============================================================================="
echo ""
echo "1) Adicione no GCP Secret Manager (dotenv-backend-prod):"
echo "   --------------------------------------------------------------------------"
echo "   NTFY_SERVER_URL=http://${INTERNAL_IP}:${NTFY_PORT}"
echo "   NTFY_TOPIC=${NTFY_TOPIC}"
echo "   NTFY_ACCESS_TOKEN=${ACCESS_TOKEN:-<verifique o output acima>}"
echo "   --------------------------------------------------------------------------"
echo "   (Alternativa via HTTPS público: NTFY_SERVER_URL=https://${NTFY_DOMAIN})"
echo ""
echo "2) Configure no app ntfy do iPhone (iOS):"
echo "   - Abra Settings -> Default server (ou ao clicar em '+' -> Use another server):"
echo "     Server URL : https://${NTFY_DOMAIN}"
echo "   - Manage users -> Add user (para https://${NTFY_DOMAIN}):"
echo "     Username   : ${NTFY_USER}"
if [ -n "${GENERATED_PASS}" ]; then
echo "     Password   : ${GENERATED_PASS}"
else
echo "     Password   : <senha configurada anteriormente>"
fi
echo "   - Inscreva-se no tópico:"
echo "     Topic      : ${NTFY_TOPIC}"
echo ""
echo "3) Teste rápido via curl (a partir desta VM ou do seu computador):"
echo "   curl -H \"Authorization: Bearer ${ACCESS_TOKEN:-SEU_TOKEN}\" \\"
echo "        -H \"Content-Type: application/json\" \\"
echo "        -d '{\"topic\":\"${NTFY_TOPIC}\",\"title\":\"Teste Arqzin\",\"message\":\"ntfy self-hosted funcionando no iPhone!\",\"priority\":4}' \\"
echo "        https://${NTFY_DOMAIN}/"
echo "=============================================================================="
