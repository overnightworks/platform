# shellcheck shell=bash
# Sourced by the cells that send requests with Traefik's sticky cookie to two throwaway pods.

# sticky_pods <namespace> <name> <host> <image> <Service annotations>: prints a Deployment of two restricted pods labelled
# app: <name> that serve the port 8080, its Service, which carries the annotations, and its Ingress for the host. A cell
# adds with yq what is its own.
sticky_pods() {
  local manifest
  manifest="$(cat <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: "@NAME@"
  namespace: "@NAMESPACE@"
spec:
  replicas: 2
  selector:
    matchLabels: {app: "@NAME@"}
  template:
    metadata:
      labels: {app: "@NAME@"}
    spec:
      automountServiceAccountToken: false
      enableServiceLinks: false
      securityContext:
        runAsNonRoot: true
        seccompProfile: {type: RuntimeDefault}
      containers:
        - name: server
          image: "@IMAGE@"
          ports:
            - {name: http, containerPort: 8080}
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: {drop: [ALL]}
---
apiVersion: v1
kind: Service
metadata:
  name: "@NAME@"
  namespace: "@NAMESPACE@"
spec:
  selector: {app: "@NAME@"}
  ports:
    - {name: http, port: 8080, targetPort: http}
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: "@NAME@"
  namespace: "@NAMESPACE@"
spec:
  ingressClassName: traefik
  rules:
    - host: "@HOST@"
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: "@NAME@"
                port: {number: 8080}
YAML
)"
  manifest="${manifest//@NAMESPACE@/$1}"
  manifest="${manifest//@NAME@/$2}"
  manifest="${manifest//@HOST@/$3}"
  manifest="${manifest//@IMAGE@/$4}"
  ANNOTATIONS="$5" yq '(select(.kind == "Service") | .metadata.annotations) = (strenv(ANNOTATIONS) | from_yaml)' <<<"$manifest"
}
