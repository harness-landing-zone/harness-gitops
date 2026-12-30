# Local k3d namespace-scoped SecretStore on the hub (for central hga-system
# org keys, DevEx-owned @agent org keys, or hub-hosted remote destinations).
# In production, replace with a cloud-native SecretStore (IRSA / Pod Identity / GKE WI).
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
      server: https://openbao.openbao.svc:8200
      path: secret
      version: v2
      caProvider:
        type: ConfigMap
        name: openbao-demo-ca
        key: ca.crt
      auth:
        kubernetes:
          mountPath: hub-eso
          role: __ROLE__
          serviceAccountRef:
            name: __SA_NAME__
            audiences:
              - __ROLE__
