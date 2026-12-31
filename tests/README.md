# Tests

## Unit Tests (test-render)

Validates composition logic without deploying resources.

```bash
make render
make validate
make test
```

## E2E Tests (e2etest-openshell)

Creates an EKS cluster with OSS Karpenter, installs KataStack v0.0.2 and the
AgentSandboxStack package from hops-ops/agent-sandbox-stack#5 with
`spec.openshell.enabled`, then applies OpenShellStack with `runtimeClassName:
kata-clh`. A verification Job claims a sandbox through that switch, then
creates an OpenShell sandbox and proves Kata isolation, Landlock filesystem
policy, egress policy, credential brokering, and denial audit events. The Job
writes its log to ConfigMap `e2e-verify-result` so diagnostics can print it
after the Job is deleted.

```bash
make e2e
```
