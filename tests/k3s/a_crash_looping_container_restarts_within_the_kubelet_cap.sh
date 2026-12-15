#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
node="$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')"
waiter=crash-loop-waiter
dependency=crash-loop-dependency

# Every deletion is attempted, whichever fails.
remove_objects() {
  local cell_status=$?
  delete_object delete pod "$waiter" "$dependency" --ignore-not-found --wait --timeout=2m
  delete_object delete service "$dependency" --ignore-not-found
  end_deletions "$cell_status"
}
trap remove_objects EXIT

# The kubelet runs with the cap the host file declares.
cap="$(seconds_of_timespan "$(yq '.crashLoopBackOff.maxContainerRestartPeriod' "$K3S_KUBELET_SOURCE")")"
reported="$(seconds_of_timespan "$(kubectl get --raw "/api/v1/nodes/$node/proxy/configz" |
  yq -p json '.kubeletconfig.crashLoopBackOff.maxContainerRestartPeriod')")"
[ "$reported" = "$cap" ] || fail "the kubelet caps the crash-loop back-off at ${reported}s, not the ${cap}s $K3S_KUBELET_SOURCE declares"
echo "the kubelet of $node caps the crash-loop back-off at ${reported}s, as $K3S_KUBELET_SOURCE declares"

# A container that exits while its dependency has no ready endpoint restarts within the bound after its last exit: one
# and a half caps for the kubelet's jitter, and a start margin. The default back-off doubles from 10 s up to the
# kubelet's own maximum, so the first restart n whose default gap exceeds that bound tells a capped kubelet from an
# uncapped one; a cap at or above the default maximum leaves no such restart.
default_maximum_gap=300
start_margin=10
bound=$((cap * 3 / 2 + start_margin))
discriminating=2
default_gap=10
total_default_gaps=10
while [ "$default_gap" -le "$bound" ]; do
  [ "$default_gap" -lt "$default_maximum_gap" ] ||
    fail "no restart tells the ${cap}s cap from the kubelet's default: its gaps stop at ${default_maximum_gap}s, within the ${bound}s bound"
  discriminating=$((discriminating + 1))
  default_gap=$((default_gap * 2 > default_maximum_gap ? default_maximum_gap : default_gap * 2))
  total_default_gaps=$((total_default_gaps + default_gap))
done
echo "restart $discriminating waits at least ${default_gap}s by default, more than the ${bound}s bound"

# The Pod's request to the Service fails while it has no endpoint, and the Pod exits 1; it turns Ready only once the
# request succeeds. Each run waits three seconds first, so that the status holds its start before its exit.
kubectl apply -f - <<'MANIFEST'
apiVersion: v1
kind: Service
metadata:
  name: crash-loop-dependency
spec:
  selector:
    app: crash-loop-dependency
  ports:
    - port: 8080
MANIFEST
yq '.spec.containers[0].image = strenv(CLIENT_IMAGE)' <<'MANIFEST' | kubectl apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: crash-loop-waiter
spec:
  automountServiceAccountToken: false
  containers:
    - name: waiter
      command:
        - sh
        - -c
        - sleep 3; curl --fail --silent --max-time 5 http://crash-loop-dependency:8080 || exit 1; touch /tmp/ready; sleep 86400
      readinessProbe:
        exec:
          command: [test, -e, /tmp/ready]
        periodSeconds: 1
MANIFEST

# An uncapped kubelet reaches the restart in 1.5 times the sum of its default gaps; the rest is the image's pull and the runs.
reach_timeout=$((total_default_gaps * 3 / 2 + discriminating * 10 + 120))
kubectl wait "pod/$waiter" --for=jsonpath='{.status.containerStatuses[0].restartCount}'="$discriminating" \
  --timeout="${reach_timeout}s"
kubectl wait "pod/$waiter" --for=jsonpath='{.status.containerStatuses[0].state.running.startedAt}' --timeout=30s
status="$(kubectl get "pod/$waiter" -o json)"
[ "$(yq -p json '.status.containerStatuses[0].restartCount' <<<"$status")" = "$discriminating" ] ||
  fail "the Pod restarted again before its status was read"
[ "$(yq -p json '.status.containerStatuses[0].ready' <<<"$status")" = false ] ||
  fail "the Pod was Ready while its dependency had no endpoint"
started="$(yq -p json '.status.containerStatuses[0].state.running.startedAt' <<<"$status")"
finished="$(yq -p json '.status.containerStatuses[0].lastState.terminated.finishedAt' <<<"$status")"
gap=$(($(date --date="$started" +%s) - $(date --date="$finished" +%s)))
[ "$gap" -le "$bound" ] ||
  fail "restart $discriminating came ${gap}s after the exit before it, over the ${bound}s bound the ${cap}s cap allows, against the default ${default_gap}s"
echo "restart $discriminating came ${gap}s after the exit before it, within ${bound}s, and the Pod was never Ready"

# The dependency answers; the Pod turns Ready within the same bound.
yq '.spec.containers[0].image = strenv(PROBE_IMAGE)' <<'MANIFEST' | kubectl apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: crash-loop-dependency
  labels:
    app: crash-loop-dependency
spec:
  automountServiceAccountToken: false
  containers:
    - name: dependency
      command: [sh, -c, 'echo ok > /tmp/index.html; exec httpd -f -p 8080 -h /tmp']
      readinessProbe:
        tcpSocket:
          port: 8080
        periodSeconds: 1
MANIFEST
kubectl wait "pod/$dependency" --for=condition=Ready --timeout=3m
answered=$SECONDS
kubectl wait "pod/$waiter" --for=condition=Ready --timeout="${bound}s" ||
  fail "the Pod was not Ready ${bound}s after its dependency answered"
echo "the Pod turned Ready $((SECONDS - answered))s after its dependency answered, within ${bound}s"
