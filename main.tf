# Main Infrastructure Definition: Service Account, Firewall, Static IPs, and GCE Instance (Redis + Self-Hosted ntfy)

# Auto-generated credentials for zero-SSH self-hosted ntfy provisioning
resource "random_password" "ntfy_admin_password" {
  length  = 20
  special = false
}

resource "random_string" "ntfy_access_token_suffix" {
  length  = 29
  lower   = true
  numeric = true
  upper   = false
  special = false
}

locals {
  ntfy_effective_domain = var.ntfy_domain != "" ? var.ntfy_domain : "${replace(google_compute_address.redis_static_external_ip.address, ".", "-")}.sslip.io"
  ntfy_admin_password   = var.ntfy_admin_password != "" ? var.ntfy_admin_password : random_password.ntfy_admin_password.result
  ntfy_access_token     = "tk_${random_string.ntfy_access_token_suffix.result}"
}

# 1. Service Account for the GCE Instance with Cloud Monitoring/Logging Permissions
resource "google_service_account" "redis_sa" {
  account_id   = "${var.instance_name}-sa"
  display_name = "Service Account for Redis GCE Instance"
}

resource "google_project_iam_member" "monitoring_writer" {
  project = var.project_id
  role    = "roles/monitoring.metricWriter"
  member  = "serviceAccount:${google_service_account.redis_sa.email}"
}

resource "google_project_iam_member" "logging_writer" {
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.redis_sa.email}"
}

# 2. Firewall Rules
# 2a. Allow Ingress Traffic on Redis Port 6379 from Internal VPC
resource "google_compute_firewall" "allow_redis_internal" {
  name    = "allow-redis-internal-${var.instance_name}"
  network = var.network_name

  allow {
    protocol = "tcp"
    ports    = ["6379"]
  }

  source_ranges = var.allowed_ingress_cidrs
  target_tags   = ["redis-server"]
  description   = "Allow internal VPC traffic to Redis port 6379"
}

# 2b. Allow Internal VPC Traffic to Self-Hosted ntfy Port (Cloud Run -> GCE Private Publishing)
resource "google_compute_firewall" "allow_ntfy_internal" {
  count   = var.enable_ntfy ? 1 : 0
  name    = "allow-ntfy-internal-${var.instance_name}"
  network = var.network_name

  allow {
    protocol = "tcp"
    ports    = [tostring(var.ntfy_port)]
  }

  source_ranges = var.allowed_ingress_cidrs
  target_tags   = ["redis-server"]
  description   = "Allow internal VPC traffic (Cloud Run Direct VPC Egress) to ntfy HTTP port"
}

# 2c. Allow Public HTTP/HTTPS (80/443) for Caddy Let's Encrypt TLS & iOS/Android ntfy App
resource "google_compute_firewall" "allow_ntfy_https_external" {
  count   = var.enable_ntfy ? 1 : 0
  name    = "allow-ntfy-https-${var.instance_name}"
  network = var.network_name

  allow {
    protocol = "tcp"
    ports    = ["80", "443"]
  }

  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["redis-server"]
  description   = "Allow public HTTP/HTTPS traffic for Caddy automatic TLS and ntfy mobile app"
}

# 3. Static Reserved IPv4 Addresses
# 3a. Static Internal IPv4 Address for Redis & ntfy Internal VPC Access (100% Free & Fixed Forever)
resource "google_compute_address" "redis_static_internal_ip" {
  name         = "${var.instance_name}-static-ip"
  subnetwork   = var.network_name
  address_type = "INTERNAL"
  region       = var.region
}

# 3b. Static External IPv4 Address so sslip.io HTTPS domain never changes across VM restarts
resource "google_compute_address" "redis_static_external_ip" {
  name         = "${var.instance_name}-static-external-ip"
  address_type = "EXTERNAL"
  region       = var.region
}

# 4. Google Compute Engine Instance (e2-micro for Free Tier)
resource "google_compute_instance" "redis_vm" {
  name         = var.instance_name
  machine_type = var.machine_type
  zone         = var.zone
  tags         = ["redis-server"]

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = var.disk_size_gb
      type  = "pd-standard"
    }
  }

  network_interface {
    network    = var.network_name
    subnetwork = var.network_name
    network_ip = google_compute_address.redis_static_internal_ip.address
    access_config {
      nat_ip = google_compute_address.redis_static_external_ip.address
    }
  }

  service_account {
    email  = google_service_account.redis_sa.email
    scopes = ["cloud-platform"]
  }

  metadata_startup_script = <<-EOF
    #!/bin/bash
    set -euo pipefail
    export DEBIAN_FRONTEND=noninteractive

    # Auto-recover from interrupted dpkg/apt states (e.g., hard VM reset during package install)
    dpkg --configure -a
    apt-get install -f -y

    # Update system packages and ensure Redis is installed
    apt-get update -y
    apt-get install -y curl gnupg lsb-release apt-transport-https apache2-utils redis-server

    # Configure Redis for Production & Auto-Eviction Best Practices
    REDIS_CONF="/etc/redis/redis.conf"

    # Listen on all interfaces inside the VM
    sed -i 's/^bind .*/bind 0.0.0.0/' "$REDIS_CONF"
    sed -i 's/^protected-mode .*/protected-mode yes/' "$REDIS_CONF"

    # Set Max Memory Eviction Policy (Auto-cleanup of least recently used keys)
    if grep -q "^maxmemory " "$REDIS_CONF"; then
      sed -i 's/^maxmemory .*/maxmemory ${var.redis_maxmemory_mb}mb/' "$REDIS_CONF"
    else
      echo "maxmemory ${var.redis_maxmemory_mb}mb" >> "$REDIS_CONF"
    fi

    if grep -q "^maxmemory-policy " "$REDIS_CONF"; then
      sed -i 's/^maxmemory-policy .*/maxmemory-policy allkeys-lru/' "$REDIS_CONF"
    else
      echo "maxmemory-policy allkeys-lru" >> "$REDIS_CONF"
    fi

    # Set Password Authentication
    if grep -q "^requirepass " "$REDIS_CONF"; then
      sed -i 's/^requirepass .*/requirepass ${var.redis_password}/' "$REDIS_CONF"
    else
      echo "requirepass ${var.redis_password}" >> "$REDIS_CONF"
    fi

    # Enable memory overcommit for Redis RDB background saves stability (recommended by Redis)
    sysctl -w vm.overcommit_memory=1
    if grep -q "^vm.overcommit_memory" /etc/sysctl.conf; then
      sed -i 's/^vm.overcommit_memory.*/vm.overcommit_memory = 1/' /etc/sysctl.conf
    else
      echo "vm.overcommit_memory = 1" >> /etc/sysctl.conf
    fi

    # Restart Redis Service to apply configuration
    systemctl restart redis-server

    # Install & Configure Self-Hosted ntfy + Caddy HTTPS Reverse Proxy (Zero-SSH, fully declarative & idempotent)
    if [ "${var.enable_ntfy}" = "true" ]; then
      if ! command -v ntfy >/dev/null 2>&1 || ! command -v caddy >/dev/null 2>&1; then
        mkdir -p /etc/apt/keyrings
        curl -fsSL -o /etc/apt/keyrings/ntfy.gpg https://archive.ntfy.sh/apt/keyring.gpg
        echo "deb [signed-by=/etc/apt/keyrings/ntfy.gpg] https://archive.ntfy.sh/apt stable main" > /etc/apt/sources.list.d/ntfy.list

        curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
        curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' > /etc/apt/sources.list.d/caddy-stable.list

        apt-get update -y
        apt-get install -y ntfy caddy
      fi

      systemctl stop ntfy || true
      mkdir -p /var/cache/ntfy /var/lib/ntfy

      # Reset user.db cleanly so declarative auth-users & auth-tokens are the single source of truth
      rm -f /var/lib/ntfy/user.db /var/lib/ntfy/user.db-shm /var/lib/ntfy/user.db-wal

      # Generate bcrypt hash ($2a$10$...) non-interactively for declarative auth-users
      NTFY_USER_HASH=$(htpasswd -bnBC 10 "" "${local.ntfy_admin_password}" | tr -d ':\n' | sed 's/^\$2y\$/$2a$/')

      # Write declarative server.yml with auth-users declared BEFORE auth-tokens
      cat <<NTFYEOF > /etc/ntfy/server.yml
base-url: "https://${local.ntfy_effective_domain}"
listen-http: ":${var.ntfy_port}"
upstream-base-url: "https://ntfy.sh"
behind-proxy: true
cache-file: "/var/cache/ntfy/cache.db"
cache-duration: "24h"
auth-file: "/var/lib/ntfy/user.db"
auth-default-access: "deny-all"
enable-login: true
auth-users:
  - "${var.ntfy_admin_user}:$NTFY_USER_HASH:admin"
auth-tokens:
  - "${var.ntfy_admin_user}:${local.ntfy_access_token}:arqzin-backend-prod"
NTFYEOF

      chown -R ntfy:ntfy /var/cache/ntfy /var/lib/ntfy

      cat <<CADDYEOF > /etc/caddy/Caddyfile
${local.ntfy_effective_domain} {
    reverse_proxy 127.0.0.1:${var.ntfy_port} {
        flush_interval -1
        header_up X-Forwarded-For {remote_host}
        header_up X-Forwarded-Proto {scheme}
    }
}
CADDYEOF

      systemctl enable ntfy caddy
      systemctl restart ntfy caddy

      sleep 2
      if ! curl -fsS "http://127.0.0.1:${var.ntfy_port}/v1/health"; then
        journalctl -u ntfy -n 30 --no-pager || true
        exit 1
      fi
    fi

    # Install Google Cloud Ops Agent if not properly installed
    if ! dpkg -s google-cloud-ops-agent >/dev/null 2>&1; then
      curl -sSO https://dl.google.com/cloudagents/add-google-cloud-ops-agent-repo.sh
      bash add-google-cloud-ops-agent-repo.sh --also-install
    fi

    # Configure Google Cloud Ops Agent to ingest Redis metrics & logs
    mkdir -p /etc/google-cloud-ops-agent
    cat <<OPSEOF > /etc/google-cloud-ops-agent/config.yaml
logging:
  receivers:
    redis_syslog:
      type: redis
  service:
    pipelines:
      redis_pipeline:
        receivers: [redis_syslog]
metrics:
  receivers:
    redis:
      type: redis
      address: "127.0.0.1:6379"
      password: "${var.redis_password}"
  service:
    pipelines:
      redis:
        receivers: [redis]
OPSEOF

    # Enable and restart Ops Agent to activate monitoring telemetry
    systemctl enable google-cloud-ops-agent
    systemctl restart google-cloud-ops-agent
  EOF

  depends_on = [
    google_project_iam_member.monitoring_writer,
    google_project_iam_member.logging_writer
  ]
}
