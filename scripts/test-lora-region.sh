#!/usr/bin/env bash
#
# pulzr-lora-region's decision and its country lookup, against a small map.
#
#   UCODE=/path/to/ucode scripts/test-lora-region.sh
#
# What it must do:
#   - a RAK's factory plan stands when nothing narrows it, and when the
#     country allows it alone;
#   - a 915 card in Australia offers AU915 and AS923, but only those this
#     build carries; neither carried is `unsupported`, not a silent US915;
#   - an 868 card placed in the US is a `band` mismatch with no plan;
#   - a plan in use that the band and country do not allow is a `plan`
#     mismatch, and the fix is offered;
#   - a country the upstream table leaves out is unknown, not forbidden;
#   - the country lookup reads the box index, then only the boxes' shapes,
#     and honours holes.

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOL="${ROOT_DIR}/feed/pulzr-lorawan/files/usr/sbin/pulzr-lora-region"
DATA_SCRIPT="${ROOT_DIR}/feed/pulzr-lorawan/region-data.py"
UCODE="${UCODE:-ucode}"
command -v "${UCODE}" >/dev/null 2>&1 || { echo "ucode not found; set UCODE=/path/to/ucode" >&2; exit 2; }
# fs.so and the rest sit beside a ucode built from source, not on its search path.
MODULES="$(dirname "$(command -v "${UCODE}")")/*.so"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "${SANDBOX}"' EXIT

pass=0 fail=0
expect() {
    if [ "$3" = "$2" ]; then pass=$((pass + 1)); echo "ok   $1"
    else fail=$((fail + 1)); echo "FAIL $1: got [$3], wanted [$2]"; fi
}

# Two squares for countries, one with a hole that is a third; a plan index in
# the upstream layout.
cat > "${SANDBOX}/countries.geojson" <<'EOF'
{"type":"FeatureCollection","features":[
 {"type":"Feature","properties":{"ISO_A2":"US","ISO_A2_EH":"US"},"geometry":{"type":"Polygon","coordinates":[
   [[-120,30],[-80,30],[-80,48],[-120,48],[-120,30]],
   [[-100,35],[-95,35],[-95,40],[-100,40],[-100,35]]]}},
 {"type":"Feature","properties":{"ISO_A2":"-99","ISO_A2_EH":"AU"},"geometry":{"type":"MultiPolygon","coordinates":[
   [[[115,-38],[150,-38],[150,-12],[115,-12],[115,-38]]]]}},
 {"type":"Feature","properties":{"ISO_A2":"DE","ISO_A2_EH":"DE"},"geometry":{"type":"Polygon","coordinates":[
   [[-100,35],[-95,35],[-95,40],[-100,40],[-100,35]]]}}
]}
EOF
cat > "${SANDBOX}/plans.yml" <<'EOF'
- id: US_902_928_FSB_2
  band-id: US_902_928
  country-codes: [us, ca]
- id: AU_915_928_FSB_2
  band-id: AU_915_928
  country-codes: [au, nz]
- id: AS_923
  band-id: AS_923
  country-codes: [au, jp]
- id: EU_863_870
  band-id: EU_863_870
  country-codes: [fr, ru]
EOF

DATA="${SANDBOX}/region"
mkdir -p "${DATA}"
REGION_DATA_MINIMUM=0,0 python3 -I "${DATA_SCRIPT}" "${SANDBOX}/countries.geojson" "${SANDBOX}/plans.yml" "${DATA}" >/dev/null \
    || { echo "FAIL region-data.py"; exit 1; }
expect "index lists every country" '[["AU",115,-38,150,-12],["DE",-100,35,-95,40],["US",-120,30,-80,48]]' \
    "$(cat "${DATA}/countries/index.json")"
expect "plans by country" '{"AU":["AS923","AU915"],"CA":["US915"],"FR":["EU868"],"JP":["AS923"],"NZ":["AU915"],"RU":["EU868"],"US":["US915"]}' \
    "$(cat "${DATA}/plans.json")"

country() { PULZR_REGION_DATA="${DATA}" "${UCODE}" -L "${MODULES}" "${TOOL}" country "$1" "$2"; }
expect "inside a country" US "$(country 33.99 -81.03)"
expect "inside its hole is the other" DE "$(country 37 -97)"
expect "a multipolygon" AU "$(country -25 135)"
expect "at sea" "" "$(country 0 -30)"

decide() { "${UCODE}" -L "${MODULES}" "${TOOL}" decide "$1" | python3 -c "import json,sys; d=json.load(sys.stdin); print(${2})"; }

expect "factory plan alone" "US915 factory 902-928 None" \
    "$(decide '{"factoryPlan":"US915","country":null,"legal":null,"supported":["US915"],"configured":"US915"}' \
        'd["plan"], d["planSource"], d["band"], d["mismatch"]')"

expect "factory plan the country allows" "US915 factory [] None" \
    "$(decide '{"factoryPlan":"US915","country":"US","countrySource":"gnss","legal":["US915"],"supported":["US915"],"configured":"US915"}' \
        'd["plan"], d["planSource"], d["choices"], d["mismatch"]')"

expect "Australia on a 915 card: a choice" "None ['AS923', 'AU915'] None" \
    "$(decide '{"factoryPlan":"US915","country":"AU","countrySource":"map","legal":["AS923","AU915"],"supported":["AS923","AU915","US915"],"configured":null}' \
        'd["plan"], d["choices"], d["mismatch"]')"

expect "Australia, neither carried" "None [] unsupported" \
    "$(decide '{"factoryPlan":"US915","country":"AU","legal":["AS923","AU915"],"supported":["US915"],"configured":"US915"}' \
        'd["plan"], d["choices"], d["mismatch"]')"

expect "AU915 card in Australia keeps the choice" "AU915 ['AS923', 'AU915']" \
    "$(decide '{"factoryPlan":"AU915","country":"AU","legal":["AS923","AU915"],"supported":["AS923","AU915"],"configured":"AU915"}' \
        'd["plan"], d["choices"]')"

expect "868 card in the US" "None band 863-870" \
    "$(decide '{"factoryPlan":"EU868","country":"US","legal":["US915"],"supported":["EU868","US915"],"configured":"EU868"}' \
        'd["plan"], d["mismatch"], d["band"]')"

expect "plan in use the country forbids" "plan ['US915']" \
    "$(decide '{"factoryPlan":null,"country":"US","legal":["US915"],"supported":["US915","EU868"],"configured":"EU868"}' \
        'd["mismatch"], d["choices"]')"

expect "country picks it with no factory record" "US915 country" \
    "$(decide '{"factoryPlan":null,"country":"US","legal":["US915"],"supported":["US915"],"configured":"US915"}' \
        'd["plan"], d["planSource"]')"

expect "a country the table leaves out" "EU868 factory None" \
    "$(decide '{"factoryPlan":"EU868","country":"DE","legal":null,"supported":["EU868"],"configured":"EU868"}' \
        'd["plan"], d["planSource"], d["mismatch"]')"

expect "nothing known" "None None []" \
    "$(decide '{"factoryPlan":null,"country":null,"legal":null,"supported":["US915"],"configured":"US915"}' \
        'd["plan"], d["mismatch"], d["choices"]')"

expect "a factory value that is no plan" "None None" \
    "$(decide '{"factoryPlan":"915","country":null,"legal":null,"supported":["US915"],"configured":"US915"}' \
        'd["plan"], d["band"]')"

echo "${pass} passed, ${fail} failed"
[ "${fail}" -eq 0 ]
