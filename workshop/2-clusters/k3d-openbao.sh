#!/usr/bin/env bash
# Local k3d OpenBao helper. Treats OpenBao strictly as a local stand-in for
# AWS Secrets Manager / GCP Secret Manager / Vault. Credentials pass over stdin
# or stay inside the openbao-0 pod (never printed or saved in Git/Terraform).
#
# Subcommands:
#   tls                                                 Generate local CA + SAN server cert (openbao-tls, openbao-demo-ca)
#   init                                                Init/unseal OpenBao, enable secret/ KV v2, TokenReview RBAC, hub-eso mount
#   seed [stage1-state-path]                            Seed all Stage 1 tenant_controller_tokens at orgs/<tenant>/harness
#   hub-store [hub-namespace] [store-name]              Configure hub role + apply ClusterSecretStore (default: hga-hub-agent, fleet-secrets)
#   hub-org-store <namespace> <tenant> [store-name]     Configure hub namespace SecretStore for org key (central hga-system or @agent)
#   hub-dest-store <agent-ns> <spoke> <agent> [store]   Configure hub namespace SecretStore for a spoke remote workload destination
#   spoke-auth <spoke> [tenant] [namespace]             Configure spoke JWT mount/role, NodePort 30200, NetworkPolicy, CA ConfigMap
#   spoke-store <spoke> [tenant] [namespace]            Run spoke-auth, wait for spoke ESO CRD, and apply spoke SecretStore
#   register-cluster <spoke>                            Read cluster-admin JSON from stdin and write clusters/<spoke>
#   register-destination <spoke> <agent>                Read scoped destination JSON from stdin and write destinations/<spoke>/<agent>
set +x
set -euo pipefail

workshop_dir=$(cd "$(dirname "$0")" && pwd)
stores_dir="$workshop_dir/openbao/stores"
export KUBECONFIG="$HOME/.kube/config"
hub_context=${HUB_CONTEXT:-k3d-hga-hub}
hub_eso_ns=${HUB_ESO_NAMESPACE:-external-secrets}
spoke_eso_ns=${SPOKE_ESO_NAMESPACE:-hga-system}
hub_bao_mount=hub-eso
hub_store_default=fleet-secrets
wait_timeout=${OPENBAO_WAIT_TIMEOUT:-300}

fail() { printf '%s\n' "$*" >&2; exit 1; }
kh() { kubectl --context "$hub_context" --request-timeout=25s "$@"; }

validate_dns_label() {
  local value=$1 label=${2:-name}
  [[ $value =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ && ${#value} -le 63 ]] ||
    fail "Invalid $label: '$value' (must be a DNS-1123 label)."
}

validate_spoke() {
  local name=$1
  [[ $name =~ ^spoke-[a-z0-9]([-a-z0-9]*[a-z0-9])?$ && ${#name} -le 63 ]] ||
    fail "Invalid spoke name: '$name' (expected spoke-<name>)."
}

validate_tenant() {
  local tenant=$1
  [[ $tenant =~ ^[a-z][a-z0-9]*(_[a-z0-9]+)*$ ]] ||
    fail "Invalid tenant identifier: '$tenant' (lowercase letters, digits, underscores)."
}

tenant_dns() {
  printf '%s' "${1//_/-}"
}

render_template() {
  local template=$1
  shift
  local content
  content=$(cat "$template")
  local pair key val
  for pair in "$@"; do
    key=${pair%%=*}
    val=${pair#*=}
    content=${content//"$key"/"$val"}
  done
  printf '%s\n' "$content"
}

# Run bao inside openbao-0 using the in-pod token file (never in argv or logs).
in_bao() {
  kh -n openbao exec -i openbao-0 -- sh -ec '
    unset BAO_SKIP_VERIFY VAULT_SKIP_VERIFY
    export BAO_ADDR=https://127.0.0.1:8200
    export BAO_CACERT=/openbao/tls/ca.crt
    test -s "$BAO_CACERT"
    test -s /home/openbao/.bao-token
    BAO_TOKEN=$(cat /home/openbao/.bao-token)
    export BAO_TOKEN
    exec "$@"
  ' sh "$@" 2>/dev/null
}
bao() { in_bao bao "$@"; }

wait_for_ctx() {
  local ctx=$1 deadline=$2 description=$3 remaining
  shift 3
  remaining=$((deadline - SECONDS))
  if ((remaining > 0)); then
    printf 'Waiting up to %ss for %s.\n' "$remaining" "$description"
    if kubectl --context "$ctx" --request-timeout="${remaining}s" wait --timeout="${remaining}s" "$@" >/dev/null 2>&1; then
      return
    fi
  fi
  fail "OpenBao setup timed out while waiting for $description."
}

wait_for_hub() {
  wait_for_ctx "$hub_context" "$@"
}

# Wait for an ESO installation's CRD, all three deployments, webhook EndpointSlice,
# and validating webhook CA bundle before applying any ClusterSecretStore/SecretStore.
wait_for_eso() {
  local ctx=$1 eso_ns=$2 crd_name=$3 deadline=$4
  local dep remaining ready

  wait_for_ctx "$ctx" "$deadline" "CRD $crd_name on $ctx to be created" \
    --for=create "crd/$crd_name"
  wait_for_ctx "$ctx" "$deadline" "CRD $crd_name on $ctx to be Established" \
    --for=condition=Established "crd/$crd_name"

  for dep in external-secrets external-secrets-cert-controller external-secrets-webhook; do
    wait_for_ctx "$ctx" "$deadline" "deployment $eso_ns/$dep on $ctx to be created" \
      -n "$eso_ns" --for=create "deployment/$dep"
    wait_for_ctx "$ctx" "$deadline" "deployment $eso_ns/$dep on $ctx to be Available" \
      -n "$eso_ns" --for=condition=Available "deployment/$dep"
  done

  wait_for_ctx "$ctx" "$deadline" "EndpointSlice for $eso_ns/external-secrets-webhook on $ctx to be created" \
    -n "$eso_ns" --for=create endpointslices.discovery.k8s.io -l kubernetes.io/service-name=external-secrets-webhook

  printf 'Waiting for a Ready endpoint on %s/external-secrets-webhook (%s).\n' "$eso_ns" "$ctx"
  ready=false
  while ((SECONDS < deadline)); do
    if kubectl --context "$ctx" --request-timeout=25s -n "$eso_ns" \
      get endpointslices.discovery.k8s.io -l kubernetes.io/service-name=external-secrets-webhook -o json 2>/dev/null |
      jq -e 'any(.items[].endpoints[]?; .conditions.ready == true and ((.addresses // []) | length > 0))' >/dev/null 2>&1; then
      ready=true
      break
    fi
    sleep 2
  done
  $ready || fail "Timed out waiting for a Ready EndpointSlice on $eso_ns/external-secrets-webhook ($ctx)."

  # Wait for cert-controller to populate the validating webhook CA bundle when the webhook exists.
  if kubectl --context "$ctx" --request-timeout=25s get validatingwebhookconfiguration secretstore-validate >/dev/null 2>&1; then
    ready=false
    while ((SECONDS < deadline)); do
      if kubectl --context "$ctx" --request-timeout=25s get validatingwebhookconfiguration secretstore-validate -o json 2>/dev/null |
        jq -e '(.webhooks // []) | length > 0 and all(.[]; (.clientConfig.caBundle // "" | length) > 0)' >/dev/null 2>&1; then
        ready=true
        break
      fi
      sleep 1
    done
    $ready || fail "Timed out waiting for validatingwebhookconfiguration/secretstore-validate caBundle on $ctx."
  fi
}

# Verify that an applied ClusterSecretStore or SecretStore reaches Ready=True.
wait_for_store_ready() {
  local ctx=$1 kind=$2 name=$3 ns=$4 deadline=$5 remaining
  local resource desc
  local -a ns_args=()
  case "$kind" in
    ClusterSecretStore)
      resource="clustersecretstore.external-secrets.io/$name"
      desc="ClusterSecretStore/$name on $ctx to be Ready"
      ;;
    SecretStore)
      resource="secretstore.external-secrets.io/$name"
      desc="SecretStore $ns/$name on $ctx to be Ready"
      ns_args=(-n "$ns")
      ;;
    *)
      fail "Unsupported store kind: $kind"
      ;;
  esac

  remaining=$((deadline - SECONDS))
  if ((remaining > 0)); then
    printf 'Waiting up to %ss for %s.\n' "$remaining" "$desc"
    if kubectl --context "$ctx" --request-timeout="${remaining}s" ${ns_args[@]+"${ns_args[@]}"} wait \
      --timeout="${remaining}s" --for=condition=Ready "$resource" >/dev/null 2>&1; then
      return
    fi
  fi

  kubectl --context "$ctx" --request-timeout=25s ${ns_args[@]+"${ns_args[@]}"} get "$resource" -o json 2>/dev/null |
    jq -r '.status.conditions[]? | "  \(.type)=\(.status) (\(.reason // "unknown")): \(.message // "")"' >&2 || true
  fail "OpenBao setup timed out while waiting for $desc."
}

# 1. Generate a local CA + server certificate with proper SANs for hub and spoke
#    endpoints so ESO verifies TLS natively without VAULT_TLS_SERVER_NAME=localhost.
prepare_tls() {
  kh apply -f - >/dev/null <<'YAML'
apiVersion: v1
kind: Namespace
metadata:
  name: openbao
YAML

  if kh -n openbao get secret openbao-tls >/dev/null 2>&1 &&
     kh -n openbao get configmap openbao-demo-ca >/dev/null 2>&1; then
    echo 'Reusing existing local OpenBao TLS certificate and CA.'
    return
  fi

  local tmpdir
  tmpdir=$(mktemp -d)
  trap 'rm -rf "${tmpdir:-}"' RETURN

  cat >"$tmpdir/server.cnf" <<'EOF'
[req]
distinguished_name = dn
req_extensions     = v3_req
prompt             = no

[dn]
CN = openbao.openbao.svc

[v3_req]
basicConstraints = CA:FALSE
keyUsage         = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName   = @alt_names

[alt_names]
DNS.1 = openbao.openbao.svc
DNS.2 = openbao.openbao.svc.cluster.local
DNS.3 = openbao
DNS.4 = k3d-hga-hub-server-0
DNS.5 = localhost
IP.1  = 127.0.0.1
EOF

  openssl req -x509 -newkey rsa:2048 -sha256 -days 365 -nodes \
    -keyout "$tmpdir/ca.key" -out "$tmpdir/ca.crt" \
    -subj '/CN=hga-k3d-openbao-ca' >/dev/null 2>&1

  openssl req -newkey rsa:2048 -nodes \
    -keyout "$tmpdir/tls.key" -out "$tmpdir/server.csr" \
    -config "$tmpdir/server.cnf" >/dev/null 2>&1

  openssl x509 -req -in "$tmpdir/server.csr" \
    -CA "$tmpdir/ca.crt" -CAkey "$tmpdir/ca.key" -CAcreateserial \
    -out "$tmpdir/tls.crt" -days 365 -sha256 \
    -extensions v3_req -extfile "$tmpdir/server.cnf" >/dev/null 2>&1

  kh -n openbao create secret generic openbao-tls \
    --from-file=tls.crt="$tmpdir/tls.crt" \
    --from-file=tls.key="$tmpdir/tls.key" \
    --from-file=ca.crt="$tmpdir/ca.crt" \
    --dry-run=client -o yaml | kh apply -f - >/dev/null

  kh -n openbao create configmap openbao-demo-ca \
    --from-file=ca.crt="$tmpdir/ca.crt" \
    --dry-run=client -o yaml | kh apply -f - >/dev/null

  echo 'Generated local OpenBao CA and SAN server certificate.'
}

enable_auth() {
  local mount=$1 type=$2 owner="hga-workshop-$1" current
  current=$(bao auth list -format=json </dev/null | jq -er --arg mount "$mount/" --arg type "$type" --arg owner "$owner" '
    if has($mount) then .[$mount] |
      if .type==$type and .description==$owner then "workshop" else "other" end
    else "absent" end')
  case "$current" in
    absent) bao auth enable -description="$owner" -path="$mount" "$type" </dev/null >/dev/null ;;
    workshop) ;;
    *) fail "OpenBao auth mount $mount is already in use." ;;
  esac
}

enable_kv_secret() {
  local current
  current=$(bao secrets list -format=json </dev/null | jq -er '
    if has("secret/") then .["secret/"].type else "absent" end')
  case "$current" in
    absent) bao secrets enable -path=secret kv-v2 </dev/null >/dev/null ;;
    kv) ;;
    *) fail "OpenBao mount secret/ has unexpected type: $current" ;;
  esac
}

write_policy() {
  local name=$1 path=$2 policy
  policy=$(printf '%s\n' \
    "path \"$path\" { capabilities = [\"read\"] }" \
    'path "auth/token/lookup-self" { capabilities = ["read"] }' \
    'path "auth/token/revoke-self" { capabilities = ["update"] }')
  printf '%s\n' "$policy" | bao policy write "$name" - >/dev/null
}

copy_ca_to_namespace() {
  local target_ctx=$1 target_ns=$2
  kubectl --context "$target_ctx" apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Namespace
metadata:
  name: $target_ns
YAML
  kh -n openbao get configmap openbao-demo-ca -o json |
    jq -ec --arg ns "$target_ns" '{
      apiVersion: "v1",
      kind: "ConfigMap",
      metadata: {name: "openbao-demo-ca", namespace: $ns},
      data: {"ca.crt": (.data["ca.crt"] | select(startswith("-----BEGIN CERTIFICATE-----")))}
    }' |
    kubectl --context "$target_ctx" apply -f - >/dev/null
}

# 2. Initialize/unseal standalone OpenBao immediately after Helm installs it,
#    enable secret/ KV v2, ensure TokenReview RBAC, and configure hub-eso auth.
init_openbao() {
  local deadline=$((SECONDS + wait_timeout))
  wait_for_hub "$deadline" 'namespace/openbao to be created' --for=create namespace/openbao
  wait_for_hub "$deadline" 'pod openbao/openbao-0 to be created' -n openbao --for=create pod/openbao-0

  printf 'Waiting for openbao/openbao-0 API to start.\n'
  local started=false
  while ((SECONDS < deadline)); do
    if kh -n openbao exec openbao-0 -- sh -ec '
      export BAO_ADDR=https://127.0.0.1:8200 BAO_CACERT=/openbao/tls/ca.crt
      rc=0
      bao status -format=json >/dev/null 2>&1 || rc=$?
      test "$rc" -eq 0 -o "$rc" -eq 2
    ' >/dev/null 2>&1; then
      started=true
      break
    fi
    sleep 2
  done
  $started || fail 'Timed out waiting for openbao/openbao-0 API to respond.'

  # Initialize and unseal strictly inside the pod so root_token never leaves openbao-0.
  kh -n openbao exec openbao-0 -- sh -ec '
    umask 077
    export BAO_ADDR=https://127.0.0.1:8200 BAO_CACERT=/openbao/tls/ca.crt
    status=$(bao status -format=json 2>/dev/null || true)
    compact_status=$(printf "%s" "$status" | tr -d "\n\r\t ")
    if printf "%s" "$compact_status" | grep -q "\"initialized\":false"; then
      init_json=$(bao operator init -key-shares=1 -key-threshold=1 -format=json)
      compact=$(printf "%s" "$init_json" | tr -d "\n\r\t ")
      unseal_key=$(printf "%s" "$compact" | sed -n "s/.*\"unseal_keys_b64\":\[\"\([^\"]*\)\".*/\1/p")
      root_token=$(printf "%s" "$compact" | sed -n "s/.*\"root_token\":\"\([^\"]*\)\".*/\1/p")
      test -n "$unseal_key" && test -n "$root_token"
      printf "%s" "$root_token" > /home/openbao/.bao-token
      bao operator unseal "$unseal_key" >/dev/null
    elif printf "%s" "$compact_status" | grep -q "\"sealed\":true"; then
      echo "OpenBao is initialized but sealed; restart the pod or recreate the lab OpenBao instance." >&2
      exit 1
    fi
  '

  wait_for_hub "$deadline" 'pod openbao/openbao-0 to be Ready' -n openbao --for=condition=Ready pod/openbao-0
  bao status </dev/null >/dev/null || fail 'OpenBao pod is Ready but TLS health check failed.'

  enable_kv_secret

  local reviewer
  reviewer=$(kh -n openbao get pod openbao-0 -o jsonpath='{.spec.serviceAccountName}')
  [[ $reviewer =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ && $reviewer != default ]] ||
    fail 'OpenBao needs its own Kubernetes ServiceAccount for TokenReview.'
  if ! kh auth can-i create tokenreviews.authentication.k8s.io \
    --as="system:serviceaccount:openbao:$reviewer" --quiet; then
    kh apply -f - >/dev/null <<YAML
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata: {name: hga-workshop-openbao-tokenreview}
rules:
  - apiGroups: [authentication.k8s.io]
    resources: [tokenreviews]
    verbs: [create]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata: {name: hga-workshop-openbao-tokenreview}
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: hga-workshop-openbao-tokenreview
subjects:
  - {kind: ServiceAccount, name: "$reviewer", namespace: openbao}
YAML
  fi

  enable_auth "$hub_bao_mount" kubernetes
  bao write "auth/$hub_bao_mount/config" kubernetes_host=https://kubernetes.default.svc:443 \
    disable_local_ca_jwt=false disable_iss_validation=true </dev/null >/dev/null

  echo 'Initialized OpenBao (TLS, KV v2 secret/, TokenReview RBAC, hub-eso mount).'
}

# 3. Seed ALL tenant controller keys from Stage 1 state into orgs/<tenant>/harness.
seed_keys() {
  local state_path=$1
  state_path=$(cd "$(dirname "$state_path")" && pwd)/$(basename "$state_path")
  [[ -r $state_path ]] || fail "Stage 1 local state path is unreadable: $state_path"

  local tokens_json tenants tenant key_path
  tokens_json=$(TF_WORKSPACE=default TF_LOG=OFF TF_LOG_CORE=OFF TF_LOG_PROVIDER=OFF \
    tofu -chdir="$(dirname "$state_path")" output -state="$state_path" -json tenant_controller_tokens 2>/dev/null || true)
  printf '%s' "$tokens_json" | jq -e 'type=="object" and length>0' >/dev/null 2>&1 ||
    fail 'Stage 1 tenant_controller_tokens output must be a non-empty map.'

  tenants=$(printf '%s' "$tokens_json" | jq -r 'keys[]')
  for tenant in $tenants; do
    validate_tenant "$tenant"
    key_path="orgs/$tenant/harness"
    printf '%s' "$tokens_json" | jq -ce --arg t "$tenant" '.[$t] | select(type=="string" and length>0) | {api_key:.}' >/dev/null ||
      fail "Stage 1 tenant_controller_tokens[$tenant] must be a non-empty string."

    if printf '%s' "$tokens_json" | jq -ce --arg t "$tenant" '{api_key: .[$t]}' |
      bao kv put -cas=0 -mount=secret "$key_path" - >/dev/null; then
      printf 'Seeded controller key for tenant %s at %s.\n' "$tenant" "$key_path"
    elif { printf '%s' "$tokens_json" | jq -ce --arg t "$tenant" '{api_key: .[$t]}' &&
           bao kv get -format=json -mount=secret "$key_path" </dev/null; } |
      jq -es 'length==2 and .[0].api_key==.[1].data.data.api_key' >/dev/null 2>&1; then
      printf 'Existing controller key for tenant %s matches Stage 1.\n' "$tenant"
    else
      fail "Could not seed $key_path without overwriting a different existing value."
    fi
  done
}

# 4. Configure the hub ClusterSecretStore (works for hga-hub-agent or platform-argocd).
configure_hub_store() {
  local hub_ns=${1:-hga-hub-agent}
  local store_name=${2:-$hub_store_default}
  local role=hub-secret-store
  local deadline=$((SECONDS + wait_timeout))
  validate_dns_label "$hub_ns" "hub namespace"
  validate_dns_label "$store_name" "store name"

  write_policy hga-workshop-hub-eso 'secret/data/clusters/*'
  bao write "auth/$hub_bao_mount/role/$role" \
    bound_service_account_names=hub-eso-openbao bound_service_account_namespaces="$hub_ns" \
    audience=hub-eso token_policies=hga-workshop-hub-eso token_no_default_policy=true \
    token_explicit_max_ttl=5m </dev/null >/dev/null

  wait_for_eso "$hub_context" "$hub_eso_ns" clustersecretstores.external-secrets.io "$deadline"

  render_template "$stores_dir/hub-cluster-store.yaml.tpl" \
    "__HUB_NAMESPACE__=$hub_ns" \
    "__STORE_NAME__=$store_name" \
    "__ROLE__=$role" |
    kh apply -f - >/dev/null

  wait_for_store_ready "$hub_context" ClusterSecretStore "$store_name" "" "$deadline"
  printf 'Configured hub ClusterSecretStore/%s (Ready=True) for namespace %s.\n' "$store_name" "$hub_ns"
}

# 5. Configure a hub namespace-scoped SecretStore for org API keys
#    (central hga-system for PE-owned keys, or <agent_ns> for DevEx @agent keys).
configure_hub_org_store() {
  local target_ns=$1 tenant=$2
  local suffix
  suffix=$(tenant_dns "$tenant")
  local store_name=${3:-hga-org-key-$suffix}
  local sa_name="hga-org-key-$suffix"
  local role="hub-${target_ns}-${tenant}"
  local policy="hga-workshop-hub-org-${tenant}"
  local deadline=$((SECONDS + wait_timeout))
  validate_dns_label "$target_ns" "target namespace"
  validate_tenant "$tenant"
  validate_dns_label "$store_name" "store name"

  copy_ca_to_namespace "$hub_context" "$target_ns"

  write_policy "$policy" "secret/data/orgs/$tenant/harness"
  bao write "auth/$hub_bao_mount/role/$role" \
    bound_service_account_names="$sa_name" bound_service_account_namespaces="$target_ns" \
    audience="$role" token_policies="$policy" token_no_default_policy=true \
    token_explicit_max_ttl=5m </dev/null >/dev/null

  wait_for_eso "$hub_context" "$hub_eso_ns" secretstores.external-secrets.io "$deadline"

  render_template "$stores_dir/hub-ns-store.yaml.tpl" \
    "__NAMESPACE__=$target_ns" \
    "__SA_NAME__=$sa_name" \
    "__STORE_NAME__=$store_name" \
    "__ROLE__=$role" |
    kh apply -f - >/dev/null

  wait_for_store_ready "$hub_context" SecretStore "$store_name" "$target_ns" "$deadline"
  printf 'Configured hub SecretStore %s/%s (Ready=True) for org %s.\n' "$target_ns" "$store_name" "$tenant"
}

# 6. Configure a hub namespace-scoped SecretStore for a hub-hosted agent's
#    scoped remote workload destination secret (destinations/<spoke>/<agent>).
configure_hub_dest_store() {
  local agent_ns=$1 spoke=$2 agent=$3
  local store_name=${4:-dest-${spoke}}
  local sa_name="hga-dest-${spoke}"
  local role="hub-dest-${spoke}-${agent}"
  local policy="hga-workshop-${role}"
  local deadline=$((SECONDS + wait_timeout))
  validate_dns_label "$agent_ns" "agent namespace"
  validate_spoke "$spoke"
  validate_dns_label "$agent" "agent name"
  validate_dns_label "$store_name" "store name"

  copy_ca_to_namespace "$hub_context" "$agent_ns"

  write_policy "$policy" "secret/data/destinations/$spoke/$agent"
  bao write "auth/$hub_bao_mount/role/$role" \
    bound_service_account_names="$sa_name" bound_service_account_namespaces="$agent_ns" \
    audience="$role" token_policies="$policy" token_no_default_policy=true \
    token_explicit_max_ttl=5m </dev/null >/dev/null

  wait_for_eso "$hub_context" "$hub_eso_ns" secretstores.external-secrets.io "$deadline"

  render_template "$stores_dir/hub-ns-store.yaml.tpl" \
    "__NAMESPACE__=$agent_ns" \
    "__SA_NAME__=$sa_name" \
    "__STORE_NAME__=$store_name" \
    "__ROLE__=$role" |
    kh apply -f - >/dev/null

  wait_for_store_ready "$hub_context" SecretStore "$store_name" "$agent_ns" "$deadline"
  printf 'Configured hub destination SecretStore %s/%s (Ready=True) for %s/%s.\n' "$agent_ns" "$store_name" "$spoke" "$agent"
}

# 7. Configure spoke OpenBao JWT auth + NodePort 30200 + NetworkPolicy + CA ConfigMap.
#    Only needed for spokes with agent_placement: spoke.
setup_spoke_auth_only() {
  local name=$1 tenant=${2:-bu1} target_ns=${3:-hga-system}
  local suffix spoke_ip issuer mount role policy sa_name
  local spoke_node="k3d-hga-$name-server-0" hub_node=k3d-hga-hub-server-0
  local ip_format='{{with (index .NetworkSettings.Networks "hga")}}{{.IPAddress}}{{end}}'
  validate_spoke "$name"
  validate_tenant "$tenant"
  validate_dns_label "$target_ns" "target namespace"

  suffix=$(tenant_dns "$tenant")
  sa_name="hga-org-key-$suffix"
  mount="jwt-$name"
  role="$name-$tenant"
  policy="hga-workshop-$role"

  spoke_ip=$(docker inspect "$spoke_node" --format "$ip_format")
  docker inspect "$hub_node" --format "$ip_format" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' ||
    fail 'The hub is outside the local hga bridge.'
  [[ $spoke_ip =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] ||
    fail "The spoke $name is outside the local hga bridge."
  if docker port "$hub_node" 30200/tcp >/dev/null 2>&1 ||
     docker port k3d-hga-hub-serverlb 30200/tcp >/dev/null 2>&1; then
    fail 'OpenBao NodePort 30200 must stay on the Docker bridge.'
  fi

  local spoke_context="k3d-hga-$name"
  issuer=$(kubectl --context "$spoke_context" get --raw /.well-known/openid-configuration |
    jq -er '.issuer | select(startswith("https://"))')
  enable_auth "$mount" jwt
  kubectl --context "$spoke_context" get --raw /openid/v1/jwks |
    ruby -ropenssl -rjson -rbase64 -e '
      keys = JSON.parse(STDIN.read).fetch("keys")
      abort "Expected RSA service-account signing keys" if keys.empty? || keys.any? { |key| key["kty"] != "RSA" }
      pems = keys.map do |key|
        components = %w[n e].map do |name|
          OpenSSL::ASN1::Integer(OpenSSL::BN.new(Base64.urlsafe_decode64(key.fetch(name)), 2))
        end
        rsa = OpenSSL::ASN1::Sequence(components)
        algorithm = OpenSSL::ASN1::Sequence([OpenSSL::ASN1::ObjectId("rsaEncryption"), OpenSSL::ASN1::Null(nil)])
        body = Base64.strict_encode64(OpenSSL::ASN1::Sequence([algorithm, OpenSSL::ASN1::BitString(rsa.to_der)]).to_der)
        "-----BEGIN PUBLIC KEY-----\n#{body.scan(/.{1,64}/).join("\n")}\n-----END PUBLIC KEY-----\n"
      end
      puts JSON.generate(bound_issuer: ARGV.fetch(0), jwt_validation_pubkeys: pems, jwt_supported_algs: ["RS256"])
    ' "$issuer" | bao write "auth/$mount/config" - >/dev/null

  write_policy "$policy" "secret/data/orgs/$tenant/harness"
  bao write "auth/$mount/role/$role" role_type=jwt user_claim=sub \
    bound_subject="system:serviceaccount:${target_ns}:${sa_name}" bound_audiences="$role" \
    token_policies="$policy" token_no_default_policy=true token_explicit_max_ttl=5m </dev/null >/dev/null

  copy_ca_to_namespace "$spoke_context" "$target_ns"

  kh -n openbao apply -f - >/dev/null <<YAML
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: openbao-$name-org-key
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/instance: openbao
      app.kubernetes.io/name: openbao
      component: server
  policyTypes: [Ingress]
  ingress:
    - from:
        - ipBlock: {cidr: $spoke_ip/32}
      ports:
        - {port: 8200, protocol: TCP}
---
apiVersion: v1
kind: Service
metadata:
  name: openbao-spoke-org-key
spec:
  type: NodePort
  externalTrafficPolicy: Local
  selector:
    app.kubernetes.io/instance: openbao
    app.kubernetes.io/name: openbao
    component: server
  ports:
    - {name: https, port: 8200, targetPort: 8200, nodePort: 30200}
YAML
}

apply_spoke_store() {
  local name=$1 tenant=${2:-bu1} target_ns=${3:-hga-system} deadline=${4:-$((SECONDS + wait_timeout))}
  local suffix sa_name store_name mount role spoke_context="k3d-hga-$name"
  suffix=$(tenant_dns "$tenant")
  sa_name="hga-org-key-$suffix"
  store_name="$sa_name"
  mount="jwt-$name"
  role="$name-$tenant"

  wait_for_eso "$spoke_context" "$spoke_eso_ns" secretstores.external-secrets.io "$deadline"

  render_template "$stores_dir/spoke-jwt-store.yaml.tpl" \
    "__NAMESPACE__=$target_ns" \
    "__SA_NAME__=$sa_name" \
    "__STORE_NAME__=$store_name" \
    "__JWT_MOUNT__=$mount" \
    "__ROLE__=$role" |
    kubectl --context "$spoke_context" apply -f - >/dev/null

  wait_for_store_ready "$spoke_context" SecretStore "$store_name" "$target_ns" "$deadline"
  printf 'Applied spoke SecretStore %s/%s (Ready=True) on %s.\n' "$target_ns" "$store_name" "$name"
}

prepare_spoke_auth() {
  local name=$1 tenant=${2:-bu1} target_ns=${3:-hga-system}
  local spoke_context="k3d-hga-$name" deadline=$((SECONDS + wait_timeout))
  setup_spoke_auth_only "$name" "$tenant" "$target_ns"

  # If spoke ESO CRDs are already installed (e.g., after an OpenBao restart),
  # wait for ESO + webhook readiness, reconcile the SecretStore, and verify Ready=True.
  if kubectl --context "$spoke_context" get crd secretstores.external-secrets.io >/dev/null 2>&1; then
    apply_spoke_store "$name" "$tenant" "$target_ns" "$deadline"
  else
    printf 'Prepared OpenBao JWT auth, CA, and NodePort for %s (tenant=%s, ns=%s).\n' "$name" "$tenant" "$target_ns"
  fi
}

prepare_spoke_store() {
  local name=$1 tenant=${2:-bu1} target_ns=${3:-hga-system}
  local deadline=$((SECONDS + wait_timeout))
  setup_spoke_auth_only "$name" "$tenant" "$target_ns"
  apply_spoke_store "$name" "$tenant" "$target_ns" "$deadline"
}

case "${1:-}" in
  tls)
    [[ $# == 1 ]] || fail 'Usage: k3d-openbao.sh tls'
    prepare_tls ;;
  init)
    [[ $# == 1 ]] || fail 'Usage: k3d-openbao.sh init'
    init_openbao ;;
  seed)
    [[ $# -le 2 ]] || fail 'Usage: k3d-openbao.sh seed [stage1-state-path]'
    seed_keys "${2:-$workshop_dir/../1-harness-setup/terraform.tfstate}" ;;
  hub-store)
    [[ $# -ge 1 && $# -le 3 ]] || fail 'Usage: k3d-openbao.sh hub-store [hub-namespace] [store-name]'
    configure_hub_store "${2:-hga-hub-agent}" "${3:-$hub_store_default}" ;;
  hub-org-store)
    [[ $# -ge 3 && $# -le 4 ]] || fail 'Usage: k3d-openbao.sh hub-org-store <namespace> <tenant> [store-name]'
    configure_hub_org_store "$2" "$3" "${4:-}" ;;
  hub-dest-store)
    [[ $# -ge 4 && $# -le 5 ]] || fail 'Usage: k3d-openbao.sh hub-dest-store <agent-ns> <spoke> <agent> [store-name]'
    configure_hub_dest_store "$2" "$3" "$4" "${5:-}" ;;
  spoke-auth)
    [[ $# -ge 2 && $# -le 4 ]] || fail 'Usage: k3d-openbao.sh spoke-auth <spoke> [tenant] [namespace]'
    prepare_spoke_auth "$2" "${3:-bu1}" "${4:-hga-system}" ;;
  spoke-store)
    [[ $# -ge 2 && $# -le 4 ]] || fail 'Usage: k3d-openbao.sh spoke-store <spoke> [tenant] [namespace]'
    prepare_spoke_store "$2" "${3:-bu1}" "${4:-hga-system}" ;;
  register-cluster|register)
    [[ $# == 2 ]] || fail 'Usage: k3d-openbao.sh register-cluster <spoke>'
    validate_spoke "$2"
    bao kv put -mount=secret "clusters/$2" - >/dev/null || fail "Unable to write clusters/$2." ;;
  register-destination)
    [[ $# == 3 ]] || fail 'Usage: k3d-openbao.sh register-destination <spoke> <agent>'
    validate_spoke "$2"
    validate_dns_label "$3" "agent name"
    bao kv put -mount=secret "destinations/$2/$3" - >/dev/null || fail "Unable to write destinations/$2/$3." ;;
  *)
    fail 'Usage: k3d-openbao.sh tls | init | seed [state] | hub-store [ns] [store] | hub-org-store <ns> <tenant> [store] | hub-dest-store <ns> <spoke> <agent> [store] | spoke-auth <spoke> [tenant] [ns] | spoke-store <spoke> [tenant] [ns] | register-cluster <spoke> | register-destination <spoke> <agent>' ;;
esac
