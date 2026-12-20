#!/bin/sh
set -eu
cd "$(dirname "$0")"
umask 077
case "$(uname -m)" in
  arm64|aarch64) arch=arm64 ;;
  x86_64|amd64) arch=amd64 ;;
  *) echo "Use Docker Compose with a local build for this CPU." >&2; exit 2 ;;
esac
os=$(uname -s | tr '[:upper:]' '[:lower:]')
bin="./bin/bc-server-$os-$arch"
if [ ! -x "$bin" ];then
  command -v go >/dev/null || { echo "Install Go 1.25+ or use the compiled package." >&2; exit 2; }
  mkdir -p bin
  CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o "$bin" .
fi
if [ ! -f .env ];then "$bin" init; echo 'Created .env with private keys.';fi
case "${1:-init}" in
  init) ;;
  native)
    while IFS= read -r row || [ -n "$row" ]; do
      case "$row" in BC_*=*) export "$row";; esac
    done <.env
    exec "$bin" ;;
  docker)
    if [ -f "images/bc-server-$arch.tar.gz" ];then
      docker load -i "images/bc-server-$arch.tar.gz"
      docker compose up -d --no-build --pull never
    else
      docker compose up -d --build
    fi ;;
  *) echo "Usage: ./setup.sh [init|native|docker]" >&2;exit 2 ;;
esac
