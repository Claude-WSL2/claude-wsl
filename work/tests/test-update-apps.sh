#!/bin/bash
set -euo pipefail
exec bash "$(dirname "$0")/../../modules/app-maintenance/tests/update-apps.sh" "$@"
