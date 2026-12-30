# Local k3d ClusterSecretStore for the hub Argo CD namespace.
# In production, replace this with an AWS Secrets Manager, GCP Secret Manager,
# or Vault ClusterSecretStore named `fleet-secrets`.
apiVersion: v1
kind: ServiceAccount
metadata:
  name: hub-eso-openbao
  namespace: __HUB_NAMESPACE__
automountServiceAccountToken: false
---
apiVersion: external-secrets.io/v1
kind: ClusterSecretStore
metadata:
  name: __STORE_NAME__
spec:
  conditions:
    - namespaces:
        - __HUB_NAMESPACE__
  provider:
    vault:
      server: https://openbao.openbao.svc:8200
      path: secret
      version: v2
      caProvider:
        type: ConfigMap
        name: openbao-demo-ca
        namespace: openbao
        key: ca.crt
      auth:
        kubernetes:
          mountPath: hub-eso
          role: __ROLE__
          serviceAccountRef:
            name: hub-eso-openbao
            namespace: __HUB_NAMESPACE__
            audiences:
              - hub-eso
