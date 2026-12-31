#!/bin/bash
set -euo pipefail
exec bash "$(dirname "$0")/../../modules/input-method/tests/xfce.sh" "$@"
