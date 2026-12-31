# openshell-stack

Installs [NVIDIA OpenShell](https://docs.nvidia.com/openshell) on Kubernetes.
OpenShell is a CNCF Sandbox runtime that governs AI agents with a gateway,
a supervisor, Landlock filesystem policy, seccomp and privilege drop, network
egress policy, credential brokering, Cedar policies, and OCSF audit events.

**API group:** `hops.ops.com.ai`

## What it creates

| Resource | When | Purpose |
|---|---|---|
| Namespace `openshell` | Always | Helm release namespace |
| Helm Release `openshell` | Always | Chart `0.1.15` from `oci://quay.io/ai-openshell/charts` |
| Namespace `openshell-credentials` | `credentials.driver: kubernetesSecrets` | Provider credential Secrets |
| Job `openshell-client-ca-sync` | `sandboxNamespace` differs from the release namespace | Copies only `ca.crt` from `openshell-client-tls` into the sandbox namespace |

The chart preflight requires the Agent Sandbox API (`agents.x-k8s.io`). This
stack does not install that controller.

## Agent Sandbox

OpenShell's Kubernetes driver creates `agents.x-k8s.io` Sandbox resources.
[`hops-ops/agent-sandbox-stack`](https://github.com/hops-ops/agent-sandbox-stack)
already installs that controller and its CRDs. OpenShellStack requires
AgentSandboxStack to be present and does not install the controller itself.
Installing it here would race AgentSandboxStack for the same cluster-scoped
CRDs and controller Deployment. The Helm chart also refuses to install Agent
Sandbox; its preflight only checks that the API exists.

Apply AgentSandboxStack first. The live e2e installs the package from
[`hops-ops/agent-sandbox-stack#5`](https://github.com/hops-ops/agent-sandbox-stack/pull/5)
with `spec.openshell.enabled` so the sandbox template and warm pool land in
the OpenShell sandbox namespace. That switch stays default-off for other
installs.

Shared-mode supervisors mount `openshell-client-tls` from the sandbox
namespace and read `ca.crt`. The chart creates that Secret in the gateway
namespace. When `sandboxNamespace` is a different namespace, that namespace
must already exist, and this stack copies only the CA into it. The client
private key stays in the gateway namespace.

## Prerequisites

1. Crossplane with `provider-helm` and `provider-kubernetes`.
2. AgentSandboxStack, or another install of the Agent Sandbox controller and CRDs.
3. A CNI that enforces ingress and egress NetworkPolicy. On EKS, VPC CNI must
   run `aws-eks-nodeagent` with `--enable-network-policy=true`.
4. For Kata sandboxes, [`hops-ops/kata-stack`](https://github.com/hops-ops/kata-stack)
   and nodes that expose nested virtualization.
5. A default StorageClass, or set `workspaceStorageClass` and `dataStorageClass`.

## Usage

```yaml
apiVersion: hops.ops.com.ai/v1alpha1
kind: OpenShellStack
metadata:
  name: openshell
  namespace: default
spec:
  clusterName: my-cluster
```

This installs OpenShell `0.1.15` in `openshell`. Sandboxes use the cluster
default runtime. Network egress stays denied until a sandbox policy or an
attached provider allows a destination. Filesystem policy stays at the
OpenShell restrictive default: the workspace is writable, system paths are
read-only, and other writes fail.

## Topology

OpenShell 0.0 ran the supervisor in the agent pod as `combined` or `sidecar`.
OpenShell 0.1 removed those modes. The chart now runs a supervisor Pod per
sandbox unless `supervisorTopology` selects a shared pool.

This API keeps the names platform engineers used for the old modes:

| `spec.topology` | Default when | Effective 0.1 placement |
|---|---|---|
| `combined` | `runtimeClassName` is `kata-*` or `isolated-sandbox` | One supervisor Pod per sandbox. The supervisor stays on the node runtime so it is outside the guest. |
| `sidecar` | Any other runtime, including the cluster default | Shared supervisor pool (`supervisor_topology=gateway`). |

Set `spec.topology` to override the default. Set `spec.supervisorTopology` to
`gateway` or `node` to choose the shared pool directly. Leave
`supervisorRuntimeClassName` empty so a Kata or Nitro sandbox does not pull
the trusted supervisor into the guest.

## Kata and Nitro

```yaml
spec:
  clusterName: production-cluster
  runtimeClassName: kata-clh
  topology: combined
  nodeSelector:
    kata.hops.ops.com.ai/enabled: "true"
  tolerations:
  - key: kata.hops.ops.com.ai/enabled
    operator: Equal
    value: "true"
    effect: NoSchedule
```

`runtimeClassName: kata-clh` is passed to the chart as
`server.defaultRuntimeClassName`. Resource admission stays disabled so
kata-deploy can own that RuntimeClass. Callers still cannot change the
runtime class unless `allowDriverConfig` is true. `isolated-sandbox` selects the Nitro guest
runtime the same way. KataStack labels nested-virt nodes
`kata.hops.ops.com.ai/enabled=true` and taints them
`kata.hops.ops.com.ai/enabled=true:NoSchedule`. OpenShell 0.1.15 can set a
sandbox node selector, and it cannot set default sandbox tolerations. When
`spec.tolerations` is non-empty, the stack enables Kubernetes driver config
and records the tolerations in `status.requiredTolerations`. Sandbox create
requests must pass those tolerations in driver config:

```bash
openshell sandbox create --driver-config-json '{"kubernetes":{"pod":{"tolerations":[{"key":"kata.hops.ops.com.ai/enabled","operator":"Equal","value":"true","effect":"NoSchedule"}]}}}'
```

## Credentials and policy

Provider credentials stay in the gateway's encrypted database by default.
Set `credentials.driver: kubernetesSecrets` to store them in
`openshell-credentials`. The stack does not create provider instances or
import profiles; those are gateway API objects and can contain secret values.

Cedar is the policy language OpenShell accepts alongside YAML. The gateway
evaluates Cedar policies. This stack does not install a separate Cedar engine.

Gateway OCSF JSONL is enabled by default (`server.ocsfLog.enabled`). Denial
events also appear in `openshell logs` and in the gateway log.

## Later integration points

These are intentionally not built here:

- `hops-ops/agent-sandbox-stack` templates and claims, behind an opt-in
  `openshell` section.
- `hops-ops/holmes-stack` agents, which can create sandboxes through the
  OpenShell gateway instead of running tools on the host.

## Status

```yaml
status:
  ready: true
  namespace: openshell
  releaseName: openshell
  chartVersion: 0.1.15
  runtimeClassName: kata-clh
  topology: combined
  supervisorMode: dedicated
  agentSandboxRequired: true
  credentialDriver: encryptedDatabase
  ocsfLogEnabled: true
```

## Development

```bash
make render
make validate
make test
```

## E2E

CI creates a real EKS cluster with [`aws-eks-cluster`](https://github.com/hops-ops/aws-eks-cluster)
`v0.10.1` and self-managed OSS Karpenter, installs KataStack `v0.0.2` and
the agent-sandbox-stack pull request package with `spec.openshell` enabled,
then applies OpenShellStack with `runtimeClassName: kata-clh`. A verification
Job claims a sandbox from that switch, then creates an OpenShell sandbox in
the same namespace and proves:

1. The claimed sandbox lands in the OpenShell namespace and runs on Kata. The
   OpenShell workload also runs on Kata, and the guest kernel differs from the
   host kernel.
2. A write outside the allowed paths fails, and a write under `/sandbox` works.
3. Egress to a disallowed host is blocked, and an allowed host succeeds.
4. The agent can call an allowed endpoint with a brokered credential and cannot
   read the raw credential.
5. Denial audit events are emitted.

The Job writes its log to ConfigMap `e2e-verify-result`. Diagnostics print that
ConfigMap while the cluster is up. Cleanup deletes OpenShellStack, then
AgentSandboxStack, then KataStack, then the cluster. A leftover-cleanup job
deletes any remaining `e2e-osh-*` clusters.

```bash
make e2e
```

## License

Apache-2.0
