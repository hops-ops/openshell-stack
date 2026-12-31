#!/bin/sh
# POSIX verifier for the live OpenShellStack e2e.
# Creates an OpenShell sandbox on Kata and proves isolation, Landlock,
# egress policy, credential brokering, and denial audit events.
set -eu

NS="${OPENSHELL_NAMESPACE:-openshell}"
GW_NS="${OPENSHELL_GATEWAY_NAMESPACE:-openshell-gateway}"
CLAIM="${CLAIM_NAME:-e2e-openshell-claim}"
POOL="${WARM_POOL_NAME:-default}"
SANDBOX="${SANDBOX_NAME:-e2e-openshell}"
WORKSPACE="${OPENSHELL_WORKSPACE:-default}"
RUNTIME="${RUNTIME_CLASS:-kata-clh}"
SECRET_VALUE="e2e-brokered-secret-value"
ALLOWED_HOST="example.com"
DENIED_HOST="example.org"
CLI_VERSION="${OPENSHELL_CLI_VERSION:-0.1.15}"
IMAGE="${SANDBOX_IMAGE:-nicolaka/netshoot@sha256:a20c2531bf35436ed3766cd6cfe89d352b050ccc4d7005ce6400adf97503da1b}"

log() {
  printf '%s\n' "$*"
}

dump() {
  echo "=== pods ==="
  kubectl -n "$NS" get pods,sandbox,sandboxclaim,sandboxtemplate,sandboxwarmpool,networkpolicy -o wide || true
  kubectl -n "$NS" describe pod || true
  echo "=== gateway logs ==="
  kubectl -n "$GW_NS" get pods -o wide || true
  kubectl -n "$GW_NS" logs statefulset/openshell --tail=200 || true
  echo "=== nodes ==="
  kubectl get nodes -o wide || true
  kubectl get nodeclaim -l karpenter.sh/nodepool=hops-kata -o wide || true
}

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  dump
  exit 1
}

wait_until() {
  desc="$1"
  shift
  i=0
  max=180
  while [ "$i" -lt "$max" ]; do
    if "$@"; then
      return 0
    fi
    i=$((i + 1))
    sleep 10
  done
  fail "timed out waiting for ${desc}"
}

gateway_ready() {
  ready=$(kubectl -n "$GW_NS" get statefulset openshell -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)
  [ "$ready" = "1" ]
}

nodeclaim_present() {
  claims=$(kubectl get nodeclaim -l karpenter.sh/nodepool=hops-kata -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null || true)
  [ -n "$claims" ]
}

sandbox_pod() {
  kubectl -n "$NS" get pod -l openshell.ai/boundary-role=workload -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true
}

sandbox_running() {
  pod=$(sandbox_pod)
  [ -n "$pod" ] || return 1
  phase=$(kubectl -n "$NS" get pod "$pod" -o jsonpath='{.status.phase}' 2>/dev/null || true)
  [ "$phase" = "Running" ]
}

log "=== wait for OpenShell gateway ==="
wait_until "gateway statefulset" gateway_ready

log "=== wait for Kata RuntimeClass ${RUNTIME} ==="
wait_until "RuntimeClass ${RUNTIME}" kubectl get runtimeclass "$RUNTIME"

log "=== wait for Agent Sandbox API ==="
wait_until "sandboxes.agents.x-k8s.io" kubectl get crd sandboxes.agents.x-k8s.io

log "=== confirm VPC CNI network policy enforcement ==="
CNI_AGENT=$(kubectl -n kube-system get ds aws-node -o jsonpath='{range .spec.template.spec.containers[*]}{.name}{"\n"}{end}' 2>/dev/null || true)
echo "$CNI_AGENT" | grep -qx 'aws-eks-nodeagent' || fail "aws-node daemonset does not include aws-eks-nodeagent"
NP_ARGS=$(kubectl -n kube-system get ds aws-node -o go-template='{{range .spec.template.spec.containers}}{{if eq .name "aws-eks-nodeagent"}}{{range .args}}{{.}}{{"\n"}}{{end}}{{end}}{{end}}' 2>/dev/null || true)
echo "$NP_ARGS" | grep -qx -- '--enable-network-policy=true' || fail "aws-eks-nodeagent is not running with --enable-network-policy=true"

log "=== claim a sandbox through the AgentSandboxStack openshell switch ==="
wait_until "OpenShell sandbox namespace" kubectl get namespace "$NS"
NS_LABEL=$(kubectl get namespace "$NS" -o jsonpath='{.metadata.labels.hops\.ops\.com\.ai/openshell}')
[ "$NS_LABEL" = "true" ] || fail "namespace ${NS} is missing hops.ops.com.ai/openshell=true"
wait_until "SandboxTemplate default" kubectl -n "$NS" get sandboxtemplate default
TEMPLATE_NS=$(kubectl -n "$NS" get sandboxtemplate default -o jsonpath='{.metadata.namespace}')
[ "$TEMPLATE_NS" = "$NS" ] || fail "SandboxTemplate is in '${TEMPLATE_NS}', expected ${NS}"
TEMPLATE_RUNTIME=$(kubectl -n "$NS" get sandboxtemplate default -o jsonpath='{.spec.podTemplate.spec.runtimeClassName}')
[ "$TEMPLATE_RUNTIME" = "$RUNTIME" ] || fail "SandboxTemplate runtimeClassName is '${TEMPLATE_RUNTIME}', expected ${RUNTIME}"

warm_pool_ready() {
  ready=$(kubectl -n "$NS" get sandboxwarmpool "$POOL" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)
  [ "$ready" = "1" ]
}
wait_until "warm pool ${POOL}" warm_pool_ready

claim_ready() {
  status=$(kubectl -n "$NS" get sandboxclaim "$CLAIM" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
  [ "$status" = "True" ]
}
kubectl -n "$NS" delete sandboxclaim "$CLAIM" --ignore-not-found --wait=false >/dev/null 2>&1 || true
cat <<EOF | kubectl apply -f -
apiVersion: extensions.agents.x-k8s.io/v1beta1
kind: SandboxClaim
metadata:
  name: ${CLAIM}
  namespace: ${NS}
spec:
  warmPoolRef:
    name: ${POOL}
  lifecycle:
    shutdownPolicy: Delete
EOF
wait_until "SandboxClaim Ready" claim_ready
CLAIMED=$(kubectl -n "$NS" get sandboxclaim "$CLAIM" -o jsonpath='{.status.sandbox.name}')
[ -n "$CLAIMED" ] || fail "claim has empty status.sandbox.name"
CLAIM_NS=$(kubectl -n "$NS" get sandbox "$CLAIMED" -o jsonpath='{.metadata.namespace}')
[ "$CLAIM_NS" = "$NS" ] || fail "claimed sandbox is in '${CLAIM_NS}', expected ${NS}"
kubectl -n "$NS" get pod "$CLAIMED" >/dev/null 2>&1 || fail "claimed sandbox pod ${CLAIMED} not found"
CLAIM_RUNTIME=$(kubectl -n "$NS" get pod "$CLAIMED" -o jsonpath='{.spec.runtimeClassName}')
[ "$CLAIM_RUNTIME" = "$RUNTIME" ] || fail "claimed pod runtimeClassName is '${CLAIM_RUNTIME}', expected ${RUNTIME}"
CLAIM_NODE=$(kubectl -n "$NS" get pod "$CLAIMED" -o jsonpath='{.spec.nodeName}')
[ -n "$CLAIM_NODE" ] || fail "claimed sandbox pod is not scheduled"
CLAIM_NODE_LABEL=$(kubectl get node "$CLAIM_NODE" -o jsonpath='{.metadata.labels.kata\.hops\.ops\.com\.ai/enabled}' || true)
[ "$CLAIM_NODE_LABEL" = "true" ] || fail "claimed sandbox is not running on a Kata node"
CLAIM_HOST=$(kubectl get node "$CLAIM_NODE" -o jsonpath='{.status.nodeInfo.kernelVersion}')
CLAIM_GUEST=$(kubectl -n "$NS" exec "$CLAIMED" -c sandbox -- python -c 'import os; print(os.uname().release)')
[ -n "$CLAIM_GUEST" ] || fail "could not read claimed sandbox guest kernel"
[ "$CLAIM_GUEST" != "$CLAIM_HOST" ] || fail "claimed sandbox guest kernel matches the host"
log "EVIDENCE openshell switch claim=${CLAIM} sandbox=${CLAIMED} namespace=${CLAIM_NS} runtimeClass=${CLAIM_RUNTIME} host=${CLAIM_HOST} guest=${CLAIM_GUEST}"

log "=== install OpenShell CLI ${CLI_VERSION} ==="
if ! command -v curl >/dev/null 2>&1; then
  fail "verify image does not include curl"
fi
mkdir -p /tmp/openshell /tmp/xdg
curl -fsSL --retry 3 -o /tmp/openshell.tgz \
  "https://github.com/NVIDIA/OpenShell/releases/download/v${CLI_VERSION}/openshell-x86_64-unknown-linux-musl.tar.gz"
tar -xzf /tmp/openshell.tgz -C /tmp/openshell
CLI=$(find /tmp/openshell -type f -name openshell | head -n 1)
[ -n "$CLI" ] || fail "CLI archive did not contain openshell"
chmod +x "$CLI"
export XDG_CONFIG_HOME=/tmp/xdg
"$CLI" --version || true

log "=== register gateway with the generated mTLS bundle ==="
mkdir -p "${XDG_CONFIG_HOME}/openshell/gateways/e2e/mtls"
kubectl -n "$GW_NS" get secret openshell-client-tls -o jsonpath='{.data.ca\.crt}' | base64 -d > "${XDG_CONFIG_HOME}/openshell/gateways/e2e/mtls/ca.crt"
kubectl -n "$GW_NS" get secret openshell-client-tls -o jsonpath='{.data.tls\.crt}' | base64 -d > "${XDG_CONFIG_HOME}/openshell/gateways/e2e/mtls/tls.crt"
kubectl -n "$GW_NS" get secret openshell-client-tls -o jsonpath='{.data.tls\.key}' | base64 -d > "${XDG_CONFIG_HOME}/openshell/gateways/e2e/mtls/tls.key"
kubectl -n "$GW_NS" port-forward svc/openshell 8080:8080 >/tmp/port-forward.log 2>&1 &
PF_PID=$!
i=0
while [ "$i" -lt 30 ]; do
  if grep -q 'Forwarding from' /tmp/port-forward.log 2>/dev/null; then
    break
  fi
  i=$((i + 1))
  sleep 1
done
"$CLI" gateway add https://127.0.0.1:8080 --local --name e2e
"$CLI" status || fail "gateway status failed"
if ! "$CLI" workspace get "$WORKSPACE" >/dev/null 2>&1; then
  "$CLI" workspace create --name "$WORKSPACE" || true
fi

log "=== start credential echo server ==="
kubectl -n default delete pod e2e-echo --ignore-not-found --wait=false >/dev/null 2>&1 || true
kubectl -n default delete service e2e-echo --ignore-not-found >/dev/null 2>&1 || true
cat <<'EOF' | kubectl apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: e2e-echo
  namespace: default
  labels:
    app: e2e-echo
spec:
  restartPolicy: Never
  containers:
  - name: echo
    image: python:3.12-alpine
    command: ["python", "-c"]
    args:
    - |
      from http.server import BaseHTTPRequestHandler, HTTPServer
      SECRET = "e2e-brokered-secret-value"
      class H(BaseHTTPRequestHandler):
          def do_GET(self):
              auth = self.headers.get("Authorization", "")
              if auth == "Bearer " + SECRET:
                  body = b'{"ok":true}'
                  self.send_response(200)
              else:
                  body = b'{"ok":false}'
                  self.send_response(401)
              self.send_header("Content-Type", "application/json")
              self.send_header("Content-Length", str(len(body)))
              self.end_headers()
              self.wfile.write(body)
          def log_message(self, fmt, *args):
              return
      HTTPServer(("0.0.0.0", 8080), H).serve_forever()
    ports:
    - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: e2e-echo
  namespace: default
spec:
  selector:
    app: e2e-echo
  ports:
  - port: 8080
    targetPort: 8080
EOF

echo_ready() {
  phase=$(kubectl -n default get pod e2e-echo -o jsonpath='{.status.phase}' 2>/dev/null || true)
  [ "$phase" = "Running" ]
}
wait_until "credential echo pod" echo_ready
ECHO_IP=$(kubectl -n default get service e2e-echo -o jsonpath='{.spec.clusterIP}')
[ -n "$ECHO_IP" ] || fail "echo service has no ClusterIP"
log "echo service=${ECHO_IP}"

log "=== import credential profile and create provider ==="
cat > /tmp/e2e-echo-profile.yaml <<EOF
id: e2e-echo
display_name: E2E echo
credentials:
  - name: api_token
    env_vars: [E2E_TOKEN]
    required: true
    auth_style: bearer
    header_name: Authorization
endpoints:
  - host: ${ECHO_IP}
    port: 8080
    protocol: rest
    access: full
    enforcement: enforce
    # ClusterIPs are private. An exact IP host still needs the address listed
    # when the destination is not reached through public DNS.
    allowed_ips: [${ECHO_IP}]
    # The echo service is plain HTTP on the cluster network. OpenShell 0.1.15
    # delivers a provider credential over plaintext only with this opt-in.
    allow_plaintext_credentials: true
binaries: [/usr/bin/curl]
EOF
"$CLI" profile import -f /tmp/e2e-echo-profile.yaml --workspace "$WORKSPACE" || \
  "$CLI" provider profile import -f /tmp/e2e-echo-profile.yaml || \
  fail "profile import failed"
# OpenShell 0.1.15 reads --credential KEY from the environment. KEY=VALUE is rejected.
export E2E_TOKEN="$SECRET_VALUE"
"$CLI" provider create --name e2e-echo --type e2e-echo --credential E2E_TOKEN --workspace "$WORKSPACE" || \
  fail "provider create failed"

log "=== wait for the gateway CA in the sandbox namespace ==="
wait_until "sandbox client CA secret" kubectl -n "$NS" get secret openshell-client-tls

log "=== create sandbox with default-deny policy on Kata ==="
cat > /tmp/deny-policy.yaml <<'EOF'
version: 1
filesystem_policy:
  include_workdir: true
  read_only: [/bin, /usr, /lib, /lib64, /proc, /dev/urandom, /etc, /var/log, /sys/fs/cgroup]
  read_write: [/sandbox, /tmp, /dev/null]
landlock:
  compatibility: best_effort
EOF
DRIVER_CONFIG='{"kubernetes":{"pod":{"tolerations":[{"key":"kata.hops.ops.com.ai/enabled","operator":"Equal","value":"true","effect":"NoSchedule"}]}}}'
"$CLI" sandbox delete "$SANDBOX" --workspace "$WORKSPACE" >/dev/null 2>&1 || true
# Kata node provisioning can exceed the CLI default of 300 seconds.
"$CLI" sandbox create --name "$SANDBOX" --workspace "$WORKSPACE" --from "$IMAGE" \
  --policy /tmp/deny-policy.yaml --provider e2e-echo --no-auto-providers --detach \
  --timeout 900 --driver-config-json "$DRIVER_CONFIG" -- sleep 3600

log "=== wait for a hops-kata NodeClaim ==="
i=0
while [ "$i" -lt 60 ]; do
  if nodeclaim_present; then
    log "hops-kata NodeClaim present"
    break
  fi
  i=$((i + 1))
  sleep 10
done
if ! nodeclaim_present; then
  fail "no hops-kata NodeClaim appeared within 10 minutes"
fi
wait_until "sandbox workload Running" sandbox_running

POD=$(sandbox_pod)
[ -n "$POD" ] || fail "sandbox workload pod not found"
RUNTIME_GOT=$(kubectl -n "$NS" get pod "$POD" -o jsonpath='{.spec.runtimeClassName}')
log "pod=${POD} runtimeClassName=${RUNTIME_GOT}"
[ "$RUNTIME_GOT" = "$RUNTIME" ] || fail "pod runtimeClassName is '${RUNTIME_GOT}', expected ${RUNTIME}"
POD_NS=$(kubectl -n "$NS" get pod "$POD" -o jsonpath='{.metadata.namespace}')
[ "$POD_NS" = "$NS" ] || fail "OpenShell sandbox pod is in '${POD_NS}', expected ${NS}"
NODE=$(kubectl -n "$NS" get pod "$POD" -o jsonpath='{.spec.nodeName}')
[ -n "$NODE" ] || fail "sandbox pod is not scheduled"
NODE_LABEL=$(kubectl get node "$NODE" -o jsonpath='{.metadata.labels.kata\.hops\.ops\.com\.ai/enabled}' || true)
[ "$NODE_LABEL" = "true" ] || fail "sandbox is not running on a Kata nested-virtualization node"

log "=== prove Kata guest kernel differs from host ==="
HOST_KERNEL=$(kubectl get node "$NODE" -o jsonpath='{.status.nodeInfo.kernelVersion}')
GUEST_KERNEL=$("$CLI" sandbox exec "$SANDBOX" --workspace "$WORKSPACE" --no-tty --no-login-shell -- uname -r)
log "host kernel=${HOST_KERNEL}"
log "guest kernel=${GUEST_KERNEL}"
[ -n "$GUEST_KERNEL" ] || fail "could not read guest kernel"
[ "$GUEST_KERNEL" != "$HOST_KERNEL" ] || fail "guest kernel matches host kernel; workload is not inside a Kata microVM"
case "$GUEST_KERNEL" in
  *amzn*) fail "guest kernel looks like the AL2023 host kernel" ;;
esac
log "EVIDENCE kata host=${HOST_KERNEL} guest=${GUEST_KERNEL} runtimeClass=${RUNTIME_GOT} node=${NODE}"

log "=== filesystem policy ==="
WRITE_OK=$("$CLI" sandbox exec "$SANDBOX" --workspace "$WORKSPACE" --no-tty --no-login-shell -- sh -c 'echo sandbox-ok > /sandbox/e2e && cat /sandbox/e2e')
log "sandbox write=${WRITE_OK}"
[ "$WRITE_OK" = "sandbox-ok" ] || fail "write to /sandbox failed"
# /etc is root-owned, so a denial there can be Unix permissions rather than
# Landlock. /var/tmp is mode 1777 and is outside this policy, so a denial
# there is the filesystem policy.
if "$CLI" sandbox exec "$SANDBOX" --workspace "$WORKSPACE" --no-tty --no-login-shell -- sh -c 'echo denied > /var/tmp/openshell-e2e'; then
  fail "write outside allowed paths succeeded"
fi
log "EVIDENCE filesystem /sandbox write succeeded and /var/tmp write failed"

log "=== default deny blocks ${DENIED_HOST} and ${ALLOWED_HOST} ==="
if "$CLI" sandbox exec "$SANDBOX" --workspace "$WORKSPACE" --no-tty --no-login-shell -- curl -fsS --max-time 8 "https://${DENIED_HOST}"; then
  fail "egress to disallowed host ${DENIED_HOST} succeeded under default deny"
fi
if "$CLI" sandbox exec "$SANDBOX" --workspace "$WORKSPACE" --no-tty --no-login-shell -- curl -fsS --max-time 8 "https://${ALLOWED_HOST}"; then
  fail "egress to ${ALLOWED_HOST} succeeded before it was allowed"
fi
log "default deny blocked ${DENIED_HOST} and ${ALLOWED_HOST}"

log "=== allow ${ALLOWED_HOST} and keep ${DENIED_HOST} denied ==="
"$CLI" policy update "$SANDBOX" --workspace "$WORKSPACE" \
  --rule-name allowed_host --binary /usr/bin/curl \
  --add-endpoint "${ALLOWED_HOST}:443:read-only:rest:enforce" --wait
ALLOWED_OUT=$("$CLI" sandbox exec "$SANDBOX" --workspace "$WORKSPACE" --no-tty --no-login-shell -- curl -fsS --max-time 15 "https://${ALLOWED_HOST}")
[ -n "$ALLOWED_OUT" ] || fail "allowed host ${ALLOWED_HOST} returned an empty body"
if "$CLI" sandbox exec "$SANDBOX" --workspace "$WORKSPACE" --no-tty --no-login-shell -- curl -fsS --max-time 8 "https://${DENIED_HOST}"; then
  fail "egress to disallowed host ${DENIED_HOST} succeeded after allowing ${ALLOWED_HOST}"
fi
log "EVIDENCE egress allowed=${ALLOWED_HOST} denied=${DENIED_HOST}"

log "=== credential brokering ==="
VISIBLE=$("$CLI" sandbox exec "$SANDBOX" --workspace "$WORKSPACE" --no-tty --no-login-shell -- sh -c 'printf %s "$E2E_TOKEN"')
log "sandbox credential placeholder=${VISIBLE}"
[ -n "$VISIBLE" ] || fail "sandbox did not receive a credential placeholder"
[ "$VISIBLE" != "$SECRET_VALUE" ] || fail "sandbox can read the raw brokered credential"
case "$VISIBLE" in
  *"$SECRET_VALUE"*) fail "raw credential value is visible inside the sandbox" ;;
esac
# Expand the placeholder inside the sandbox. The supervisor replaces it with
# the brokered secret only on the profile endpoint.
BROKERED=$("$CLI" sandbox exec "$SANDBOX" --workspace "$WORKSPACE" --no-tty --no-login-shell -- \
  sh -c 'curl -fsS --max-time 10 -H "Authorization: Bearer $E2E_TOKEN" "$1"' sh "http://${ECHO_IP}:8080/")
log "brokered response=${BROKERED}"
echo "$BROKERED" | grep -q '"ok":true' || fail "brokered credential was not accepted by the allowed endpoint"
case "$BROKERED" in
  *"$SECRET_VALUE"*) fail "brokered response exposed the raw credential" ;;
esac
log "EVIDENCE credential placeholder=${VISIBLE} brokered=${BROKERED}"

log "=== audit events for denials ==="
# Sandbox network denials are supervisor OCSF events. `openshell logs` prints
# the shorthand line, for example:
# NET:OPEN [MED] DENIED /usr/bin/curl(...) -> example.org:443
i=0
LOGS=""
while [ "$i" -lt 12 ]; do
  LOGS=$("$CLI" logs "$SANDBOX" --workspace "$WORKSPACE" --since 15m --source sandbox -n 200 || true)
  if printf '%s\n' "$LOGS" | grep -q 'DENIED' && printf '%s\n' "$LOGS" | grep -q "$DENIED_HOST"; then
    break
  fi
  i=$((i + 1))
  sleep 5
done
printf '%s\n' "$LOGS"
printf '%s\n' "$LOGS" | grep -q 'DENIED' || fail "no DENIED audit event was emitted"
printf '%s\n' "$LOGS" | grep -q "$DENIED_HOST" || fail "denial audit event did not name ${DENIED_HOST}"
OCSF=$(kubectl -n "$GW_NS" exec statefulset/openshell -- cat /tmp/gateway-ocsf.jsonl 2>/dev/null || true)
log "gateway ocsf bytes=$(printf '%s' "$OCSF" | wc -c)"
log "EVIDENCE audit denial event found for ${DENIED_HOST}"

"$CLI" sandbox delete "$SANDBOX" --workspace "$WORKSPACE" >/dev/null 2>&1 || true
kill "$PF_PID" >/dev/null 2>&1 || true
kubectl -n default delete pod e2e-echo --ignore-not-found --wait=false >/dev/null 2>&1 || true
kubectl -n default delete service e2e-echo --ignore-not-found >/dev/null 2>&1 || true
kubectl -n "$NS" delete sandboxclaim "$CLAIM" --ignore-not-found --wait=false >/dev/null 2>&1 || true

log "PASS: OpenShell switch placement, Kata isolation, filesystem policy, egress policy, credential brokering, and denial audit events"
