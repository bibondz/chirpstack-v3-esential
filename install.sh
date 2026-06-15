#!/bin/bash
# ChirpStack v3 (RAK-style) installer
# Supports: Linux (Ubuntu/Debian/RHEL family), macOS (Docker Desktop), WSL2
# For native Windows: use install.ps1 in PowerShell as Administrator
#
# Usage:
#   sudo ./install.sh
#   INSTALL_DIR=/srv/chirp ./install.sh        # custom install path
#   WEB_PORT=8888 ./install.sh                # custom ports

set -e

# ---- Defaults ----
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

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---- Platform detection ----
hdr "Platform detection"
UNAME_S="$(uname -s 2>/dev/null || echo Unknown)"
IS_WSL=false
IS_MAC=false
IS_LINUX=false
OS_FAMILY=""

case "$UNAME_S" in
    Linux)
        IS_LINUX=true
        if [ -r /proc/version ] && grep -qiE 'microsoft|wsl' /proc/version 2>/dev/null; then
            IS_WSL=true
            info "WSL2 detected"
        fi
        if [ -f /etc/os-release ]; then
            . /etc/os-release
            OS_ID="$ID"
            OS_VERSION="${VERSION_CODENAME:-}"
            info "Linux: $PRETTY_NAME"
        fi
        case "$OS_ID" in
            ubuntu|debian)         OS_FAMILY="debian" ;;
            rhel|centos|rocky|almalinux|fedora)  OS_FAMILY="rhel"  ;;
            *)
                warn "Untested distro: $OS_ID. Will try generic install."
                OS_FAMILY="unknown"
                ;;
        esac
        ;;
    Darwin)
        IS_MAC=true
        OS_ID="macos"
        OS_FAMILY="macos"
        OS_VERSION="$(sw_vers -productVersion 2>/dev/null || echo unknown)"
        info "macOS: $OS_VERSION"
        ;;
    MINGW*|MSYS*|CYGWIN*)
        err "Native Windows detected. Use install.ps1 in PowerShell as Administrator:"
        err "  powershell -ExecutionPolicy Bypass -File install.ps1"
        exit 1
        ;;
    *)
        err "Unsupported platform: $UNAME_S"
        exit 1
        ;;
esac

# ---- Docker check / install ----
hdr "Docker"
DOCKER_OK=false
if command -v docker >/dev/null 2>&1; then
    if docker info >/dev/null 2>&1; then
        DOCKER_OK=true
        info "Already installed and running: $(docker --version)"
    else
        warn "Docker installed but daemon not running. Start Docker Desktop / dockerd."
        if [ "$IS_MAC" = true ]; then
            err "Open Docker Desktop from Applications and wait for the whale icon to settle."
        fi
        exit 1
    fi
else
    case "$OS_FAMILY" in
        debian)
            warn "Installing Docker (apt)..."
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
            DOCKER_OK=true
            ;;
        rhel)
            warn "Installing Docker (dnf)..."
            dnf -y install dnf-plugins-core
            dnf config-manager --add-repo https://download.docker.com/linux/centos/docker-ce.repo
            dnf install -y docker-ce docker-ce-cli containerd.io \
                            docker-buildx-plugin docker-compose-plugin
            systemctl enable --now docker
            DOCKER_OK=true
            ;;
        macos)
            err "Docker not found. Install Docker Desktop for Mac:"
            err "  https://www.docker.com/products/docker-desktop/"
            err "Then re-run this script."
            exit 1
            ;;
        *)
            err "Cannot auto-install Docker on this OS. Install Docker manually and re-run."
            exit 1
            ;;
    esac
    info "Installed: $(docker --version)"
fi

# Compose plugin check
if ! docker compose version >/dev/null 2>&1; then
    err "docker compose plugin missing. Reinstall Docker (compose v2)."
    exit 1
fi
info "Compose: $(docker compose version --short)"

# ---- Copy files to install dir ----
hdr "Install directory: $INSTALL_DIR"
mkdir -p "$INSTALL_DIR"
for f in Dockerfile docker-compose.yml entrypoint.sh supervisord.conf \
         init_sql.sql mosquitto chirpstack-application-server.toml \
         chirpstack-gateway-bridge.toml chirpstack-network-server_conf \
         README.md .dockerignore .gitignore; do
    if [ -e "$SCRIPT_DIR/$f" ]; then
        cp -r "$SCRIPT_DIR/$f" "$INSTALL_DIR/"
    fi
done
chown -R root:root "$INSTALL_DIR" 2>/dev/null || true
cd "$INSTALL_DIR"
info "Files copied."

# ---- Firewall ----
hdr "Firewall"
FW_OPENED=false
if command -v ufw >/dev/null 2>&1; then
    if ufw status 2>/dev/null | grep -q "Status: active"; then
        info "Configuring ufw..."
        ufw allow "$WEB_PORT/tcp"  comment "ChirpStack Web UI"         || true
        ufw allow "$GW_PORT/udp"   comment "ChirpStack Gateway Bridge" || true
        ufw allow "$MQTT_PORT/tcp"  comment "ChirpStack MQTT"           || true
        FW_OPENED=true
    else
        warn "ufw installed but inactive. Enable with: sudo ufw enable"
    fi
elif command -v firewall-cmd >/dev/null 2>&1; then
    info "Configuring firewalld..."
    firewall-cmd --permanent --add-port="$WEB_PORT/tcp" || true
    firewall-cmd --permanent --add-port="$GW_PORT/udp"  || true
    firewall-cmd --permanent --add-port="$MQTT_PORT/tcp" || true
    firewall-cmd --reload
    FW_OPENED=true
elif [ "$IS_MAC" = true ]; then
    warn "macOS detected. Open System Settings > Network > Firewall to allow:"
    warn "  TCP $WEB_PORT, UDP $GW_PORT, TCP $MQTT_PORT"
    warn "Or in Terminal:"
    warn "  sudo /usr/libexec/ApplicationFirewall/socketfilterfw --add /Applications/Docker.app/Contents/MacOS/Docker"
    warn "  sudo /usr/libexec/ApplicationFirewall/socketfilterfw --unblock /Applications/Docker.app/Contents/MacOS/Docker"
elif [ "$IS_WSL" = true ]; then
    warn "WSL2: ports are reachable from the Windows host. If you also need LAN access,"
    warn "open Windows Firewall on the host:"
    warn "  powershell -Command 'New-NetFirewallRule -DisplayName ChirpStack -Direction Inbound -Protocol TCP -LocalPort $WEB_PORT -Action Allow'"
fi
[ "$FW_OPENED" = false ] && warn "Manual firewall setup may be required."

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
    warn "UI not responding yet. Check: cd $INSTALL_DIR && docker compose logs -f"
fi

# ---- Summary ----
hdr "Access info"
HOST_IP=""
# Try several ways to get a usable IP
if [ "$IS_MAC" = true ]; then
    HOST_IP="$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || echo)"
fi
if [ -z "$HOST_IP" ]; then
    HOST_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
fi
if [ -z "$HOST_IP" ] && [ "$IS_WSL" = true ]; then
    # WSL2 has its own IP, separate from Windows
    HOST_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
    warn "WSL2 IP detected: $HOST_IP — your Windows host and LAN devices must route to this."
fi
[ -z "$HOST_IP" ] && HOST_IP="<server-ip>"

cat <<EOF

${GREEN}============================================================${NC}
${GREEN} ChirpStack v3 installed and running!                       ${NC}
${GREEN}============================================================${NC}

  Web UI:   http://$HOST_IP:$WEB_PORT
  Login:    admin / admin  (CHANGE IMMEDIATELY!)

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
    3. Configure your LoRaWAN gateway to forward to:
         Server: $HOST_IP
         Port:   $GW_PORT (UDP)
    4. Register the gateway in ChirpStack UI (Gateways → + Add)

EOF
