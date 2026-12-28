#!/usr/bin/env bash
#
# scripts/boards-json.sh against a release of a few images: that each board
# lists the routes its images and board.conf allow, in order, and that a
# board with no image is left out.

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v jq >/dev/null 2>&1 || { echo "jq is required" >&2; exit 2; }

REL="$(mktemp -d)"
trap 'rm -rf "${REL}"' EXIT
for f in rpi4.img.gz rpi4-sysupgrade.img.gz rak7289cv2.bin rak7289v2.bin gl-sft1200.bin; do
    touch "${REL}/PulzrOS-1.2.3-${f}" "${REL}/PulzrOS-1.2.3-${f}.pulzr.json"
done
touch "${REL}/sha256sums.txt"
OUT="$("${ROOT_DIR}/scripts/boards-json.sh" "${REL}" v1.2.3)" || { echo "FAIL: boards-json.sh"; exit 1; }

pass=0 fail=0
check() {
    local what="$1" expr="$2"
    if jq -e "${expr}" >/dev/null 2>&1 <<<"${OUT}"; then pass=$((pass + 1)); else echo "FAIL: ${what}"; fail=1; fi
}
board() { printf '.boards[] | select(.id == "%s")' "$1"; }

check "schema 1" '.schema == 1'
check "only boards with an image" '[.boards[].id] == ["gl-sft1200", "rak7289cv2", "rak7289v2", "rpi4"]'
check "a Pi: card, then sysupgrade" "$(board rpi4) | [.install[].method] == [\"card\", \"sysupgrade\"]"
check "its card takes the seed on the FAT" "$(board rpi4) | .install[0] == {method: \"card\", image: \"PulzrOS-{version}-rpi4.img.gz\", seed: \"fat\"}"
check "its sysupgrade image" "$(board rpi4) | .install[1].image == \"PulzrOS-{version}-rpi4-sysupgrade.img.gz\""
check "a Pi's family" "$(board rpi4) | .family == \"raspberrypi\""
check "a RAK7289CV2: sysupgrade, WisGateOS, U-Boot" "$(board rak7289cv2) | [.install[].method] == [\"sysupgrade\", \"vendor-ssh\", \"uboot-tftp\"]"
check "U-Boot's seed through the local API" "$(board rak7289cv2) | .install[2].seed == \"local-api\""
check "a box on PulzrOS is seeded over its console" "$(board rak7289cv2) | .install[0].seed == \"local-api\""
check "a RAK7289V2 does not inherit the CV2's routes" "$(board rak7289v2) | [.install[].method] == [\"sysupgrade\"]"
check "a GL-SFT1200: sysupgrade, GL's SSH, failsafe" "$(board gl-sft1200) | [.install[].method] == [\"sysupgrade\", \"vendor-ssh\", \"gl-failsafe\"]"
check "failsafe carries no seed" "$(board gl-sft1200) | .install[2].seed == \"none\""
check "every image a file name" '[.boards[].install[].image | select(test("/") or (startswith("PulzrOS-{version}-") | not))] == []'

echo "${pass} passed"
exit "${fail}"
