#!/usr/bin/env bash
# Smoke test against the local k3d deployment on http://localhost:8080.
set -euo pipefail

BASE=${1:-http://localhost:8080}
BODY=$(mktemp)
trap 'rm -f "$BODY"' EXIT

FAIL=0
check() {
  if [ "$2" = "$3" ]; then
    echo "  ✓ $1"
  else
    echo "  ✗ $1 — expected '$2', got '$3'"
    FAIL=1
  fi
}
jget() { python3 -c "import sys, json; d = json.load(sys.stdin); print($1)" <"$BODY"; }

echo "1. deployments are ready"
kubectl -n vigil rollout status deploy/vigil-operator --timeout=120s >/dev/null
kubectl -n vigil rollout status deploy/vigil-api --timeout=120s >/dev/null
echo "  ✓ rollouts complete"

echo "2. ingress routes to the new pod (settling)"
# Rollouts briefly leave the old pod in the endpoint rotation; demand a
# streak of successes so round-robin can't sneak a dying pod past us.
SETTLED=""
STREAK=0
for _ in $(seq 1 30); do
  if [ "$(curl -s -o /dev/null -w '%{http_code}' "$BASE/healthz")" = "200" ]; then
    STREAK=$((STREAK + 1))
    [ "$STREAK" -ge 5 ] && SETTLED=yes && break
  else
    STREAK=0
    sleep 2
  fi
done
check "healthz stable through ingress" yes "$SETTLED"

echo "3. healthz responds"
STATUS=$(curl -s -o "$BODY" -w '%{http_code}' "$BASE/healthz")
check "returns 200" 200 "$STATUS"

echo "4. api reports all configured checks"
curl -s -o "$BODY" "$BASE/api/status"
check "three checks present" 3 "$(jget "len(d['checks'])")"

echo "5. probes converge (waiting up to 60s)"
UP="";  DOWN=""
for _ in $(seq 1 30); do
  curl -s -o "$BODY" "$BASE/api/status"
  UP=$(jget "next((c['status'] for c in d['checks'] if c['name'] == 'github'), '?')")
  DOWN=$(jget "next((c['status'] for c in d['checks'] if c['name'] == 'always-down'), '?')")
  [ "$UP" = "up" ] && [ "$DOWN" = "down" ] && break
  sleep 2
done
check "github is up" up "$UP"
check "always-down is down" down "$DOWN"

echo "6. status page renders"
STATUS=$(curl -s -o "$BODY" -w '%{http_code}' "$BASE/")
check "returns 200" 200 "$STATUS"
check "contains title" Vigil "$(grep -o 'Vigil' "$BODY" | head -1)"

echo "7. operator reconciles dynamically (create → status → delete)"
kubectl apply -f - >/dev/null <<'EOF'
apiVersion: vigil.dev/v1
kind: UptimeCheck
metadata:
  name: smoke-temp
  namespace: vigil
spec:
  url: https://example.com
  intervalSeconds: 5
EOF
TEMP_STATE=""
for _ in $(seq 1 15); do
  TEMP_STATE=$(kubectl -n vigil get uptimecheck smoke-temp -o jsonpath='{.status.state}' 2>/dev/null || true)
  [ "$TEMP_STATE" = "up" ] && break
  sleep 2
done
check "new check probed without restart" up "$TEMP_STATE"
kubectl -n vigil delete uptimecheck smoke-temp --timeout=30s >/dev/null
curl -s -o "$BODY" "$BASE/api/status"
check "deleted check gone from API" 3 "$(jget "len(d['checks'])")"

echo "8. probe history flows into uptime percentages"
UPTIME="null"
for _ in $(seq 1 20); do
  curl -s -o "$BODY" "$BASE/api/status"
  UPTIME=$(jget "next((str(c['uptime_24h'] is not None) for c in d['checks'] if c['name'] == 'github'), 'False')")
  [ "$UPTIME" = "True" ] && break
  sleep 3
done
check "github has a 24h uptime figure" True "$UPTIME"

echo "9. state change is recorded as a transition (down → up)"
kubectl apply -f - >/dev/null <<'EOF'
apiVersion: vigil.dev/v1
kind: UptimeCheck
metadata:
  name: smoke-flip
  namespace: vigil
spec:
  url: https://broken.invalid
  intervalSeconds: 5
  timeoutSeconds: 2
EOF
FLIP=""
for _ in $(seq 1 15); do
  FLIP=$(kubectl -n vigil get uptimecheck smoke-flip -o jsonpath='{.status.state}' 2>/dev/null || true)
  [ "$FLIP" = "down" ] && break
  sleep 2
done
check "starts down" down "$FLIP"

kubectl -n vigil patch uptimecheck smoke-flip --type=merge -p '{"spec":{"url":"https://example.com"}}' >/dev/null
EVENT=""
for _ in $(seq 1 15); do
  curl -s -o "$BODY" "$BASE/api/events"
  EVENT=$(jget "next((e['to'] for e in d['events'] if e['check'] == 'smoke-flip' and e['from'] == 'down'), '')")
  [ "$EVENT" = "up" ] && break
  sleep 2
done
check "down→up transition recorded" up "$EVENT"
kubectl -n vigil delete uptimecheck smoke-flip --timeout=30s >/dev/null

echo "10. hardening is in force"
check "namespace enforces restricted PSS" restricted \
  "$(kubectl get ns vigil -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}')"
check "five network policies" 5 "$(kubectl -n vigil get networkpolicies --no-headers | wc -l | tr -d ' ')"
check "helm release deployed" deployed "$(helm status vigil -n vigil -o json | python3 -c 'import sys, json; print(json.load(sys.stdin)["info"]["status"])')"

if [ "$FAIL" -eq 0 ]; then echo "PASS"; else echo "FAIL"; exit 1; fi
