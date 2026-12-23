#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
# shellcheck source=../layer_includes.sh
source "$(dirname "${BASH_SOURCE[0]}")/../layer_includes.sh"
# The key, the values and the plain manifests exist only in this runner's temp directory; no step prints them.
umask 077
private_dir="$RUNNER_TEMP/decryption-proof"
artifact_dir="$RUNNER_TEMP/platform-secrets"
mkdir "$private_dir" "$artifact_dir"
key_file="$private_dir/ci.agekey"
# A classic and a hybrid key, as the PC's key file holds during the move; every file is encrypted to the hybrid one.
age-keygen -o "$key_file" 2>/dev/null
age-keygen -pq 2>/dev/null >>"$key_file"
# Each Secret's data holds the files of its own directory, keyed by file name; the same name in two
# namespaces is two Secrets.
files_dir="$private_dir/files"
plain_files=()
secret_files() { mkdir -p "$files_dir/$2/$1" && echo "$files_dir/$2/$1"; }
plain_secret() {
  local file
  plain_files+=("$private_dir/$2.$1.yaml")
  NAME="$1" NAMESPACE="$2" TYPE="$3" yq --null-input \
    '{"apiVersion": "v1", "kind": "Secret", "metadata": {"name": strenv(NAME), "namespace": strenv(NAMESPACE)}, "type": strenv(TYPE)}' \
    > "${plain_files[-1]}"
  while IFS= read -r file; do
    KEY="${file##*/}" FILE="$file" yq --inplace '.data[strenv(KEY)] = (load_str(strenv(FILE)) | @base64)' "${plain_files[-1]}"
  done < <(find "$files_dir/$2/$1" -maxdepth 1 -type f | sort)
}

# Eighteen fixed characters, a multiple of three, so the dummy's base64 form starts with a fixed string too.
dummy="platform-ci-dummy-$(openssl rand -hex 16)"
echo "::add-mask::$dummy"
echo "::add-mask::$(printf '%s' "$dummy" | base64 --wrap=0)"
dummy_file="$(secret_files "$PROOF_SECRET_NAME" "$PROOF_SECRET_NAMESPACE")/value"
printf '%s' "$dummy" > "$dummy_file"
plain_secret "$PROOF_SECRET_NAME" "$PROOF_SECRET_NAMESPACE" Opaque

# Each app's files as dummies, one per key the PC's Secret holds, for an app that mounts a Secret; hex meets
# the TURN files' grammar, and 64 characters the session secret's minimum; operator_account_id is an account id that
# names no person. web_push_key is a P-256 key in PEM, as the PC's Secret holds it: it goes straight to its file, and
# each of its lines is masked on its own, as add-mask hides one line.
auth="$(printf '%s:%s' "$PULL_USER" "$PULL_TOKEN" | base64 --wrap=0)"
echo "::add-mask::$auth"
for manifest in $APP_MANIFESTS; do
  deployment="$(yq 'select(.kind == "Deployment")' "$manifest")"
  app_namespace="$(yq '.metadata.namespace' <<<"$deployment")"
  # The app's own Secret is the volume's Secret, or the first source of a projected volume, which then adds the Postgres password.
  app_secret="$(yq '.spec.template.spec.volumes[] | select(.name == "secrets") | (.secret.secretName // .projected.sources[0].secret.name)' \
    <<<"$deployment")"
  pull_secret="$(yq '.spec.template.spec.imagePullSecrets[].name' <<<"$deployment")"
  if [ -n "$app_secret" ]; then
    app_files="$(secret_files "$app_secret" "$app_namespace")"
    case "$app_namespace" in
      board) app_keys="oidc_client_secret session_secret" ;;
      skat) app_keys="oidc_client_secret session_secret operator_account_id web_push_key" ;;
      songmaker) app_keys="oidc_client_secret session_secret songmaker_internal_token litellm_key songmaker_monitoring_token" ;;
      presentator) app_keys="presentator_secret_key oidc_client_secret litellm_key" ;;
      personas) app_keys="litellm_key mozart_client_secret leonardo_client_secret humboldt_client_secret curie_client_secret lovelace_client_secret hildegard_client_secret" ;;
      *) app_keys="oidc_client_secret session_secret turn_key_id turn_api_token" ;;
    esac
    for key in $app_keys; do
      if [ "$key" = web_push_key ]; then
        openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$app_files/$key"
        while IFS= read -r line; do echo "::add-mask::$line"; done < "$app_files/$key"
        continue
      fi
      case "$key" in
        operator_account_id) value='00000000-0000-4000-8000-000000000000' ;;
        *) value="$(openssl rand -hex 32)" ;;
      esac
      echo "::add-mask::$value"
      printf '%s' "$value" > "$app_files/$key"
    done
    plain_secret "$app_secret" "$app_namespace" Opaque
  fi
  pull_file="$(secret_files "$pull_secret" "$app_namespace")/.dockerconfigjson"
  printf '{"auths":{"ghcr.io":{"auth":"%s"}}}' "$auth" > "$pull_file"
  echo "::add-mask::$(base64 --wrap=0 < "$pull_file")"
  plain_secret "$pull_secret" "$app_namespace" kubernetes.io/dockerconfigjson
done

# Kyverno reads its own copy of the pull credential, in its namespace and under the name the attestation policy's
# credentials.secrets gives, and holds this job's token like the apps' pull Secrets do.
attestation_pull_secret="$(yq 'select(.kind == "ImageValidatingPolicy") | .spec.credentials.secrets[0]' "$ATTESTATION_LAYER/app-attestations.yaml")"
attestation_namespace="$(yq 'select(.kind == "Deployment") | .metadata.namespace' "$ATTESTATION_LAYER/rendered.yaml")"
[ -n "$attestation_pull_secret" ] && [ -n "$attestation_namespace" ] || fail "$ATTESTATION_LAYER names no pull Secret or no namespace of Kyverno"
attestation_pull_file="$(secret_files "$attestation_pull_secret" "$attestation_namespace")/.dockerconfigjson"
printf '{"auths":{"ghcr.io":{"auth":"%s"}}}' "$auth" > "$attestation_pull_file"
echo "::add-mask::$(base64 --wrap=0 < "$attestation_pull_file")"
plain_secret "$attestation_pull_secret" "$attestation_namespace" kubernetes.io/dockerconfigjson

# presentator's build workers read the key of their hello from a file of a Secret of their own, which the web reads from its
# volume of Secret files; the web's item names the file, and the workers' volume the Secret.
worker_key_secret="$(yq 'select(.kind == "StatefulSet") | .spec.template.spec.volumes[] | select(.secret) | .secret.secretName' apps/presentator/worker.yaml)"
worker_key_file="$(WORKER_KEY_SECRET="$worker_key_secret" yq 'select(.kind == "Deployment") | .spec.template.spec.volumes[] | select(.name == "secrets")
  | .projected.sources[] | select(.secret.name == strenv(WORKER_KEY_SECRET)) | .secret.items[0].key' apps/presentator/web.yaml)"
[ -n "$worker_key_secret" ] && [ -n "$worker_key_file" ] || fail "presentator's worker and web name no Secret of the workers' key"
worker_key="$(openssl rand -hex 32)"
echo "::add-mask::$worker_key"
printf '%s' "$worker_key" > "$(secret_files "$worker_key_secret" presentator)/$worker_key_file"
plain_secret "$worker_key_secret" presentator Opaque

# The object store's Secret holds the files its StatefulSet reads its two secrets from, in the hex form Garage takes. Each
# namespace the Job apply makes a bucket for holds its key in the Secret that namespace's web mounts as its credentials
# file, an access key ID of GK and 24 hex digits and a secret of 64, in the INI form the SDKs read.
garage_statefulset="$(yq 'select(.kind == "StatefulSet")' "$OBJECTSTORE_LAYER/garage.yaml")"
garage_secret="$(yq '.spec.template.spec.volumes[] | select(.secret) | .secret.secretName' <<<"$garage_statefulset")"
garage_namespace="$(yq '.metadata.namespace' <<<"$garage_statefulset")"
garage_files="$(secret_files "$garage_secret" "$garage_namespace")"
while IFS= read -r garage_secret_file; do
  value="$(openssl rand -hex 32)"
  echo "::add-mask::$value"
  printf '%s' "$value" > "$garage_files/${garage_secret_file##*/}"
done < <(yq '.spec.template.spec.containers[0].env[] | select(.value | test("^/run/secrets/")) | .value' <<<"$garage_statefulset")
[ -n "$(ls -A "$garage_files")" ] || fail "$OBJECTSTORE_LAYER/garage.yaml names no secret file"
plain_secret "$garage_secret" "$garage_namespace" Opaque
web_deployment="$(yq 'select(.kind == "Deployment")' apps/presentator/web.yaml)"
credentials_path="$(yq '.spec.template.spec.containers[0].env[] | select(.name == "AWS_SHARED_CREDENTIALS_FILE") | .value' <<<"$web_deployment")"
secrets_mount="$(yq '.spec.template.spec.containers[0].volumeMounts[] | select(.name == "secrets") | .mountPath' <<<"$web_deployment")"
read -r store_secret store_key < <(CREDENTIALS_ITEM="${credentials_path#"$secrets_mount"/}" yq '.spec.template.spec.volumes[] | select(.name == "secrets")
  | .projected.sources[] | select(.secret.items[0].path == strenv(CREDENTIALS_ITEM)) | .secret.name + " " + .secret.items[0].key' <<<"$web_deployment")
[ -n "$store_secret" ] && [ -n "$store_key" ] || fail "presentator's web mounts no Secret as its AWS_SHARED_CREDENTIALS_FILE"
while IFS= read -r bucket_namespace; do
  access_key_id="GK$(openssl rand -hex 12)"
  secret_access_key="$(openssl rand -hex 32)"
  echo "::add-mask::$access_key_id"
  echo "::add-mask::$secret_access_key"
  printf '[default]\naws_access_key_id = %s\naws_secret_access_key = %s\n' "$access_key_id" "$secret_access_key" \
    > "$(secret_files "$store_secret" "$bucket_namespace")/$store_key"
  plain_secret "$store_secret" "$bucket_namespace" Opaque
done < "$OBJECTSTORE_LAYER/namespaces.txt"

# A layer that includes the Component that backs its bucket up reads the backup's own key from the Secret that Component
# mounts, under the key the app's Secret holds, as another key than the app's (the Job apply grants it read alone). Its
# namespace needs a bucket, and the Component must mount the file the key is made for.
bucket_component=infrastructure/postgres/backup/files/bucket
bucket_volume="$(yq '.patches[] | select(.target.kind == "PreBackupPod") | .patch' "$bucket_component/kustomization.yaml" |
  yq '.[] | select(.op == "add" and .path == "/spec/pod/spec/volumes/-") | .value')"
read -r backup_secret backup_key < <(yq '.secret.secretName + " " + .secret.items[0].key' <<<"$bucket_volume")
[ -n "$backup_secret" ] && [ "$backup_key" = "$store_key" ] ||
  fail "$bucket_component mounts the key '$backup_key' of the Secret '$backup_secret', not the key $store_key the app's Secret $store_secret holds"
bucket_layers=0
for layer in infrastructure/*/kustomization.yaml apps/*/kustomization.yaml; do
  layer_includes "$layer" components "$bucket_component" || continue
  bucket_namespace="$(yq '.namespace' "$layer")"
  grep -qxF "$bucket_namespace" "$OBJECTSTORE_LAYER/namespaces.txt" ||
    fail "$layer includes $bucket_component, but $bucket_namespace is no namespace $OBJECTSTORE_LAYER/namespaces.txt makes a bucket for"
  access_key_id="GK$(openssl rand -hex 12)"
  secret_access_key="$(openssl rand -hex 32)"
  echo "::add-mask::$access_key_id"
  echo "::add-mask::$secret_access_key"
  printf '[default]\naws_access_key_id = %s\naws_secret_access_key = %s\n' "$access_key_id" "$secret_access_key" \
    > "$(secret_files "$backup_secret" "$bucket_namespace")/$backup_key"
  plain_secret "$backup_secret" "$bucket_namespace" Opaque
  bucket_layers=$((bucket_layers + 1))
done
[ "$bucket_layers" -gt 0 ] || fail "no layer under infrastructure/ or apps/ includes $bucket_component"

# Prometheus mounts songmaker's monitoring token as a file, which the secretKeyRef scan below does not find, so its Secret
# takes the value of the key songmaker reads it from.
monitoring_files="$(secret_files songmaker-monitoring prometheus)"
cp "$(secret_files songmaker songmaker)/songmaker_monitoring_token" "$monitoring_files/token"
plain_secret songmaker-monitoring prometheus Opaque

# Each namespace whose layer includes the Postgres base gets its password, in the URL-safe alphabet, as the
# file the base's StatefulSet reads from its Secret.
postgres_statefulset="$(yq 'select(.kind == "StatefulSet")' "$POSTGRES_BASE/postgres.yaml")"
postgres_secret="$(yq '.spec.template.spec.volumes[] | select(.secret) | .secret.secretName' <<<"$postgres_statefulset")"
password_file="$(yq '.spec.template.spec.containers[0].env[] | select(.name == "POSTGRES_PASSWORD_FILE") | .value' \
  <<<"$postgres_statefulset")"
postgres_namespaces=()
for layer in infrastructure/*/kustomization.yaml apps/*/kustomization.yaml; do
  layer_includes "$layer" resources "$POSTGRES_BASE" || continue
  postgres_namespace="$(yq '.namespace' "$layer")"
  value="$(openssl rand -hex 32)"
  echo "::add-mask::$value"
  printf '%s' "$value" > "$(secret_files "$postgres_secret" "$postgres_namespace")/${password_file##*/}"
  plain_secret "$postgres_secret" "$postgres_namespace" Opaque
  postgres_namespaces+=("$postgres_namespace")
done
[ "${#postgres_namespaces[@]}" -gt 0 ] || fail "no layer under infrastructure/ or apps/ includes $POSTGRES_BASE"

# Each namespace whose layer includes the Postgres backup component gets its restic Secret, under the
# names the Schedule reads: a rest user, its rest password and its repository password, each in the URL-safe alphabet;
# the Secret rest-users holds every user's password as a file named after the user.
schedule="$(yq 'select(.kind == "Schedule")' "$BACKUP_SCHEDULE_COMPONENT/schedule.yaml")"
restic_secret="$(yq '.spec.backend.repoPasswordSecretRef.name' <<<"$schedule")"
user_key="$(yq '.spec.backend.rest.userSecretRef.key' <<<"$schedule")"
password_key="$(yq '.spec.backend.rest.passwordSecretReg.key' <<<"$schedule")"
repository_password_key="$(yq '.spec.backend.repoPasswordSecretRef.key' <<<"$schedule")"
rest_namespace="$(yq '.namespace' "${REST_SERVER_MANIFEST%/*}/kustomization.yaml")"
rest_users_secret="$(yq 'select(.kind == "Deployment") | .spec.template.spec.volumes[] | select(.secret) | .secret.secretName' \
  "$REST_SERVER_MANIFEST")"
rest_users_files="$(secret_files "$rest_users_secret" "$rest_namespace")"
backup_namespaces=()
while read -r _ backup_namespace; do
  backup_namespaces+=("$backup_namespace")
  restic_files="$(secret_files "$restic_secret" "$backup_namespace")"
  # rest-server's --private-repos admits a user only to the path that starts with its name, and the repository's path
  # is the namespace, so the user equals the namespace.
  rest_user="$backup_namespace"
  printf '%s' "$rest_user" > "$restic_files/$user_key"
  for key in "$password_key" "$repository_password_key"; do
    value="$(openssl rand -hex 32)"
    echo "::add-mask::$value"
    printf '%s' "$value" > "$restic_files/$key"
  done
  cp "$restic_files/$password_key" "$rest_users_files/$rest_user"
  plain_secret "$restic_secret" "$backup_namespace" Opaque
done < <("$(dirname "${BASH_SOURCE[0]}")/../backup/backup_namespaces.sh")
[ "${#backup_namespaces[@]}" -gt 0 ] || fail "no layer under infrastructure/ or apps/ includes $POSTGRES_BACKUP_COMPONENT"
plain_secret "$rest_users_secret" "$rest_namespace" Opaque

# Each Secret a container of a layer in SECRET_KEY_LAYERS reads by key, beside the Postgres base's, gets a dummy per
# key, in the URL-safe alphabet; Alertmanager's smarthost, username and recipient take the forms its init container
# accepts, on a name that never resolves, so a send fails at the lookup.
key_secrets=()
while read -r secret_namespace secret_name secret_key; do
  [ "$secret_name" != "$postgres_secret" ] || continue
  [ "$secret_name" != "$restic_secret" ] || continue
  case "$secret_namespace/$secret_name/$secret_key" in
    prometheus/alertmanager/smarthost) value="mail.invalid:587" ;;
    prometheus/alertmanager/username | prometheus/alertmanager/to) value="$secret_key@mail.invalid" ;;
    *) value="$(openssl rand -hex 32)" ;;
  esac
  echo "::add-mask::$value"
  printf '%s' "$value" > "$(secret_files "$secret_name" "$secret_namespace")/$secret_key"
  [[ " ${key_secrets[*]} " == *" $secret_namespace/$secret_name "* ]] || key_secrets+=("$secret_namespace/$secret_name")
done < <(for layer in $SECRET_KEY_LAYERS; do kubectl kustomize "$layer"; echo ---; done | yq --no-doc \
  '.metadata.namespace as $namespace | .. | select(tag == "!!map" and has("secretKeyRef")) |
   $namespace + " " + .secretKeyRef.name + " " + .secretKeyRef.key' | sort -u)
[ "${#key_secrets[@]}" -gt 0 ] || fail "no container of $SECRET_KEY_LAYERS reads a Secret by key"
for secret in "${key_secrets[@]}"; do plain_secret "${secret#*/}" "${secret%/*}" Opaque; done

# The recipient is the hybrid key's public half, so sops encrypts without reading any private key.
recipient="$(age-keygen -y "$key_file" | grep '^age1pq1')"
data_values() { yq '.data // {} | .[]' "$1"; }
for plain_file in "${plain_files[@]}"; do
  encrypted_file="$artifact_dir/${plain_file##*/}"
  sops --encrypt --age "$recipient" --encrypted-regex '^(data|stringData)$' "$plain_file" > "$encrypted_file"

  # Flux applies a value left outside the encrypted fields as it is, which would fake the proof or leak it. The search
  # leaves out a Secret's own name and namespace, which stay in plain text and may equal a value; .data's values, each of
  # which must be ciphertext below; and .sops, which sops itself writes. Ciphertext and recipient can hold a short value
  # by chance.
  encrypted="$(yq 'del(.metadata.name, .metadata.namespace, .sops) | .data[] = ""' "$encrypted_file")"
  while IFS= read -r value; do
    [[ $encrypted != *"$value"* && $encrypted != *"$(base64 --decode <<<"$value")"* ]] ||
      fail "$encrypted_file holds a value in plain text"
  done < <(data_values "$plain_file")
  values="$(data_values "$encrypted_file")"
  [ -n "$values" ] || fail "$encrypted_file holds no data value"
  while IFS= read -r value; do
    [[ $value == 'ENC['* ]] || fail "a data value in $encrypted_file is not sops ciphertext"
  done <<<"$values"
  echo "every data value in $encrypted_file is sops ciphertext, and no plain value is in it"
done

# Every namespace gets its Secrets, but the backup cells of this leg loop over the ones its part applies. The list is
# read apart from the echo, so a failing derivation stops the step instead of leaving the loops empty.
part_backup_namespaces="$("$(dirname "${BASH_SOURCE[0]}")/../backup/backup_namespaces.sh" "$CLUSTER_PART")"
{
  echo "AGE_KEY_FILE=$key_file"
  echo "DUMMY_FILE=$dummy_file"
  echo "SECRETS_ARTIFACT_DIR=$artifact_dir"
  echo "POSTGRES_NAMESPACES=${postgres_namespaces[*]}"
  echo "BACKUP_NAMESPACES=$part_backup_namespaces"
} >> "$GITHUB_ENV"
