import base64
import file
import datetime
import math
import models.ai.com.ops.hops.v1alpha1 as stacksv1alpha1
import models.io.upbound.dev.meta.v1alpha1 as metav1alpha1

# ==============================================================================
# E2E Test for OpenShellStack on AWS
#
# Creates an EKS cluster with OSS Karpenter, installs Kata from kata-stack
# v0.0.2 and the Agent Sandbox controller from the agent-sandbox-stack
# pull request package with spec.openshell enabled,
# applies OpenShellStack with runtimeClassName kata-clh, then proves the
# sandbox isolation, policy, credential, and audit guarantees.
#
# Run: make e2e
# ==============================================================================

_creds = file.read("secrets/aws-creds")
_base64_creds = base64.encode(_creds)
_aws_access_key_id = [line.split("=", 1)[1].strip() for line in _creds.split("\n") if line.strip().startswith("aws_access_key_id")][0]
_aws_secret_access_key = [line.split("=", 1)[1].strip() for line in _creds.split("\n") if line.strip().startswith("aws_secret_access_key")][0]
_aws_session_token = [line.split("=", 1)[1].strip() for line in _creds.split("\n") if line.strip().startswith("aws_session_token")][0]
_region = file.read("env/AWS_REGION").strip()
_account_id = file.read("env/AWS_ACCOUNT_ID").strip()
_admin_role_arn = file.read("env/ADMIN_ROLE_ARN").strip()
_github_run_id = file.read("env/GITHUB_RUN_ID").strip()
_private_subnet_ids = [
    file.read("env/PRIVATE_SUBNET_ID_A").strip()
    file.read("env/PRIVATE_SUBNET_ID_B").strip()
]
_verify_script = file.read("verify.sh")

_now = str(int(math.floor(datetime.ticks())))
_test_name = "e2e-osh-" + _now
_namespace = "default"
_node_role = _test_name + "-node"
_node_pool = "hops-kata"

_items = [
    metav1alpha1.E2ETest {
        metadata.name = "openshell-e2e"
        spec = {
            crossplane = {
                autoUpgrade.channel = "Rapid"
            }
            defaultConditions = ["Ready"]
            timeoutSeconds = 4800
            cleanupTimeoutSeconds = 1500
            setupTimeoutSeconds = 900
            skipDelete = False

            initResources = [
                {
                    apiVersion = "v1"
                    kind = "Secret"
                    metadata = {
                        name = "provider-helm-aws"
                        namespace = "crossplane-system"
                    }
                    data = {
                        AWS_ACCESS_KEY_ID = base64.encode(_aws_access_key_id)
                        AWS_SECRET_ACCESS_KEY = base64.encode(_aws_secret_access_key)
                        AWS_SESSION_TOKEN = base64.encode(_aws_session_token)
                    }
                }
                {
                    apiVersion = "pkg.crossplane.io/v1beta1"
                    kind = "DeploymentRuntimeConfig"
                    metadata.name = "provider-helm-public-ecr"
                    spec.deploymentTemplate.spec = {
                        selector.matchLabels = {
                            "pkg.crossplane.io/provider" = "provider-helm-public-ecr"
                        }
                        template.metadata.labels = {
                            "pkg.crossplane.io/provider" = "provider-helm-public-ecr"
                        }
                        template.spec.containers = [
                        {
                            name = "package-runtime"
                            env = [
                                {
                                    name = "AWS_ACCESS_KEY_ID"
                                    valueFrom.secretKeyRef = {name = "provider-helm-aws", key = "AWS_ACCESS_KEY_ID"}
                                }
                                {
                                    name = "AWS_SECRET_ACCESS_KEY"
                                    valueFrom.secretKeyRef = {name = "provider-helm-aws", key = "AWS_SECRET_ACCESS_KEY"}
                                }
                                {
                                    name = "AWS_SESSION_TOKEN"
                                    valueFrom.secretKeyRef = {name = "provider-helm-aws", key = "AWS_SESSION_TOKEN"}
                                }
                                {name = "AWS_REGION", value = "us-east-1"}
                                {name = "AWS_DEFAULT_REGION", value = "us-east-1"}
                                {name = "AWS_EC2_METADATA_DISABLED", value = "true"}
                            ]
                        }
                        ]
                    }
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Configuration"
                    metadata.name = "aws-eks-cluster"
                    # renovate: datasource=github-releases depName=hops-ops/aws-eks-cluster
                    spec.package = "ghcr.io/hops-ops/aws-eks-cluster:v0.10.1"
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Configuration"
                    metadata.name = "hops-ops-kata-stack"
                    # renovate: datasource=github-releases depName=hops-ops/kata-stack
                    spec.package = "ghcr.io/hops-ops/kata-stack:v0.0.2"
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Configuration"
                    metadata.name = "hops-ops-agent-sandbox-stack"
                    # Package published by hops-ops/agent-sandbox-stack#5.
                    spec.package = "ghcr.io/hops-ops/agent-sandbox-stack:pr-5-3f11907525457c08f84c01a507160884c79b68b2"
                }
            ]

            extraResources = [
                {
                    apiVersion = "v1"
                    kind = "Secret"
                    metadata = {
                        name = "aws-creds"
                        namespace = _namespace
                    }
                    data = {
                        creds = _base64_creds
                    }
                }
                {
                    apiVersion = "aws.m.upbound.io/v1beta1"
                    kind = "ProviderConfig"
                    metadata = {
                        name = "default"
                        namespace = _namespace
                    }
                    spec = {
                        credentials = {
                            source = "Secret"
                            secretRef = {
                                namespace = _namespace
                                name = "aws-creds"
                                key = "creds"
                            }
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "ProviderConfig"
                    metadata = {
                        name = "default"
                        namespace = "default"
                    }
                    spec = {
                        credentials = {
                            source = "InjectedIdentity"
                        }
                    }
                }
                {
                    apiVersion = "pkg.crossplane.io/v1beta1"
                    kind = "DeploymentRuntimeConfig"
                    metadata.name = "crossplane-contrib-provider-kubernetes"
                    spec.serviceAccountTemplate.metadata.name = "crossplane-contrib-provider-kubernetes"
                }
                {
                    apiVersion = "v1"
                    kind = "ServiceAccount"
                    metadata = {
                        name = "crossplane-contrib-provider-kubernetes"
                        namespace = "crossplane-system"
                    }
                }
                {
                    apiVersion = "rbac.authorization.k8s.io/v1"
                    kind = "ClusterRoleBinding"
                    metadata.name = "crossplane-contrib-provider-kubernetes-admin"
                    roleRef = {
                        apiGroup = "rbac.authorization.k8s.io"
                        kind = "ClusterRole"
                        name = "cluster-admin"
                    }
                    subjects = [
                        {
                            kind = "ServiceAccount"
                            name = "crossplane-contrib-provider-kubernetes"
                            namespace = "crossplane-system"
                        }
                    ]
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Provider"
                    metadata.name = "crossplane-contrib-provider-kubernetes"
                    spec = {
                        package = "xpkg.crossplane.io/crossplane-contrib/provider-kubernetes:v1.2.0"
                        runtimeConfigRef.name = "crossplane-contrib-provider-kubernetes"
                    }
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Provider"
                    metadata.name = "crossplane-contrib-provider-helm"
                    spec = {
                        package = "xpkg.crossplane.io/crossplane-contrib/provider-helm:v1.6.0"
                        runtimeConfigRef.name = "provider-helm-public-ecr"
                    }
                }
                {
                    apiVersion = "aws.hops.ops.com.ai/v1alpha1"
                    kind = "EKSCluster"
                    metadata = {
                        name = _test_name
                        namespace = _namespace
                    }
                    spec = {
                        adminRoleArn = _admin_role_arn
                        clusterName = _test_name
                        region = _region
                        accountId = _account_id
                        version = "1.35"
                        subnetIds = _private_subnet_ids
                        providerConfigRef = {
                            name = "default"
                            kind = "ProviderConfig"
                        }
                        kubernetesProviderConfigRef = {
                            name = "default"
                            kind = "ProviderConfig"
                        }
                        tags = {
                            e2etest = "true"
                            "test-run" = _now
                            "github-run-id" = _github_run_id
                            repo = "https://github.com/hops-ops/openshell-stack"
                        }
                        publicAccess = True
                        oidc.enabled = True
                        fargate = {
                            enabled = True
                            profileName = "a-bootstrap"
                            subnetIds = [_private_subnet_ids[0]]
                        }
                        addons.vpcCni.configurationValues = "{\"enableNetworkPolicy\":\"true\"}"
                        karpenter = {
                            enabled = True
                            nodePools.default.limits = {
                                cpu = "8"
                                memory = "32Gi"
                            }
                            nodePools.default.requirements = [
                                {
                                    key = "karpenter.sh/capacity-type"
                                    operator = "In"
                                    values = ["on-demand"]
                                }
                                {
                                    key = "karpenter.k8s.aws/instance-category"
                                    operator = "In"
                                    values = ["c", "m", "r"]
                                }
                                {
                                    key = "karpenter.k8s.aws/instance-generation"
                                    operator = "Gte"
                                    values = ["6"]
                                }
                                {
                                    key = "kubernetes.io/os"
                                    operator = "In"
                                    values = ["linux"]
                                }
                                {
                                    key = "kubernetes.io/arch"
                                    operator = "In"
                                    values = ["amd64"]
                                }
                            ]
                        }
                    }
                }
            ]

            manifests = [
                # Chainsaw deletes these manifests in apply order. OpenShellStack
                # goes first, then AgentSandboxStack, then KataStack, so
                # kata-deploy can uninstall while nodes still exist.
                stacksv1alpha1.OpenShellStack {
                    metadata = {
                        name = _test_name
                        namespace = _namespace
                    }
                    spec = {
                        clusterName = _test_name
                        labels = {
                            "hops.ops.com.ai/e2etest" = "true"
                            "hops.ops.com.ai/test-run" = _now
                        }
                        namespace = "openshell-gateway"
                        sandboxNamespace = "openshell"
                        runtimeClassName = "kata-clh"
                        topology = "combined"
                        allowDriverConfig = True
                        nodeSelector = {
                            "kata.hops.ops.com.ai/enabled" = "true"
                        }
                        tolerations = [
                            {
                                key = "kata.hops.ops.com.ai/enabled"
                                operator = "Equal"
                                value = "true"
                                effect = "NoSchedule"
                            }
                        ]
                    }
                }
                {
                    apiVersion = "hops.ops.com.ai/v1alpha1"
                    kind = "AgentSandboxStack"
                    metadata = {
                        name = "agent-sandbox"
                        namespace = _namespace
                    }
                    spec = {
                        clusterName = _test_name
                        sandboxRouter.enabled = False
                        openshell = {
                            enabled = True
                            sandboxNamespace = "openshell"
                            runtimeClassName = "kata-clh"
                        }
                        sandboxTemplate = {
                            enabled = True
                            runtimeClassName = "kata-clh"
                            nodeSelector = {
                                "kata.hops.ops.com.ai/enabled" = "true"
                            }
                            tolerations = [
                                {
                                    key = "kata.hops.ops.com.ai/enabled"
                                    operator = "Equal"
                                    value = "true"
                                    effect = "NoSchedule"
                                }
                            ]
                        }
                        warmPool = {
                            enabled = True
                            replicas = 1
                        }
                    }
                }
                {
                    apiVersion = "hops.ops.com.ai/v1alpha1"
                    kind = "KataStack"
                    metadata = {
                        name = "kata"
                        namespace = _namespace
                    }
                    spec = {
                        clusterName = _test_name
                        namespace = "kata-system"
                        labels = {
                            "hops.ops.com.ai/e2etest" = "true"
                            "hops.ops.com.ai/test-run" = _now
                        }
                        karpenter = {
                            enabled = True
                            role = _node_role
                            clusterName = _test_name
                            nodePoolName = _node_pool
                            instanceFamilies = ["c8i", "m8i", "r8i", "c7i", "m7i", "r7i"]
                            includeMetal = False
                            capacityTypes = ["on-demand"]
                            minCPU = 2
                            limits = {
                                cpu = "8"
                                memory = "32Gi"
                            }
                            subnetSelectorTerms = [
                                {id = _private_subnet_ids[0]}
                                {id = _private_subnet_ids[1]}
                            ]
                            securityGroupSelectorTerms = [
                                {
                                    tags = {
                                        "aws:eks:cluster-name" = _test_name
                                    }
                                }
                            ]
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {
                        name = "e2e-verify-sa"
                        namespace = _namespace
                    }
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "v1"
                            kind = "ServiceAccount"
                            metadata = {
                                name = "e2e-openshell-verify"
                                namespace = "default"
                            }
                        }
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {
                        name = "e2e-verify-role"
                        namespace = _namespace
                    }
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "rbac.authorization.k8s.io/v1"
                            kind = "ClusterRole"
                            metadata.name = "e2e-openshell-verify"
                            rules = [
                                {
                                    apiGroups = [""]
                                    resources = ["pods", "pods/exec", "pods/log", "pods/portforward", "services", "nodes", "namespaces", "events", "secrets"]
                                    verbs = ["get", "list", "watch", "create", "delete"]
                                }
                                {
                                    apiGroups = [""]
                                    resources = ["configmaps"]
                                    verbs = ["get", "create", "update", "patch"]
                                }
                                {
                                    apiGroups = ["apps"]
                                    resources = ["daemonsets", "statefulsets"]
                                    verbs = ["get", "list"]
                                }
                                {
                                    apiGroups = ["apps"]
                                    resources = ["statefulsets"]
                                    verbs = ["get", "list"]
                                }
                                {
                                    apiGroups = ["karpenter.sh"]
                                    resources = ["nodepools", "nodeclaims"]
                                    verbs = ["get", "list", "watch"]
                                }
                                {
                                    apiGroups = ["node.k8s.io"]
                                    resources = ["runtimeclasses"]
                                    verbs = ["get", "list"]
                                }
                                {
                                    apiGroups = ["networking.k8s.io"]
                                    resources = ["networkpolicies"]
                                    verbs = ["get", "list"]
                                }
                                {
                                    apiGroups = ["apiextensions.k8s.io"]
                                    resources = ["customresourcedefinitions"]
                                    verbs = ["get", "list"]
                                }
                                {
                                    apiGroups = ["agents.x-k8s.io"]
                                    resources = ["sandboxes"]
                                    verbs = ["get", "list", "watch"]
                                }
                                {
                                    apiGroups = ["extensions.agents.x-k8s.io"]
                                    resources = ["sandboxclaims", "sandboxtemplates", "sandboxwarmpools"]
                                    verbs = ["get", "list", "watch", "create", "delete"]
                                }
                            ]
                        }
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {
                        name = "e2e-verify-binding"
                        namespace = _namespace
                    }
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "rbac.authorization.k8s.io/v1"
                            kind = "ClusterRoleBinding"
                            metadata.name = "e2e-openshell-verify"
                            roleRef = {
                                apiGroup = "rbac.authorization.k8s.io"
                                kind = "ClusterRole"
                                name = "e2e-openshell-verify"
                            }
                            subjects = [
                                {
                                    kind = "ServiceAccount"
                                    name = "e2e-openshell-verify"
                                    namespace = "default"
                                }
                            ]
                        }
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {
                        name = "e2e-verify-script"
                        namespace = _namespace
                    }
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "v1"
                            kind = "ConfigMap"
                            metadata = {
                                name = "e2e-openshell-verify"
                                namespace = "default"
                            }
                            data = {
                                "verify.sh" = _verify_script
                            }
                        }
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {
                        name = "e2e-verify-job"
                        namespace = _namespace
                    }
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "batch/v1"
                            kind = "Job"
                            metadata = {
                                name = "e2e-openshell-verify"
                                namespace = "default"
                            }
                            spec = {
                                backoffLimit = 0
                                activeDeadlineSeconds = 3600
                                template.metadata.annotations = {
                                    # The verifier waits while the cluster is still scaling.
                                    # Without this, Karpenter consolidates the underused node
                                    # and the Job fails before any policy check runs.
                                    "karpenter.sh/do-not-disrupt" = "true"
                                }
                                template.spec = {
                                    restartPolicy = "Never"
                                    serviceAccountName = "e2e-openshell-verify"
                                    containers = [
                                        {
                                            name = "verify"
                                            image = "docker.io/alpine/k8s:1.33.4"
                                            # Stream the log so live diagnostics can read it
                                            # while the Job is still running.
                                            command = ["/bin/sh", "-c", "touch /tmp/verify.log; tail -n +1 -f /tmp/verify.log & tailpid=$!; /bin/sh /scripts/verify.sh >> /tmp/verify.log 2>&1; rc=$?; sleep 1; kill $tailpid 2>/dev/null || true; kubectl -n default create configmap e2e-verify-result --from-file=verify.log=/tmp/verify.log --dry-run=client -o yaml | kubectl apply -f - || true; exit $rc"]
                                            volumeMounts = [
                                                {
                                                    name = "scripts"
                                                    mountPath = "/scripts"
                                                }
                                            ]
                                        }
                                    ]
                                    volumes = [
                                        {
                                            name = "scripts"
                                            configMap = {
                                                name = "e2e-openshell-verify"
                                                defaultMode = 493
                                            }
                                        }
                                    ]
                                }
                            }
                        }
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                        readiness = {
                            policy = "DeriveFromCelQuery"
                            celQuery = "has(object.status.succeeded) && object.status.succeeded > 0"
                        }
                    }
                }
                {
                    apiVersion = "protection.crossplane.io/v1beta1"
                    kind = "Usage"
                    metadata = {
                        name = "e2e-openshell-uses-helm-pc"
                        namespace = _namespace
                    }
                    spec = {
                        replayDeletion = True
                        of = {
                            apiVersion = "helm.m.crossplane.io/v1beta1"
                            kind = "ProviderConfig"
                            resourceRef.name = _test_name
                        }
                        by = {
                            apiVersion = "helm.m.crossplane.io/v1beta1"
                            kind = "Release"
                            resourceRef.name = "openshell"
                        }
                    }
                }
                {
                    apiVersion = "protection.crossplane.io/v1beta1"
                    kind = "Usage"
                    metadata = {
                        name = "e2e-katadeploy-uses-helm-pc"
                        namespace = _namespace
                    }
                    spec = {
                        replayDeletion = True
                        of = {
                            apiVersion = "helm.m.crossplane.io/v1beta1"
                            kind = "ProviderConfig"
                            resourceRef.name = _test_name
                        }
                        by = {
                            apiVersion = "helm.m.crossplane.io/v1beta1"
                            kind = "Release"
                            resourceRef.name = "kata-deploy"
                        }
                    }
                }
                {
                    apiVersion = "protection.crossplane.io/v1beta1"
                    kind = "Usage"
                    metadata = {
                        name = "e2e-katanodepool-uses-k8s-pc"
                        namespace = _namespace
                    }
                    spec = {
                        replayDeletion = True
                        of = {
                            apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                            kind = "ProviderConfig"
                            resourceRef.name = _test_name
                        }
                        by = {
                            apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                            kind = "Object"
                            resourceRef.name = "kata-nodepool"
                        }
                    }
                }
            ]
        }
    }
]

items = _items
