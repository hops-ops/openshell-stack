# AGENTS

- Avoid Upbound-hosted configuration packages (paid-account restrictions). Favor crossplane-contrib packages.
- Target Crossplane 2+: do not set deletionPolicy on managed resources; use managementPolicies and defaults.
- Install NVIDIA OpenShell from the official Helm chart `oci://quay.io/ai-openshell/charts/openshell`. Pin the chart version.
- Do not install the Agent Sandbox controller. `hops-ops/agent-sandbox-stack` owns `agents.x-k8s.io`. The OpenShell chart preflight fails when that API is missing.
- OpenShell 0.1 replaced the 0.0 `combined` and `sidecar` pod topologies with a supervisor Pod per sandbox. Keep the supervisor off the workload RuntimeClass unless `supervisorRuntimeClassName` is set.
- Default sandbox policy is deny-by-default for network egress. Do not weaken chart TLS or mTLS defaults.
