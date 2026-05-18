#!/usr/bin/env bash
# Encrypt tools/secrets/paper.env -> tools/secrets/paper.env.enc.
#
# Reads the plaintext paper.env (gitignored), encrypts it under the age
# recipients listed in .sops.yaml, writes paper.env.enc (committed),
# and shreds the plaintext.

set -euo pipefail

cd "$(dirname "$0")/../.."

SRC=tools/secrets/paper.env
DST=tools/secrets/paper.env.enc

if [[ ! -f "$SRC" ]]; then
  echo "error: $SRC not found" >&2
  echo "       copy tools/secrets/paper.env.example to $SRC and fill in real values first" >&2
  exit 1
fi

sops --encrypt --input-type dotenv --output-type dotenv "$SRC" > "$DST"
shred -u "$SRC" 2>/dev/null || rm -f "$SRC"

echo "wrote $DST"
echo "shredded $SRC"
