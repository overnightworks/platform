#!/usr/bin/env bash
# Cases 2 to 6 of the fresh-machine run: the operator's moves on the guest named by FRESH_MACHINE_NAME, played from the
# runner. The guest clones the candidate commit and runs scripts/bootstrap_pc.sh twice, each in a login through PAM that
# has its user manager. The first run must stop after bootstrap:docker-group. The throwaway age key stands in for his
# restore from the password manager, and the candidate overlay for his adding the deploy key at the moment the second
# run prints it. Every layer must then be Ready at the candidate, a plan of the bootstrap must find nothing to do, and
# the Postgres image the platform pins must answer and stop cleanly in the guest's Docker, with no process of it stacked.
# The cluster cells run on the runner, against the guest's API server through a tunnel over the VM agent to its loopback.
# Expects CANDIDATE_REVISION, CANDIDATE_BRANCH, CANDIDATE_SOURCE_PORT, CANDIDATE_BIND_ADDRESS, SECRETS_ARTIFACT_DIR,
# AGE_KEY_FILE, DUMMY_FILE, PROOF_SECRET_NAMESPACE, PROOF_SECRET_NAME, CLUSTER_NAME, GITHUB_REPOSITORY and RUNNER_TEMP,
# as the workflow's steps before it set them, and GITHUB_META_TOKEN, which the guest's shared runner address needs for
# GitHub's anonymous meta read; it also reads the stand-in's values of tests/flux/stand_in.vars.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=docker_default_label.sh
source "$(dirname "${BASH_SOURCE[0]}")/docker_default_label.sh"
: "${FRESH_MACHINE_NAME:?the lxc name of the guest}" "${CANDIDATE_REVISION:?}" "${AGE_KEY_FILE:?}" "${RUNNER_TEMP:?}"
: "${GITHUB_REPOSITORY:?}" "${CANDIDATE_BIND_ADDRESS:?}"
guest_user=ubuntu
api_port=6443
# bootstrap:secrets waits up to 15 minutes for the deploy key, and k3s's installer and Flux's first pulls come before it.
bootstrap_timeout_seconds=2400
cue_timeout_seconds=900
# Every layer Ready: the 4 GB scoring-worker image pull on the 4-vCPU guest takes 222 to 331 s, and the layers need more
# than 600 s when pulls run slow, so the bound is 1200 s.
all_layers_ready_timeout_seconds=1200
scratch="$RUNNER_TEMP/fresh-machine-driver"
mkdir "$scratch"
kubeconfig="$scratch/kubeconfig"
second_run_log="$scratch/second-run.log"

as_root_in_guest() { sudo lxc exec "$FRESH_MACHINE_NAME" --force-noninteractive -- "$@"; }
# su -l logs in through PAM as a desktop login does: the login gets its user manager and the groups the account holds now.
login_in_guest() { as_root_in_guest su -l "$guest_user" -c "$1"; }
bootstrap_in_guest() {
  # mise cuts a failure's text at the terminal's width, which a login without a terminal sets to 80.
  # The token travels on stdin, never in an argument: argv shows in /proc and in sudo's log.
  login_in_guest "read -r GITHUB_META_TOKEN; export GITHUB_META_TOKEN; cd ~/git/platform && COLUMNS=400 timeout --kill-after=30 $bootstrap_timeout_seconds scripts/bootstrap_pc.sh $*" <<<"${GITHUB_META_TOKEN-}"
}
lap_started=$SECONDS
lap() { echo "timing: $1 took $((SECONDS - lap_started)) s"; lap_started=$SECONDS; }

# What a killed or restarting Postgres leaves: the Pod's last state, exit code, restarts and events with their times, the
# container's logs from their first line (the postStart hook writes to PID 1's stderr) and its limits. A hook killed
# from outside, not failed, shows here as an exit code 137 and a FailedPostStartHook with no line from the hook.
print_postgres_evidence() {
  local -x KUBECONFIG="$kubeconfig"
  echo "::group::postgres-0 in hopin ($1)"
  kubectl --namespace hopin describe pod postgres-0 || true
  kubectl --namespace hopin get pod postgres-0 --output jsonpath='{.spec.containers[*].resources}{"\n"}' || true
  kubectl --namespace hopin logs postgres-0 --all-containers --timestamps || true
  kubectl --namespace hopin logs postgres-0 --all-containers --timestamps --previous || true
  # A signal between two processes of one user refused with "Permission denied" is a security module's or a seccomp's answer.
  as_root_in_guest sh -c 'uname -r; aa-status 2>&1 | head -5; dmesg | grep -i -E "apparmor|denied|audit" | tail -20' || true
  echo "::endgroup::"
}
# The guest's kernel and its AppArmor record, printed on every exit: how many stacked-profile conversions it logged and how
# many of them name docker-default, and how many signal or ptrace denials hit a container of containerd's profile and of
# Docker's. The guest counts, so that only five lines cross the VM agent; a count that cannot be read is named, never a failure of the run.
print_apparmor_counts() {
  local counts kernel stacking docker_stacking containerd_denials docker_denials
  if ! counts=$(as_root_in_guest sh -c 'uname -r
    log=$(journalctl -k --no-pager 2>/dev/null)
    [ -n "$log" ] || { journalctl -k --no-pager 2>&1 | tail -2; exit 1; }
    printf "%s\n" "$log" | grep -c "converted to stacking"
    printf "%s\n" "$log" | grep "converted to stacking" | grep -c docker-default
    for profile in cri-containerd docker-default; do
      printf "%s\n" "$log" | grep "apparmor=\"DENIED\"" | grep -E "operation=\"(signal|ptrace)\"" | grep -c "$profile"
    done
    true' 2>&1); then
    echo "apparmor evidence: the guest's kernel log could not be read"
    echo "${counts:-no output}" | tail -3
    return 0
  fi
  { read -r kernel; read -r stacking; read -r docker_stacking; read -r containerd_denials; read -r docker_denials; } <<<"$counts"
  echo "apparmor evidence: guest kernel $kernel; converted to stacking lines: $stacking, of them for docker-default: $docker_stacking; DENIED signal or ptrace lines for cri-containerd: $containerd_denials; for docker-default: $docker_denials"
}
tunnel_pid=""
tail_pid=""
evidence_pid=""
cleanup() {
  local status=$?
  if [ "$status" -ne 0 ] && [ -f "$kubeconfig" ]; then
    echo "::group::the cluster's state at the failure"
    KUBECONFIG="$kubeconfig" tests/flux/print_flux_state.sh || true
    print_postgres_evidence "at the failure" || true
    as_root_in_guest docker logs proof-postgres || true
    as_root_in_guest sh -c 'uptime; free --mebi; vmstat 1 5' || true
    echo "::endgroup::"
  fi
  print_apparmor_counts || true
  [ -z "$tail_pid" ] || kill "$tail_pid" 2>/dev/null || true
  [ -z "$evidence_pid" ] || kill "$evidence_pid" 2>/dev/null || true
  [ -z "$tunnel_pid" ] || kill "$tunnel_pid" 2>/dev/null || true
  tests/flux/stop_the_candidate_server.sh || true
  exit "$status"
}
trap cleanup EXIT

# The first move: a clone of the candidate at the checkout the live-check unit names.
for program in git curl sha256sum; do
  as_root_in_guest sh -c 'command -v "$1"' _ "$program" >/dev/null || fail "the guest lacks $program, which the bootstrap needs first"
done
login_in_guest "mkdir -p ~/git && git clone --quiet https://github.com/$GITHUB_REPOSITORY ~/git/platform &&
  git -C ~/git/platform checkout --quiet --detach $CANDIDATE_REVISION"
lap "the clone"

# Case 2: the first run, with no flags, stops after bootstrap:docker-group.
first_status=0
bootstrap_in_guest || first_status=$?
lap "the first run"
[ "$first_status" -ne 0 ] || fail "the first run ended 0, though the new login after bootstrap:docker-group is still owed"
{ members="$(as_root_in_guest getent group docker | cut --delimiter=: --fields=4)" &&
  grep --quiet --line-regexp "$guest_user" <<<"${members//,/$'\n'}"; } ||
  fail "the first run ended $first_status, and the group docker does not list $guest_user"
echo "the first run ended $first_status and the group docker lists $guest_user"

# The second move: the age key at the path secrets:key-file prints, mode 600 in a directory at 700.
key_path="$(login_in_guest 'cd ~/git/platform && ~/.local/bin/mise run secrets:key-file')"
login_in_guest "umask 077 && mkdir -p \"\$(dirname '$key_path')\" && chmod 700 \"\$(dirname '$key_path')\" && cat > '$key_path'" \
  <"$AGE_KEY_FILE"
login_in_guest "chmod 600 '$key_path'"

# Case 3: the second run, in a new login that holds the group, ends 0 and prints the deploy key once.
{ login_groups="$(login_in_guest 'id -nG')" && grep --quiet --line-regexp docker <<<"${login_groups// /$'\n'}"; } || fail "the new login does not list the group docker"
bootstrap_in_guest >"$second_run_log" 2>&1 &
second_run_pid=$!
tail --follow=name --retry "$second_run_log" 2>/dev/null &
tail_pid=$!
cue_deadline=$((SECONDS + cue_timeout_seconds))
until grep --quiet '^  Key:   ' "$second_run_log"; do
  kill -0 "$second_run_pid" 2>/dev/null || fail "the second run ended before it printed the deploy key"
  [ "$SECONDS" -lt "$cue_deadline" ] || fail "the second run printed no deploy key within $cue_timeout_seconds s"
  sleep 5
done
lap "the second run's start up to the deploy key"

# The cluster cells reach the guest's API server on the runner's loopback; nc -N ends a connection with its client.
as_root_in_guest cat /etc/rancher/k3s/k3s.yaml >"$kubeconfig"
export KUBECONFIG="$kubeconfig"
sudo apt-get install --yes --no-install-recommends socat >/dev/null
socat "TCP-LISTEN:$api_port,bind=127.0.0.1,fork,reuseaddr" \
  "EXEC:sudo lxc exec $FRESH_MACHINE_NAME --force-noninteractive -- nc -N 127.0.0.1 $api_port" &
tunnel_pid=$!
until_true 60 "the guest's API server answers through the tunnel" kubectl get --raw /livez

# The moment he would add the key on GitHub: Flux reads the job's stand-in and the candidate commit.
server_environment="$scratch/candidate-server.env"
: >"$server_environment"
GITHUB_ENV="$server_environment" tests/flux/serve_the_candidate_commit.sh
set -a
# shellcheck source=/dev/null
source "$server_environment"
set +a
# The fresh machine runs no tunnel stand-in, so no container trusts its authority.
WITHOUT_TUNNEL_STAND_IN=1 CLUSTER_PART=core tests/flux/reconcile_the_candidate_tree.sh >/dev/null
overlay_applied_at=$SECONDS
# One reading while the layers start, to set beside the one at a failure.
{ sleep 180; print_postgres_evidence "3 minutes after the overlay"; } &
evidence_pid=$!

second_status=0
wait "$second_run_pid" || second_status=$?
sleep 2
lap "the second run's rest"
[ "$second_status" -eq 0 ] || fail "the second run ended $second_status"
deploy_key_secret="$(yq 'select(.kind == "GitRepository" and .metadata.name == "platform-secrets") | .spec.secretRef.name' clusters/pc/secrets.yaml)"
public_key="$(kubectl --namespace flux-system get secret "$deploy_key_secret" --output jsonpath='{.data.identity\.pub}' | base64 --decode)"
[ -n "$public_key" ] || fail "the Secret $deploy_key_secret holds no public key"
[ "$(grep --count --fixed-strings -- "$public_key" "$second_run_log")" -eq 1 ] ||
  fail "the second run's output does not hold the public key of $deploy_key_secret exactly once"
echo "the second run ended 0 and printed the public key of $deploy_key_secret once, before the candidate was applied"

# Case 4: exactly the layers and the root exist, every one Ready at the candidate, and Flux decrypted the dummy.
expected_layers="$({ tests/flux/part_closure.sh --layers; echo flux-system; } | sort)"
existing_layers="$(kubectl get kustomizations.kustomize.toolkit.fluxcd.io --all-namespaces \
  --output jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' | sort)"
[ "$existing_layers" = "$expected_layers" ] || fail "the Kustomizations that exist differ from the layers and the root:
$(diff <(echo "$expected_layers") <(echo "$existing_layers") || true)"
echo "the Kustomizations that exist are the $(wc -l <<<"$expected_layers") layers and the root"
CLUSTER_PART=core ALL_LAYERS_READY_TIMEOUT_SECONDS="$all_layers_ready_timeout_seconds" \
  tests/flux/scoped_layers_reconcile_the_candidate.sh
tests/flux/flux_reconciled_the_candidate_and_decrypted_the_dummy.sh
lap "every layer's Ready"
echo "timing: from the overlay's apply to every layer Ready took $((SECONDS - overlay_applied_at)) s"

# Case 5: a plan of the bootstrap finds nothing to do, and coturn is installed with its service masked and no relay listening.
bootstrap_in_guest plan --detailed-exitcode
echo "plan --detailed-exitcode ended 0"
as_root_in_guest sh -c 'command -v turnserver' >/dev/null || fail "the guest lacks turnserver"
coturn_state="$(as_root_in_guest systemctl is-enabled coturn || true)"
[ "$coturn_state" = masked ] || fail "coturn.service is $coturn_state in the guest, not masked"
[ -z "$(as_root_in_guest ss --numeric --listening --tcp --udp --no-header 'sport = :3478')" ] || fail "something listens on 3478 in the guest"
echo "turnserver is installed, coturn.service is masked and nothing listens on 3478"
echo "the guest's login: $(login_in_guest "loginctl show-user $guest_user --property=Linger")"

# Case 6: the Postgres image the platform pins, run in the guest's Docker, answers and stops with the server's clean exit.
postgres_image="$(yq 'select(.kind == "StatefulSet") | .spec.template.spec.containers[] | select(.name == "postgres") | .image' infrastructure/postgres/postgres.yaml)"
[ -n "$postgres_image" ] || fail "infrastructure/postgres/postgres.yaml names no image for the container postgres"
as_root_in_guest docker pull --quiet "$postgres_image" >/dev/null
as_root_in_guest docker run --detach --name proof-postgres --env POSTGRES_HOST_AUTH_METHOD=trust "$postgres_image" >/dev/null
until_true 60 "the Postgres container answers pg_isready" as_root_in_guest docker exec proof-postgres pg_isready --quiet
# The container's first process takes its profile before runc drops privileges, a process of `docker exec` after it; each
# label is read from the guest's /proc as root. `cat` is the process the exec starts, so its own label is the exec's.
label_of_pid() { as_root_in_guest sh -c "tr -d '\\0' </proc/$1/attr/current"; }
first_pid="$(as_root_in_guest docker inspect --format '{{.State.Pid}}' proof-postgres)"
child_pid="$(as_root_in_guest pgrep --parent "$first_pid" | head -n 1)"
[ -n "$child_pid" ] || fail "the first process $first_pid of the Postgres container has no child"
first_label="$(label_of_pid "$first_pid")"
child_label="$(label_of_pid "$child_pid")"
exec_label="$(as_root_in_guest docker exec proof-postgres cat /proc/self/attr/current | tr -d '\0')"
echo "apparmor evidence: labels in the Postgres container: first process '$first_label', its child '$child_label', a process of docker exec '$exec_label'"
require_unstacked_docker_default "the container's first process" "$first_label"
require_unstacked_docker_default "a child of the container's first process" "$child_label"
require_unstacked_docker_default "a process started by docker exec" "$exec_label"
as_root_in_guest docker stop proof-postgres >/dev/null
postgres_exit_status="$(as_root_in_guest docker inspect --format '{{.State.ExitCode}}' proof-postgres)"
as_root_in_guest docker rm proof-postgres >/dev/null
[ "$postgres_exit_status" -eq 0 ] || fail "docker stop ended the Postgres container with exit status $postgres_exit_status, not the server's clean 0"
echo "the Postgres container of the pinned image answered pg_isready and docker stop ended it with exit status 0"
