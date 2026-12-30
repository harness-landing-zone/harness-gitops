#!/usr/bin/env bash
# Local k3d only. Install and seed OpenBao before bootstrap, then wait for
# GitOps to install ESO before creating the hub and spoke stores.
set +x
set -euo pipefail

workshop_dir=$(cd "$(dirname "$0")" && pwd)
stores_dir="$workshop_dir/openbao/stores"
export KUBECONFIG="$HOME/.kube/config"
hub_context=k3d-hga-hub
hub_eso_ns=${HUB_ESO_NAMESPACE:-external-secrets}
spoke_eso_ns=${SPOKE_ESO_NAMESPACE:-hga-system}
hub_bao_mount=hub-eso
hub_store_default=fleet-secrets
wait_timeout=${OPENBAO_WAIT_TIMEOUT:-300}

fail() { printf '%s\n' "$*" >&2; exit 1; }
[[ $wait_timeout =~ ^[1-9][0-9]*$ ]] || fail 'OPENBAO_WAIT_TIMEOUT must be a positive number of seconds.'
kh() { kubectl --context "$hub_context" --request-timeout=25s "$@"; }

validate_dns_label() {
  local value=$1 label=${2:-name}
  [[ $value =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ && ${#value} -le 63 ]] ||
    fail "Invalid $label: '$value' (must be a DNS-1123 label)."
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
  local dep ready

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

# The same certificate covers the in-cluster service and the private bridge.
prepare_tls() (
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
  umask 077
  tmpdir=$(mktemp -d)
  trap 'rm -rf "$tmpdir"' EXIT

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
    -CA "$tmpdir/ca.crt" -CAkey "$tmpdir/ca.key" -CAserial "$tmpdir/ca.srl" -CAcreateserial \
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
)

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

# Initialize and unseal inside the pod, then configure Kubernetes auth.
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

stage1_bu1_key() {
  TF_WORKSPACE=default TF_LOG=OFF TF_LOG_CORE=OFF TF_LOG_PROVIDER=OFF \
    tofu -chdir="$(dirname "$1")" output -state="$1" -json tenant_controller_tokens 2>/dev/null |
    jq -ce '.bu1 | select(type=="string" and length>0) | {api_key:.}' 2>/dev/null
}

seed_bu1_key() {
  local state_path=$1 key_path=orgs/bu1/harness
  state_path=$(cd "$(dirname "$state_path")" && pwd)/$(basename "$state_path")
  [[ -r $state_path ]] || fail 'The Stage 1 local state path is unreadable.'
  stage1_bu1_key "$state_path" >/dev/null ||
    fail 'The Stage 1 tenant_controller_tokens output must contain a nonempty bu1 string.'
  if stage1_bu1_key "$state_path" | bao kv put -cas=0 -mount=secret "$key_path" - >/dev/null; then
    echo 'Seeded the bu1 controller key.'
  elif { stage1_bu1_key "$state_path" && bao kv get -format=json -mount=secret "$key_path" </dev/null; } |
    jq -es 'length==2 and .[0].api_key==.[1].data.data.api_key' >/dev/null 2>&1; then
    echo 'The existing bu1 controller key matches Stage 1.'
  else
    fail "Could not seed $key_path without overwriting the existing value."
  fi
}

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

validate_spoke() {
  case "$1" in
    spoke-staging|spoke-prod) ;;
    *) fail 'Choose spoke-staging or spoke-prod.' ;;
  esac
}

prepare_spoke() {
  local name=$1 spoke_ip issuer mount role policy
  local spoke_node="k3d-hga-$1-server-0" hub_node=k3d-hga-hub-server-0
  local ip_format='{{with (index .NetworkSettings.Networks "hga")}}{{.IPAddress}}{{end}}'
  validate_spoke "$name"
  mount="jwt-$name"
  role="$name-bu1"
  policy="hga-workshop-$role"
  spoke_ip=$(docker inspect "$spoke_node" --format "$ip_format")
  docker inspect "$hub_node" --format "$ip_format" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' ||
    fail 'The hub is outside the local hga bridge.'
  [[ $spoke_ip =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] ||
    fail 'The spoke is outside the local hga bridge.'
  if docker port "$hub_node" 30200/tcp >/dev/null 2>&1 ||
    docker port k3d-hga-hub-serverlb 30200/tcp >/dev/null 2>&1; then
    fail 'OpenBao NodePort 30200 must stay on the Docker bridge.'
  fi

  local spoke_context="k3d-hga-$name"
  issuer=$(kubectl --context "$spoke_context" get --raw /.well-known/openid-configuration |
    jq -er '.issuer | select(startswith("https://"))')
  enable_auth "$mount" jwt
  # Configure verification with the spoke's public signing keys. ESO presents
  # its service-account JWT to OpenBao at login. The separate cluster-admin
  # token in clusters/<spoke> is for hub Argo CD access to the spoke API.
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
  write_policy "$policy" secret/data/orgs/bu1/harness
  bao write "auth/$mount/role/$role" role_type=jwt user_claim=sub \
    bound_subject=system:serviceaccount:hga-system:hga-harness-key-bu1 bound_audiences="$role" \
    token_policies="$policy" token_no_default_policy=true token_explicit_max_ttl=5m </dev/null >/dev/null

  # Prepare access before cluster registration lets Argo create the spoke's ESO.
  kubectl --context "$spoke_context" apply -f - >/dev/null <<'YAML'
apiVersion: v1
kind: Namespace
metadata: {name: hga-system}
YAML
  kh -n openbao get configmap openbao-demo-ca -o json |
    jq -ec '{apiVersion:"v1",kind:"ConfigMap",metadata:{name:"openbao-demo-ca",namespace:"hga-system"},
      data:{"ca.crt":(.data["ca.crt"]|select(startswith("-----BEGIN CERTIFICATE-----")))}}' |
    kubectl --context "$spoke_context" apply -f - >/dev/null
  kh -n openbao apply -f - >/dev/null <<YAML
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: openbao-$name-harness-key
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
  name: openbao-spoke-harness-key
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
  printf 'Prepared the private OpenBao endpoint, CA, and JWT role for %s.\n' "$name"
}

apply_spoke_store() {
  local name=$1 deadline=$((SECONDS + wait_timeout))
  local spoke_context="k3d-hga-$name"
  validate_spoke "$name"
  wait_for_eso "$spoke_context" "$spoke_eso_ns" secretstores.external-secrets.io "$deadline"
  render_template "$stores_dir/spoke-jwt-store.yaml.tpl" "__SPOKE__=$name" |
    kubectl --context "$spoke_context" apply -f - >/dev/null
  wait_for_store_ready "$spoke_context" SecretStore hga-harness-key-bu1 hga-system "$deadline"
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
    seed_bu1_key "${2:-$workshop_dir/../1-harness-setup/terraform.tfstate}" ;;
  hub-store)
    [[ $# -ge 1 && $# -le 3 ]] || fail 'Usage: k3d-openbao.sh hub-store [hub-namespace] [store-name]'
    configure_hub_store "${2:-hga-hub-agent}" "${3:-$hub_store_default}" ;;
  spoke-store)
    [[ $# == 2 ]] || fail 'Usage: k3d-openbao.sh spoke-store <name>'
    apply_spoke_store "$2" ;;
  spoke) [[ $# == 2 ]] || fail 'Usage: k3d-openbao.sh spoke <name>'; prepare_spoke "$2" ;;
  register)
    [[ $# == 2 ]] || fail 'Usage: k3d-openbao.sh register <name>'
    validate_spoke "$2"
    bao kv put -mount=secret "clusters/$2" - >/dev/null || fail 'Unable to write the spoke connection.'
    ;;
  *) fail 'Usage: k3d-openbao.sh tls | init | seed [state] | hub-store [namespace] [store] | spoke <name> | register <name> | spoke-store <name>' ;;
esac
