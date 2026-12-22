#!/usr/bin/env bash
# Spec: OPS-61, OPS-62, OPS-63.
set -eo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
export PATH="$HOME/.local/bin:$PATH"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/bin" "$scratch/home"
# The fake kubectl answers each read from a file of the case's directory; a missing file is a failing read.
cat >"$scratch/bin/kubectl" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
  "get persistentvolumes -o json") file=persistentvolumes.json ;;
  "get pods --all-namespaces -o json") file=pods.json ;;
  "get configmap local-path-config --namespace local-path-storage -o json") file=provisioner.json ;;
  *) echo "unexpected kubectl $*" >&2; exit 2 ;;
esac
[ -r "$FAKE_CLUSTER/$file" ] || { echo "the server could not answer $file" >&2; exit 1; }
cat "$FAKE_CLUSTER/$file"
FAKE
chmod +x "$scratch/bin/kubectl"
keep_mise_directories

new_cluster() {
  local directory="$scratch/$1"
  mkdir -p "$directory"
  cat >"$directory/persistentvolumes.json" <<'JSON'
{"items": [
  {"spec": {"hostPath": {"path": "/srv/checkpoints"}}},
  {"spec": {"local": {"path": "/mnt/fast"}}},
  {"spec": {"hostPath": {"path": "/srv/checkpoints"}}},
  {"spec": {"nfs": {"path": "/not-a-host-path"}}}
]}
JSON
  cat >"$directory/pods.json" <<'JSON'
{"items": [
  {"spec": {"volumes": [{"name": "cache", "emptyDir": {}}, {"name": "logs", "hostPath": {"path": "/var/log/pods"}}]}},
  {"spec": {"containers": []}}
]}
JSON
  cat >"$directory/provisioner.json" <<'JSON'
{"data": {"config.json": "{\"nodePathMap\":[{\"node\":\"DEFAULT_PATH_FOR_NON_LISTED_NODES\",\"paths\":[\"/opt/local-path-provisioner\",\"/srv/checkpoints\"]}]}"}}
JSON
  echo "$directory"
}

# Stdout and stderr go to separate files, so that the case can judge each; the exit code is the command's.
# The command after the cluster is the one run; it defaults to the mise task.
run_host_paths() {
  local cluster="$1"
  shift
  local -a command=("$@")
  [ "${#command[@]}" -gt 0 ] || command=(mise run host:paths)
  set +e
  env "${mise_dirs[@]}" "PATH=$scratch/bin:$PATH" "HOME=$scratch/home" "FAKE_CLUSTER=$cluster" \
    MISE_DISABLE_TOOLS=kubectl,gh KUBECONFIG=/nonexistent \
    timeout --kill-after=5 60 "${command[@]}" >"$scratch/stdout" 2>"$scratch/stderr"
  exit_code=$?
  set -e
}

cluster="$(new_cluster full)"
for run in fresh repeated; do
  run_host_paths "$cluster"
  [ "$exit_code" = 0 ] || fail "$run: host:paths exited $exit_code: $(cat "$scratch/stderr")"
  expected="$(printf '%s\n' /mnt/fast /opt/local-path-provisioner /srv/checkpoints /var/lib/rancher/k3s /var/log/pods \
    "$scratch/home/.local/share/platform" | LC_ALL=C sort)"
  [ "$(cat "$scratch/stdout")" = "$expected" ] ||
    fail "$run: the list is not the sorted unique paths of the cluster and the PC's stores: $(cat "$scratch/stdout")"
done

# Each read that fails or yields nothing ends the command non-zero with the reason on stderr and no stdout.
for broken in persistentvolumes.json pods.json provisioner.json; do
  cluster="$(new_cluster "without-$broken")"
  rm "$cluster/$broken"
  run_host_paths "$cluster"
  [ "$exit_code" != 0 ] || fail "host:paths exited 0 without $broken"
  [ ! -s "$scratch/stdout" ] || fail "host:paths printed without $broken: $(cat "$scratch/stdout")"
  [ -s "$scratch/stderr" ] || fail "host:paths named no reason without $broken"
done
cluster="$(new_cluster empty)"
echo '{"items": []}' | tee "$cluster/persistentvolumes.json" >"$cluster/pods.json"
run_host_paths "$cluster"
[ "$exit_code" != 0 ] || fail "host:paths exited 0 on an empty cluster"
[ ! -s "$scratch/stdout" ] || fail "host:paths printed on an empty cluster: $(cat "$scratch/stdout")"
[ -s "$scratch/stderr" ] || fail "host:paths named no reason on an empty cluster"
cluster="$(new_cluster relative)"
echo '{"items": [{"spec": {"hostPath": {"path": "data"}}}]}' >"$cluster/persistentvolumes.json"
run_host_paths "$cluster"
[ "$exit_code" != 0 ] && [ ! -s "$scratch/stdout" ] || fail "host:paths accepted a relative path"
[ -s "$scratch/stderr" ] || fail "host:paths named no reason for a relative path"
# k3s's data directory is the one host/k3s/config.yaml sets, plain, quoted or with a comment, not its default.
tree="$scratch/tree"
mkdir -p "$tree/scripts" "$tree/host/k3s"
cp "$(dirname "${BASH_SOURCE[0]}")/../../scripts/host_paths.sh" "$(dirname "${BASH_SOURCE[0]}")/../../scripts/k3s_data_dir.sh" \
  "$tree/scripts/"
cluster="$(new_cluster configured)"
for case in 'data-dir: /srv/k3s-plain|/srv/k3s-plain' 'data-dir: "/srv/k3s-quoted"|/srv/k3s-quoted' \
  'data-dir: /srv/k3s-commented # moved|/srv/k3s-commented'; do
  line="${case%|*}"
  expected_dir="${case##*|}"
  printf 'write-kubeconfig-mode: "0644"\n%s\n' "$line" >"$tree/host/k3s/config.yaml"
  run_host_paths "$cluster" mise exec -- "$tree/scripts/host_paths.sh"
  [ "$exit_code" = 0 ] || fail "'$line': exited $exit_code: $(cat "$scratch/stderr")"
  grep -qxF "$expected_dir" "$scratch/stdout" || fail "'$line': $expected_dir is not listed: $(cat "$scratch/stdout")"
  ! grep -qxF /var/lib/rancher/k3s "$scratch/stdout" || fail "'$line': the default data directory is listed"
done
echo "host:paths listed the volumes, the Pod hostPaths, the provisioner roots and the PC's stores folded and sorted, twice, and failed whole on each broken read, an empty cluster and a relative path"
