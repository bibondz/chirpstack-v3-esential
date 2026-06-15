# ChirpStack v3 Docker (RAK-aligned)

A single-container Docker image that replicates the
[RAKWireless/ChirpStack_on_Ubuntu](https://github.com/RAKWireless/ChirpStack_on_Ubuntu)
`install.sh` setup. **File layout and config files mirror the RAK repo 1:1** so anyone familiar with the RAK guide will recognize the structure.

## Quick install

### Linux / macOS / WSL2

```bash
git clone https://github.com/bibondz/chirpstack-v3-esential.git
cd chirpstack-v3-esential
sudo ./install.sh
```

### Windows + Docker Desktop

Open PowerShell **as Administrator**:

```powershell
git clone https://github.com/bibondz/chirpstack-v3-esential.git
cd chirpstack-v3-esential
powershell -ExecutionPolicy Bypass -File install.ps1
```

Or right-click `install.ps1` → Run with PowerShell (as Admin).

The installer handles:
- OS detection (Ubuntu / Debian / RHEL family / macOS / WSL2 / Windows)
- Docker + Compose plugin install (if missing)
- Files copy to `/opt/chirpstack` (Linux) or `C:\chirpstack` (Windows)
- Firewall ports open (ufw / firewalld / Windows Firewall)
- Image build + stack start
- Login info printout

To uninstall:
- Linux: `sudo ./uninstall.sh`
- Windows: `powershell -ExecutionPolicy Bypass -File uninstall.ps1`

## Why this image exists

The RAK install script targets Ubuntu 20.04 / 22.04. On **Ubuntu 24.04 LTS
the script breaks** because `apt-key` was removed in Debian 12 / Ubuntu 22.10+.

This image packages the exact same components (ChirpStack v3 + PostgreSQL
+ Redis + Mosquitto) as a Docker image so it runs unchanged on any host —
including Ubuntu 24.04.

## File layout (mirrors the RAK repo)

```
chirpstack-v3-docker/
├── install.sh                              # one-command installer (Linux/macOS/WSL2)
├── install.ps1                             # one-command installer (Windows + Docker Desktop)
├── uninstall.sh                            # clean removal (Linux/macOS/WSL2)
├── uninstall.ps1                           # clean removal (Windows)
├── Dockerfile
├── docker-compose.yml
├── entrypoint.sh                           # init postgres + run RAK init SQL
├── supervisord.conf                        # manages all services
├── mosquitto/mosquitto.conf
├── init_sql.sql                            # copied from RAK repo (full pg_dump)
├── chirpstack-application-server.toml      # copied from RAK repo
├── chirpstack-gateway-bridge.toml          # our default (AS923 topic prefix)
├── chirpstack-network-server_conf/         # copied from RAK repo
│   ├── chirpstack-network-server.as_923.toml        ← active default
│   ├── chirpstack-network-server.au_915_928.toml
│   ├── chirpstack-network-server.cn_470_510.toml
│   ├── chirpstack-network-server.cn_779_787.toml
│   ├── chirpstack-network-server.eu_433.toml
│   ├── chirpstack-network-server.eu_863_870.toml
│   ├── chirpstack-network-server.in_865_867.toml
│   ├── chirpstack-network-server.kr_920_923.toml
│   ├── chirpstack-network-server.ru_864_870.toml
│   └── chirpstack-network-server.us_902_928.toml
└── README.md
```

## What's inside

- **Base:** Ubuntu 22.04 (so `apt-key` still works inside the container)
- **ChirpStack v3** (from `artifacts.chirpstack.io/packages/3.x/deb`)
  - `chirpstack-network-server`
  - `chirpstack-application-server`
  - `chirpstack-gateway-bridge`
- **PostgreSQL 14** with `pg_trgm` and `hstore` extensions
- **Redis** (system package)
- **Mosquitto 2** (system package)
- **supervisord** managing all services inside the container
- **RAK's `init_sql.sql`** applied on first start (best effort)

## Quick start

```bash
cd chirpstack-v3-docker
docker compose up -d --build
docker compose logs -f chirpstack
```

Then open **http://localhost:8080** — login `admin` / `admin` (change it immediately).

Point your LoRa gateway's Semtech UDP packet forwarder at `host:1700`.

## Region (active: AS923-1)

The image activates `chirpstack-network-server.as_923.toml` as the
default `chirpstack-network-server.toml`. ChirpStack's AS923 band name
internally is `AS_923` (with underscore), which is what RAK's config
uses — so it works out of the box.

To switch region, copy a different regional template over the active config:

```bash
# Example: switch to US915
docker compose exec chirpstack cp \
  /etc/chirpstack-network-server/chirpstack-network-server.us_902_928.toml \
  /etc/chirpstack-network-server/chirpstack-network-server.toml
docker compose restart chirpstack

# Then update the gateway-bridge topic prefix to match (us915_0/, etc.)
```

The `chirpstack-gateway-bridge.toml` topic prefix (`as923/` by default)
must match the network server's region.

## Caveats — read before going to production

- **ChirpStack v3 is upstream EOL.** New security patches and features go to v4.
- **Default password:** `admin` / `admin` and `dbpassword` are for dev/test only.
- **Mosquitto** allows anonymous access on port 1883.
- **`init_sql.sql`** is a pg_dump from Raspbian PG 11. On PG 14 it will
  print a few warnings (e.g. `default_with_oids` is gone in PG 12+); the
  chirpstack binaries then auto-apply any missing migrations on first start.
- **`apt-key`** is used inside the container (Ubuntu 22.04 still has it).

## Customizing configs

To override at runtime, mount your own files (paths mirror the RAK repo):

```yaml
# docker-compose.override.yml
services:
  chirpstack:
    volumes:
      - ./chirpstack-network-server_conf:/etc/chirpstack-network-server:ro
      - ./chirpstack-application-server.toml:/etc/chirpstack-application-server/chirpstack-application-server.toml:ro
      - ./chirpstack-gateway-bridge.toml:/etc/chirpstack-gateway-bridge/chirpstack-gateway-bridge.toml:ro
```

Then `docker compose restart chirpstack`.

## Troubleshooting

### `pg_ctl: could not start server` on startup

The PostgreSQL data volume is in a bad state. The container will now
print the actual postgres log on failure (look for `BEGIN pg-init.log`
in the docker logs output).

**Fix:** wipe the volume and restart with force-reinit:

```bash
docker compose down -v
docker compose up -d --build
```

If it still fails, the new entrypoint will show the postgres log so we
can see the actual error.

### ChirpStack services start but UI shows connection error

`docker compose logs chirpstack | grep -E 'error|ERROR'` to see what
chirpstack-network-server / chirpstack-application-server is complaining about. Common causes: postgres not ready yet (wait ~30s), wrong dsn, port conflict.
