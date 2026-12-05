#!/bin/bash
# Emit recovery sources on stdout. Omit transient inputs and unstable CIFS directory
# metadata; tar recreates writable parents when extracting file/link entries.
set -euo pipefail
exec python3 "$(dirname "$0")/bundle.py"
