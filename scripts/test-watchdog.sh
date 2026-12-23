#!/usr/bin/env bash
#
# pulzr-watchdog's judgement and pulzr-reboot's record of why.
#
#   UCODE=/path/to/ucode scripts/test-watchdog.sh
#
# What it must do:
#   - judge nothing in the first five minutes after boot;
#   - call two minutes of page refaults over 500/s with memory short a thrash,
#     and the same refaults with memory to spare not one;
#   - call two minutes under 3 MB available out of memory, and one dip not;
#   - call three rounds in a row with neither sshd nor the console answering
#     unresponsive, and one that answered healthy;
#   - stop judging after three health reboots in a row, each inside the hour,
#     and not after three spread over hours;
#   - file a recorded reason once per boot, newest first, ten at most, and
#     with none recorded say watchdog or power from what the watchdog said;
#   - keep a recorded reason over a plain reboot's, and drop one an install
#     cleared.

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WATCHDOG="${ROOT_DIR}/feed/pulzr-base/files/usr/sbin/pulzr-watchdog"
REBOOT="${ROOT_DIR}/feed/pulzr-base/files/usr/sbin/pulzr-reboot"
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

decide() {
    "${UCODE}" -L "${MODULES}" "${WATCHDOG}" decide "$1" 2>&1
}
field() { printf '%s' "$1" | python3 -c "import json,sys; v=json.load(sys.stdin).get('$2'); print(json.dumps(v) if not isinstance(v,str) else v)"; }

# Samples every 10 s for the last 130 s, ending at uptime $1: available kB $2,
# refaults climbing by $3 a sample.
samples() {
    python3 - "$1" "$2" "$3" <<'EOF'
import json, sys
now, avail, step = int(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3])
print(json.dumps([{"t": now - 130 + 10 * i, "avail": avail, "refaults": 1000 + step * i} for i in range(14)]))
EOF
}
rounds() {  # three rounds ending at $1, ssh $2 console $3 for the last
    printf '[{"t":%d,"ssh":false,"console":false},{"t":%d,"ssh":false,"console":false},{"t":%d,"ssh":%s,"console":%s}]' \
        $(($1 - 120)) $(($1 - 60)) "$1" "$2" "$3"
}

# ── the judgement ──────────────────────────────────────────────────────────

out="$(decide "{\"uptime\":200,\"samples\":$(samples 200 1000 20000),\"rounds\":[],\"history\":[]}")"
expect "boot: nothing judged in the grace" "false" "$(field "${out}" judging)"
expect "boot: and healthy" "true" "$(field "${out}" healthy)"

out="$(decide "{\"uptime\":1000,\"samples\":$(samples 1000 8000 10000),\"rounds\":[],\"history\":[]}")"
expect "thrash: unhealthy" "false" "$(field "${out}" healthy)"
case "$(field "${out}" reason)" in "memory thrashing: "*) r=yes ;; *) r="$(field "${out}" reason)" ;; esac
expect "thrash: says so" "yes" "${r}"

out="$(decide "{\"uptime\":1000,\"samples\":$(samples 1000 40000 10000),\"rounds\":[],\"history\":[]}")"
expect "refaults with memory to spare: healthy" "true" "$(field "${out}" healthy)"

out="$(decide "{\"uptime\":1000,\"samples\":$(samples 1000 8000 100),\"rounds\":[],\"history\":[]}")"
expect "a few refaults: healthy" "true" "$(field "${out}" healthy)"

out="$(decide "{\"uptime\":1000,\"samples\":$(samples 1000 2000 0),\"rounds\":[],\"history\":[]}")"
case "$(field "${out}" reason)" in "out of memory: "*) r=yes ;; *) r="$(field "${out}" reason)" ;; esac
expect "two minutes under 3 MB: out of memory" "yes" "${r}"

dip="$(python3 -c "
import json
print(json.dumps([{'t': 870 + 10 * i, 'avail': 2000 if i == 7 else 20000, 'refaults': 1000} for i in range(14)]))")"
out="$(decide "{\"uptime\":1000,\"samples\":${dip},\"rounds\":[],\"history\":[]}")"
expect "one dip under 3 MB: healthy" "true" "$(field "${out}" healthy)"

short="$(python3 -c "
import json
print(json.dumps([{'t': 960 + 10 * i, 'avail': 2000, 'refaults': 1000 + 9000 * i} for i in range(5)]))")"
out="$(decide "{\"uptime\":1000,\"samples\":${short},\"rounds\":[],\"history\":[]}")"
expect "forty seconds of it is not two minutes: healthy" "true" "$(field "${out}" healthy)"

out="$(decide "{\"uptime\":1000,\"samples\":[],\"rounds\":$(rounds 1000 false false),\"history\":[]}")"
case "$(field "${out}" reason)" in "unresponsive: "*) r=yes ;; *) r="$(field "${out}" reason)" ;; esac
expect "three rounds unanswered: unresponsive" "yes" "${r}"

out="$(decide "{\"uptime\":1000,\"samples\":[],\"rounds\":$(rounds 1000 true false),\"history\":[]}")"
expect "sshd answered in the last round: healthy" "true" "$(field "${out}" healthy)"

out="$(decide "{\"uptime\":1000,\"samples\":[],\"rounds\":$(rounds 1000 false true),\"history\":[]}")"
expect "the console answered in the last round: healthy" "true" "$(field "${out}" healthy)"

# A slow first boot: rounds unanswered while it was still starting do not
# count once judging begins, and nothing is judged until boot has finished.
out="$(decide "{\"uptime\":310,\"samples\":[],\"rounds\":$(rounds 300 false false),\"history\":[]}")"
expect "rounds from the grace do not count" "true" "$(field "${out}" healthy)"
out="$(decide "{\"uptime\":1000,\"samples\":[],\"rounds\":$(rounds 1000 false false),\"history\":[],\"booted\":false}")"
expect "boot still running: not judged" "false" "$(field "${out}" judging)"
out="$(decide "{\"uptime\":1000,\"samples\":$(samples 1000 2000 0),\"rounds\":[],\"history\":[],\"booted\":true,\"from\":950}")"
expect "boot finished late: memory before it does not count" "true" "$(field "${out}" healthy)"
out="$(decide "{\"uptime\":1500,\"samples\":[],\"rounds\":$(rounds 1490 false false),\"history\":[],\"booted\":true,\"from\":1200}")"
case "$(field "${out}" reason)" in "unresponsive: "*) r=yes ;; *) r="$(field "${out}" reason)" ;; esac
expect "after a late boot, three rounds unanswered: unresponsive" "yes" "${r}"
out="$(decide "{\"uptime\":1810,\"samples\":[],\"rounds\":[],\"history\":[],\"booted\":false}")"
case "$(field "${out}" reason)" in "boot did not finish: "*) r=yes ;; *) r="$(field "${out}" reason)" ;; esac
expect "a boot still running after 30 min: wedged" "yes" "${r}"

loop='[{"cause":"health","uptime":700},{"cause":"health","uptime":900},{"cause":"health","uptime":650}]'
out="$(decide "{\"uptime\":1000,\"samples\":$(samples 1000 8000 10000),\"rounds\":[],\"history\":${loop}}")"
expect "three quick health reboots: no longer judged" "false" "$(field "${out}" judging)"
expect "and not rebooted again" "true" "$(field "${out}" healthy)"

spread='[{"cause":"health","uptime":700},{"cause":"health","uptime":40000},{"cause":"health","uptime":650}]'
out="$(decide "{\"uptime\":1000,\"samples\":$(samples 1000 8000 10000),\"rounds\":[],\"history\":${spread}}")"
expect "health reboots hours apart: still judged" "false" "$(field "${out}" healthy)"

mixed='[{"cause":"health","uptime":700},{"cause":"asked","uptime":900},{"cause":"health","uptime":650}]'
out="$(decide "{\"uptime\":1000,\"samples\":$(samples 1000 8000 10000),\"rounds\":[],\"history\":${mixed}}")"
expect "a reboot somebody asked for breaks the streak" "false" "$(field "${out}" healthy)"

# ── the record ─────────────────────────────────────────────────────────────

mkdir -p "${SANDBOX}/bin"
printf '#!/bin/sh\nexit 0\n' > "${SANDBOX}/bin/logger"
chmod +x "${SANDBOX}/bin/logger"
export PATH="${SANDBOX}/bin:${PATH}"
export PULZR_REBOOT_DIR="${SANDBOX}/etc" PULZR_REBOOT_RUN="${SANDBOX}/run"

r() { sh "${REBOOT}" "$@"; }
newboot() { rm -rf "${PULZR_REBOOT_RUN}"; }
j() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }

r note health 'memory thrashing: 900 page refaults/s' ''
r boot unknown
expect "filed: the recorded cause" "health" "$(r last | j "d['cause']")"
expect "filed: its detail" "memory thrashing: 900 page refaults/s" "$(r last | j "d['detail']")"
r note asked '' 'joe'
r boot unknown
expect "filed once a boot" "1" "$(r list | j "len(d)")"

newboot
r boot unknown
expect "a reason noted after the boot's filing is the next boot's" "asked" "$(r last | j "d['cause']")"
expect "and who asked" "joe" "$(r last | j "d['by']")"

newboot
r boot watchdog
expect "nothing recorded, the watchdog's reset: watchdog" "watchdog" "$(r last | j "d['cause']")"
newboot
r boot none
expect "nothing recorded, not the watchdog: power" "power" "$(r last | j "d['cause']")"
expect "newest first" "power,watchdog,asked,health" "$(r list | j "','.join(x['cause'] for x in d)")"

r note install 'from 0.7.30' 'joseph'
r note-unless asked '' 'a shell on the gateway'
newboot
r boot unknown
expect "a plain reboot does not overwrite a recorded reason" "install" "$(r last | j "d['cause']")"

r note install 'from 0.7.31' 'joseph'
r clear
newboot
r boot none
expect "an install that gave up is not this boot's reason" "power" "$(r last | j "d['cause']")"

for _ in 1 2 3 4 5 6 7 8; do newboot; r boot none; done
expect "ten kept" "10" "$(r list | j "len(d)")"

# An install from a system that had no pulzr-reboot: the journal says it.
export PULZR_REBOOT_UPGRADE="${SANDBOX}/journal" PULZR_REBOOT_BOARD="${SANDBOX}/board.conf"
printf "PULZR_VERSION='0.7.33'\n" > "${PULZR_REBOOT_BOARD}"
printf 'state=pending\nissuer=joseph\nfrom_version=0.7.31\ntarget_sha256=abc\n' > "${PULZR_REBOOT_UPGRADE}"
newboot
r boot none
expect "an install the old system did not record: install" "install" "$(r last | j "d['cause']")"
expect "from the journal's version" "from 0.7.31" "$(r last | j "d['detail']")"
expect "by its issuer" "joseph" "$(r last | j "d['by']")"
newboot
r boot none
expect "a second reboot before it is confirmed is not the install" "power" "$(r last | j "d['cause']")"
printf 'state=pending\nissuer=joseph\nfrom_version=0.7.33\ntarget_sha256=def\n' > "${PULZR_REBOOT_UPGRADE}"
newboot
r boot none
expect "an install that never happened (same version) is not one" "power" "$(r last | j "d['cause']")"
printf 'state=pending\nissuer=joe\nfrom_version=0.7.32\ntarget_sha256=ghi\n' > "${PULZR_REBOOT_UPGRADE}"
r note install 'from 0.7.32' 'joe'
newboot
r boot none
newboot
r boot none
expect "a recorded install is filed once too" "install,power" "$(r list | j "','.join(x['cause'] for x in d[:2][::-1])")"
rm -f "${PULZR_REBOOT_UPGRADE}"

expect "an unknown cause is refused" "2" "$(r note sideways '' '' 2>/dev/null; echo $?)"
r note asked 'a "quoted" \\ thing' 'x'
newboot
r boot unknown
expect "a quote cannot break the JSON" "a quoted  thing" "$(r last | j "d['detail']")"

echo
echo "${pass} passed, ${fail} failed"
[ "${fail}" -eq 0 ]
