#!/usr/bin/env bash
# Local k3d only. Credentials pass over stdin or stay inside the dev server pod.
set +x
set -euo pipefail

workshop_dir=$(cd "$(dirname "$0")" && pwd)
export KUBECONFIG="$HOME/.kube/config"
hub_context=k3d-hga-hub
hub_bao_mount=hub-eso
hub_startup_timeout=600

fail() { printf '%s\n' "$*" >&2; exit 1; }
kh() { kubectl --context "$hub_context" --request-timeout=25s "$@"; }

# The generated root token is read by the in-pod dev token helper. The TLS
# listener and its generated CA are required for every operation.
in_bao() {
  kh -n openbao exec -i openbao-0 -- sh -ec '
    test "$BAO_ADDR" = https://127.0.0.1:8200
    unset BAO_SKIP_VERIFY VAULT_SKIP_VERIFY BAO_TOKEN VAULT_TOKEN
    for ca in /tmp/vault-tls*/vault-ca.pem; do
      if test -s "$ca"; then export BAO_CACERT="$ca"; break; fi
    done
    test -n "${BAO_CACERT:-}"
    export BAO_TLS_SERVER_NAME=localhost VAULT_TLS_SERVER_NAME=localhost
    exec "$@"
  ' sh "$@" 2>/dev/null
}
bao() { in_bao bao "$@"; }

hub_startup_status() {
  kh -n hga-hub-agent get applications.argoproj.io -o json 2>/dev/null |
    jq -r '
      def symptom:
        if test("x509|failed to verify certificate|certificate signed by unknown authority|certificate verification|tls handshake"; "i") then
          "TLS failure while fetching or comparing the source"
        elif test("connection refused|no route to host|deadline exceeded|i/o timeout|no such host"; "i") then
          "source or repo-server connection failed or timed out"
        elif test("failed to fetch|helm pull|index\\.yaml|chart.*not found|unknown revision|failed to list refs"; "i") then
          "chart or Git source fetch failed"
        elif test("no matches for kind|resource mapping not found|could not find the requested resource"; "i") then
          "required API or CRD is not available"
        else "see the Application condition in Argo CD" end;
      [.items[] | select(.metadata.name | IN("fleet-bootstrap", "addons-hub-cluster",
                                          "hub-cluster-openbao", "hub-cluster-external-secrets"))]
      | if length == 0 then "No hub bootstrap or add-on Applications are present."
        else .[] | .metadata.name as $name |
          "\($name): sync=\(.status.sync.status // "Pending"), health=\(.status.health.status // "Pending"), operation=\(.status.operationState.phase // "none")",
          (.status.conditions[]? | select(.type | endswith("Error")) |
            "  \($name) \(.type): \((.message // "") | symptom)"),
          (.status.operationState | select(.phase == "Failed" or .phase == "Error") |
            "  \($name) sync operation: \((.message // "") | symptom)")
        end' >&2 || echo 'Could not read hub Argo CD Application status.' >&2
  kh -n openbao get pod openbao-0 -o json 2>/dev/null |
    jq -r '
      "openbao/openbao-0: phase=\(.status.phase // "Pending")",
      (.status.conditions[]? | select(.status != "True" and .reason != null) | "  \(.type): \(.reason)"),
      ((.status.initContainerStatuses[]?, .status.containerStatuses[]?) |
        select(.state.waiting.reason != null) | "  \(.name): \(.state.waiting.reason)")' >&2 ||
    echo 'Pod openbao/openbao-0 has not been created or could not be read.' >&2
}

wait_for_hub() {
  local deadline=$1 description=$2 remaining
  shift 2
  remaining=$((deadline - SECONDS))
  if ((remaining > 0)); then
    printf 'Waiting up to %ss for %s.\n' "$remaining" "$description"
    if kubectl --context "$hub_context" --request-timeout="${remaining}s" wait --timeout="${remaining}s" "$@" >/dev/null 2>&1; then
      return
    fi
  fi
  hub_startup_status
  fail "Hub OpenBao setup stopped while waiting for $description."
}

wait_for_bao() {
  local deadline=$1
  wait_for_hub "$deadline" 'namespace/openbao to be created' --for=create namespace/openbao
  wait_for_hub "$deadline" 'pod openbao/openbao-0 to be created' -n openbao --for=create pod/openbao-0
  wait_for_hub "$deadline" 'pod openbao/openbao-0 to be Ready' -n openbao --for=condition=Ready pod/openbao-0
  bao status </dev/null >/dev/null || fail 'Pod openbao/openbao-0 is Ready, but the OpenBao TLS health check using the generated dev CA failed.'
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

write_policy() {
  local name=$1 path=$2 policy
  policy=$(printf '%s\n' \
    "path \"$path\" { capabilities = [\"read\"] }" \
    'path "auth/token/lookup-self" { capabilities = ["read"] }' \
    'path "auth/token/revoke-self" { capabilities = ["update"] }')
  printf '%s\n' "$policy" | bao policy write "$name" - >/dev/null
}

prepare_hub() {
  local reviewer deadline=$((SECONDS + hub_startup_timeout))
  wait_for_bao "$deadline"
  in_bao sh -ec 'cat "$BAO_CACERT"' </dev/null |
    jq -eRs 'select(startswith("-----BEGIN CERTIFICATE-----") and contains("-----END CERTIFICATE-----")) |
      {apiVersion:"v1",kind:"ConfigMap",metadata:{name:"openbao-demo-ca",namespace:"openbao"},data:{"ca.crt":.}}' |
    kh apply -f - >/dev/null

  reviewer=$(kh -n openbao get pod openbao-0 -o jsonpath='{.spec.serviceAccountName}')
  [[ $reviewer =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ && $reviewer != default ]] ||
    fail 'OpenBao needs its own Kubernetes ServiceAccount for TokenReview.'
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

  enable_auth "$hub_bao_mount" kubernetes
  bao write "auth/$hub_bao_mount/config" kubernetes_host=https://kubernetes.default.svc:443 \
    disable_local_ca_jwt=false disable_iss_validation=true </dev/null >/dev/null
  write_policy hga-workshop-hub-eso 'secret/data/clusters/*'
  bao write "auth/$hub_bao_mount/role/hub-secret-store" \
    bound_service_account_names=hub-eso-openbao bound_service_account_namespaces=hga-hub-agent \
    audience=hub-eso token_policies=hga-workshop-hub-eso token_no_default_policy=true \
    token_explicit_max_ttl=5m </dev/null >/dev/null

  # The add-on owns the store. Verify its contract without waiting for a spoke
  # or a secret delivered through the store.
  wait_for_hub "$deadline" 'CRD clustersecretstores.external-secrets.io to be created' \
    --for=create crd/clustersecretstores.external-secrets.io
  wait_for_hub "$deadline" 'CRD clustersecretstores.external-secrets.io to be Established' \
    --for=condition=Established crd/clustersecretstores.external-secrets.io
  wait_for_hub "$deadline" 'ClusterSecretStore hub-openbao to be created' \
    --for=create clustersecretstore.external-secrets.io/hub-openbao
  kh get clustersecretstore.external-secrets.io hub-openbao -o json |
    jq -e '
      .spec.conditions==[{namespaces:["hga-hub-agent"]}] and
      (.spec.provider.vault |
        .server=="https://openbao.openbao.svc:8200" and .path=="secret" and .version=="v2" and
        .caProvider=={type:"ConfigMap",name:"openbao-demo-ca",namespace:"openbao",key:"ca.crt"} and
        .auth.kubernetes.mountPath=="hub-eso" and .auth.kubernetes.role=="hub-secret-store" and
        .auth.kubernetes.serviceAccountRef=={name:"hub-eso-openbao",namespace:"hga-hub-agent",audiences:["hub-eso"]})
    ' >/dev/null || fail 'GitOps must install the workshop hub-openbao store with TLS and hub-eso Kubernetes auth.'
  wait_for_hub "$deadline" 'the External Secrets controller Deployment in external-secrets to be created' \
    -n external-secrets --for=create deployment -l app.kubernetes.io/name=external-secrets
  kh -n external-secrets get deployment -l app.kubernetes.io/name=external-secrets -o json |
    jq -e 'any(.items[].spec.template.spec.containers[];
      any(.env[]?; .name=="VAULT_TLS_SERVER_NAME" and .value=="localhost"))' >/dev/null ||
    fail 'Hub ESO must verify the OpenBao dev certificate as localhost.'
  echo 'Prepared the hub OpenBao CA and read-only cluster store auth.'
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
    bound_subject=system:serviceaccount:hga-system:hga-org-key-bu1 bound_audiences="$role" \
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
  printf 'Prepared the private OpenBao endpoint, CA, and JWT role for %s.\n' "$name"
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
  wait_for_bao "$((SECONDS + hub_startup_timeout))"
  if stage1_bu1_key "$state_path" | bao kv put -cas=0 -mount=secret "$key_path" - >/dev/null; then
    echo 'Seeded the bu1 controller key.'
  elif { stage1_bu1_key "$state_path" && bao kv get -format=json -mount=secret "$key_path" </dev/null; } |
    jq -es 'length==2 and .[0].api_key==.[1].data.data.api_key' >/dev/null 2>&1; then
    echo 'The existing bu1 controller key matches Stage 1.'
  else
    fail "Could not seed $key_path without overwriting the existing value."
  fi
}

case "${1:-}" in
  hub) [[ $# == 1 ]] || fail 'Usage: k3d-openbao.sh hub'; prepare_hub ;;
  spoke) [[ $# == 2 ]] || fail 'Usage: k3d-openbao.sh spoke <name>'; prepare_spoke "$2" ;;
  register)
    [[ $# == 2 ]] || fail 'Usage: k3d-openbao.sh register <name>'
    validate_spoke "$2"
    bao kv put -mount=secret "clusters/$2" - >/dev/null || fail 'Unable to write the spoke connection.'
    ;;
  seed)
    [[ $# -le 2 ]] || fail 'Usage: k3d-openbao.sh seed [stage1-state-path]'
    seed_bu1_key "${2:-$workshop_dir/../1-harness-setup/terraform.tfstate}"
    ;;
  *) fail 'Usage: k3d-openbao.sh hub | spoke <name> | register <name> | seed [stage1-state-path]' ;;
esac
