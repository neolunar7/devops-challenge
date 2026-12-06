#!/usr/bin/env bash
# Releases through Argo CD. The currencies Application follows main with
# auto-sync off. A release sets the scanned app and migrate images (by digest)
# and appVersion as Helm parameters on the Application, then starts a sync of
# one main commit. The release record is the Application's sync history in
# the cluster, not a Git commit.
#
#   scripts/release.sh sync [COMMIT]   release COMMIT (default HEAD)
#   scripts/release.sh wait [COMMIT]   wait until Argo CD runs that release, Healthy
#   scripts/release.sh revert COMMIT   sync the last release before COMMIT again
#
# Image refs come from .build/<name>.ref (written by `make build`) when they
# match the commit, otherwise from Artifact Registry by tag, and are always
# tag@sha256.
set -euo pipefail

TIMEOUT_S=${RELEASE_TIMEOUT_S:-600}
app() { kubectl -n argocd "$@" application currencies; }

commit() { git rev-parse --verify "${1:-HEAD}^{commit}"; }

image_ref() { # NAME SHORT_SHA
  local f=".build/$1.ref" repo digest
  if [ -f "$f" ] && grep -q ":$2@sha256:" "$f"; then cat "$f"; return; fi
  repo=$(terraform -chdir=infra/main output -raw artifact_repo)
  digest=$(gcloud artifacts docker images describe "$repo/$1:$2" --format='value(image_summary.digest)')
  [ -n "$digest" ] || { echo "release: no image $repo/$1:$2" >&2; return 1; }
  echo "$repo/$1:$2@$digest"
}

start() { # SHA PARAMETERS_JSON
  local running
  # A new operation does not replace a running one, so stop it first.
  running=$(app get -o jsonpath='{.status.operationState.phase}')
  if [ "$running" = Running ]; then
    app patch --type merge -p '{"status":{"operationState":{"phase":"Terminating"}}}' >/dev/null
    for _ in $(seq 1 30); do
      [ "$(app get -o jsonpath='{.status.operationState.phase}')" != Terminating ] && break
      sleep 2
    done
  fi
  app patch --type merge -p "$(jq -n --arg sha "$1" --argjson params "$2" '{
    spec: {source: {helm: {parameters: $params}}},
    operation: {initiatedBy: {username: "release.sh"},
      sync: {revision: $sha, prune: true, syncOptions: ["CreateNamespace=true"]}}}')" >/dev/null
}

sync() {
  local sha short app migrate
  sha=$(commit "${1:-}"); short=$(git rev-parse --short "$sha")
  # Argo CD reads the chart at this commit from GitHub.
  git fetch -q origin
  [ -n "$(git branch -r --contains "$sha")" ] || { echo "release: push $short to GitHub first" >&2; return 1; }
  app=$(image_ref app "$short"); migrate=$(image_ref migrate "$short")
  start "$sha" "$(jq -n --arg app "$app" --arg migrate "$migrate" --arg v "$short" '[
    {name: "image.app", value: $app, forceString: true},
    {name: "image.migrate", value: $migrate, forceString: true},
    {name: "appVersion", value: $v, forceString: true}]')"
  echo "syncing $short: $app $migrate"
}

revert() {
  local bad prev
  bad=$(commit "${1:?revert needs the failed commit}")
  # History holds every sync that applied, newest last, broken ones included.
  prev=$(app get -o json | jq -c --arg bad "$bad" \
    '[.status.history[]? | select(.revision != $bad)] | last // empty')
  [ -n "$prev" ] || { echo "release: no earlier release to revert to" >&2; return 1; }
  start "$(jq -r .revision <<<"$prev")" "$(jq -c .source.helm.parameters <<<"$prev")"
  echo "reverted to: $(jq -r .revision <<<"$prev")"
}

wait_release() {
  local sha deadline s want
  sha=$(commit "${1:-}")
  deadline=$((SECONDS + TIMEOUT_S))
  while [ "$SECONDS" -lt "$deadline" ]; do
    s=$(app get -o json | jq -r --arg sha "$sha" '
      [ (.status.operationState.operation.sync.revision // ""), (.status.operationState.phase // "none"),
        .status.health.status ] as [$rev, $op, $health]
      | (if $rev != $sha then "WAIT"
         elif $op == "Failed" or $op == "Error" then "FAILED"
         # Health from a refresh that started after the sync finished, not before it.
         elif $op == "Succeeded" and $health == "Healthy"
           and (.status.reconciledAt // "") > (.status.operationState.finishedAt // "~") then "OK"
         elif $op == "Succeeded" then "REFRESH"
         else "WAIT" end)
        + " sync=\($rev[0:7]) op=\($op) health=\($health)"
        + (if $op == "Failed" or $op == "Error" then " message=\(.status.operationState.message)" else "" end)')
    echo "$s"
    case $s in
      # Ask for a refresh now instead of at Argo CD's next 60 s poll.
      REFRESH*) kubectl -n argocd annotate application currencies argocd.argoproj.io/refresh=normal --overwrite >/dev/null ;;
      FAILED*) echo "FAILED: Argo CD could not sync $(git rev-parse --short "$sha")" >&2; return 1 ;;
      OK*)
        want=$(app get -o jsonpath='{.spec.source.helm.parameters[?(@.name=="image.app")].value}')
        [ "$(kubectl -n currencies get deploy currencies -o jsonpath='{.spec.template.spec.containers[?(@.name=="app")].image}')" = "$want" ] \
          || { echo "release: Deployment image is not $want" >&2; return 1; }
        echo "OK: Argo CD runs $(git rev-parse --short "$sha") with $want"
        return ;;
    esac
    sleep 10
  done
  echo "FAILED: release $(git rev-parse --short "$sha") not Healthy after ${TIMEOUT_S}s" >&2
  return 1
}

case "${1:-}" in
  sync) sync "${2:-}" ;;
  wait) wait_release "${2:-}" ;;
  revert) revert "${2:-}" ;;
  *) sed -n '2,15p' "$0" >&2; exit 2 ;;
esac
