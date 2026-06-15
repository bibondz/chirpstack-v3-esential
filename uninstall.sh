#!/bin/bash
# ChirpStack v3 uninstaller
#
# Usage:
#   sudo ./uninstall.sh

set -e

INSTALL_DIR="${INSTALL_DIR:-/opt/chirpstack}"

if [ "$(id -u)" -ne 0 ]; then
    echo "Please run as root: sudo $0"
    exit 1
fi

cd "$INSTALL_DIR" || { echo "Not installed at $INSTALL_DIR"; exit 1; }

echo "Stopping services..."
docker compose down

echo
read -rp "Wipe database (ChirpStack data, devices, gateways)? [y/N] " ans
if [[ "$ans" =~ ^[Yy]$ ]]; then
    docker compose down -v
    echo "Data volume removed."
fi

echo
read -rp "Remove install directory $INSTALL_DIR? [y/N] " ans
if [[ "$ans" =~ ^[Yy]$ ]]; then
    rm -rf "$INSTALL_DIR"
    echo "Install directory removed."
else
    echo "Install directory kept at $INSTALL_DIR"
fi

echo
echo "Done."
echo "To reinstall later: cd $INSTALL_DIR && sudo ./install.sh"
