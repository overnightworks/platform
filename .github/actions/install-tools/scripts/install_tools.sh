#!/bin/sh
# Runs scripts/bootstrap_pc.sh --only $PARTS in the checkout, up to three attempts: GitHub now and then answers a release
# asset with other bytes, mise's checksum check refuses them and another attempt fetches the asset again. An attempt that
# fails is named in a warning, and the third failure fails the step. Then puts mise's directory on the job's PATH.
set -eu

for attempt in 1 2 3; do
  if scripts/bootstrap_pc.sh --only "$PARTS"; then
    echo "$HOME/.local/bin" >>"$GITHUB_PATH"
    exit 0
  fi
  echo "::warning::Attempt $attempt of 3 to install the pinned tools ($PARTS) failed"
done
exit 1
