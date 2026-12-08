#!/bin/sh
# DR watcher (GKE): probe the EKS public URL; EKS down -> scale GKE weather up; EKS healthy again -> scale back to 0
API=https://kubernetes.default.svc
SA=/var/run/secrets/kubernetes.io/serviceaccount
SCALE_URL="$API/apis/apps/v1/namespaces/weather/deployments/weather/scale"

log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $*"; }

api() { # $1 method, $2 body ("" for none), rest: extra curl flags
  method="$1"; body="$2"; shift 2
  curl -s --cacert "$SA/ca.crt" -H "Authorization: Bearer $(cat "$SA/token")" \
    -H "Content-Type: application/merge-patch+json" -X "$method" ${body:+-d "$body"} "$@" "$SCALE_URL"
}

replicas() { api GET "" | grep -o '"replicas":[0-9]*' | head -1 | cut -d: -f2; }  # spec.replicas comes first

scale() {
  code="$(api PATCH "{\"spec\":{\"replicas\":$1}}" -o /dev/null -w '%{http_code}')"
  log "scaled GKE weather to $1 (HTTP $code)"
}

# resume correctly after a restart: replicas > 0 means we are already failed over
state=standby
[ "$(replicas)" -gt 0 ] 2>/dev/null && state=active
armed=false # don't fail over before EKS has been seen healthy once (cluster still starting)
fails=0; oks=0
log "start: target=$EKS_URL/healthz state=$state every ${INTERVAL}s, failover after $FAIL_THRESHOLD fails, failback after $RECOVER_THRESHOLD oks"

while true; do
  if curl -s -f -m 5 -o /dev/null "$EKS_URL/healthz"; then
    oks=$((oks + 1)); fails=0
    [ "$armed" = false ] && { armed=true; log "EKS healthy, watcher armed"; }
  else
    fails=$((fails + 1)); oks=0
    log "EKS check failed ($fails/$FAIL_THRESHOLD)"
  fi

  if [ "$state" = standby ] && [ "$armed" = true ] && [ "$fails" -ge "$FAIL_THRESHOLD" ]; then
    log "FAILOVER: EKS down"; scale "$ACTIVE_REPLICAS"; state=active
  elif [ "$state" = active ] && [ "$oks" -ge "$RECOVER_THRESHOLD" ]; then
    log "FAILBACK: EKS healthy for $((oks * INTERVAL))s"; scale 0; state=standby
  fi
  sleep "$INTERVAL"
done
