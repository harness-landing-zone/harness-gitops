# Local k3d namespace-scoped SecretStore on a spoke cluster (agent_placement: spoke).
# Authenticates to hub OpenBao using the spoke's Kubernetes ServiceAccount JWT.
# In production, replace with an AWS Secrets Manager, GCP Secret Manager, or Vault SecretStore.
apiVersion: v1
kind: ServiceAccount
metadata:
  name: __SA_NAME__
  namespace: __NAMESPACE__
automountServiceAccountToken: false
---
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: __STORE_NAME__
  namespace: __NAMESPACE__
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
          path: __JWT_MOUNT__
          role: __ROLE__
          kubernetesServiceAccountToken:
            serviceAccountRef:
              name: __SA_NAME__
              audiences:
                - __ROLE__
