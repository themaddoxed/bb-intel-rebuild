#!/bin/bash
# Run locally; never paste a private key into chat, source code or release assets.
set -euo pipefail
umask 077
repo=themaddoxed/bb-intel-rebuild
dir="$HOME/.config/bb-intel-update-signing"
mkdir -p "$dir"; chmod 700 "$dir"
gh auth status
if [[ ! -s "$dir/private.pem" ]]; then
  # Refuse to rotate an already configured key.
  if gh variable get BB_INTEL_UPDATE_PUBLIC_KEY -R "$repo" >/dev/null 2>&1; then
    echo 'A repository public key already exists. Recover its existing private key rather than rotating.' >&2
    exit 1
  fi
  node --input-type=module - "$dir" <<'JS'
import { generateKeyPairSync } from "node:crypto";
import { writeFileSync } from "node:fs";
const dir=process.argv[2], pair=generateKeyPairSync("ed25519");
writeFileSync(dir+"/private.pem",pair.privateKey.export({type:"pkcs8",format:"pem"}),{flag:"wx",mode:0o600});
writeFileSync(dir+"/public.pem",pair.publicKey.export({type:"spki",format:"pem"}),{flag:"wx",mode:0o644});
JS
fi
test -s "$dir/public.pem"
existing="$(gh variable get BB_INTEL_UPDATE_PUBLIC_KEY -R "$repo" 2>/dev/null || true)"
if [[ -n "$existing" && "$existing" != "$(cat "$dir/public.pem")" ]]; then
  echo 'Repository public key differs; refusing rotation.' >&2; exit 1
fi
gh secret set BB_INTEL_UPDATE_PRIVATE_KEY -R "$repo" < "$dir/private.pem"
gh variable set BB_INTEL_UPDATE_PUBLIC_KEY -R "$repo" --body "$(cat "$dir/public.pem")"
echo 'Signing configured. Back up the private key securely; it is required for future updates.'
