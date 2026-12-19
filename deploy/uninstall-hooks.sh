#!/bin/bash
# Older installers ignore all arguments. Never invoke one for removal.
set -euo pipefail
installer="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/install-hooks.sh"
if ! grep -Fxq '# redroid-pve maintenance API 1' "$installer"; then
    echo 'Use install-hooks.sh and uninstall-hooks.sh from the same runtime bundle.' >&2
    exit 1
fi
exec bash "$installer" --uninstall "$@"
