#!/bin/bash
# Entrypoint for ChirpStack v3 (RAK-aligned) all-in-one container.
#
# Uses pg_ctlcluster (the Ubuntu-native wrapper) instead of raw pg_ctl
# so we don't need to know the config file path — Debian/Ubuntu put
# postgresql.conf in /etc, not in the data dir.

set -e

PG_CLUSTER="14/main"
PG_DATA=/var/lib/postgresql/14/main
PG_USER=postgres

log() { echo "[entrypoint] $*"; }

# Wipe everything INSIDE the data dir (the dir itself is a Docker
# volume mount point and CANNOT be removed; only its contents can).
wipe_data_dir_contents() {
    if [ -d "$PG_DATA" ]; then
        find "$PG_DATA" -mindepth 1 -delete 2>/dev/null || true
    fi
}

# --- 0. Optional force-reinit (escape hatch) ---
# Wipes the cluster's data dir contents + /etc config. Use this to
# recover from auth-method mismatches, corrupt data dirs, or to switch
# from scram-sha-256 to md5 (PG 14 default vs RAK init_sql.sql format).
if [ "${FORCE_REINIT_POSTGRES:-false}" = "true" ]; then
    log "FORCE_REINIT_POSTGRES=true — wiping cluster"
    wipe_data_dir_contents
    rm -rf /etc/postgresql/${PG_CLUSTER%/*}/${PG_CLUSTER#*/} 2>/dev/null || true
fi

# --- 1. Initialize cluster if needed ---
if [ ! -s "$PG_DATA/PG_VERSION" ]; then
    log "Initializing PostgreSQL cluster $PG_CLUSTER ..."
    wipe_data_dir_contents
    chown -R "$PG_USER:$PG_USER" /var/lib/postgresql
    # pg_createcluster creates BOTH the data dir contents AND the
    # /etc config. The -- separates cluster opts.
    # Use --auth-host=md5 so TCP connections from chirpstack-* are
    # authenticated (default is trust, which would fail on a different host).
    pg_createcluster ${PG_CLUSTER%/*} ${PG_CLUSTER#*/} \
        -- --auth-local=trust --auth-host=md5

    # PG 14 defaults to scram-sha-256 password encryption which conflicts
    # with RAK init_sql.sql (which uses md5 password format). Force md5
    # so the password format matches end-to-end.
    echo "password_encryption = md5" \
        >> /etc/postgresql/${PG_CLUSTER%/*}/${PG_CLUSTER#*/}/postgresql.conf
    log "Cluster created with --auth-host=md5 and password_encryption=md5"
else
    log "PostgreSQL data directory already initialized."
    # Sanity check: detect broken state (PG_VERSION present but base/ missing)
    if [ ! -d "$PG_DATA/base" ]; then
        log "Data dir broken (PG_VERSION present, base/ missing). Wiping contents and reinit."
        wipe_data_dir_contents
        rm -rf /etc/postgresql/${PG_CLUSTER%/*}/${PG_CLUSTER#*/} 2>/dev/null || true
        chown -R "$PG_USER:$PG_USER" /var/lib/postgresql
        pg_createcluster ${PG_CLUSTER%/*} ${PG_CLUSTER#*/} \
            -- --auth-local=trust --auth-host=md5
        echo "password_encryption = md5" \
            >> /etc/postgresql/${PG_CLUSTER%/*}/${PG_CLUSTER#*/}/postgresql.conf
    fi
fi

# Always chown (Windows volume mounts may have wrong owner)
chown -R "$PG_USER:$PG_USER" /var/lib/postgresql

# --- 2. Start the cluster ---
log "Starting PostgreSQL cluster $PG_CLUSTER ..."
if ! pg_ctlcluster ${PG_CLUSTER%/*} ${PG_CLUSTER#*/} start; then
    log "PostgreSQL failed to start. Last log:"
    echo "---------- BEGIN pg log ----------"
    tail -50 /var/log/postgresql/*.log 2>/dev/null || echo "(no log file)"
    echo "---------- END pg log ----------"
    log "If the data dir is corrupt, restart with FORCE_REINIT_POSTGRES=true"
    log "  docker compose down"
    log "  \$env:FORCE_REINIT_POSTGRES = \"true\"   # PowerShell"
    log "  docker compose up -d --build"
    exit 1
fi

log "Waiting for PostgreSQL to be ready..."
for i in $(seq 1 30); do
    if su - "$PG_USER" -c "psql -c 'SELECT 1'" >/dev/null 2>&1; then
        log "PostgreSQL is ready."
        break
    fi
    sleep 1
done

# --- 3. Create roles and databases (idempotent) ---
log "Creating chirpstack roles and databases..."

create_role_if_missing() {
    local role="$1" password="$2"
    if ! su - "$PG_USER" -c "psql -tAc \"SELECT 1 FROM pg_roles WHERE rolname='$role'\"" | grep -q 1; then
        su - "$PG_USER" -c "psql -c \"CREATE ROLE $role WITH LOGIN PASSWORD '$password';\""
    fi
}

create_db_if_missing() {
    local db="$1" owner="$2"
    if ! su - "$PG_USER" -c "psql -tAc \"SELECT 1 FROM pg_database WHERE datname='$db'\"" | grep -q 1; then
        su - "$PG_USER" -c "psql -c \"CREATE DATABASE $db WITH OWNER $owner;\""
    fi
}

create_role_if_missing chirpstack_as dbpassword
create_role_if_missing chirpstack_ns dbpassword
create_db_if_missing    chirpstack_as chirpstack_as
create_db_if_missing    chirpstack_ns chirpstack_ns

# --- 4. Extensions (idempotent) ---
log "Installing PostgreSQL extensions..."
su - "$PG_USER" -c "psql chirpstack_as -c 'CREATE EXTENSION IF NOT EXISTS pg_trgm;'"  >/dev/null 2>&1 || true
su - "$PG_USER" -c "psql chirpstack_as -c 'CREATE EXTENSION IF NOT EXISTS hstore;'" >/dev/null 2>&1 || true

# --- 5. RAK's init SQL ---
INIT_SQL="/docker-entrypoint-initdb.d/01-init.sql"
if [ -f "$INIT_SQL" ]; then
    log "Applying RAK init_sql.sql (PG 14 differences logged but ignored)..."
    su - "$PG_USER" -c "psql -f $INIT_SQL" 2>&1 | tail -10 || true
fi

# --- 6. Stop cluster; supervisord will start it again ---
log "Stopping temporary PostgreSQL cluster..."
pg_ctlcluster ${PG_CLUSTER%/*} ${PG_CLUSTER#*/} stop || true

# --- 7. Hand off to CMD (supervisord) ---
log "Initialization complete. Starting supervisord..."
exec "$@"
