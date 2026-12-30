# Local k3d namespace-scoped SecretStore on a spoke cluster.
# Authenticates to hub OpenBao using the spoke's Kubernetes ServiceAccount JWT.
# In production, replace with an AWS Secrets Manager, GCP Secret Manager, or Vault SecretStore.
apiVersion: v1
kind: ServiceAccount
metadata:
  name: hga-harness-key-bu1
  namespace: hga-system
automountServiceAccountToken: false
---
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: hga-harness-key-bu1
  namespace: hga-system
spec:
  provider:
    vault:
      server: https://k3d-hga-hub-server-0:30200
      path: secret
      version: v2
      caProvider:
        type: ConfigMap
        name: openbao-demo-ca
        key: ca.crt
      auth:
        jwt:
          path: jwt-__SPOKE__
          role: __SPOKE__-bu1
          kubernetesServiceAccountToken:
            serviceAccountRef:
              name: hga-harness-key-bu1
              audiences:
                - __SPOKE__-bu1
