#!/usr/bin/env bash
# Proves the Task 2 done checks against the live GKE deployment.
#   scripts/prove.sh            all read-only checks
#   scripts/prove.sh pod-kill   + delete an app pod during a request loop
#   scripts/prove.sh zone-loss  + drain one zone's nodes and fail over Cloud SQL
#                                 during a request loop (disruptive, recovers)
set -uo pipefail
cd "$(dirname "$0")/.."

NS=currencies
tf_json=$(terraform -chdir=infra/main output -json)
out() { jq -r --arg k "$1" '.[$k].value' <<<"$tf_json"; }
URL="https://$(out hostname)"
PROJECT=$(out project_id)
GSA=$(out app_gsa_email)
INSTANCE=$(out cloudsql_connection_name | cut -d: -f3)

pass=0 fail=0
check() { if [ "$2" = ok ]; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1  ($2)"; fail=$((fail+1)); fi; }
section() { printf '\n== %s\n' "$1"; }
app_pod() { kubectl -n "$NS" get pods -l app.kubernetes.io/component=app --field-selector=status.phase=Running -o name | head -1; }

# Sends one request every 0.2 s for $1 seconds; prints "total non200".
request_loop() {
  local end=$((SECONDS + $1)) total=0 bad=0 code
  while [ $SECONDS -lt $end ]; do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$URL/" || true)
    total=$((total+1))
    if [ "$code" != 200 ]; then bad=$((bad+1)); echo "  non-200 at $(date -u +%H:%M:%S): $code" >&2; fi
    sleep 0.2
  done
  echo "$total $bad"
}

section "public endpoint"
body=$(curl -s --max-time 10 "$URL/")
echo "$body" | grep -oE 'Bitcoin|Ethereum|Dogecoin' | sort -u | paste -sd' ' -
check "GET $URL shows seeded currencies" "$(grep -q Bitcoin <<<"$body" && echo ok || echo 'no Bitcoin')"
redirect=$(curl -s -o /dev/null -w '%{http_code}' "http://$(out hostname)/")
check "HTTP redirects to HTTPS ($redirect)" "$([ "$redirect" = 301 ] && echo ok || echo "$redirect")"

section "migration ran once, before the app"
mig_ts=$(gcloud logging read "resource.type=k8s_container AND resource.labels.namespace_name=$NS AND resource.labels.container_name=migrate AND textPayload:\"migrations\"" \
  --project "$PROJECT" --freshness=7d --limit 1 --format='value(timestamp)')
mig_msg=$(gcloud logging read "resource.type=k8s_container AND resource.labels.namespace_name=$NS AND resource.labels.container_name=migrate AND (textPayload:\"successfully applied\" OR textPayload:\"No pending migrations\")" \
  --project "$PROJECT" --freshness=7d --limit 1 --format='value(textPayload)')
first_pod=$(kubectl -n "$NS" get pods -l app.kubernetes.io/component=app -o jsonpath='{.items[*].metadata.creationTimestamp}' | tr ' ' '\n' | sort | head -1)
echo "last migrate log: $mig_ts  \"$mig_msg\""
echo "oldest app pod created: $first_pod"
check "migration succeeded" "$([ -n "$mig_msg" ] && echo ok || echo 'no migrate log')"
check "migration finished before the oldest app pod started" "$([[ "$mig_ts" < "$first_pod" ]] && echo ok || echo "$mig_ts >= $first_pod")"

section "replicas spread across zones"
zones=$(kubectl -n "$NS" get pods -l app.kubernetes.io/component=app -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' \
  | xargs -I{} kubectl get node {} -o jsonpath='{.metadata.labels.topology\.kubernetes\.io/zone}{"\n"}' | sort | uniq -c)
echo "$zones"
check "app pods in >= 2 zones" "$([ "$(wc -l <<<"$zones")" -ge 2 ] && echo ok || echo 'one zone')"

section "pod security"
P=$(app_pod)
echo "id: $(kubectl -n "$NS" exec "$P" -c app -- id)"
touch_out=$(kubectl -n "$NS" exec "$P" -c app -- touch /app/x 2>&1 || true)
echo "touch /app/x: $touch_out"
check "app runs as non-root" "$(kubectl -n "$NS" exec "$P" -c app -- id -u | grep -qx 1000 && echo ok || echo root)"
check "root filesystem is read-only" "$(grep -q 'Read-only' <<<"$touch_out" && echo ok || echo writable)"

section "workload identity, no keys"
email=$(kubectl -n "$NS" exec "$P" -c app -- wget -qO- --header Metadata-Flavor:Google \
  http://169.254.169.254/computeMetadata/v1/instance/service-accounts/default/email)
keys=$(gcloud iam service-accounts keys list --iam-account "$GSA" --managed-by=user --project "$PROJECT" --format='value(name)' | wc -l | tr -d ' ')
echo "pod identity: $email; user-managed keys: $keys"
check "pod gets the app GSA through Workload Identity" "$([ "$email" = "$GSA" ] && echo ok || echo "$email")"
check "GSA has no user-managed keys" "$([ "$keys" = 0 ] && echo ok || echo "$keys keys")"

section "no plaintext secret"
k8s_secrets=$(kubectl -n "$NS" get secrets -o name | grep -v 'sh.helm.release' || true)
# Literal URLs only; Terraform templates like ${random_password.db.result} are not secrets.
pw_in_git=$(git grep -nIiE 'postgres(ql)?://[^:@/ ]+:[^@/ $]{12,}@' -- ':!*.md' ':!docker-compose.yaml' ':!.env.example' || true)
sensitive_outputs=$(jq -r 'to_entries[] | select(.value.sensitive) | .key' <<<"$tf_json")
echo "k8s secrets in ns: ${k8s_secrets:-none}; DB URLs with passwords in git: ${pw_in_git:-none}; sensitive TF outputs: ${sensitive_outputs:-none}"
check "no Kubernetes Secret holds the DB password" "$([ -z "$k8s_secrets" ] && echo ok || echo "$k8s_secrets")"
check "no DB password in git (compose dev default excluded)" "$([ -z "$pw_in_git" ] && echo ok || echo found)"
check "no sensitive Terraform outputs" "$([ -z "$sensitive_outputs" ] && echo ok || echo "$sensitive_outputs")"

section "only the app can reach the database"
# Cloud SQL's private IP accepts the Auth Proxy protocol on 3307 (5432 is closed
# to everyone with connector enforcement, so probing it proves nothing).
DB_IP=$(gcloud sql instances describe "$INSTANCE" --project "$PROJECT" --format='value(ipAddresses[0].ipAddress)')
tcp_probe() { # $1 namespace, $2 labels (may be empty); prints open|closed
  kubectl -n "$1" run "db-probe-$RANDOM" --rm -i --restart=Never --quiet --image=busybox:1.36 \
    ${2:+--labels="$2"} --overrides='{"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":65534}}}' \
    -- sh -c "sleep 2; nc -z -w 5 $DB_IP 3307 && echo open || echo closed" 2>/dev/null | grep -Eo 'open|closed' | tail -1
}
as_app=$(tcp_probe "$NS" "app.kubernetes.io/instance=currencies,app.kubernetes.io/component=app")
unlabeled=$(tcp_probe "$NS" "")
other_ns=$(tcp_probe default "")
enforcement=$(gcloud sql instances describe "$INSTANCE" --project "$PROJECT" --format='value(settings.connectorEnforcement,settings.ipConfiguration.ipv4Enabled)')
echo "3307 from an app-labelled pod in $NS: $as_app; unlabelled pod in $NS: $unlabeled; pod in default: $other_ns"
echo "connector enforcement, public IP: $enforcement"
check "control: an app pod reaches the DB on 3307" "$([ "$as_app" = open ] && echo ok || echo "${as_app:-no result}")"
check "NetworkPolicy blocks a non-app pod in $NS" "$([ "$unlabeled" = closed ] && echo ok || echo "${unlabeled:-no result}")"
# Other namespaces have no NetworkPolicy, so the port is reachable there; the
# DB only accepts connections that carry the app's IAM identity.
check "Cloud SQL requires the IAM connector and has no public IP" "$([ "$enforcement" = "$(printf 'REQUIRED\tFalse')" ] && echo ok || echo "$enforcement")"

section "HPA reads real metrics"
kubectl -n "$NS" get hpa
cur=$(kubectl -n "$NS" get hpa -o jsonpath='{.items[0].status.currentMetrics[0].containerResource.current.averageUtilization}')
check "HPA has a current CPU utilization ($cur%)" "$([ -n "$cur" ] && echo ok || echo unknown)"

if [[ " $* " == *" pod-kill "* ]]; then
  section "delete an app pod during a request loop"
  victim=$(app_pod)
  ( sleep 10; kubectl -n "$NS" delete "$victim" --wait=false >/dev/null; echo "deleted $victim at +10s" ) &
  read -r total bad < <(request_loop 90); wait
  echo "requests: $total, non-200: $bad"
  check "no failed requests while a pod was deleted" "$([ "$bad" = 0 ] && echo ok || echo "$bad failed")"
fi

if [[ " $* " == *" zone-loss "* ]]; then
  section "lose zone us-central1-f (drain its nodes) and fail over Cloud SQL"
  nodes=$(kubectl get nodes -l topology.kubernetes.io/zone=us-central1-f -o name)
  (
    sleep 10
    for n in $nodes; do kubectl cordon "$n" >/dev/null; done
    for n in $nodes; do kubectl drain "$n" --ignore-daemonsets --delete-emptydir-data --timeout=120s >/dev/null 2>&1; done
    echo "drained zone f at +10s"
  ) &
  read -r total bad < <(request_loop 120); wait
  echo "app-zone loss: requests $total, non-200 $bad"
  check "no failed requests while zone f was drained" "$([ "$bad" = 0 ] && echo ok || echo "$bad failed")"
  ( sleep 10; gcloud sql instances failover "$INSTANCE" --project "$PROJECT" --quiet >/dev/null 2>&1; echo "Cloud SQL failover done" ) &
  read -r total bad < <(request_loop 180); wait
  echo "DB zone failover: requests $total, non-200 $bad (the error window is the span of the timestamps above)"
  # Polls instead of one curl, and prints each attempt, so a miss is explained.
  recovered=down
  for i in $(seq 1 12); do
    attempt=$(curl -s -o /tmp/prove-body -w '%{http_code} %{time_total}s' --max-time 10 "$URL/" || true)
    echo "post-failover check $i at $(date -u +%H:%M:%S): $attempt"
    if grep -q Bitcoin /tmp/prove-body 2>/dev/null; then recovered=ok; break; fi
    sleep 5
  done
  check "app serves again after the DB failover" "$recovered"
  for n in $nodes; do kubectl uncordon "$n" >/dev/null; done
  echo "zone f uncordoned"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]
