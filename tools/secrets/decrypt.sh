#!/usr/bin/env bash
# Decrypt tools/secrets/paper.env.enc and print as shell exports.
#
# Usage:
#   eval "$(tools/secrets/decrypt.sh)"
#
# Requires SOPS_AGE_KEY_FILE to point at an age private key listed as
# a recipient in .sops.yaml, or for the key to live at the sops default
# (~/.config/sops/age/keys.txt).

set -euo pipefail

cd "$(dirname "$0")/../.."

ENC=tools/secrets/paper.env.enc

if [[ ! -f "$ENC" ]]; then
  echo "error: $ENC not found" >&2
  exit 1
fi

# Decrypt to stdout as KEY=VALUE lines, prefix each with `export ` so
# `eval` picks them up. Comments and blanks are dropped.
sops --decrypt --input-type dotenv --output-type dotenv "$ENC" \
  | grep -E '^[A-Za-z_][A-Za-z0-9_]*=' \
  | sed 's/^/export /'
