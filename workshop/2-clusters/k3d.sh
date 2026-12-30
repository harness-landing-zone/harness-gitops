#!/usr/bin/env bash
# Local k3d hub and spoke clusters on Docker bridge network hga.
#   k3d.sh preflight                 check required CLIs, Docker memory, and hga network
#   k3d.sh hub                       create hga-hub if missing, pin IPs, wait for /readyz
#   k3d.sh spoke <name>              create hga-<name> (spoke-*), pin IPs, configure OpenBao
#                                    (JWT auth only when agent_placement=spoke), and store
#                                    clusters/<name> in hub OpenBao
#   k3d.sh register [spoke...]       restore connections (and spoke JWT auth when placement=spoke)
#                                    for existing hga-spoke-* clusters after an OpenBao restart
#   k3d.sh register-dest <spoke> <agent> [namespace]
#                                    export a spoke's scoped workload-destination token into
#                                    hub OpenBao at destinations/<spoke>/<agent> (hub-hosted agents)
#   k3d.sh pin [cluster...]          fix container IPs on network hga
#   k3d.sh down <name...>            delete only the named workshop clusters on hga
set +x
set -euo pipefail

workshop_dir=$(cd "$(dirname "$0")" && pwd)
values_dir="$workshop_dir/cluster-values"
export KUBECONFIG="$HOME/.kube/config"

use_local_docker() {
  local endpoint
  if [[ -z ${DOCKER_CONTEXT:-} && -n ${DOCKER_HOST:-} ]]; then
    endpoint=$DOCKER_HOST
  else
    endpoint=$(docker context inspect --format '{{.Endpoints.docker.Host}}')
  fi
  [[ $endpoint == unix://* ]] || { echo "$0: select a local Docker socket" >&2; exit 1; }
  unset DOCKER_CONTEXT
  export DOCKER_HOST=$endpoint
}

# Read a simple top-level scalar key from cluster-values/<name>.yaml (defaults if missing).
cluster_value() {
  local name=$1 key=$2 default=${3:-}
  local file="$values_dir/$name.yaml"
  if [[ ! -r $file ]]; then
    printf '%s' "$default"
    return
  fi
  local val
  val=$(awk -v k="$key" '
    $0 ~ "^" k ":[[:space:]]*" {
      sub("^" k ":[[:space:]]*", "")
      sub(/[[:space:]]*#.*$/, "")
      gsub(/^["'\'']|["'\'']$/, "")
      print
      exit
    }
  ' "$file")
  printf '%s' "${val:-$default}"
}

wait_ready() {
  local ctx="k3d-$1"
  for _ in $(seq 1 60); do
    if kubectl --context "$ctx" get --raw='/readyz' >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  echo "$0: timed out waiting for $ctx /readyz" >&2
  return 1
}

pin() {
  local c n ip
  for c in "$@"; do
    for n in "k3d-$c-server-0" "k3d-$c-serverlb"; do
      [ -n "$(docker inspect "$n" --format \
        '{{with (index .NetworkSettings.Networks "hga").IPAMConfig}}{{.IPv4Address}}{{end}}')" ] &&
        continue
      ip=$(docker inspect "$n" --format '{{(index .NetworkSettings.Networks "hga").IPAddress}}')
      [ -n "$ip" ] || { echo "$n is not running on hga" >&2; return 1; }
      docker stop "$n" >/dev/null
      docker network disconnect hga "$n"
      docker network connect --ip "$ip" hga "$n"
      docker start "$n" >/dev/null
      echo "pinned $n at $ip"
    done
    wait_ready "$c"
  done
}

k3d_clusters() {
  k3d cluster list -o json | jq -r --arg p "$1" '.[].name | select(startswith($p))'
}

check_network() {
  if ! docker network inspect hga | jq -e '
    .[0] | .Driver == "bridge" and .Internal == false and
    any(.IPAM.Config[]?; (.Subnet // "") | test("^[0-9.]+/[0-9]+$"))
  ' >/dev/null; then
    echo "$0: use a local Docker bridge named 'hga' with an IPv4 subnet and external access, e.g.:" >&2
    echo "  docker network create --driver bridge --subnet 172.30.80.0/24 hga" >&2
    exit 1
  fi
}

check_cluster_network() {
  local node ip
  for node in "k3d-$1-server-0" "k3d-$1-serverlb"; do
    ip=$(docker inspect "$node" --format '{{with (index .NetworkSettings.Networks "hga")}}{{.IPAddress}}{{end}}')
    [[ $ip =~ ^[0-9.]+$ ]] || { echo "$0: $node is outside the hga bridge" >&2; return 1; }
  done
}

create_cluster() {
  check_network
  k3d cluster list "$1" >/dev/null 2>&1 ||
    k3d cluster create "$1" \
      --network hga \
      --api-port 127.0.0.1:random \
      --k3s-arg "--disable=traefik@server:0" \
      --kubeconfig-update-default=false \
      --kubeconfig-switch-context=false \
      --wait
  check_cluster_network "$1"
  k3d kubeconfig merge "$1" --output "$KUBECONFIG" \
    --kubeconfig-switch-context=false >/dev/null
}

# Create a cluster-admin ServiceAccount argocd-manager on spoke $1 and store its
# connection in hub OpenBao at clusters/<spoke> (server, caData, token).
register_spoke() {
  local name=$1 spoke=k3d-hga-$1 ready=false
  spoke_name "$name"
  check_cluster_network "hga-$name"
  local server=https://k3d-hga-$name-server-0:6443
  kubectl --context "$spoke" apply -f - >/dev/null <<YAML
apiVersion: v1
kind: ServiceAccount
metadata: {name: argocd-manager, namespace: kube-system}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata: {name: argocd-manager}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: cluster-admin}
subjects:
  - {kind: ServiceAccount, name: argocd-manager, namespace: kube-system}
---
apiVersion: v1
kind: Secret
metadata:
  name: argocd-manager-token
  namespace: kube-system
  annotations: {kubernetes.io/service-account.name: argocd-manager}
type: kubernetes.io/service-account-token
YAML
  for _ in $(seq 1 30); do
    if kubectl --context "$spoke" -n kube-system get secret argocd-manager-token -o json |
      jq -e '(.data.token // "" | length > 0) and (.data["ca.crt"] // "" | length > 0)' >/dev/null; then
      ready=true
      break
    fi
    sleep 1
  done
  $ready || { echo "$0: timed out waiting for the spoke registration token and CA" >&2; return 1; }
  kubectl --context "$spoke" -n kube-system get secret argocd-manager-token -o json |
    jq -c --arg server "$server" \
      '{server: $server, caData: .data["ca.crt"], token: (.data.token | @base64d)}' |
    "$workshop_dir/k3d-openbao.sh" register-cluster "$name"
  echo "stored clusters/$name in OpenBao ($server)"
}

# Export a spoke's least-privilege workload-destination token into hub OpenBao
# at destinations/<spoke>/<agent> so a hub-hosted agent can sync to this spoke.
register_destination() {
  local name=$1 agent=$2 ns=${3:-workload-agent}
  local spoke=k3d-hga-$name server=https://k3d-hga-$name-server-0:6443
  spoke_name "$name"
  check_cluster_network "hga-$name"
  kubectl --context "$spoke" -n "$ns" get secret workload-destination-token -o json |
    jq -ce --arg server "$server" \
      'select((.data.token // "" | length > 0) and (.data["ca.crt"] // "" | length > 0)) |
       {server: $server, caData: .data["ca.crt"], token: (.data.token | @base64d)}' |
    "$workshop_dir/k3d-openbao.sh" register-destination "$name" "$agent"
  echo "stored destinations/$name/$agent in OpenBao ($server)"
}

# Configure OpenBao spoke auth only when agent_placement == spoke.
setup_spoke_openbao() {
  local name=$1
  local placement bu key_ns
  placement=$(cluster_value "$name" agent_placement spoke)
  bu=$(cluster_value "$name" bu bu1)
  key_ns=$(cluster_value "$name" api_key_namespace hga-system)
  case "$placement" in
    spoke)
      "$workshop_dir/k3d-openbao.sh" spoke-auth "$name" "$bu" "$key_ns"
      ;;
    hub)
      echo "skipping spoke OpenBao JWT setup for $name (agent_placement=hub)"
      ;;
    *)
      echo "$0: unsupported agent_placement '$placement' in cluster-values/$name.yaml (expected spoke or hub)" >&2
      exit 2
      ;;
  esac
}

spoke_name() {
  local re='^spoke-[a-z0-9]([-a-z0-9]*[a-z0-9])?$'
  [[ ${1:-} =~ $re ]] && [ ${#1} -le 63 ] ||
    { echo "$0: '${1:-}' is not spoke-<name> (a DNS label)" >&2; exit 2; }
}

case "${1:-}" in
  preflight|hub|spoke|register|register-dest|pin|down) use_local_docker ;;
esac

case "${1:-}" in
  preflight)
    for bin in git tofu docker k3d kubectl helm jq ruby openssl; do
      command -v "$bin" >/dev/null 2>&1 || { echo "missing required tool: $bin" >&2; exit 1; }
    done
    mem_gb=$(docker info --format '{{.MemTotal}}' | awk '{printf "%.1f", $1/1024/1024/1024}')
    echo "Docker memory: ${mem_gb} GiB (recommended >= 8 GiB)"
    check_network
    echo "preflight OK (network hga ready)"
    ;;
  hub)
    create_cluster hga-hub
    pin hga-hub
    ;;
  spoke)
    spoke_name "${2:-}"
    check_cluster_network hga-hub
    create_cluster "hga-$2"
    pin "hga-$2"
    setup_spoke_openbao "$2"
    register_spoke "$2"
    ;;
  register)
    shift
    if [[ $# -gt 0 ]]; then
      names=("$@")
    else
      names=()
      while IFS= read -r cluster; do
        [[ -n $cluster ]] && names+=("${cluster#hga-}")
      done < <(k3d_clusters hga-spoke-)
    fi
    for name in ${names[@]+"${names[@]}"}; do
      spoke_name "$name"
      check_cluster_network hga-hub
      check_cluster_network "hga-$name"
      setup_spoke_openbao "$name"
      register_spoke "$name"
    done
    ;;
  register-dest)
    [[ $# -ge 3 && $# -le 4 ]] || { echo "usage: $0 register-dest <spoke> <agent> [namespace]" >&2; exit 2; }
    check_cluster_network hga-hub
    register_destination "$2" "$3" "${4:-workload-agent}"
    ;;
  pin)
    shift
    if [ $# -eq 0 ]; then
      clusters=$(k3d_clusters hga-)
      set -- $clusters
    fi
    for c in "$@"; do
      if [[ $c != hga-hub ]]; then
        [[ $c == hga-spoke-* ]] || { echo "$0: expected hga-hub or hga-spoke-<name>" >&2; exit 2; }
        spoke_name "${c#hga-}"
      fi
      check_cluster_network "$c"
    done
    pin "$@"
    ;;
  down)
    shift
    [ $# -gt 0 ] || { echo "$0: specify hub or a spoke-<name> to delete" >&2; exit 2; }
    clusters=$(k3d_clusters hga-)
    targets=()
    for name in "$@"; do
      [[ $name == hub ]] || spoke_name "$name"
      if [[ $'\n'$clusters$'\n' == *$'\n'"hga-$name"$'\n'* ]]; then
        check_cluster_network "hga-$name"
        targets+=("hga-$name")
      fi
    done
    if [[ -n ${targets[0]:-} ]]; then k3d cluster delete "${targets[@]}"; fi
    ;;
  *)
    echo "usage: $0 preflight|hub|spoke <name>|register [spoke...]|register-dest <spoke> <agent> [ns]|pin [cluster...]|down <name...>" >&2
    exit 2
    ;;
esac
