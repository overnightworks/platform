#!/usr/bin/env bash
# The command behind `mise run ghcr-pull:renew`, the one paste of keys:check's step for ghcr-pull: platform-secrets
# encrypts the new pull token, which it reads without echo, under the login gh is logged in as, and opens the pull
# request of the changed Secret. The token travels only through platform-secrets' own tasks.
set -euo pipefail
login="$(gh api user --jq .login)"
cd "$HOME/git/platform-secrets"
mise run secrets:put-registry ghcr.io "$login"
mise run secrets:pull-request "ghcr-pull renewed"
