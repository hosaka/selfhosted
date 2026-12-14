#!/usr/bin/env bash
# OpenTofu external key provider for the test state, the staged copy runs it in place of
# production's script. The passphrase is the test environment's own, made by `just test stage`.
set -euo pipefail

key=${TEST_OUT:?TEST_OUT must point at the test environment}/state.key
if [ ! -r "$key" ]; then
  echo "$key doesn't exist, run just test stage first" >&2
  exit 1
fi

echo '{"magic":"OpenTofu-External-Key-Provider","version":1}'

# null when OpenTofu only encrypts, the stored metadata when it also decrypts
input=$(cat)
passphrase=$(base64 -w0 <"$key")

if [ "$input" = null ]; then
  printf '{"keys":{"encryption_key":"%s"},"meta":{"external_data":{}}}\n' "$passphrase"
else
  printf '{"keys":{"encryption_key":"%s","decryption_key":"%s"},"meta":{"external_data":{}}}\n' \
    "$passphrase" "$passphrase"
fi
