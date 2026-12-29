#!/usr/bin/env bash
# Usage: tests/postgres/connections_stay_within_max_connections.sh <layer directory>...
# Needs kubectl and yq, and no cluster. Renders each layer directory (one namespace with its own Postgres) and judges
# that what can hold a connection to that Postgres at once fits: the sum over its Deployments and CronJobs that mount or
# read the Secret postgres of the pods they can have at once x connections per pod, plus the backup's dump and the
# connections of the role reader (the key connections of the generated ConfigMap postgres-roles), is at most max_connections less
# superuser_reserved_connections, both read from the Postgres StatefulSet's arguments. A Recreate Deployment has its
# replicas, since its old pods are gone before the new ones start. A RollingUpdate has 2 x replicas
# + the surge: a pod being stopped is no part of the surge and may hold its connections for as long as its stop takes,
# so every old pod may still be stopping while the surge pods run. Each surge pod also runs its migrate before its own
# pool opens, which adds 1 connection per surge pod where an init container mounts a volume that mounts the Secret
# postgres. A CronJob has its Job's parallelism (one unless set) of pods at once when its concurrencyPolicy is Forbid,
# since a failed pod has ended before its Job's retry starts, which a Job that retries (backoffLimit above 0; unset is 6)
# holds only with podReplacementPolicy Failed, and any other policy is a problem. A workload declares its connections per pod once: the pool and
# overflow its container sets (the process holds at most pool + overflow + 1, its init-time engines being the 1), or, where the app fixes them, the annotation
# below. The restore test restores into a throwaway server of its own and holds none. It then renders apps/songmaker
# and apps/personas with one value each changed to break exactly one rule, and fails unless the judgement names that
# rule; personas' mutants first set a per-pod count of their own.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"

[ $# -ge 1 ] || fail "usage: $0 <layer directory>..."
repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
declared_annotation=hallucinai.de/postgres-connections-per-pod
# pg_dump holds one connection: k8up's backup command and the files layer's PreBackupPod are the only dumps.
backup_connections=1
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# workloads <rendered>: one line per Deployment and CronJob: kind|name|replicas|strategy|surge|pool|overflow|declared|
# opens|migrates|backoff|replacement, where a CronJob's strategy is its concurrencyPolicy, backoff and replacement are
# its Job's backoffLimit (6 when unset) and podReplacementPolicy, opens is the number of its volumes that mount the
# Secret postgres plus its container environment variables that read it, and migrates the number of its init containers
# that mount one of those volumes.
workloads() {
  yq --no-doc 'select(.kind == "Deployment" or .kind == "CronJob") | (.spec.jobTemplate.spec.template.spec // .spec.template.spec) as $pod | [
    .kind,
    .metadata.name,
    .spec.replicas // .spec.jobTemplate.spec.parallelism // 1,
    .spec.strategy.type // .spec.concurrencyPolicy // (if .kind == "CronJob" then "Allow" else "RollingUpdate" end),
    .spec.strategy.rollingUpdate.maxSurge // "25%",
    [$pod.containers[].env[]? | select(.name == "DATABASE_POOL_SIZE") | .value][0] // "",
    [$pod.containers[].env[]? | select(.name == "DATABASE_MAX_OVERFLOW") | .value][0] // "",
    .metadata.annotations["'"$declared_annotation"'"] // "",
    ([$pod.volumes[]? | select(.secret.secretName == "postgres" or .projected.sources[]?.secret.name == "postgres")] | length) +
      ([$pod.containers[].env[]? | select(.valueFrom.secretKeyRef.name == "postgres")] | length),
    ([$pod.volumes[]? | select(.secret.secretName == "postgres" or .projected.sources[]?.secret.name == "postgres") | .name] as $postgres_volumes |
      [$pod.initContainers[]? | select(([.volumeMounts[]?.name] - ([.volumeMounts[]?.name] - $postgres_volumes)) | length > 0)] | length),
    .spec.jobTemplate.spec.backoffLimit // (if .kind == "CronJob" then 6 else "" end),
    .spec.jobTemplate.spec.podReplacementPolicy // ""
  ] | join("|")' "$1"
}

# server_limit <rendered> <setting>: the value the Postgres StatefulSet's arguments give the setting.
server_limit() {
  yq --no-doc 'select(.kind == "StatefulSet" and .metadata.name == "postgres") | .spec.template.spec.containers[] | select(.name == "postgres") | .args[]' "$1" |
    sed -n "s/^$2=//p"
}

reader_connections_selector='select(.kind == "ConfigMap" and (.metadata.name | test("^postgres-roles-"))) | .data.connections'
# reader_connections <rendered>: the connections the generated ConfigMap postgres-roles gives the role reader.
reader_connections() {
  yq --no-doc "$reader_connections_selector" "$1"
}

# judge <rendered>: prints one problem line for each breach and, last, one summary line for the render's namespace.
judge() {
  local rendered="$1" max reserved reader total=0 kind name replicas strategy surge pool overflow declared opens migrates backoff replacement per_pod pods migrate_connections namespace rows value
  namespace="$(yq --no-doc 'select(.kind == "StatefulSet" and .metadata.name == "postgres") | .metadata.namespace' "$rendered")"
  max="$(server_limit "$rendered" max_connections)"
  reserved="$(server_limit "$rendered" superuser_reserved_connections)"
  if [ -z "$max" ] || [ -z "$reserved" ]; then
    echo "problem: $namespace: the Postgres StatefulSet gives no max_connections and superuser_reserved_connections"
    return
  fi
  reader="$(reader_connections "$rendered")"
  if ! [[ $reader =~ ^(0|[1-9][0-9]*)$ ]]; then
    echo "problem: $namespace: the ConfigMap postgres-roles gives '$reader' connections to the role reader, not a non-negative integer"
    return
  fi
  rows="$(workloads "$rendered")" || {
    echo "problem: $namespace: the Deployments and CronJobs do not read from the render"
    return
  }
  while IFS='|' read -r kind name replicas strategy surge pool overflow declared opens migrates backoff replacement; do
    [ -n "$name" ] && [ "$opens" -gt 0 ] || continue
    for value in "$pool" "$overflow" "$declared"; do
      if [ -n "$value" ] && ! [[ $value =~ ^(0|[1-9][0-9]*)$ ]]; then
        echo "problem: $namespace: the $kind $name declares '$value' connections, not a non-negative integer"
        continue 2
      fi
    done
    if [ -n "$pool$overflow" ] && [ -n "$declared" ]; then
      echo "problem: $namespace: the $kind $name declares its connections twice, as a pool and as an annotation"
      continue
    elif [ -n "$pool" ] && [ -n "$overflow" ]; then
      per_pod=$((pool + overflow + 1))
    elif [ -n "$declared" ]; then
      per_pod="$declared"
    else
      echo "problem: $namespace: the $kind $name opens the Postgres and declares no connections per pod (DATABASE_POOL_SIZE with DATABASE_MAX_OVERFLOW, or $declared_annotation)"
      continue
    fi
    if [ "$kind" = CronJob ] && [ "$strategy" != Forbid ]; then
      echo "problem: $namespace: the CronJob $name has the concurrencyPolicy $strategy, so its runs may overlap and hold more connections than one pod's"
      continue
    elif [ "$kind" = CronJob ] && [ "$backoff" != 0 ] && [ "$replacement" != Failed ]; then
      echo "problem: $namespace: the CronJob $name retries (backoffLimit $backoff) without podReplacementPolicy Failed, so a retry may start while the failed pod still holds its connections"
      continue
    elif [ "$strategy" = Recreate ] || [ "$strategy" = Forbid ]; then
      pods="$replicas"
      migrate_connections=0
    else
      if [[ $surge == *% ]]; then
        surge=$(((replicas * ${surge%\%} + 99) / 100))
      fi
      pods=$((2 * replicas + surge))
      migrate_connections=$((surge * (migrates > 0 ? 1 : 0)))
    fi
    total=$((total + pods * per_pod + migrate_connections))
  done <<<"$rows"
  total=$((total + backup_connections + reader))
  if [ "$total" -gt $((max - reserved)) ]; then
    echo "problem: $namespace: up to $total connections (the workloads' pods, those still stopping and the surge's migrates included, the backup and the role reader) exceed max_connections $max less $reserved reserved"
  fi
  echo "$namespace: up to $total connections of $((max - reserved)) (max_connections $max, $reserved reserved)"
}

for directory in "$@"; do
  rendered="$work/$(basename "$directory").yaml"
  kubectl kustomize "$repository_root/$directory" >"$rendered" || fail "$directory does not render"
  verdict="$(judge "$rendered")"
  problems="$(grep '^problem: ' <<<"$verdict" || true)"
  [ -z "$problems" ] || fail "$directory: ${problems//$'\n'/; }"
  echo "$verdict"
done

# broken <layer directory> <expected problem text> <yq expression>: a copy of the render changed by the expression
# must make the judgement name the rule.
broken() {
  local directory="$1" mutated="$work/mutant.yaml"
  kubectl kustomize "$repository_root/$directory" | yq "$3" >"$mutated"
  expect_problem "$2" "$3 of $directory" judge "$mutated"
}
personas='select(.kind == "Deployment" and .metadata.name == "personas")'
web='select(.kind == "Deployment" and .metadata.name == "web")'
postgres='select(.kind == "StatefulSet" and .metadata.name == "postgres") | .spec.template.spec.containers[0]'
# personas' mutants judge it at a per-pod count of their own, so their limits hold whatever its release declares.
broken_personas() {
  broken apps/personas "$1" "($personas | .metadata.annotations.\"$declared_annotation\") = \"31\" | $2"
}
broken_personas "exceed max_connections" "($personas | .spec.replicas) = 3"
broken_personas "exceed max_connections" "($personas | .spec.strategy.rollingUpdate.maxSurge) = 4"
broken_personas "exceed max_connections" "($personas | .spec.strategy.rollingUpdate.maxSurge) = \"300%\""
broken_personas "declares no connections per pod" "del($personas | .metadata.annotations)"
broken_personas "exceed max_connections" "($postgres | .args[] | select(test(\"^max_connections=\"))) = \"max_connections=96\""
# The next two are max_connections values against the mutants' 159 connections: 100 leaves 97 slots, 62 short, and 161
# leaves 158, one connection short, so only the 161 mutant sits one connection beyond the budget.
broken_personas "exceed max_connections" "($postgres | .args[] | select(test(\"^max_connections=\"))) = \"max_connections=100\""
broken_personas "exceed max_connections" "($postgres | .args[] | select(test(\"^max_connections=\"))) = \"max_connections=161\""
broken_personas "exceed max_connections" "($postgres | .args[] | select(test(\"^superuser_reserved_connections=\"))) = \"superuser_reserved_connections=50\""
broken_personas "gives no max_connections" "del($postgres | .args)"
broken_personas "exceed max_connections" "($reader_connections_selector) = \"60\""
broken_personas "not a non-negative integer" "($reader_connections_selector) = \"2x\""
broken_personas "not a non-negative integer" "del($reader_connections_selector)"
broken apps/songmaker "exceed max_connections" "($web | .spec.template.spec.containers[0].env[] | select(.name == \"DATABASE_POOL_SIZE\") | .value) = \"250\""
broken apps/songmaker "declares no connections per pod" "del($web | .spec.template.spec.containers[0].env[] | select(.name == \"DATABASE_MAX_OVERFLOW\"))"
broken apps/songmaker "not a non-negative integer" "($web | .spec.template.spec.containers[0].env[] | select(.name == \"DATABASE_POOL_SIZE\") | .value) = \"5x\""
anchor='select(.kind == "CronJob" and .metadata.name == "anchor-evidence")'
broken apps/songmaker "exceed max_connections" "($anchor | .spec.jobTemplate.spec.template.spec.containers[0].env[] | select(.name == \"DATABASE_POOL_SIZE\") | .value) = \"250\""
broken apps/songmaker "declares no connections per pod" "del($anchor | .spec.jobTemplate.spec.template.spec.containers[0].env[] | select(.name == \"DATABASE_POOL_SIZE\"))"
broken apps/songmaker "concurrencyPolicy Allow" "del($anchor | .spec.concurrencyPolicy)"
broken apps/songmaker "without podReplacementPolicy Failed" "del($anchor | .spec.jobTemplate.spec.podReplacementPolicy)"
broken apps/songmaker "exceed max_connections" "($anchor | .spec.jobTemplate.spec.parallelism) = 10"
broken_personas "not a non-negative integer" "($personas | .metadata.annotations.\"$declared_annotation\") = \"31x\""
broken infrastructure/keycloak "declares no connections per pod" "del(select(.kind == \"Deployment\" and .metadata.name == \"keycloak\") | .metadata.annotations)"
broken apps/songmaker "declares its connections twice" "($web | .metadata.annotations.\"$declared_annotation\") = \"16\""
echo "every mutant of the connection budget is red"
