#!/usr/bin/env bash
# presentator's web, as the layer applied it, has every replica Ready, and a rollout restart keeps every replica
# available in every status the Deployment reports from the restart's start to its end.
set -euo pipefail
"$(dirname "${BASH_SOURCE[0]}")/../rollout_keeps_every_replica.sh" presentator web
