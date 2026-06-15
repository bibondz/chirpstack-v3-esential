#!/bin/bash
# ChirpStack v3 (RAK-style) installer for Linux
# Tested on: Ubuntu 22.04, Ubuntu 24.04, Debian 12
#
# Usage:
#   cd <repo directory>
#   sudo ./install.sh
#
# What this does:
#   1. Detects OS (Ubuntu / Debian / RHEL family)
#   2. Installs Docker + Compose plugin if missing
#   3. Copies project files to $INSTALL_DIR
#   4. Opens firewall ports (8080/tcp, 1700/udp, 1883/tcp)
#   5. Builds image and starts the stack
#   6. Prints login info

set -e

# ---- Defaults (override with env vars) ----
INSTALL_DIR="${INSTALL_DIR:-/opt/chirpstack}"
WEB_PORT="${WEB_PORT:-8080}"
GW_PORT="${GW_PORT:-1700}"
MQTT_PORT="${MQTT_PORT:-1883}"

# ---- Pretty output ----
if [ -t 1 ]; then
    GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
else
    GREEN=''; YELLOW=''; RED=''; NC=''
fi
info() { echo -e "${GREEN}[+]${NC} $*"; }
warn() { echo -e "${YELLOW}[!]${NC} $*"; }
err()  { echo -e "${RED}[-]${NC} $*" >&2; }
hdr()  { echo -e "\n${GREEN}== $* ==${NC}"; }

# ---- Pre-flight ----
if [ "$(id -u)" -ne 0 ]; then
    err "Please run as root: sudo $0"
    exit 1
fi

# Where are the source files? (script's own dir)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---- OS detection ----
hdr "OS detection"
if [ -f /etc/os-release ]; then
    . /etc/os-release
    OS_ID="$ID"
    OS_VERSION="$VERSION_CODENAME"
    info "$PRETTY_NAME"
else
    err "Cannot detect OS (no /etc/os-release)"
    exit 1
fi

case "$OS_ID" in
    ubuntu|debian)        OS_FAMILY="debian" ;;
    rhel|centos|rocky|almalinux|fedora)  OS_FAMILY="rhel"  ;;
    *)
    err "Unsupported OS: $OS_ID"
    err "Supported: Ubuntu, Debian, RHEL, CentOS, Rocky, AlmaLinux, Fedora"
    exit 1
    ;;
esac

# ---- Docker check / install ----
hdr "Docker"
if command -v docker >/dev/null 2>&1; then
    info "Already installed: $(docker --version)"
else
    warn "Docker not found. Installing..."
    case "$OS_FAMILY" in
        debian)
            apt-get update
            apt-get install -y ca-certificates curl gnupg
            install -m 0755 -d /etc/apt/keyrings
            curl -fsSL "https://download.docker.com/linux/$OS_ID/gpg" \
                | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
            chmod a+r /etc/apt/keyrings/docker.gpg
            echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/$OS_ID $OS_VERSION stable" \
                > /etc/apt/sources.list.d/docker.list
            apt-get update
            apt-get install -y docker-ce docker-ce-cli containerd.io \
                                docker-buildx-plugin docker-compose-plugin
            ;;
        rhel)
            dnf -y install dnf-plugins-core
            dnf config-manager --add-repo \
                https://download.docker.com/linux/centos/docker-ce.repo
            dnf install -y docker-ce docker-ce-cli containerd.io \
                            docker-buildx-plugin docker-compose-plugin
            systemctl enable --now docker
            ;;
    esac
    info "Installed: $(docker --version)"
fi

# Docker compose plugin check
if ! docker compose version >/dev/null 2>&1; then
    err "docker compose plugin missing. Reinstall Docker."
    exit 1
fi
info "Compose: $(docker compose version --short)"

# ---- Copy files to install dir ----
hdr "Install directory: $INSTALL_DIR"
mkdir -p "$INSTALL_DIR"
# Copy everything except .git and the install/uninstall scripts
for f in Dockerfile docker-compose.yml entrypoint.sh supervisord.conf \
         init_sql.sql mosquitto chirpstack-application-server.toml \
         chirpstack-gateway-bridge.toml chirpstack-network-server_conf \
         README.md .dockerignore; do
    if [ -e "$SCRIPT_DIR/$f" ]; then
        cp -r "$SCRIPT_DIR/$f" "$INSTALL_DIR/"
    fi
done
chown -R root:root "$INSTALL_DIR"
cd "$INSTALL_DIR"
info "Files copied."

# ---- Firewall ----
hdr "Firewall"
if command -v ufw >/dev/null 2>&1; then
    if ufw status 2>/dev/null | grep -q "Status: active"; then
        info "Configuring ufw..."
        ufw allow "$WEB_PORT/tcp" comment "ChirpStack Web UI"        || true
        ufw allow "$GW_PORT/udp"  comment "ChirpStack Gateway Bridge" || true
        ufw allow "$MQTT_PORT/tcp" comment "ChirpStack MQTT"           || true
    else
        warn "ufw is installed but inactive. Run 'ufw enable' after this script, or open these ports manually:"
        warn "  $WEB_PORT/tcp, $GW_PORT/udp, $MQTT_PORT/tcp"
    fi
elif command -v firewall-cmd >/dev/null 2>&1; then
    info "Configuring firewalld..."
    firewall-cmd --permanent --add-port="$WEB_PORT/tcp" || true
    firewall-cmd --permanent --add-port="$GW_PORT/udp"  || true
    firewall-cmd --permanent --add-port="$MQTT_PORT/tcp" || true
    firewall-cmd --reload
else
    warn "No firewall tool detected. Make sure ports are open:"
    warn "  $WEB_PORT/tcp  $GW_PORT/udp  $MQTT_PORT/tcp"
fi

# ---- Build & start ----
hdr "Build (this takes 2-3 minutes the first time)"
docker compose build

hdr "Start"
docker compose up -d

# ---- Wait & verify ----
hdr "Health check"
for i in $(seq 1 30); do
    if curl -fsS "http://localhost:$WEB_PORT/" >/dev/null 2>&1; then
        info "ChirpStack UI is responding on port $WEB_PORT"
        break
    fi
    sleep 2
done

if ! curl -fsS "http://localhost:$WEB_PORT/" >/dev/null 2>&1; then
    warn "UI not responding yet. Check logs: cd $INSTALL_DIR && docker compose logs -f"
fi

# ---- Summary ----
HOST_IP=$(hostname -I 2>/dev/null | awk '{print $1}')
[ -z "$HOST_IP" ] && HOST_IP="<server-ip>"

cat <<EOF

${GREEN}============================================================${NC}
${GREEN} ChirpStack v3 installed and running!                       ${NC}
${GREEN}============================================================${NC}

  Web UI:   http://$HOST_IP:$WEB_PORT
  Login:    admin / admin  (change immediately!)

  Ports:
    $WEB_PORT/tcp   Web UI
    $GW_PORT/udp    Gateway Bridge (Semtech UDP)
    $MQTT_PORT/tcp   MQTT broker

  Install dir:    $INSTALL_DIR
  Data volume:    chirpstack-v3-postgres

  Useful commands:
    cd $INSTALL_DIR
    docker compose logs -f chirpstack    # follow logs
    docker compose restart               # restart
    docker compose down                  # stop
    docker compose down -v               # stop + WIPE DATA

  Next steps:
    1. Open http://$HOST_IP:$WEB_PORT in a browser
    2. Login admin/admin and CHANGE PASSWORD
    3. Point your LoRaWAN gateway to:
         Server: $HOST_IP
         Port:   $GW_PORT (UDP)
    4. Register the gateway in ChirpStack UI (Gateways → + Add)

EOF
