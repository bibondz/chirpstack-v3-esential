# ChirpStack v3 Docker image (RAK-style all-in-one).
# Replicates https://github.com/RAKWireless/ChirpStack_on_Ubuntu install.sh
# as a single container. File layout mirrors the RAK repo:
#
#   chirpstack-network-server_conf/   <- RAK's regional toml templates
#   chirpstack-application-server.toml
#   init_sql.sql
#
# Runs on any host (Ubuntu 24.04 included) because the container
# itself is Ubuntu 22.04, where apt-key still works for the
# ChirpStack v3 apt repository.

FROM ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive

# --- 1. System packages (mirrors RAK install.sh apt-get line) ---
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        ca-certificates curl gnupg supervisor \
        mosquitto mosquitto-clients \
        redis-server redis-tools \
        postgresql postgresql-contrib \
        apt-transport-https dirmngr \
        sudo procps iproute2 iputils-ping \
        net-tools less vim-tiny jq \
    && rm -rf /var/lib/apt/lists/*

# --- 2. ChirpStack v3 repository (apt-key still works on 22.04) ---
RUN apt-key adv --keyserver keyserver.ubuntu.com --recv-keys 1CE2AFD36DBCCA00 && \
    echo "deb https://artifacts.chirpstack.io/packages/3.x/deb stable main" \
        > /etc/apt/sources.list.d/chirpstack.list && \
    apt-get update && \
    apt-get install -y --no-install-recommends \
        chirpstack-network-server \
        chirpstack-gateway-bridge \
        chirpstack-application-server && \
    rm -rf /var/lib/apt/lists/* && \
    # The .deb post-install scripts auto-start services; stop them so
    # supervisord is the only process manager.
    service postgresql stop 2>/dev/null || true && \
    service redis-server stop   2>/dev/null || true && \
    service mosquitto stop      2>/dev/null || true

# --- 3. RAK-aligned config files ---
# Network-server: copy RAK's regional templates + activate as_923 as default
COPY chirpstack-network-server_conf/ /etc/chirpstack-network-server/
COPY chirpstack-network-server_conf/chirpstack-network-server.as_923.toml \
     /etc/chirpstack-network-server/chirpstack-network-server.toml

# Application-server: RAK's stock config
COPY chirpstack-application-server.toml \
     /etc/chirpstack-application-server/chirpstack-application-server.toml

# Gateway-bridge: AS923 topic prefix (RAK doesn't customize this)
COPY chirpstack-gateway-bridge.toml \
     /etc/chirpstack-gateway-bridge/chirpstack-gateway-bridge.toml

# RAK's init SQL (full pg_dump; some PG 12+ incompatibilities are
# expected but harmless — chirpstack binaries will auto-migrate).
COPY init_sql.sql /docker-entrypoint-initdb.d/01-init.sql

# --- 4. supervisord + mosquitto configs ---
COPY supervisord.conf /etc/supervisor/conf.d/chirpstack.conf
COPY mosquitto/mosquitto.conf /etc/mosquitto/mosquitto.conf

# --- 5. Entrypoint ---
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

# --- 6. Persistence for postgres data ---
VOLUME ["/var/lib/postgresql/14/main"]

# --- 7. Expose ports ---
# 8080  = ChirpStack Application Server UI
# 1700/UDP = ChirpStack Gateway Bridge (Semtech UDP)
# 1883  = Mosquitto MQTT
EXPOSE 8080 1700/UDP 1883

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["supervisord", "-n", "-c", "/etc/supervisor/supervisord.conf"]
