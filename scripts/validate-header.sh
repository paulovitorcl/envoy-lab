#!/usr/bin/env bash
###############################################################################
# validate-header.sh — End-to-end validation of x-journey-id propagation
#
# Usage:
#   ./scripts/validate-header.sh [BASE_URL]
#
# Examples:
#   # Against a local docker-compose / port-forward
#   ./scripts/validate-header.sh http://localhost:8080
#
#   # Against an in-cluster service (from a debug pod)
#   ./scripts/validate-header.sh http://my-service.default.svc.cluster.local:8080
#
#   # Against an external gateway
#   ./scripts/validate-header.sh https://api.example.com
###############################################################################
set -euo pipefail

BASE_URL="${1:-http://localhost:8080}"
JOURNEY_ID="test-$(date +%s)-$$"
PASS=0
FAIL=0

green()  { printf "\033[0;32m%s\033[0m\n" "$*"; }
red()    { printf "\033[0;31m%s\033[0m\n" "$*"; }
yellow() { printf "\033[0;33m%s\033[0m\n" "$*"; }
bold()   { printf "\033[1m%s\033[0m\n" "$*"; }

check() {
  local desc="$1" ok="$2"
  if [[ "$ok" == "true" ]]; then
    green "  ✓ $desc"
    ((PASS++))
  else
    red "  ✗ $desc"
    ((FAIL++))
  fi
}

bold "═══════════════════════════════════════════════════════════"
bold " x-journey-id Header Propagation — Validation Suite"
bold "═══════════════════════════════════════════════════════════"
echo ""
echo "  Target:     $BASE_URL"
echo "  Journey ID: $JOURNEY_ID"
echo ""

###############################################################################
# Test 1 — Header is returned in the response
###############################################################################
bold "── Test 1: Response contains x-journey-id ──"

RESPONSE_HEADERS=$(curl -sS -D - -o /dev/null \
  -H "x-journey-id: ${JOURNEY_ID}" \
  "${BASE_URL}/")

RETURNED_ID=$(echo "$RESPONSE_HEADERS" \
  | grep -i "^x-journey-id:" \
  | tr -d '\r' \
  | awk '{print $2}' \
  | head -1)

check "x-journey-id header present in response" \
  "$( [[ -n "$RETURNED_ID" ]] && echo true || echo false )"

check "Returned value matches sent value (${JOURNEY_ID})" \
  "$( [[ "$RETURNED_ID" == "$JOURNEY_ID" ]] && echo true || echo false )"

###############################################################################
# Test 2 — Request WITHOUT the header still succeeds (no crash)
###############################################################################
bold "── Test 2: Request without x-journey-id succeeds ──"

HTTP_CODE=$(curl -sS -o /dev/null -w "%{http_code}" "${BASE_URL}/")

check "HTTP status is 2xx (got ${HTTP_CODE})" \
  "$( [[ "$HTTP_CODE" =~ ^2 ]] && echo true || echo false )"

NO_HEADER=$(curl -sS -D - -o /dev/null "${BASE_URL}/" \
  | grep -ic "^x-journey-id:" || true)

check "x-journey-id is NOT in response when not sent" \
  "$( [[ "$NO_HEADER" -eq 0 ]] && echo true || echo false )"

###############################################################################
# Test 3 — Multiple unique journey IDs are isolated
###############################################################################
bold "── Test 3: Multiple concurrent journey IDs stay isolated ──"

ID_A="journey-A-$$"
ID_B="journey-B-$$"

RET_A=$(curl -sS -D - -o /dev/null \
  -H "x-journey-id: ${ID_A}" \
  "${BASE_URL}/" \
  | grep -i "^x-journey-id:" | tr -d '\r' | awk '{print $2}' | head -1)

RET_B=$(curl -sS -D - -o /dev/null \
  -H "x-journey-id: ${ID_B}" \
  "${BASE_URL}/" \
  | grep -i "^x-journey-id:" | tr -d '\r' | awk '{print $2}' | head -1)

check "Journey A returned correctly (${ID_A})" \
  "$( [[ "$RET_A" == "$ID_A" ]] && echo true || echo false )"

check "Journey B returned correctly (${ID_B})" \
  "$( [[ "$RET_B" == "$ID_B" ]] && echo true || echo false )"

###############################################################################
# Test 4 — Verbose output for debugging
###############################################################################
bold "── Test 4: Full verbose request (for manual inspection) ──"

echo ""
yellow "  → Request:"
echo "    curl -v -H 'x-journey-id: ${JOURNEY_ID}' ${BASE_URL}/"
echo ""
yellow "  → Response headers:"
curl -sS -D - -o /dev/null \
  -H "x-journey-id: ${JOURNEY_ID}" \
  "${BASE_URL}/" 2>&1 | sed 's/^/    /'

###############################################################################
# Summary
###############################################################################
echo ""
bold "═══════════════════════════════════════════════════════════"
if [[ "$FAIL" -eq 0 ]]; then
  green " All ${PASS} checks passed."
else
  red " ${FAIL} check(s) failed out of $((PASS + FAIL))."
fi
bold "═══════════════════════════════════════════════════════════"

exit "$FAIL"
