#!/bin/bash
# KIZARU STORE VPN: standard kernel BBR, no aggressive sysctl defaults.
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
exec python3 "$ROOT/Modules/network.py" fresh-kernel
