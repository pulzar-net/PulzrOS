#!/usr/bin/env bash
#
# The boards.json a release publishes: each board with an image in DIR, and
# the ways the provisioning tool installs it, in the order to try them.
#
#   scripts/boards-json.sh <release dir> <tag>   # boards.json on stdout
#
# From board-facts.sh, so it says what the board files say, and from the
# images actually in the release, so it never names an asset that is not
# there. {schema: 1, boards: [{id, name, family, status, install: [{method,
# image, seed}]}]}, where image is an asset name with {version} for the tag
# without its v:
#
#   card        <id>.img.gz, the seed in the FAT boot partition
#   sysupgrade  <id>-sysupgrade.img.gz, else <id>.bin, on a box already
#               running PulzrOS, uploaded to its console and the seed
#               posted there (POST /api/claim/seed)
#   and the routes a board's PULZR_PROVISION_ROUTES names, each with <id>.bin:
#   vendor-ssh  the vendor's own firmware, over SSH; config archive
#   uboot-tftp  U-Boot over serial and TFTP; no seed: a RAK's initial
#               password is only in root's login banner, so nothing signs in
#               to post one
#   gl-failsafe GL.iNet's failsafe upload page; no seed
#
# Not signed: an asset named here is used only once its own .pulzr.json has
# verified.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dir="${1:?usage: boards-json.sh <release dir> <tag>}"
tag="${2:?usage: boards-json.sh <release dir> <tag>}"

have="$(ls -1 "${dir}" | jq -R . | jq -s .)"

"${ROOT_DIR}/scripts/board-facts.sh" | jq --arg v "${tag#v}" --argjson have "${have}" '
  def has($id; $suffix): ($have | index("PulzrOS-\($v)-\($id)\($suffix)")) != null;
  def image($id; $suffix): "PulzrOS-{version}-\($id)\($suffix)";
  def seed: {"vendor-ssh": "config-archive", "uboot-tftp": "none", "gl-failsafe": "none"}[.];
  {
    schema: 1,
    boards: [
      .[] | select(.status == "supported") | . as $b
      | ( [ if has($b.id; ".img.gz") then
              {method: "card", image: image($b.id; ".img.gz"), seed: "fat"}
            else empty end ]
        + [ if has($b.id; "-sysupgrade.img.gz") then
              {method: "sysupgrade", image: image($b.id; "-sysupgrade.img.gz"), seed: "local-api"}
            elif has($b.id; ".bin") then
              {method: "sysupgrade", image: image($b.id; ".bin"), seed: "local-api"}
            else empty end ]
        + [ $b.routes[] | select(has($b.id; ".bin"))
            | {method: ., image: image($b.id; ".bin"), seed: seed} ]
        ) as $install
      | select($install | length > 0)
      | {id: $b.id, name: $b.name, family: ($b.dir | split("/")[1]),
         status: $b.status, install: $install}
    ]
  }'
