#!/usr/bin/env bash
# Run in every part, after the reconcile starts: where the part serves the public names (tests/flux/public_names.sh
# --serves), a stand-in for the tunnel answers them inside the cluster (tests/flux/tunnel_stand_in.yaml) under a throwaway
# authority, which the containers the overlay patches trust through their ConfigMap. The authority's key is deleted after
# it signs the one leaf; the leaf's key goes only into a Secret of the namespace cloudflared.
set -euo pipefail
# shellcheck source=../failure.sh
source "$(dirname "${BASH_SOURCE[0]}")/../failure.sh"
here="$(dirname "${BASH_SOURCE[0]}")"
public_names="$here/public_names.sh"
if [ "$("$public_names" --serves "$CLUSTER_PART")" != yes ]; then
  echo "the part $CLUSTER_PART serves no public name: its names answer nothing"
  exit 0
fi
# The leaf's namespace and every namespace of a patched container exist once the layer namespaces applied; the stand-in's
# pods are admitted once admission did.
for layer in namespaces admission; do
  kubectl --namespace flux-system wait "kustomization/$layer" --for=create --timeout=3m
  kubectl --namespace flux-system wait "kustomization/$layer" --for=condition=Ready --timeout=5m
done

pki="$(mktemp --directory --tmpdir="$RUNNER_TEMP")"
mapfile -t hostnames < <("$public_names" --hostnames)
subject_alternative_names="$(printf 'DNS:%s\n' "${hostnames[@]}" | paste -sd ',')"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 \
  -config <(printf '%s\n' '[req]' 'distinguished_name=name' 'prompt=no' 'x509_extensions=authority' '[name]' 'CN=tunnel stand-in authority' \
    '[authority]' 'basicConstraints=critical,CA:TRUE' 'keyUsage=critical,keyCertSign' 'subjectKeyIdentifier=hash') \
  -keyout "$pki/authority.key" -out "$pki/authority.pem" 2>/dev/null
openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=${hostnames[0]}" \
  -keyout "$pki/leaf.key" -out "$pki/leaf.csr" 2>/dev/null
openssl x509 -req -in "$pki/leaf.csr" -CA "$pki/authority.pem" -CAkey "$pki/authority.key" -CAcreateserial -days 2 \
  -extfile <(printf '%s\n' "subjectAltName=$subject_alternative_names" basicConstraints=critical,CA:FALSE \
    keyUsage=critical,digitalSignature extendedKeyUsage=serverAuth subjectKeyIdentifier=hash authorityKeyIdentifier=keyid) \
  -out "$pki/leaf.pem" 2>/dev/null
rm -f "$pki/authority.key"

# The authority's file name is its subject hash, which OpenSSL looks it up by in a trust directory.
authority_file="$(openssl x509 -in "$pki/authority.pem" -noout -subject_hash).0"
read -r stand_in_namespace stand_in_name < <("$public_names" --stand-in-deployment)
kubectl --namespace "$stand_in_namespace" create secret tls "$("$public_names" --stand-in-secret)" --cert="$pki/leaf.pem" --key="$pki/leaf.key"
rm -f "$pki/leaf.key"

image="$(yq --no-doc 'select(.kind == "Deployment") | .spec.template.spec.containers[0].image' infrastructure/traefik/rendered.yaml)"
service="$("$public_names" --service)"
manifest="$(<"$here/tunnel_stand_in.yaml")"
manifest="${manifest//@IMAGE@/${image}}"
printf '%s\n' "${manifest//@SERVICE@/${service}}" | kubectl apply -f -

stand_in_label="$("$public_names" --stand-in-label)"
stand_in_port="$("$public_names" --stand-in-port)"
# Each namespace of a patched container reads the authority. The pods that take the policy public-https send only to the
# internet's 443, so the policy beside it opens the stand-in's port, to the pods that policy selects, in each namespace of
# an app that holds it.
while read -r namespace; do
  kubectl --namespace "$namespace" create configmap "$TUNNEL_STAND_IN_AUTHORITY" --from-file="$authority_file=$pki/authority.pem"
done < <("$public_names" --containers "$CLUSTER_PART" | cut -d' ' -f2 | sort -u)
public_https_selector="$(yq 'select(.kind == "NetworkPolicy") | .spec.podSelector' infrastructure/network/public-https/public-https.yaml)"
public_https_namespaces="$("$public_names" --public-https-namespaces "$CLUSTER_PART")"
while read -r namespace; do
  [ -n "$namespace" ] || continue
  SELECTOR="$public_https_selector" NAMESPACE="$namespace" STAND_IN_NAMESPACE="$stand_in_namespace" LABEL="$stand_in_label" PORT="$stand_in_port" yq --null-input '
    {"apiVersion": "networking.k8s.io/v1", "kind": "NetworkPolicy",
     "metadata": {"name": "public-https-to-the-tunnel-stand-in", "namespace": strenv(NAMESPACE)},
     "spec": {"podSelector": (strenv(SELECTOR) | from_yaml), "policyTypes": ["Egress"],
       "egress": [{"to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": strenv(STAND_IN_NAMESPACE)}},
         "podSelector": {"matchLabels": {(strenv(LABEL) | sub("=.*"; "")): (strenv(LABEL) | sub("^[^=]*="; ""))}}}],
         "ports": [{"port": (strenv(PORT) | tonumber), "protocol": "TCP"}]}]}}' | kubectl apply -f -
done <<<"$public_https_namespaces"
kubectl --namespace "$stand_in_namespace" wait "deployment/$stand_in_name" --for=condition=Available --timeout=3m
echo "the tunnel stand-in answers ${hostnames[*]} for $("$public_names" --containers "$CLUSTER_PART" | wc -l) containers"
