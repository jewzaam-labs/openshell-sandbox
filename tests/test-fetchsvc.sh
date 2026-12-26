#!/bin/bash
# Runs the fetch service's own no-network selfcheck: scheme and address
# refusals, that 100.64.0.0/10 is not refused, the connect-time rebinding refusal, and
# that an encoded newline in a URL cannot split an audit log line.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY=python3
command -v "$PY" >/dev/null 2>&1 || PY=python

"$PY" "$HERE/../fetchsvc/fetch_service.py" --selfcheck
echo "ok: fetchsvc selfcheck"
