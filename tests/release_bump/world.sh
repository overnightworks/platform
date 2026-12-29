# shellcheck shell=bash
# Sourced by the cells under tests/release_bump/: the world one release bump runs in, with no way out of it. The app
# repositories hopin and speech and platform are bare repositories under $work/remote, which git reads for github.com through
# insteadOf, so a call that is not faked reaches nothing: docker and gh are fakes on PATH that answer only the calls the
# scripts make and fail any other, git has neither a global configuration nor a credential, gh has no login and
# docker's configuration is an empty directory. A cell reads $work, $checkout (a clone of platform's main), the
# fixture registry through registry_add and the fakes' records in $work/gh-calls and $work/docker-calls.
repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=../failure.sh
source "${repository_root}/tests/failure.sh"
# shellcheck source=../../scripts/release_bump_patterns.sh
source "${repository_root}/scripts/release_bump_patterns.sh"

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
checkout="${work}/checkout"
app_repository="${work}/app-hopin"
registry="${work}/registry"
gh_state="${work}/gh-state"
mkdir -p "${work}/bin" "${work}/denied" "${work}/remote/overnightworks" "${work}/gh-config" "${work}/docker-config" "${registry}" "${gh_state}"
: >"${work}/gh-calls"
: >"${work}/docker-calls"

export MISE_DISABLE_TOOLS=gh GH_CONFIG_DIR="${work}/gh-config" DOCKER_CONFIG="${work}/docker-config"
export MISE_TRUSTED_CONFIG_PATHS="${work}"
unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.file://${work}/remote/.insteadOf" GIT_CONFIG_VALUE_0=https://github.com/
export FAKE_REGISTRY="${registry}" FAKE_GH_STATE="${gh_state}" FAKE_GH_CALLS="${work}/gh-calls" FAKE_DOCKER_CALLS="${work}/docker-calls"
export PATH="${work}/bin:${work}/denied:${PATH}"

# Each tool that reaches a network past git's rewritten remotes is denied in a directory that follows the fakes' on PATH
# and precedes the caller's own tools, so a removed fake leaves the denial and never the caller's real tool.
for denied in docker gh curl wget ssh; do
  printf '#!/usr/bin/env bash\necho "the fixture world denies %s: $*" >&2\nexit 98\n' "${denied}" >"${work}/denied/${denied}"
  chmod +x "${work}/denied/${denied}"
done
# docker answers only `buildx imagetools inspect <ref> --format ...` from the fixture registry, one file per ref holding
# its digest, and `login`, whose password it reads from stdin and never records.
cat >"${work}/bin/docker" <<'FAKE'
#!/usr/bin/env bash
echo "docker $* [config ${DOCKER_CONFIG}]" >>"${FAKE_DOCKER_CALLS}"
case "$1 $2 $3" in
  "buildx imagetools inspect")
    file="${FAKE_REGISTRY}/${4//\//_}"
    [ -f "${file}" ] || { echo "ERROR: $4: not found" >&2; exit 1; }
    printf '{"mediaType":"application/vnd.oci.image.index.v1+json","digest":"%s"}\n' "$(cat "${file}")"
    ;;
  "login ghcr.io --username") cat >/dev/null ;;
  *) echo "the fake docker has no answer for: $*" >&2; exit 97 ;;
esac
FAKE
# gh answers the pull request calls of the publish step from $gh_state/pulls.json, one record per pull request with its
# number, head branch, state, title and whether it comes from a fork. pr list applies the call's own --head, --state
# (closed includes merged), --limit, --json and --jq. The one body file is that of platform's own pull request, which
# pr create and pr edit take from --body-file and pr view --json body answers. run download copies what a job kept under
# $FAKE_ARTIFACTS/<run>/<name>, auth setup-git does nothing and every call records the token it carried. The hand
# command makes two more calls for its login.
cat >"${work}/bin/gh" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
echo "gh $*" >>"${FAKE_GH_CALLS}"
echo "$1 $2 ${GH_TOKEN-}" >>"${FAKE_GH_STATE}/tokens"
pulls="${FAKE_GH_STATE}/pulls.json"
declare -A option=()
previous=""
for argument in "$@"; do
  case "${previous}" in
    --head | --state | --limit | --json | --jq | --title | --body-file | --name | --dir) option["${previous#--}"]="${argument}" ;;
  esac
  previous="${argument}"
done
# change <jq arguments>: rewrite the records.
change() { jq "$@" "${pulls}" >"${pulls}.new" && mv "${pulls}.new" "${pulls}"; }
case "$1 $2" in
  "pr list")
    state="${option[state]:-open}"
    jq --arg head "${option[head]}" --arg state "${state^^}" --argjson limit "${option[limit]:-30}" --arg fields "${option[json]}" '
      map(select(.headRefName == $head and (.state == $state or ($state == "CLOSED" and .state == "MERGED"))))
      | sort_by(-.number) | .[:$limit]
      | map(. as $pull | reduce ($fields / ",")[] as $field ({}; .[$field] = $pull[$field]))' "${pulls}" | jq -r "${option[jq]}"
    ;;
  "pr create")
    change --arg head "${option[head]}" --arg title "${option[title]}" '
      if any(.[]; .headRefName == $head and .state == "OPEN" and (.isCrossRepository | not)) then
        error("a pull request for branch \($head) already exists") else
        . + [{number: ((map(.number) | max // 0) + 1), headRefName: $head, state: "OPEN", title: $title, isCrossRepository: false}] end'
    cat "${option[body-file]}" >"${FAKE_GH_STATE}/body"
    echo https://github.com/overnightworks/platform/pull/1
    ;;
  "pr edit")
    change --argjson number "$3" --arg title "${option[title]}" 'map(if .number == $number then .title = $title else . end)'
    cat "${option[body-file]}" >"${FAKE_GH_STATE}/body"
    ;;
  "pr view") cat "${FAKE_GH_STATE}/body"; echo ;; # --jq .body prints a newline after the body
  "pr close") change --argjson number "$3" 'map(if .number == $number then .state = "CLOSED" else . end)' ;;
  "run download") mkdir -p "${option[dir]}" && cp -r "${FAKE_ARTIFACTS}/$3/${option[name]}/." "${option[dir]}" ;;
  "auth setup-git") ;;
  "auth token") echo fixture-token ;;
  "api user") echo fixture-user ;;
  *) echo "the fake gh has no answer for: $*" >&2; exit 97 ;;
esac
FAKE
echo '[]' >"${gh_state}/pulls.json"
chmod +x "${work}/bin/docker" "${work}/bin/gh"

# digest_of <image name> <version>: the digest the fixture registry holds, once the image is added.
digest_of() { printf 'sha256:%s\n' "$(printf '%s:%s' "$1" "$2" | sha256sum | cut -d' ' -f1)"; }
# registry_add <image name> <version>
registry_add() { digest_of "$1" "$2" >"${registry}/${1//\//_}:$2"; }
# calls <file> <pattern>: how many recorded calls hold the pattern.
calls() { grep -c -- "$2" "$1" || true; }
# seed_pull_request <number> <app> <state> <title> <from a fork: true|false>: a pull request from release/<app>.
seed_pull_request() {
  jq --argjson number "$1" --arg head "release/$2" --arg state "$3" --arg title "$4" --argjson fork "$5" \
    '. + [{number: $number, headRefName: $head, state: $state, title: $title, isCrossRepository: $fork}]' \
    "${gh_state}/pulls.json" >"${gh_state}/pulls.seeded"
  mv "${gh_state}/pulls.seeded" "${gh_state}/pulls.json"
}
# own_open_pulls <app>: the titles of the open pull requests platform's own release/<app> has, one per line.
own_open_pulls() {
  jq -r --arg head "release/$1" '.[] | select(.headRefName == $head and .state == "OPEN" and (.isCrossRepository | not)) | .title' "${gh_state}/pulls.json"
}

# release_commit <repository directory> <remote repository name> <version>: commits what is staged in the repository on
# the version's day, tags v<version> and pushes both to the remote.
release_commit() {
  local date
  date="$(grep -oE '^[0-9]{4}\.[0-9]{2}\.[0-9]{2}' <<<"$3" || echo 2026.11.20)"
  date="${date//./-}"
  GIT_AUTHOR_DATE="${date}T12:00:00+0000" GIT_COMMITTER_DATE="${date}T12:00:00+0000" \
    git -C "$1" -c user.name=fixture -c user.email=fixture@example.org commit --quiet --allow-empty --message "release $3"
  git -C "$1" tag "v$3"
  git -C "$1" push --quiet "file://${work}/remote/overnightworks/$2" main --tags
}
# The app repository's first commit holds the pages of the real hopin copies; app_release <version> [change] commits and
# tags v<version> on the given day, with the pages changed ("text"), one page removed ("remove") or untouched.
git init --quiet --bare "${work}/remote/overnightworks/hopin"
git init --quiet --initial-branch=main "${app_repository}"
mkdir "${app_repository}/legal"
cp "${repository_root}"/infrastructure/legal/app-texts/hopin/*.html "${app_repository}/legal/"
app_release() {
  local version="$1" change="${2:-}"
  case "${change}" in
    text) sed -i 's/Videoanrufe im Browser/Videoanrufe und Chats im Browser/' "${app_repository}/legal/datenschutz.html" ;;
    remove) rm "${app_repository}/legal/nutzungsbedingungen.html" ;;
  esac
  git -C "${app_repository}" add --all
  release_commit "${app_repository}" hopin "${version}"
}
# The app speech holds no legal pages in its repository, which carries the images; speech_release <version> tags
# v<version> in it.
speech_repository="${work}/app-speech"
git init --quiet --bare "${work}/remote/overnightworks/speech"
git init --quiet --initial-branch=main "${speech_repository}"
speech_release() { release_commit "${speech_repository}" speech "$1"; }
# unreadable_release <version>: hopin's tag v<version> names no commit, so a compute step that takes it fails.
unreadable_release() {
  git -C "${app_repository}" -c user.name=fixture -c user.email=fixture@example.org tag -a "v$1" -m unreadable \
    "$(git -C "${app_repository}" hash-object -w --stdin <<<unreadable)"
  git -C "${app_repository}" push --quiet "file://${work}/remote/overnightworks/hopin" --tags
}

# Platform's main holds the real tree of what a bump reads and writes: the legal layer and its builder, hopin's
# Component, whose shape the fixture keeps and whose release it replaces, the Component of speech (two images of
# one repository under placeholder names, the second a variant of the first) and the bump's own scripts.
git init --quiet --bare --initial-branch=main "${work}/remote/overnightworks/platform"
seed="${work}/seed"
mkdir "${seed}"
(cd "${repository_root}" && git ls-files -z -- mise.toml mise.lock src/legal/pyproject.toml src/legal/uv.lock src/legal/src \
  infrastructure/legal apps/hopin/release | xargs -0 cp --parents --target-directory "${seed}" &&
  cp --parents scripts/release_bump_* scripts/gh_login_environment.sh "${seed}")
# The release main runs in the fixture: newer than the cells' "older" releases (2026.11.01.1, 2020.01.01.1) and older
# than every release they bump to, whatever release the shipped Component names.
fixture_main_release=2026.11.22.1
yq -i ".images[0].newTag = \"${fixture_main_release}\"" "${seed}/apps/hopin/release/kustomization.yaml"
speech_component=apps/speech/release/kustomization.yaml
mkdir -p "${seed}/${speech_component%/*}"
cat >"${seed}/${speech_component}" <<'FIXTURE'
apiVersion: kustomize.config.k8s.io/v1alpha1
kind: Component
images:
  - name: speech-cpu
    newName: ghcr.io/overnightworks/speech
  - name: speech-gpu
    newName: ghcr.io/overnightworks/speech
FIXTURE
# The variant each image of speech_component carries: the first runs the plain version, the second its variant.
speech_variants=("" "${APP_IMAGE_VARIANT_SUFFIX}")
set_speech_image() { # <file> <index> <version>: the image of that index runs the version with its variant
  local tag="$3${speech_variants[$2]}"
  INDEX="$2" TAG="${tag}" DIGEST="$(digest_of ghcr.io/overnightworks/speech "${tag}")" \
    yq -i '.images[env(INDEX)] |= (.newTag = strenv(TAG) | .digest = strenv(DIGEST))' "$1"
}
for index in 0 1; do
  set_speech_image "${seed}/${speech_component}" "${index}" "${fixture_main_release}"
done
git -C "${seed}" init --quiet --initial-branch=main
git -C "${seed}" add --all
git -C "${seed}" -c user.name=fixture -c user.email=fixture@example.org commit --quiet --message "main"
git -C "${seed}" push --quiet "file://${work}/remote/overnightworks/platform" main
git clone --quiet https://github.com/overnightworks/platform "${checkout}"
main_version="$(yq '.images[0].newTag' "${checkout}/apps/hopin/release/kustomization.yaml")"

# clone_main <directory>: a fresh clone of the platform remote's main, on which a cell applies a patch.
clone_main() { git clone --quiet https://github.com/overnightworks/platform "$1"; }
