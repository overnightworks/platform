#!/usr/bin/env bash
# Run release-bump.yml's job compute and then its job publish, as yq reads them from the file, in the fixture world with
# fakes for gh and for the token action: a new release opens one pull request and the next release edits it; publish
# runs only for a bump and only on main, also when compute is red for one app, whose others it then publishes; a failed
# publish of one app leaves the others published and makes the run red. The cell also holds the protective limits:
# publish alone runs in the environment that src/opentofu/github declares and holds actions read alone, the key that
# release:create-app stores reaches only the token action's input, the token is for platform alone with contents and
# pull-requests write, no other action runs, and the artifact is read with the job's own token while every pull request
# call carries the App's.
# Usage: mise exec -- tests/release_bump/the_publishing_job_opens_one_pull_request_with_the_apps_token_on_main_alone.sh
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/world.sh"
source "$(dirname "${BASH_SOURCE[0]}")/job.sh"

workflow="${repository_root}/.github/workflows/release-bump.yml"
platform="file://${work}/remote/overnightworks/platform"
export FAKE_ARTIFACTS="${work}/artifacts"
export GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=overnightworks/platform
runs=0

# fake_step <step path> <uses> <script>: the compute job's two fakes, and the token action, whose token the cell names.
fake_step() {
  if [[ $2 == actions/create-github-app-token@* ]]; then
    context["steps.$(yq "$1.id" "${workflow}").outputs.token"]=fixture-app-token
    return 0
  fi
  fake_compute_step "${workflow}" "$1" "$2"
}

# job_runs <compute result> <bumps> <ref>: whether GitHub starts publish, read from the job's condition.
job_runs() {
  local condition
  condition="$(yq '.jobs.publish.if' "${workflow}")"
  condition="${condition#\$\{\{ }"
  condition="${condition% \}\}}"
  # GitHub adds success() to a condition that calls no status function.
  [[ ${condition} =~ (success|failure|always|cancelled)\(\) ]] || condition="success() && ${condition}"
  condition="${condition//'success()'/ "'$1'" == "'success'" }"
  condition="${condition//'always()'/ -n always }"
  condition="${condition//'cancelled()'/ -n "''" }"
  condition="${condition//needs.compute.outputs.bumps/"'$2'"}"
  condition="${condition//github.ref/"'$3'"}"
  eval "[[ ${condition} ]]"
}

# workflow_run: one run on main's tip; sets compute_status, publish_status (skipped when the job does not start) and
# publish_log.
workflow_run() {
  local directory="${work}/run-$((++runs))" result=success
  export GITHUB_RUN_ID="${runs}"
  GITHUB_SHA="$(git ls-remote "${platform}" refs/heads/main | cut -f1)"
  export GITHUB_SHA
  job_artifacts="${FAKE_ARTIFACTS}/${GITHUB_RUN_ID}"
  context=(["github.token"]=fixture-job-token)
  run_job_steps "${workflow}" .jobs.compute "${directory}/compute"
  compute_status="${job_status}"
  [ "${compute_status}" -eq 0 ] || result=failure
  context["steps.compute.outputs.bumps"]="$(sed -n 's/^bumps=//p' "${directory}/compute/outputs/compute")"
  publish_status=skipped publish_log=/dev/null
  if job_runs "${result}" "$(evaluate "$(yq '.jobs.compute.outputs.bumps' "${workflow}")")" refs/heads/main; then
    run_job_steps "${workflow}" .jobs.publish "${directory}/publish"
    publish_status="${job_status}" publish_log="${job_log}"
  fi
}
hopin_release() { app_release "$1" && registry_add ghcr.io/overnightworks/hopin "$1"; }
speech_bump() {
  speech_release "$1"
  registry_add ghcr.io/overnightworks/speech "$1"
  registry_add ghcr.io/overnightworks/speech "$1${APP_IMAGE_VARIANT_SUFFIX}"
}
# token_of <gh command>: the tokens the calls of that command carried.
token_of() { sed -n "s/^$1 //p" "${gh_state}/tokens" | sort -u; }

speech_release "${fixture_main_release}"

# A new release opens one pull request; the next one updates it.
hopin_release 2026.11.24.1
workflow_run
[ "${compute_status}" -eq 0 ] && [ "${publish_status}" = 0 ] || fail "a new release was not published (compute ${compute_status}, publish ${publish_status}): $(cat "${publish_log}")"
[ "$(own_open_pulls hopin)" = "hopin runs release 2026.11.24.1" ] || fail "the run did not open hopin's pull request: $(cat "${publish_log}")"
echo "a new release opens one pull request"
[ "$(token_of 'run download')" = fixture-job-token ] || fail "the artifact is not read with the job's own token"
for command in 'auth setup-git' 'pr list' 'pr create'; do
  [ "$(token_of "${command}")" = fixture-app-token ] || fail "gh ${command} does not carry the App's token"
done
echo "the artifact is read with the job's own token, and the pull request is opened with the App's"

hopin_release 2026.11.25.1
workflow_run
[ "${publish_status}" = 0 ] || fail "the second release was not published: $(cat "${publish_log}")"
[ "$(own_open_pulls hopin)" = "hopin runs release 2026.11.25.1" ] && [ "$(calls "${work}/gh-calls" 'pr create')" -eq 1 ] ||
  fail "the second release did not update the one pull request: $(cat "${work}/gh-calls")"
echo "a second release on the same pull request edits it"

# Without a bump the job does not start; it starts only on main, and also when compute is red for one app.
app_release 2026.11.26.1
workflow_run
[ "${compute_status}" -eq 0 ] && [ "${publish_status}" = skipped ] || fail "a run with no bump started publish: $(cat "${publish_log}")"
job_runs success true refs/heads/main || fail "a bump on main does not start publish"
job_runs failure true refs/heads/main || fail "a compute job that is red for one app keeps the others from publish"
! job_runs success false refs/heads/main || fail "publish starts without a bump"
! job_runs success true refs/heads/feature || fail "publish starts off main"
! job_runs success true refs/tags/v1 || fail "publish starts for a tag"
echo "publish starts only for a bump and only on main, also when compute is red"

unreadable_release 2026.11.27.1
registry_add ghcr.io/overnightworks/hopin 2026.11.27.1
speech_bump 2026.11.28.1
workflow_run
[ "${compute_status}" -ne 0 ] || fail "the fixture's failing app left compute green"
[ "${publish_status}" = 0 ] && [ "$(own_open_pulls speech)" = "speech runs release 2026.11.28.1" ] ||
  fail "speech was not published beside hopin's failed compute: $(cat "${publish_log}")"
echo "compute's failure for one app leaves the others published"

# The remote refuses hopin's branch, which comes first, and speech is still published.
printf '#!/usr/bin/env bash\n[ "$1" != refs/heads/release/hopin ]\n' >"${work}/remote/overnightworks/platform/hooks/update"
chmod +x "${work}/remote/overnightworks/platform/hooks/update"
hopin_release 2026.11.29.1
speech_bump 2026.11.29.1
workflow_run
[ "${publish_status}" != 0 ] && [ "${publish_status}" != skipped ] || fail "a failed publish left the job green: $(cat "${publish_log}")"
[ "$(own_open_pulls speech)" = "speech runs release 2026.11.29.1" ] || fail "hopin's failed publish stopped speech's: $(cat "${publish_log}")"
grep -q '^::error.*hopin' "${publish_log}" || fail "the failed publish of hopin is no error annotation: $(cat "${publish_log}")"
echo "one app's failed publish leaves the others published and makes the run red"

# The protective limits, on the workflow as it stands.
environment="$(sed -nE 's/^ *environment *= "([^"]+)"$/\1/p' "${repository_root}/src/opentofu/github/release_bump.tf")"
secret="$(sed -n 's/^secret=//p' "${repository_root}/scripts/release_bump_create_app.sh")"
[ -n "${environment}" ] && [ -n "${secret}" ] || fail "the cell reads no environment or secret name from their owners"
[ "$(yq '.jobs.publish.environment' "${workflow}")" = "${environment}" ] || fail "publish does not run in the environment ${environment}"
[ "$(yq -N '.jobs[] | select(has("environment")) | key' "${repository_root}"/.github/workflows/*.yml)" = publish ] ||
  fail "another job names an environment"
[ "$(yq '.jobs.publish.permissions | to_entries | map(.key + ":" + .value) | join(",")' "${workflow}")" = actions:read ] ||
  fail "publish holds more or less than actions read"
[ "$(yq '.jobs.publish.steps[] | select(has("uses")) | .uses' "${workflow}" | grep -cEv '^actions/create-github-app-token@[0-9a-f]{40}$')" -eq 0 ] ||
  fail "publish runs an action but the sha-pinned token action"
token_step='.jobs.publish.steps[] | select(has("uses"))'
[ "$(yq "[${token_step}] | length" "${workflow}")" -eq 1 ] || fail "publish does not have one token step"
[ "$(yq "${token_step}.with.private-key" "${workflow}")" = "\${{ secrets.${secret} }}" ] || fail "the token step does not take the key ${secret}"
[ "$(yq '[.. | select(tag == "!!str" and test("secrets"))] | length' "${workflow}")" -eq 1 ] || fail "a secret reaches more than the token step's input"
[ "$(yq "${token_step} | .with.owner + \"/\" + .with.repositories" "${workflow}")" = "${GITHUB_REPOSITORY}" ] ||
  fail "the token is not for platform alone"
[ "$(yq "${token_step} | .with | to_entries | map(select(.key == \"permission-*\")) | map(.key + \":\" + .value) | sort | join(\",\")" "${workflow}")" = \
  permission-contents:write,permission-pull-requests:write ] || fail "the token holds other rights than contents and pull-requests write"
echo "publish alone holds the environment, actions read and the key, and mints a token for platform with exactly its two rights"
