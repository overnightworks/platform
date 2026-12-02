# Runbook: GPU runtime handler missing

Symptom: the Pod events of NVIDIA's device plugin in namespace `nvidia` name a missing runtime handler.
Impact: the node offers no `nvidia.com/gpu`, so no workload gets the card.

## Check

1. An agent: `mise exec -- tests/nvidia/restricted_pod_lists_the_card.sh`. It passes when the node offers
   `nvidia.com/gpu` 1 and a `restricted` Pod with the class and the limit lists exactly one card.

## Fix

`host/k3s/config.yaml` keeps `runtimes` disabled: k3s adds containerd's `nvidia` runtime only when it starts with
the NVIDIA container toolkit present.

1. The operator: `sudo systemctl restart k3s`, once. It does not touch Docker.
2. An agent: the check's step 1 again. It passes.

Rollback: none needed.

## Escalate

The check still fails after the restart:

1. An agent: `mise bootstrap packages status`. It names `nvidia-container-toolkit` as installed or missing. If it is
   missing, the operator runs `scripts/bootstrap_pc.sh --only files,packages` (never `--only packages` alone: a
   hand-written NVIDIA source that is still present breaks `apt-get update`), then the Fix's restart.
2. The toolkit is installed, but `nvidia-smi` prints no card: the driver is missing or not loaded. The operator runs
   `sudo ubuntu-drivers install` and reboots; the bootstrap does not install the driver.
