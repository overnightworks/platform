#!/usr/bin/env bash
# The two image policies, probed by server-side dry-run: their settings, what each admits and refuses for the images the
# tree, ci.yml and the cells of tests/flux/parts.yaml hold, and the vendor list's filter on a throwaway copy of the first policy.
# Needs POLICY_FILE, VENDOR_LIST, ATTESTATION_POLICY_FILE, PROBE_NAMESPACE, FLUX_CONTROLLER and FLUX_COMPONENTS, and
# kubectl on the cluster.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=anonymous_reader.sh
source "$(dirname "${BASH_SOURCE[0]}")/anonymous_reader.sh"
# shellcheck source=live_pod_specs.sh
source "$(dirname "${BASH_SOURCE[0]}")/live_pod_specs.sh"
# The first policy's throwaway copy and its parameter, which the cell deletes on every exit.
filter_name="vendor-filter-probe"
objects="$(mktemp)"
remove_throwaway_policy() {
  delete_object delete validatingadmissionpolicybinding "$filter_name" --ignore-not-found
  delete_object delete validatingadmissionpolicy "$filter_name" --ignore-not-found
  delete_object --namespace kube-system delete configmap "$filter_name" --ignore-not-found
}
end_cell() {
  local cell_status=$?
  rm -f "$objects"
  remove_throwaway_policy
  end_deletions "$cell_status"
}
trap end_cell EXIT
# The policy with the vendor list as its parameter, and the system namespaces' policy without one.
policy="$(yq 'select(.kind == "ValidatingAdmissionPolicy" and .spec.paramKind != null) | .metadata.name' "$POLICY_FILE")"
binding="$(yq 'select(.kind == "ValidatingAdmissionPolicyBinding" and .spec.paramRef != null) | .metadata.name' "$POLICY_FILE")"
system_policy="$(yq 'select(.kind == "ValidatingAdmissionPolicy" and .spec.paramKind == null) | .metadata.name' "$POLICY_FILE")"
system_binding="$(yq 'select(.kind == "ValidatingAdmissionPolicyBinding" and .spec.paramRef == null) | .metadata.name' "$POLICY_FILE")"
# The resources of the first policy's rules, which the form rule judges.
matched_resources="$(yq eval-all --output-format json --indent 0 "[select(.kind == \"ValidatingAdmissionPolicy\" and .metadata.name == \"$policy\")
  | .spec.matchConstraints.resourceRules[].resources[]]" "$POLICY_FILE")"
vendor_list="$(yq '.metadata.namespace + "/" + .metadata.name' "$VENDOR_LIST")"
failure_policy="$(kubectl get validatingadmissionpolicy "$policy" -o jsonpath='{.spec.failurePolicy}')"
[ "$failure_policy" = Fail ] || fail "the policy $policy has failurePolicy '$failure_policy', not Fail"
settings="$(kubectl get validatingadmissionpolicybinding "$binding" -o jsonpath='{.spec.policyName}|{.spec.validationActions[*]}|{.spec.paramRef.namespace}/{.spec.paramRef.name}|{.spec.paramRef.parameterNotFoundAction}')"
[ "$settings" = "$policy|Deny|$vendor_list|Deny" ] ||
  fail "the binding $binding reads '$settings', not '$policy|Deny|$vendor_list|Deny'"
echo "$policy fails closed; $binding only denies, reads $vendor_list and denies without it"

# The system namespaces are exactly those the first policy leaves out, and nothing there reads the vendor list.
exempt=" $(kubectl get validatingadmissionpolicy "$policy" -o jsonpath='{.spec.matchConstraints.namespaceSelector.matchExpressions[?(@.operator=="NotIn")].values[*]}') "
settings="$(kubectl get validatingadmissionpolicy "$system_policy" -o jsonpath='{.spec.failurePolicy}|{.spec.paramKind}| {.spec.matchConstraints.namespaceSelector.matchExpressions[?(@.operator=="In")].values[*]} ')"
[ "$settings" = "Fail||$exempt" ] || fail "the policy $system_policy reads '$settings', not 'Fail||$exempt'"
settings="$(kubectl get validatingadmissionpolicybinding "$system_binding" -o jsonpath='{.spec.policyName}|{.spec.validationActions[*]}|{.spec.paramRef}')"
[ "$settings" = "$system_policy|Deny|" ] || fail "the binding $system_binding reads '$settings', not '$system_policy|Deny|'"
echo "$system_policy fails closed in the namespaces$exempt; $system_binding only denies and reads no parameter"
# Both policies find a Pod spec's images through the same first three variables.
shared_variables() {
  yq -o json -I 0 "select(.kind == \"ValidatingAdmissionPolicy\" and .metadata.name == \"$1\") | .spec.variables[0:3]" "$POLICY_FILE"
}
[ "$(shared_variables "$policy")" = "$(shared_variables "$system_policy")" ] ||
  fail "the first three variables of $system_policy differ from those of $policy"
# What flux-system admits follows the controllers the locked flux2 exports, which flux-system runs exactly.
mapfile -t controller_refs < <(flux install --export --components="$FLUX_COMPONENTS" |
  yq --no-doc 'select(.kind == "Deployment") | .spec.template.spec.containers[].image')
controller_repositories="$(printf '%s\n' "${controller_refs[@]%:*}" | sort -u)"
admitted_repositories="$(kubectl get validatingadmissionpolicy "$system_policy" \
  -o jsonpath='{.spec.variables[?(@.name=="controllerRepositories")].expression}' | grep -oE "'[^']+'" | tr -d "'" | sort -u)"
[ "$admitted_repositories" = "$controller_repositories" ] ||
  fail "$system_policy admits '${admitted_repositories//$'\n'/ }', not the controllers of flux install --export"
echo "$system_policy admits the ${#controller_refs[@]} controller repositories of flux install --export"
inventory_objects >"$objects"
live_controller_refs="$(pod_specs <"$objects" | spec_images | awk -F "$FIELD_SEPARATOR" '$2 == "flux-system" { print $4 }' | sort -u)"
[ "$live_controller_refs" = "$(printf '%s\n' "${controller_refs[@]}" | sort -u)" ] ||
  fail "flux-system runs '${live_controller_refs//$'\n'/ }', not the images of flux install --export"
echo "flux-system runs exactly the images of flux install --export"

attestation_policy="$(yq 'select(.kind == "ImageValidatingPolicy") | .metadata.name' "$ATTESTATION_POLICY_FILE")"
create_in() { kubectl --namespace "$1" create --dry-run=server -f -; }
# The admission a refusal came from: a Pod spec that no Pod of its workload ran, since it has no replica or runs on a
# schedule, may meet an admission other than the image rule.
refused_by() {
  case "$1" in
    *"ValidatingAdmissionPolicy '"*) echo "an image rule" ;;
    *"$attestation_policy"*) echo "the attestation policy" ;;
    *PodSecurity*) echo "Pod Security" ;;
    *RuntimeClass*) echo "a RuntimeClass" ;;
    *quota*) echo "a resource quota" ;;
    *) echo "an admission this cell does not name" ;;
  esac
}
admitted() {
  local what="$1" output
  shift
  output="$("$@" 2>&1)" || fail "$what was refused by $(refused_by "$output"): $output"
  echo "admitted: $what"
}
# refused <what> <text>... -- <command>...: the refusal names each of judged_by and each text.
judged_by=("$policy" digest)
refused() {
  local what="$1" texts=() text output
  shift
  while [ "$1" != -- ]; do texts+=("$1") && shift; done
  shift
  if output="$("$@" 2>&1)"; then fail "$what was admitted"; fi
  for text in "${judged_by[@]}" "${texts[@]}"; do
    [[ $output == *"$text"* ]] || fail "$what was refused without naming '$text': $output"
  done
  echo "refused: $what: $output"
}
# probe_object <kind> <name> <Pod spec fields>: a YAML flow mapping of that kind whose Pods have the fields.
probe_object() {
  local kind="$1" name="$2" spec="{$3}" template
  case "$kind" in Pod | Job | CronJob) spec="{restartPolicy: Never, $3}" ;; esac
  template="{metadata: {labels: {probe: $name}}, spec: $spec}"
  case "$kind" in
    Pod) echo "{apiVersion: v1, kind: Pod, metadata: {name: $name}, spec: $spec}" ;;
    ReplicationController) echo "{apiVersion: v1, kind: $kind, metadata: {name: $name}, spec: {selector: {probe: $name}, template: $template}}" ;;
    StatefulSet) echo "{apiVersion: apps/v1, kind: $kind, metadata: {name: $name}, spec: {serviceName: $name, selector: {matchLabels: {probe: $name}}, template: $template}}" ;;
    Deployment | DaemonSet | ReplicaSet) echo "{apiVersion: apps/v1, kind: $kind, metadata: {name: $name}, spec: {selector: {matchLabels: {probe: $name}}, template: $template}}" ;;
    Job) echo "{apiVersion: batch/v1, kind: Job, metadata: {name: $name}, spec: {template: $template}}" ;;
    CronJob) echo "{apiVersion: batch/v1, kind: CronJob, metadata: {name: $name}, spec: {schedule: '@daily', jobTemplate: {spec: {template: $template}}}}" ;;
  esac
}
one_container() { echo "containers: [{name: $1, image: '$2'}]"; }
# The fields Pod Security's restricted level asks of a container, for a Pod in a namespace that enforces it.
restricted_container() {
  echo "containers: [{name: $1, image: '$2', securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]},
    runAsNonRoot: true, runAsUser: 65534, seccompProfile: {type: RuntimeDefault}}}]"
}
template_containers='(.spec.template.spec.containers[], .spec.template.spec.initContainers[])'

# Each running workload's Pod template, copied from the live object under a new name; the probes after this
# loop build on the vendor refs among its images.
# The attestation policy's prefix is the one app refs share with the form rule's pattern; its name is what refuses a ref
# the form rule admits.
app_prefix="$(yq 'select(.kind == "ImageValidatingPolicy") | .spec.matchImageReferences[0].glob | sub("[*]$"; "")' "$ATTESTATION_POLICY_FILE")"
live_refs=() live_deployment="" live_pod=""
while IFS='|' read -r namespace workload; do
  [[ $exempt != *" $namespace "* ]] || continue
  [ -n "$live_deployment" ] || [[ $workload != Deployment/* ]] || live_deployment="$namespace|$workload"
  copy="$(kubectl --namespace "$namespace" get "$workload" -o yaml |
    yq '{"apiVersion": .apiVersion, "kind": .kind, "metadata": {"name": .metadata.name + "-probe"}, "spec": .spec}')"
  admitted "a copy of $namespace/$workload with its digests" create_in "$namespace" <<<"$copy"
  stripped="$(yq "$template_containers.image |= sub(\"@sha256:[0-9a-f]{64}\$\"; \"\")" <<<"$copy")"
  mapfile -t texts < <(yq "$template_containers | (.name, .image)" <<<"$stripped")
  refused "a copy of $namespace/$workload without its digests" "${texts[@]}" -- create_in "$namespace" <<<"$stripped"
  while IFS= read -r image; do
    [[ $image == "$app_prefix"* ]] || live_refs+=("$image")
  done < <(yq "$template_containers | .image" <<<"$copy")
done < <(kubectl get deployments,statefulsets,daemonsets --all-namespaces \
  -o jsonpath='{range .items[*]}{.metadata.namespace}|{.kind}/{.metadata.name}{"\n"}{end}')
[ -n "$live_deployment" ] || fail "no vendor Deployment runs outside the namespaces$exempt"
while IFS='|' read -r namespace pod; do
  [[ $exempt == *" $namespace "* ]] || { live_pod="$namespace|pod/$pod" && break; }
done < <(kubectl get pods --all-namespaces --field-selector=status.phase=Running \
  -o jsonpath='{range .items[*]}{.metadata.namespace}|{.metadata.name}{"\n"}{end}')
[ -n "$live_pod" ] || fail "no Pod runs outside the namespaces$exempt"

kubectl create namespace "$PROBE_NAMESPACE"
for namespace in "$PROBE_NAMESPACE" "${vendor_list%/*}"; do
  kubectl --namespace "$namespace" wait serviceaccount/default --for=create --timeout=1m
done
pod() { create_in "$PROBE_NAMESPACE" <<<"$(probe_object Pod probe "$(one_container app "$1")")"; }
# The probes after this loop build on its last live vendor ref, its repository and its digest.
for ref in "${live_refs[@]}"; do
  named="${ref%@*}" digest="${ref##*@}"
  repository="$named"
  [[ ${named##*/} != *:* ]] || repository="${named%:*}"
  admitted "$repository@$digest" pod "$repository@$digest"
  admitted "$repository:probe@$digest" pod "$repository:probe@$digest"
done

# Every Pod spec of the inventories that holds an app ref, or of a kind the form rule does not match, and every env
# reference of ci.yml and of the cells in tests/flux/parts.yaml, as a Pod, which the policies judge as they judge the Pods of a workload. The spec of an app ref
# goes without imagePullSecrets into its own namespace and is admitted on Kyverno's own credential; an anonymous reader
# gets no manifest of hopin's package first, so the credential is what admits.
hopin_image="$(kubectl --namespace hopin get deployment hopin -o jsonpath='{.spec.template.spec.containers[0].image}')"
hopin_repository="${hopin_image%%[:@]*}"
anonymous_reader_is_refused "$hopin_repository" "${hopin_image##*@}"
probed_specs=0
while IFS= read -r spec; do
  object="$(jq --raw-output .object <<<"$spec")" namespace="$(jq --raw-output .namespace <<<"$spec")"
  pod_copy="$(jq '{"apiVersion": "v1", "kind": "Pod", "metadata": {"name": "attested-probe"},
    "spec": (.spec | del(.imagePullSecrets) | .restartPolicy = "Never")}' <<<"$spec")"
  started="$(date +%s.%N)"
  admitted "a Pod built from $object without imagePullSecrets" create_in "$namespace" <<<"$pod_copy"
  echo "the call took $(awk -v end="$(date +%s.%N)" -v start="$started" 'BEGIN { printf "%.1f", end - start }') of the 30 seconds the webhook has"
  probed_specs=$((probed_specs + 1))
done < <(pod_specs <"$objects" | jq --compact-output --arg prefix "$app_prefix" --argjson matched "$matched_resources" \
  "$SPEC_IMAGE_FIELDS"'
  [.spec | spec_image_fields | .[1]] as $images | ((.kind | ascii_downcase) + "s") as $resource
  | select(($images | length > 0) and (($matched | index($resource) | not) or ($images | any(startswith($prefix)))))')
[ "$probed_specs" -gt 0 ] || fail "no Pod spec of the inventories holds an app ref or is of a kind the form rule does not match"
echo "$probed_specs Pod specs with app refs or of kinds the form rule does not match were admitted as Pods"
while IFS="$FIELD_SEPARATOR" read -r location reference; do
  admitted "$reference of $location" pod "$reference"
done < <(env_references)

generated_digest="sha256:$(openssl rand -hex 32)"
unlisted="docker.io/someone/hopin@$generated_digest"
app="${app_prefix}probe-app"
for image in "$unlisted" "${repository##*/}@$digest" "$repository:probe" "$repository:.probe@$digest" \
  "$app:v1.0.0" "$app@$generated_digest" "GHCR.io/${app#ghcr.io/}:v1.0.0@$generated_digest" \
  "quay.io/${app#ghcr.io/}:v1.0.0@$generated_digest"; do
  refused "$image" app "$image" -- pod "$image"
done
# A full app ref passes the form rule and meets the attestation policy, which has no attestor for this repository.
judged_by=("$attestation_policy")
refused "the full app ref $app:v1.0.0@$generated_digest" -- pod "$app:v1.0.0@$generated_digest"
judged_by=("$policy" digest)
refused "an init container running $unlisted" setup "$unlisted" -- create_in "$PROBE_NAMESPACE" \
  <<<"$(probe_object Pod probe "$(one_container app "$ref"), initContainers: [{name: setup, image: '$unlisted'}]")"
for kind in Pod Deployment StatefulSet DaemonSet ReplicaSet Job CronJob; do
  refused "a $kind running $unlisted" app "$unlisted" -- create_in "$PROBE_NAMESPACE" \
    <<<"$(probe_object "$kind" "${kind,,}-probe" "$(one_container app "$unlisted")")"
done
IFS='|' read -r namespace workload <<<"$live_deployment"
patch='[{"op": "replace", "path": "/spec/template/spec/containers/0/image", "value": "'"$unlisted"'"}]'
refused "$namespace/$workload patched to $unlisted" "$unlisted" -- \
  kubectl --namespace "$namespace" patch "$workload" --type=json --patch="$patch" --dry-run=server
IFS='|' read -r namespace pod <<<"$live_pod"
refused "$namespace/$pod patched in place to $unlisted" "$unlisted" -- \
  kubectl --namespace "$namespace" patch "$pod" --type=json --patch="${patch//template\/spec\//}" --dry-run=server

# The namespace of the vendor list admits listed vendor refs only.
refused "the full app ref in ${vendor_list%/*}" app "$app:v1.0.0@$generated_digest" -- create_in "${vendor_list%/*}" \
  <<<"$(probe_object Pod probe "$(restricted_container app "$app:v1.0.0@$generated_digest")")"
admitted "$ref in ${vendor_list%/*}" create_in "${vendor_list%/*}" <<<"$(probe_object Pod probe "$(restricted_container app "$ref")")"
kubectl delete namespace "$PROBE_NAMESPACE" --wait --timeout=2m

# The vendor list ignores every entry under the app namespace, in any case and with any port of the host: a throwaway
# copy of the first policy, limited to kube-system, where only the list admits, reads a list of its own that holds such
# entries and one vendor repository as the control. The copy changes the first policy's name, matchConstraints and paramRef.
filtered_entries=(ghcr.io/overnightworks/probe GHCR.io/overnightworks/probe ghcr.io:443/overnightworks/probe ghcr.io/OvernightWorks/probe)
control_repository=docker.io/library/busybox
kubectl --namespace kube-system create configmap "$filter_name" --from-literal=control="$control_repository" \
  --from-literal=bare="${filtered_entries[0]}" --from-literal=upper="${filtered_entries[1]}" \
  --from-literal=port="${filtered_entries[2]}" --from-literal=mixed="${filtered_entries[3]}"
{
  FILTER_NAME="$filter_name" yq 'select(.kind == "ValidatingAdmissionPolicy" and .spec.paramKind != null) | .metadata.name = strenv(FILTER_NAME)
    | .spec.matchConstraints.namespaceSelector = {"matchExpressions": [{"key": "kubernetes.io/metadata.name", "operator": "In", "values": ["kube-system"]}]}' "$POLICY_FILE"
  echo ---
  FILTER_NAME="$filter_name" yq 'select(.kind == "ValidatingAdmissionPolicyBinding" and .spec.paramRef != null) | .metadata.name = strenv(FILTER_NAME)
    | .spec.policyName = strenv(FILTER_NAME)
    | .spec.paramRef = {"name": strenv(FILTER_NAME), "namespace": "kube-system", "parameterNotFoundAction": "Deny"}' "$POLICY_FILE"
} | kubectl create -f -
kube_system_pod() { create_in kube-system <<<"$(probe_object Pod probe "$(one_container app "$1")")"; }
binding_refuses_the_unlisted() { ! kube_system_pod "$unlisted" >/dev/null 2>&1; }
until_true 60 "the throwaway binding $filter_name refuses an unlisted image in kube-system" binding_refuses_the_unlisted
admitted "$control_repository@$generated_digest, the control entry of the throwaway list" kube_system_pod "$control_repository@$generated_digest"
judged_by=("$filter_name" digest)
for entry in "${filtered_entries[@]}"; do
  refused "$entry@$generated_digest, an entry under the app namespace" app "$entry@$generated_digest" -- kube_system_pod "$entry@$generated_digest"
done
judged_by=("$policy" digest)
# The copy leaves before the next probes, since it judges every Pod and Deployment of kube-system until it is gone.
remove_throwaway_policy
binding_admits_the_unlisted() { kube_system_pod "$unlisted" >/dev/null 2>&1; }
until_true 60 "the throwaway binding $filter_name is gone and admits an unlisted image in kube-system" binding_admits_the_unlisted

# flux-system admits Flux's controller repositories by tag and nothing else.
judged_by=("$system_policy")
flux_pod() { create_in flux-system <<<"$(probe_object Pod probe "$(one_container manager "$1")")"; }
for controller in "${controller_refs[@]}"; do
  admitted "$controller in flux-system" flux_pod "$controller"
done
for image in "$unlisted" "${controller%/*}/helm-controller:${controller##*:}" "${controller%:*}" \
  "$app:v1.0.0@$generated_digest"; do
  refused "$image in flux-system" manager "$image" -- flux_pod "$image"
done
refused "an init container running $unlisted in flux-system" setup "$unlisted" -- create_in flux-system \
  <<<"$(probe_object Pod probe "$(one_container manager "$controller"), initContainers: [{name: setup, image: '$unlisted'}]")"
refused "a Deployment running $unlisted in flux-system" app "$unlisted" -- create_in flux-system \
  <<<"$(probe_object Deployment deployment-probe "$(one_container app "$unlisted")")"

# kube-system refuses what a Flux controller writes and leaves the rest, as k3s's own parts, unjudged.
for kind in Pod Deployment ReplicationController; do
  object="$(probe_object "$kind" "${kind,,}-probe" "$(one_container app "$unlisted")")"
  refused "a $kind in kube-system written as $FLUX_CONTROLLER" kube-system "$FLUX_CONTROLLER" -- \
    kubectl --as="$FLUX_CONTROLLER" --namespace kube-system create --dry-run=server -f - <<<"$object"
  admitted "a $kind in kube-system written as the job's user" create_in kube-system <<<"$object"
done
