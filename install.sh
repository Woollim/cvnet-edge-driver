#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage:
  ./install.sh --install                 Package, upload, and install on a hub
  ./install.sh --build-only <output.zip>  Create a local ZIP
  ./install.sh --help                     Show this help
USAGE
}

case "${1:-}" in
  --install)
    if [[ $# -ne 1 ]]; then usage >&2; exit 2; fi
    ;;
  --build-only)
    if [[ $# -ne 2 || -z "${2:-}" ]]; then usage >&2; exit 2; fi
    ;;
  -h|--help|"")
    usage
    exit 0
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac

if ! command -v smartthings >/dev/null 2>&1; then
  printf '%s\n' 'SmartThings CLI가 필요합니다. 설치 명령은 npm install -g @smartthings/cli 입니다.' >&2
  exit 1
fi

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
if [[ "$1" == --build-only ]]; then
  exec smartthings edge:drivers:package --build-only "$2" "$project_dir"
fi
exec smartthings edge:drivers:package --install "$project_dir"
