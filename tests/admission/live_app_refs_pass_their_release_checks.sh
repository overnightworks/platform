#!/usr/bin/env bash
# Every distinct app ref of every Pod spec in the Flux inventories and of every env value of ci.yml and of the cells in
# tests/flux/parts.yaml passes its release checks: the tag v<version> of its repository names a commit, gh verifies an attestation of the ref's digest whose
# source digest is that commit, and every verified attestation's signer commit lies on quality's main. The cell is red
# on a vendor entry that no Pod spec or env value uses, on an object of a kind that runs no Pod and still carries an
# image key or a host-qualified reference, and on a ref that a committed layer holds and the overlay-patched cluster does
# not, and it proves each release check red by a probe that breaks it.
# Needs GITHUB_REPOSITORY_OWNER, GITHUB_SERVER_URL, GH_TOKEN, ATTESTATION_POLICY_FILE and VENDOR_LIST, a docker login to
# ghcr.io, the committed clusters/pc and kubectl on the cluster.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=live_pod_specs.sh
source "$(dirname "${BASH_SOURCE[0]}")/live_pod_specs.sh"
# shellcheck source=../../scripts/release_bump_patterns.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../scripts/release_bump_patterns.sh"
SHA256_DIGEST_PATTERN='^@sha256:[0-9a-f]{64}$'
# shellcheck source=../flux/render_layer.sh
source "$(dirname "${BASH_SOURCE[0]}")/../flux/render_layer.sh"
overlay_patched_layers="$(dirname "${BASH_SOURCE[0]}")/../flux/overlay_patched_layers.sh"

# An app's release is built and attested by quality's reusable workflow from the app's main, and the signer's commit must
# lie on quality's main. The variant image of a release (APP_IMAGE_VARIANT_SUFFIX) is checked against the same tag.
SIGNER_REPOSITORY_NAME="quality"
SIGNER_WORKFLOW=".github/workflows/image.yml"
SIGNER_BRANCH="main"
# The release checks the cell runs at once.
PARALLEL_CHECKS=6

policy() { yq "select(.kind == \"ImageValidatingPolicy\") | $1" "$ATTESTATION_POLICY_FILE"; }
# The one value every attestor of the policy holds for the expression $1, which prints a list.
the_one_value() {
  local values
  values="$(policy "[$1] | unique | .[]")"
  [ -n "$values" ] && [ "$(wc -l <<<"$values")" -eq 1 ] || fail "the policy $ATTESTATION_POLICY_FILE holds not exactly one value for $1: '${values//$'\n'/ }'"
  echo "$values"
}
# Passed although it is gh's default, so a changed default cannot loosen the check.
RELEASE_PREDICATE_TYPE="$(the_one_value '.spec.attestations[].intoto.type')"
RELEASE_OIDC_ISSUER="$(the_one_value '.spec.attestors[].cosign.keyless.identities[].issuer')"
RELEASE_SOURCE_REF="$(the_one_value '.spec.attestors[].cosign.keyless.additionalExtensions.githubWorkflowRef')"
subject="$(the_one_value '.spec.attestors[].cosign.keyless.identities[].subjectRegExp')"
sha="$(printf 'a%.0s' {1..40})"
grep -qE "$subject" <<<"https://github.com/$owner/$SIGNER_REPOSITORY_NAME/$SIGNER_WORKFLOW@$sha" ||
  fail "the subject '$subject' refuses quality's $SIGNER_WORKFLOW at a pinned SHA"
! grep -qE "$subject" <<<"https://github.com/$owner/$SIGNER_REPOSITORY_NAME/.github/workflows/other.yml@$sha" ||
  fail "the subject '$subject' admits another workflow file of quality"
! grep -qE "$subject" <<<"https://github.com/$owner/other/$SIGNER_WORKFLOW@$sha" || fail "the subject '$subject' admits another repository"
echo "the policy's issuer, subject, ref and predicate type are the ones the release checks pass to gh"

red_count=0
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
work_directory="$scratch/work"
mkdir "$work_directory"
declare -A app_reference_locations=() used_vendor_repositories=() live_images=()

report_red() {
  red_count=$((red_count + 1))
  echo "red: $1: '${2//$'\n'/\\n}': $3"
}

# Sets records to the fields the yq program $1 prints for the file $2, NUL-terminated; returns yq's failure.
read_records() {
  yq --no-doc --nul-output --output-format yaml "$1" "$2" >"${work_directory}/records" || return
  mapfile -d '' records <"${work_directory}/records"
}

# Prints the file $1 on one line.
one_line() {
  tr '\n' ' ' <"$1"
}

# Sets tag_commit to the commit the tag v$2 of the owner's repository $1 names, peeled when annotated. Returns 1 with
# release_failure set when git cannot list the tags or the tag is missing. ls-remote matches its patterns against the
# tail of each ref name, so only the two exact names count.
resolve_tag_commit() {
  local url="${GITHUB_SERVER_URL}/${owner}/$1" tag="refs/tags/v$2" object name direct="" peeled=""
  tag_commit=""
  if ! GIT_TERMINAL_PROMPT=0 git ls-remote "${url}" "${tag}" "${tag}^{}" >"${work_directory}/tags" \
    2>"${work_directory}/tag-errors"; then
    release_failure="git ls-remote ${url} failed: $(one_line "${work_directory}/tag-errors")"
    return 1
  fi
  while read -r object name; do
    case "${name}" in
      "${tag}") direct="${object}" ;;
      "${tag}^{}") peeled="${object}" ;;
    esac
  done <"${work_directory}/tags"
  tag_commit="${peeled:-${direct}}"
  [ -n "${tag_commit}" ] || { release_failure="the tag v$2 is missing in ${owner}/$1" && return 1; }
}

# Red unless the app ref $1, used at the locations $2, passes its release checks: its tag v<version> resolves to a
# commit, gh verifies an attestation of its digest from that commit through flags on fields the signer cannot forge
# (the attestations come from GitHub's API, and nothing is read from their statement), and every verified attestation's
# signer commit lies on quality's main.
check_app_release() {
  local image="$1" locations="$2" named="${1%@*}" repository version repository_name status signer index
  local signer_repository="${owner}/${SIGNER_REPOSITORY_NAME}" reds_before="${red_count}"
  repository="${named%:*}"
  read -r version _ < <(split_image_tag "${named##*:}")
  repository_name="${repository#*/*/}" repository_name="${repository_name%%/*}"
  if ! resolve_tag_commit "${repository_name}" "${version}"; then
    report_red "${locations}" "${image}" "${release_failure}"
    return
  fi
  # Every gh process rewrites its Sigstore TUF cache files in place on each start, even a fresh one, and a process that
  # reads one half written goes on without the Public Good verifier ("public good verifier is not available"). So no two
  # checks share a cache.
  if ! XDG_CACHE_HOME="${work_directory}/cache" gh attestation verify "oci://${repository}@${image#*@}" \
    --repo "${owner}/${repository_name}" \
    --signer-workflow "${signer_repository}/${SIGNER_WORKFLOW}" --source-digest "${tag_commit}" \
    --source-ref "${RELEASE_SOURCE_REF}" --predicate-type "${RELEASE_PREDICATE_TYPE}" \
    --cert-oidc-issuer "${RELEASE_OIDC_ISSUER}" --deny-self-hosted-runners \
    --format json >"${work_directory}/attestations.json" 2>"${work_directory}/attestation-errors"; then
    report_red "${locations}" "${image}" "no attestation verifies with the tag v${version}'s commit ${tag_commit} as source digest: $(one_line "${work_directory}/attestation-errors")"
    return
  fi
  read_records '.[] | (.verificationResult.signature.certificate.buildSignerDigest // "") | tostring' \
    "${work_directory}/attestations.json"
  [ "${#records[@]}" -gt 0 ] || report_red "${locations}" "${image}" "gh verified no attestation"
  for index in "${!records[@]}"; do
    signer="${records[index]}"
    if [[ ! ${signer} =~ ^[0-9a-f]{40}$ ]]; then
      report_red "${locations}" "${image}" "a verified attestation's signer digest '${signer}' is no commit"
    elif ! status="$(gh api "repos/${signer_repository}/compare/${signer}...${SIGNER_BRANCH}" --jq .status \
      2>"${work_directory}/compare-errors")"; then
      report_red "${locations}" "${image}" "the signer commit ${signer} could not be checked, as the lookup on ${signer_repository}'s ${SIGNER_BRANCH} failed: $(one_line "${work_directory}/compare-errors")"
    elif [ "${status}" != ahead ] && [ "${status}" != identical ]; then
      report_red "${locations}" "${image}" "the signer commit ${signer} is not on ${signer_repository}'s ${SIGNER_BRANCH}: ${status}"
    fi
  done
  [ "${red_count}" -eq "${reds_before}" ] || return 0
  echo "${image} at ${locations}: the tag v${version} of ${owner}/${repository_name} is commit ${tag_commit}, its attestation verifies, and the signer commits ${records[*]} are on ${signer_repository}'s ${SIGNER_BRANCH}"
}

# Sets used_vendor_repositories and app_reference_locations from the images of the tree: an app ref passes only as one
# full ref ghcr.io/<owner>/<repo>[/<name>]:<version>@sha256:<64 hex>; the form of every other ref is the policy's.
classify_images() {
  local location image named repository
  while IFS="$FIELD_SEPARATOR" read -r location image; do
    live_images["$image"]=live
    named="${image%@*}" repository="${image%@*}"
    [[ ${named##*/} != *:* ]] || repository="${named%:*}"
    if [ -z "$image" ]; then
      report_red "$location" "" "an empty image"
    elif in_app_namespace "$repository"; then
      if [[ ${repository} =~ ^ghcr\.io/${owner}/${PATH_COMPONENT}(/${PATH_COMPONENT})?$ && ${named} != "${repository}" &&
        ${named##*:} =~ ${TAG_PATTERN} && ${image#"${named}"} =~ ${SHA256_DIGEST_PATTERN} ]]; then
        app_reference_locations["$image"]+="${app_reference_locations[$image]:+; }$location"
      else
        report_red "$location" "$image" "not one full app ref ghcr.io/${owner}/<repo>[/<name>]:<version>@sha256:<64 hex>"
      fi
    else
      used_vendor_repositories["$repository"]=used
    fi
  done <"$1"
}

# Red: each entry of the vendor list file $1 that is no lowercase <registry>/<repository> without tag or digest, that
# repeats the repository of an earlier key, or that no image of the tree uses.
judge_vendor_entries() {
  local key repository status
  local -A key_of_repository=()
  while IFS="$FIELD_SEPARATOR" read -r key repository; do
    status=0
    parse_host_qualified_reference "$repository" || status=$?
    if [ "$status" -ne 0 ] || [ -n "${reference_tag}${reference_digest}" ] || [ "$repository" != "${repository,,}" ]; then
      report_red "$1 entry $key" "$repository" "a vendor entry that is no lowercase <registry>/<repository> without tag or digest"
    fi
    if [ -n "${key_of_repository[$repository]+listed}" ]; then
      report_red "$1 entry $key" "$repository" "a vendor repository listed under two keys, ${key_of_repository[$repository]} and $key"
    fi
    key_of_repository["$repository"]="$key"
    [ -n "${used_vendor_repositories[$repository]+used}" ] ||
      report_red "$1 entry $key" "$repository" "a vendor entry no Pod spec, ci.yml env value or parts.yaml cell env value uses"
  done < <(SEPARATOR="$FIELD_SEPARATOR" yq --no-doc '.data | to_entries[] | .key + strenv(SEPARATOR) + .value' "$1")
}

# Object, apiVersion, field path, value and key or candidate of what an object of a kind that runs no Pod holds that an
# image is: an image key, or a string the grammar has to confirm as a host-qualified reference.
UNKNOWN_KIND_TRIGGERS="${POD_SPEC_PATH}
  select(pod_spec_paths[(.apiVersion // \"\") + \" \" + (.kind // \"\")] == null)
  | (.kind + \"/\" + (.metadata.namespace // \"\") + \"/\" + .metadata.name) as \$object | .apiVersion as \$api_version | . as \$root | (
    (path(.. | select(type == \"object\" and has(\"image\"))) as \$at
      | [\$object, \$api_version, (\$at | map(tostring) | join(\".\")) + \".image\",
        (\$root | getpath(\$at + [\"image\"]) | if type == \"string\" then . else \"\" end), \"key\"]),
    (path(.. | select(type == \"string\" and test(\"^((?i:localhost)|[^/ ]*[.:][^/ ]*)/[^ ]*[:@][^ /]*\$\"))) as \$at
      | [\$object, \$api_version, (\$at | map(tostring) | join(\".\")), (\$root | getpath(\$at)), \"candidate\"])
  ) | join(\"\\u001f\")"

# Red: every object of the file $1, one JSON object per line, of a kind that runs no Pod and carries an image key or a
# host-qualified reference, once per object.
judge_unknown_kinds() {
  local object api_version field value trigger
  local -A judged_objects=()
  while IFS="$FIELD_SEPARATOR" read -r object api_version field value trigger; do
    [ -z "${judged_objects[$object]+judged}" ] || continue
    if [ "$trigger" = candidate ]; then
      parse_host_qualified_reference "$value" && [ -n "${reference_tag}${reference_digest}" ] || continue
    fi
    judged_objects["$object"]=judged
    report_red "$object $field" "$value" "a kind whose image the cells do not know (${api_version})"
  done < <(jq --raw-output "$UNKNOWN_KIND_TRIGGERS" "$1")
}

# Red: each image of an overlay-patched layer's committed build that no live Pod spec holds, since the overlay replaced
# what the cluster runs there and the other checks judge only what runs.
judge_patched_layers() {
  local layer layer_file path object field image render_status layer_records
  layer_records="$("$overlay_patched_layers")"
  [ -n "$layer_records" ] || fail "the applied root patches no layer"
  while read -r layer layer_file; do
    path="$(LAYER="$layer" yq 'select(.kind == "Kustomization" and .metadata.name == strenv(LAYER)) | .spec.path' "$layer_file")"
    render_status=0
    render_layer "$path" "$scratch/committed.yaml" >"$scratch/render-reason" || render_status=$?
    [ "$render_status" -eq 0 ] || fail "the layer $layer ($path) does not render as Flux renders it: $(cat "$scratch/render-reason")"
    yq --output-format json --indent 0 --no-doc '.' "$scratch/committed.yaml" >"$scratch/committed.jsonl"
    while IFS="$FIELD_SEPARATOR" read -r object _ field image; do
      [ -n "${live_images[$image]+live}" ] ||
        report_red "layer $layer (${path#./}) $object $field" "$image" "an image of the committed build that no live Pod spec holds, since the overlay patches the layer"
    done < <(pod_specs <"$scratch/committed.jsonl" | spec_images)
  done <<<"$layer_records"
}

# check_app_release's run for the app ref number $1, $2 and $3 as it takes them, in a directory and a log of its own and
# with the number of its reds as its status: the checks run side by side.
run_check() {
  local number="$1"
  red_count=0
  work_directory="$scratch/check-$number"
  mkdir "$work_directory"
  {
    check_app_release "$2" "$3"
    echo "$red_count" >"$scratch/check-$number.reds"
  } >"$scratch/check-$number.log" 2>&1
}

# expect_red_record <description> <text> <command>...: the command, run in a subshell that sets up one scenario, prints a
# red record that holds the text; else the cell fails.
expect_red_record() {
  local description="$1" text="$2" output
  shift 2
  output="$(work_directory="$(mktemp -d "$scratch/probe.XXXXXX")" && "$@" 2>&1)" || true
  [[ $output == *"red: "*"$text"* ]] || fail "the probe '$description' printed '${output:-nothing}', not a red record with '$text'"
  echo "the probe '$description' is red: $(grep -m 1 'red: ' <<<"$output")"
}

# The scenarios of the probes; each runs in the subshell of expect_red_record, so what it sets reaches no later check.
# $probe_ref is a live app ref, $probe_name and $probe_version its repository and version.
tag_at_another_commit() {
  local directory="$scratch/remotes/${owner}/${probe_name}"
  git init --quiet "$directory"
  git -C "$directory" -c user.name=probe -c user.email=probe@invalid commit --quiet --allow-empty --message probe
  case "$1" in
    lightweight) git -C "$directory" tag "v${probe_version}" ;;
    annotated) git -C "$directory" -c user.name=probe -c user.email=probe@invalid tag --annotate --message probe "v${probe_version}" ;;
  esac
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.file://$scratch/remotes/.insteadOf" GIT_CONFIG_VALUE_0="${GITHUB_SERVER_URL}/"
  check_app_release "$probe_ref" probe
}
digest_of_another_app() { check_app_release "${probe_ref%@*}@${other_digest}" probe; }
source_ref_other_than_main() { RELEASE_SOURCE_REF=refs/heads/not-main; check_app_release "$probe_ref" probe; }
made_up_signer() { SIGNER_WORKFLOW=.github/workflows/made-up.yml; check_app_release "$probe_ref" probe; }
# Runs the release checks with gh's lookup of the signer commit answered by the command $@.
signer_lookup_answers() {
  local answer=("$@")
  gh() { if [ "$1" = api ]; then "${answer[@]}"; else command gh "$@"; fi; }
  check_app_release "$probe_ref" probe
}
failing_lookup() { echo "gh: diff temporarily unavailable (HTTP 500)" >&2; return 1; }
vendor_list_with_entry() {
  KEY="$1" VALUE="$2" yq '.data[strenv(KEY)] = strenv(VALUE)' "$VENDOR_LIST" >"$scratch/vendors-with-entry.yaml"
  judge_vendor_entries "$scratch/vendors-with-entry.yaml"
}
unknown_kind_with_an_image_key() {
  printf '%s\n' '{"apiVersion": "example.com/v1", "kind": "Foo", "metadata": {"name": "probe", "namespace": "probe"}, "spec": {"template": {"image": "x"}}}' >"$scratch/foo.jsonl"
  judge_unknown_kinds "$scratch/foo.jsonl"
}
unknown_kind_with_a_host_qualified_ref() {
  printf '%s\n' '{"apiVersion": "example.com/v1", "kind": "Foo", "metadata": {"name": "probe", "namespace": "probe"}, "data": {"ref": "docker.io/library/busybox:1.38.0"}}' >"$scratch/foo.jsonl"
  judge_unknown_kinds "$scratch/foo.jsonl"
}

inventory_objects >"$scratch/objects.jsonl"
tree_images "$scratch/objects.jsonl" >"$scratch/images.records"
classify_images "$scratch/images.records"
judge_vendor_entries "$VENDOR_LIST"
judge_unknown_kinds "$scratch/objects.jsonl"
judge_patched_layers
[ "${#app_reference_locations[@]}" -gt 0 ] || fail "the tree holds no app ref"
mapfile -t app_references < <(printf '%s\n' "${!app_reference_locations[@]}" | sort)

number=0
for image in "${app_references[@]}"; do
  number=$((number + 1))
  while [ "$(jobs -rp | wc -l)" -ge "$PARALLEL_CHECKS" ]; do wait -n || true; done
  run_check "$number" "$image" "${app_reference_locations[$image]}" &
done
wait || true
released_count=0
for ((number = 1; number <= ${#app_references[@]}; number++)); do
  cat "$scratch/check-$number.log"
  reds="$(cat "$scratch/check-$number.reds" 2>/dev/null || echo 1)"
  if [ "$reds" -eq 0 ]; then
    released_count=$((released_count + 1))
  else
    red_count=$((red_count + reds))
  fi
done
echo "${#app_references[@]} distinct full app refs, ${released_count} pass their release checks, in ${SECONDS} seconds"

# The probes: each release check turns red when its input is wrong, on the first ref and, for the digest, one of another app.
probe_ref="${app_references[0]}"
probe_named="${probe_ref%@*}"
probe_name="${probe_named#ghcr.io/"${owner}"/}" probe_name="${probe_name%%[/:]*}"
read -r probe_version _ < <(split_image_tag "${probe_named##*:}")
other_digest=""
for image in "${app_references[@]}"; do
  [[ $image == "ghcr.io/${owner}/${probe_name}"[/:]* ]] || { other_digest="${image#*@}" && break; }
done
[ -n "$other_digest" ] || fail "the tree holds app refs of one repository only, so no digest of another app is at hand"
expect_red_record "a missing tag" "is missing in ${owner}/${probe_name}" tag_at_another_commit absent
expect_red_record "a lightweight tag at another commit" "no attestation verifies" tag_at_another_commit lightweight
expect_red_record "an annotated tag at another commit" "no attestation verifies" tag_at_another_commit annotated
expect_red_record "another app's digest" "no attestation verifies" digest_of_another_app
expect_red_record "a source ref other than main" "no attestation verifies" source_ref_other_than_main
expect_red_record "a made-up signer" "no attestation verifies" made_up_signer
expect_red_record "a failed signer lookup" "the lookup on ${owner}/${SIGNER_REPOSITORY_NAME}'s ${SIGNER_BRANCH} failed: gh: diff temporarily unavailable (HTTP 500)" \
  signer_lookup_answers failing_lookup
expect_red_record "a signer commit that is not on the branch" "is not on ${owner}/${SIGNER_REPOSITORY_NAME}'s ${SIGNER_BRANCH}: diverged" \
  signer_lookup_answers echo diverged
expect_red_record "an unused vendor entry" "a vendor entry no Pod spec" vendor_list_with_entry unused-probe docker.io/library/unused-probe
expect_red_record "a vendor repository under two keys" "listed under two keys" \
  vendor_list_with_entry repeat-probe "$(yq --no-doc '.data | to_entries | .[0].value' "$VENDOR_LIST")"
expect_red_record "a vendor entry without a registry" "is no lowercase <registry>/<repository>" vendor_list_with_entry no-registry-probe nginx
expect_red_record "a vendor entry in mixed case" "is no lowercase <registry>/<repository>" \
  vendor_list_with_entry mixed-case-probe Docker.io/library/Probe
expect_red_record "a vendor entry with a digest" "is no lowercase <registry>/<repository>" \
  vendor_list_with_entry digest-probe "docker.io/library/probe@sha256:$(printf 'a%.0s' {1..64})"
expect_red_record "an unknown kind with an image key" "a kind whose image the cells do not know" unknown_kind_with_an_image_key
expect_red_record "an unknown kind with a host-qualified ref" "a kind whose image the cells do not know" unknown_kind_with_a_host_qualified_ref

[ "$red_count" -eq 0 ] || fail "${red_count} red records"
echo "no red record"
