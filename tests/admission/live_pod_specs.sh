# shellcheck shell=bash
# Sourced by the cells of tests/admission, after tests/failure.sh, with the working directory at the repository root.
# The owner of what the cluster runs: the objects of every Flux Kustomization's inventory, the Pod spec of each, the
# images of each spec, the image references of the env values of ci.yml and of the cells in tests/flux/parts.yaml, and the
# reference grammar that tells an image from any other string.

owner="${GITHUB_REPOSITORY_OWNER,,}"

CI_WORKFLOW=.github/workflows/ci.yml
CELL_PARTS_FILE=tests/flux/parts.yaml
# Separates the fields of the records the functions print; unlike a tab, `read` keeps an empty field before it.
FIELD_SEPARATOR=$'\x1f'

# The reference grammar of distribution/reference; names and digests are matched against the lowercased string.
DOMAIN_COMPONENT='[a-z0-9]([a-z0-9-]*[a-z0-9])?'
DOMAIN="(${DOMAIN_COMPONENT}(\\.${DOMAIN_COMPONENT})*|\\[[0-9a-f:]+\\])(:[0-9]+)?"
PATH_COMPONENT='[a-z0-9]+((\.|_|__|-+)[a-z0-9]+)*'
NAME_PATTERN="^(${DOMAIN}/)?${PATH_COMPONENT}(/${PATH_COMPONENT})*\$"
TAG_PATTERN='^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$'
DIGEST_PATTERN='^[a-z][a-z0-9]*([-_+.][a-z][a-z0-9]*)*:[0-9a-f]{32,}$'

# The jq definition of where each kind that runs Pods holds its Pod spec, keyed by apiVersion and kind; pod_spec_path
# is that path, and no output for any other kind.
POD_SPEC_PATH='def pod_spec_paths: {"v1 Pod": "spec", "v1 PodTemplate": "template.spec",
  "v1 ReplicationController": "spec.template.spec", "apps/v1 ReplicaSet": "spec.template.spec",
  "apps/v1 Deployment": "spec.template.spec", "apps/v1 StatefulSet": "spec.template.spec",
  "apps/v1 DaemonSet": "spec.template.spec", "batch/v1 Job": "spec.template.spec",
  "batch/v1 CronJob": "spec.jobTemplate.spec.template.spec", "k8up.io/v1 PreBackupPod": "spec.pod.spec",
  "k8up.io/v1 PodConfig": "spec.template.spec"};
  def pod_spec_path: pod_spec_paths[(.apiVersion // "") + " " + (.kind // "")] | select(. != null) | split(".");'
# The id of every object of every inventory, split into its parts, but for the Secrets, which are never fetched, the
# CustomResourceDefinitions, whose schemas hold an image key each, and Flux's Kustomizations, which no cell judges as
# objects. The id is <namespace>_<name>_<group>_<kind>, a colon of the name written as two underscores.
INVENTORY_ENTRIES='[.items[].status.inventory.entries[]?.id
  | capture("^(?<namespace>[^_]*)_(?<name>.*)_(?<group>[^_]*)_(?<kind>[^_]*)$")
  | select(.kind != "Secret" and .kind != "CustomResourceDefinition"
    and ((.kind == "Kustomization" and .group == "kustomize.toolkit.fluxcd.io") | not))
  | .name |= gsub("__"; ":")] | unique'
# The fetched objects that an inventory holds, without their status and managed fields.
INVENTORIED_OBJECTS='($entries | map({key: (.group + "/" + .kind + "/" + .namespace + "/" + .name), value: true}) | from_entries) as $wanted
  | .items[]
  | select($wanted[((.apiVersion | split("/") | if length == 2 then .[0] else "" end) + "/" + .kind + "/"
    + (.metadata.namespace // "") + "/" + .metadata.name)] // false)
  | del(.status, .metadata.managedFields)'
# The Pod spec of an object of a kind that runs Pods.
POD_SPECS="${POD_SPEC_PATH}
  . as \$object | pod_spec_path as \$at | \$object | getpath(\$at) as \$spec | select(\$spec != null)
  | {object: (.kind + \"/\" + (.metadata.namespace // \"\") + \"/\" + .metadata.name), namespace: (.metadata.namespace // \"\"),
    kind: .kind, spec: \$spec}"
# The jq definition spec_image_fields: field and image of every container, init container, ephemeral container and image
# volume of the Pod spec it is given that sets an image; a container of a k8up PodConfig sets none and runs the Job
# pod's.
SPEC_IMAGE_FIELDS='def spec_image_fields: . as $spec | (
    (("containers", "initContainers", "ephemeralContainers") as $list | ($spec[$list] // [])[] | select(has("image"))
      | [$list + "[" + (.name // "") + "].image", ((.image // "") | tostring)]),
    (($spec.volumes // [])[] | select(has("image"))
      | ["volumes[" + (.name // "") + "].image.reference", ((.image.reference // "") | tostring)]));'
# Object, namespace, field and image of every image of a Pod spec of pod_specs.
SPEC_IMAGES="${SPEC_IMAGE_FIELDS}"'
  . as $pod | .spec | spec_image_fields | [$pod.object, $pod.namespace, .[0], .[1]] | join("\u001f")'
# Field path and string value of every env entry of the workflow, of every job and of every step of every job, for the
# values without whitespace, which an image reference is.
WORKFLOW_ENV_VALUES='(["", .], ((.jobs // {}) | to_entries[] | .key as $job | (
    [".jobs." + $job, .value],
    ((.value.steps // [])[] | [".jobs." + $job + ".steps[" + (.name // "") + "]", .]))))
  | .[0] as $owner | (.[1].env // {}) | to_entries[] | select((.value | type) == "string" and (.value | test("^\\S+$")))
  | [$owner + ".env." + .key, .value] | join("\u001f")'

# Part, cell index, field path and string value of every env value of every cell of every part of the parts file, for the
# values without whitespace.
CELL_ENV_VALUES='to_entries[] | .key as $part | (.value.cells // []) | to_entries[] | .key as $index
  | (.value.env // {}) | to_entries[] | select((.value | type) == "string" and (.value | test("^\\S+$")))
  | [$part + ".cells[" + ($index | tostring) + "].env." + .key, .value] | join("\u001f")'

# inventory_objects: the objects of every Flux Kustomization's inventory, one JSON object per line. A cluster that holds
# no inventory fails.
inventory_objects() {
  local entries resources
  entries="$(kubectl get kustomizations.kustomize.toolkit.fluxcd.io --all-namespaces -o json | jq --compact-output "$INVENTORY_ENTRIES")"
  resources="$(jq --raw-output 'map(.kind + (if .group == "" then "" else "." + .group end)) | unique | join(",")' <<<"$entries")"
  [ -n "$resources" ] || fail "no Flux Kustomization holds an inventory"
  kubectl get "$resources" --all-namespaces -o json | jq --compact-output --argjson entries "$entries" "$INVENTORIED_OBJECTS"
}

# pod_specs: reads objects, one JSON object per line, and prints the Pod spec of each, as {object, namespace, kind, spec}.
pod_specs() {
  jq --compact-output "$POD_SPECS"
}

# spec_images: reads the output of pod_specs and prints each image as the fields object, namespace, field and image.
spec_images() {
  jq --raw-output "$SPEC_IMAGES"
}

# parse_host_qualified_reference <string>: sets reference_name, reference_tag and reference_digest by splitting it, then
# validates them. Returns 1 when it is no candidate (a whitespace-free string, no URL, with a registry host before its
# first slash) and 2 when a candidate breaks the reference grammar.
parse_host_qualified_reference() {
  local remainder="$1" last_component host has_digest=false has_tag=false
  reference_name="" reference_tag="" reference_digest=""
  if [[ ${remainder} == *@* ]]; then
    has_digest=true
    reference_digest="${remainder#*@}"
    remainder="${remainder%%@*}"
  fi
  last_component="${remainder##*/}"
  if [[ ${last_component} == *:* ]]; then
    has_tag=true
    reference_tag="${last_component##*:}"
    remainder="${remainder%:*}"
  fi
  reference_name="${remainder}"
  host="${reference_name%%/*}"
  [[ $1 != *[[:space:]]* && ! $1 =~ ^[A-Za-z][A-Za-z0-9+.-]*:// && ${reference_name} == */* &&
    (${host} == *.* || ${host} == *:* || ${host,,} == localhost) ]] || return 1
  [[ ${has_digest} == false || ${reference_digest,,} =~ ${DIGEST_PATTERN} ]] || return 2
  [[ ${has_tag} == false || ${reference_tag} =~ ${TAG_PATTERN} ]] || return 2
  [[ ${reference_name,,} =~ ${NAME_PATTERN} ]] || return 2
}

# in_app_namespace <repository>: whether it lies under the app namespace ghcr.io/<owner>/, in any case and with any port
# on the host, since each such spelling pulls from the same registry.
in_app_namespace() {
  [[ ${1,,} =~ ^ghcr\.io(:[0-9]+)?/${owner}/ ]]
}

# file_references <file> <jq filter>: the location and the value of each string the filter prints from the file read as
# JSON that is a host-qualified reference, separated by the field separator. A candidate that breaks the grammar is
# printed too, for the cell that judges it.
file_references() {
  local location value status
  while IFS="$FIELD_SEPARATOR" read -r location value; do
    status=0
    parse_host_qualified_reference "$value" || status=$?
    [ "$status" -eq 1 ] || printf '%s%s%s\n' "$1 ${location}" "$FIELD_SEPARATOR" "$value"
  done < <(yq --output-format json "$1" | jq --raw-output "$2")
}

# env_references: the location and the value of each env value of the CI workflow and of each cell of the parts file that
# is a host-qualified reference.
env_references() {
  file_references "$CI_WORKFLOW" "$WORKFLOW_ENV_VALUES"
  file_references "$CELL_PARTS_FILE" "$CELL_ENV_VALUES"
}

# tree_images <objects file>: the location and the image of every Pod spec of the objects and of every env reference of
# the CI workflow and the cells, separated by the field separator.
tree_images() {
  local object field image
  while IFS="$FIELD_SEPARATOR" read -r object _ field image; do
    printf '%s%s%s\n' "${object} ${field}" "$FIELD_SEPARATOR" "$image"
  done < <(pod_specs <"$1" | spec_images)
  env_references
}

# app_repositories <objects file>: the owner/repository of each app ref the tree holds, once.
app_repositories() {
  local location image repository
  while IFS="$FIELD_SEPARATOR" read -r location image; do
    [[ $image == "ghcr.io/${owner}/"* ]] || continue
    repository="${image#*/*/}"
    echo "${owner}/${repository%%[:@/]*}"
  done < <(tree_images "$1") | LC_ALL=C sort -u
}
