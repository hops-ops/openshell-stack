import models.ai.com.ops.hops.v1alpha1 as stacksv1alpha1
import models.io.upbound.dev.meta.v1alpha1 as metav1alpha1

# ==============================================================================
# Unit tests for OpenShellStack XRD
#
# Philosophy: test YOUR API, not the provider's.
# ==============================================================================

_items = [
    # Default container runtime selects the shared supervisor pool and does not
    # install Agent Sandbox. The chart is pinned.
    metav1alpha1.CompositionTest {
        metadata.name = "default-container-runtime-uses-sidecar-topology"
        spec = {
            compositionPath = "apis/openshellstacks/composition.yaml"
            xrdPath = "apis/openshellstacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = stacksv1alpha1.OpenShellStack {
                metadata.name = "openshell"
                spec.clusterName = "my-cluster"
            }
            assertResources = [
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "openshell-namespace"
                    spec.forProvider.manifest.metadata.name = "openshell"
                }
                {
                    apiVersion = "helm.m.crossplane.io/v1beta1"
                    kind = "Release"
                    metadata.name = "openshell"
                    spec.forProvider = {
                        chart = {
                            name = "openshell"
                            repository = "oci://quay.io/ai-openshell/charts"
                            # renovate: datasource=docker depName=ai-openshell/charts/openshell registryUrl=quay.io
                            version = "0.1.15"
                        }
                        namespace = "openshell"
                        values = {
                            server = {
                                telemetryEnabled = False
                                ocsfLog.enabled = True
                                auth.allowUnauthenticatedUsers = False
                                credentialDrivers.kubernetesSecrets.enabled = False
                            }
                            gatewayConfig = {
                                "openshell.drivers.kubernetes" = {
                                    supervisor_topology = "gateway"
                                    allow_driver_config = False
                                }
                            }
                        }
                    }
                    spec.providerConfigRef = {
                        name = "my-cluster"
                        kind = "ProviderConfig"
                    }
                }
            ]
        }
    }

    # Kata runtime defaults to combined topology, dedicated supervisors, and
    # the nested-virt node selector. Tolerations enable driver config.
    metav1alpha1.CompositionTest {
        metadata.name = "kata-runtime-defaults-to-combined"
        spec = {
            compositionPath = "apis/openshellstacks/composition.yaml"
            xrdPath = "apis/openshellstacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = stacksv1alpha1.OpenShellStack {
                metadata.name = "openshell"
                spec = {
                    clusterName = "my-cluster"
                    runtimeClassName = "kata-clh"
                    tolerations = [
                        {
                            key = "kata.hops.ops.com.ai/enabled"
                            operator = "Equal"
                            value = "true"
                            effect = "NoSchedule"
                        }
                    ]
                    credentials = {
                        driver = "kubernetesSecrets"
                        secretsNamespace = "openshell-credentials"
                    }
                }
            }
            assertResources = [
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "openshell-credential-namespace"
                    spec.forProvider.manifest.metadata.name = "openshell-credentials"
                }
                {
                    apiVersion = "helm.m.crossplane.io/v1beta1"
                    kind = "Release"
                    metadata.name = "openshell"
                    spec.forProvider.values = {
                        server = {
                            defaultRuntimeClassName = "kata-clh"
                            drivers.kubernetes.allowDriverConfig = True
                            credentialDrivers.kubernetesSecrets = {
                                enabled = True
                                namespace = "openshell-credentials"
                                createNamespace = True
                            }
                        }
                        gatewayConfig = {
                            "openshell.drivers.kubernetes" = {
                                sandbox_node_selector = {
                                    "kata.hops.ops.com.ai/enabled" = "true"
                                }
                                allow_driver_config = True
                            }
                        }
                    }
                }
            ]
        }
    }

    # Nitro runtime class also defaults to combined and does not force the
    # Kata node selector.
    metav1alpha1.CompositionTest {
        metadata.name = "nitro-runtime-defaults-to-combined"
        spec = {
            compositionPath = "apis/openshellstacks/composition.yaml"
            xrdPath = "apis/openshellstacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = stacksv1alpha1.OpenShellStack {
                metadata.name = "openshell"
                spec = {
                    clusterName = "nitro-cluster"
                    runtimeClassName = "isolated-sandbox"
                }
            }
            assertResources = [
                {
                    apiVersion = "helm.m.crossplane.io/v1beta1"
                    kind = "Release"
                    metadata.name = "openshell"
                    spec.forProvider.values.server.defaultRuntimeClassName = "isolated-sandbox"
                    spec.providerConfigRef.name = "nitro-cluster"
                }
            ]
        }
    }

    # A sandbox namespace separate from the gateway copies only the CA.
    metav1alpha1.CompositionTest {
        metadata.name = "separate-sandbox-namespace-copies-gateway-ca"
        spec = {
            compositionPath = "apis/openshellstacks/composition.yaml"
            xrdPath = "apis/openshellstacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = stacksv1alpha1.OpenShellStack {
                metadata.name = "openshell"
                spec = {
                    clusterName = "my-cluster"
                    namespace = "openshell-gateway"
                    sandboxNamespace = "openshell"
                }
            }
            assertResources = [
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "openshell-client-ca-sync"
                    spec.forProvider.manifest.metadata = {
                        name = "openshell-client-ca-sync"
                        namespace = "openshell-gateway"
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "openshell-client-ca-sync-target-role"
                    spec.forProvider.manifest.metadata.namespace = "openshell"
                }
            ]
        }
    }

    # Explicit sidecar topology on Kata still selects the shared pool, and
    # the workload RuntimeClass stays kata-clh.
    metav1alpha1.CompositionTest {
        metadata.name = "explicit-sidecar-on-kata"
        spec = {
            compositionPath = "apis/openshellstacks/composition.yaml"
            xrdPath = "apis/openshellstacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = stacksv1alpha1.OpenShellStack {
                metadata.name = "openshell"
                spec = {
                    clusterName = "my-cluster"
                    runtimeClassName = "kata-clh"
                    topology = "sidecar"
                    supervisorRuntimeClassName = ""
                }
            }
            assertResources = [
                {
                    apiVersion = "helm.m.crossplane.io/v1beta1"
                    kind = "Release"
                    metadata.name = "openshell"
                    spec.forProvider.values = {
                        server.defaultRuntimeClassName = "kata-clh"
                        gatewayConfig = {
                            "openshell.drivers.kubernetes" = {
                                supervisor_topology = "gateway"
                            }
                        }
                    }
                }
            ]
        }
    }
]

items = _items
