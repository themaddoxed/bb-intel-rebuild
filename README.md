# BB Intel rebuild — signed updater (r2 candidate)

Unofficial x86_64 builds from the upstream stable desktop tags.

## Candidate, not ready for production
The r2 branch tests a separate Ed25519-signed update channel. The existing r1
release remains the stable/manual channel until the r2 macOS transaction tests,
packaged smoke and a real migration on an Intel Mac all pass. Do not install
branch test artifacts as production updates: they use an ephemeral public key
when repository signing is not configured.

The initial r2 install must be done manually. Future updates are checked by BB,
downloaded and staged in a private directory next to `bb.app`, after verification
of the signed manifest, exact version, Intel architecture, size and SHA-256.
The independent Swift helper waits for BB to exit; on the next normal quit or
Relaunch it exchanges the app bundles and launches through LaunchServices.
A readiness marker from the new BB workspace and a short stability interval are
required. If startup fails and the replacement can be stopped, it restores the
previous bundle; if it cannot safely stop the process, it preserves both bundles
and logs the situation. The failed version is suppressed. No sudo, Gatekeeper
changes or removal of quarantine attributes. System launch approval can still
be required.

Supported install paths: `/Applications/bb.app` and
`~/Applications/bb.app` with writable parent directories. Other installs fall
back to a manual DMG. The helper does not change agent data; it rolls back the
application bundle, NOT database migrations. Back up the BB data before the
first r2 test. The retained backup and logs live in the hidden transaction
directory next to the app. They consume additional disk space.

## One-time key setup (only after CI test review)
On the owner's Mac, with GitHub CLI authenticated and Node installed, run
`bash scripts/setup-update-signing.sh` from this branch checkout.
This generates an Ed25519 pair locally, stores the private key in a private
directory, and sends it directly to the GitHub Actions secret
`BB_INTEL_UPDATE_PRIVATE_KEY`; the public key is stored in the repository
variable `BB_INTEL_UPDATE_PUBLIC_KEY`. Keep a secure backup of the private key.
Never paste it into a chat or commit it. Do not rotate these keys without
planning a manual reinstall of the new trust anchor.
Only the publish job sees the private key; the build receives the public key.

The branch workflow will not publish. When the production workflow is merged
to the default branch after approval and keys exist, the r2 release is signed
and the update manifest uploaded with the tested DMG.
