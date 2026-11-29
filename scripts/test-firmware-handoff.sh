#!/usr/bin/env bash
#
# pulzr-firmware handoff brings an image that waited on the flash into RAM
# and upgrades from there, stopping services first, and flashes nothing when
# memory is still short or sysupgrade -T refuses the copy.
#
#   scripts/test-firmware-handoff.sh
#
# The console stages an image on the overlay when neither a card nor RAM has
# room (firmware.uc, flashRoom); sysupgrade overwrites the overlay, so it must
# never be handed an image there. Campo's GL-SFT1200 (115MB of RAM, 23MB
# available, an 18.5MB image) is the gateway this is for.

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIRMWARE="${ROOT_DIR}/feed/pulzr-base/files/usr/sbin/pulzr-firmware"
fail=0

run_case() {   # <name> <MemAvailable kB before> <after stopping kB> [bad] [after the board's hook kB]
    local name="$1" before="$2" after="$3" bad="${4:-}" hooked="${5:-}"
    local box; box="$(mktemp -d)"
    local stubs="${box}/bin" initd="${box}/init.d"
    mkdir -p "${stubs}" "${initd}" "${box}/tmp" "${box}/overlay"
    printf 'MemAvailable:   %s kB\n' "${before}" > "${box}/meminfo"

    stub() { printf '#!/bin/sh\n%s\n' "$2" > "${stubs}/$1"; chmod +x "${stubs}/$1"; }
    stub logger 'exit 0'
    stub uci 'exit 1'
    stub sync 'exit 0'
    # -T is the check: it refuses when the case says the image is bad.
    stub sysupgrade "if [ \"\$1\" = -T ]; then [ -n '${bad}' ] && { echo 'bad image'; exit 1; }; exit 0; fi; echo \"\$1\" > '${box}/flashed'"
    stub ubus "printf '{\\n\\t\"log\": {\\n\\t},\\n\\t\"network\": {\\n\\t},\\n\\t\"dnsmasq\": {\\n\\t},\\n\\t\"wpad\": {\\n\\t},\\n\\t\"nosuch\": {\\n\\t}\\n}\\n'"
    command -v sha256sum >/dev/null || stub sha256sum 'shasum -a 256 "$1"'
    for s in log network dnsmasq wpad; do
        printf '#!/bin/sh\necho "%s $1" >> "%s/actions"\n[ "$1" = stop ] && printf "MemAvailable:   %s kB\\n" > "%s/meminfo"\nexit 0\n' \
            "${s}" "${box}" "${after}" "${box}" > "${initd}/${s}"
        chmod +x "${initd}/${s}"
    done

    # The board's hook, when the case has one: it frees memory, and says so.
    if [ -n "${hooked}" ]; then
        printf '#!/bin/sh\necho "hook $1" >> "%s/actions"\n[ "$1" = free ] && printf "MemAvailable:   %s kB\\n" > "%s/meminfo"\nexit 0\n' \
            "${box}" "${hooked}" "${box}" > "${box}/handoff-free"
        chmod +x "${box}/handoff-free"
    fi

    sed -e 's|^\. /etc/pulzr/board.conf|:|' \
        -e "s|/usr/libexec/pulzr/handoff-free|${box}/handoff-free|" \
        -e "s|/tmp/pulzr-captures|${box}/tmp/pulzr-captures|g" \
        -e "s|^JOURNAL_DIR=.*|JOURNAL_DIR=${box}/journal|" \
        -e "s|/usr/sbin/pulzr-legacy back|:|" \
        -e "s|/proc/meminfo|${box}/meminfo|g" \
        -e "s|/proc/sys/vm/drop_caches|${box}/drop_caches|g" \
        -e "s|/etc/init.d/|${initd}/|g" \
        -e "s|staged=/tmp/pulzr-firmware.img|staged=${box}/tmp/pulzr-firmware.img|" \
        "${FIRMWARE}" > "${box}/pulzr-firmware"

    # A packet capture left in RAM, as the console's devtools keep them.
    mkdir -p "${box}/tmp/pulzr-captures/c1" && : > "${box}/tmp/pulzr-captures/c1/capture.pcap"

    local image="${box}/overlay/pulzr-firmware.img"
    head -c $((2 * 1024 * 1024)) /dev/urandom > "${image}"
    PATH="${stubs}:${PATH}" sh "${box}/pulzr-firmware" pending "${image}" test
    PATH="${stubs}:${PATH}" sh "${box}/pulzr-firmware" handoff "${image}" move
    echo "${box}"
}

check() { if eval "$2"; then :; else echo "FAIL ($1): $3"; fail=1; fi; }

# Room in RAM from the start: services still stop (MemAvailable counts the
# page cache they run from), then moved, flashed from /tmp.
box="$(run_case roomy 20000 20000 | tail -n1)"
check roomy "[ \"\$(cat '${box}/flashed' 2>/dev/null)\" = '${box}/tmp/pulzr-firmware.img' ]" "not flashed from RAM"
check roomy "[ ! -f '${box}/overlay/pulzr-firmware.img' ]" "the flash copy was kept"
check roomy "grep -q 'dnsmasq stop' '${box}/actions'" "services not stopped before the image went into RAM"
check roomy "[ ! -d '${box}/tmp/pulzr-captures' ]" "a packet capture was left in RAM"
rm -rf "${box}"

# sysupgrade -T refuses the copy: nothing flashed, the copy gone, services back.
box="$(run_case bad 20000 20000 bad | tail -n1)"
check bad "[ ! -f '${box}/flashed' ]" "flashed an image -T refused"
check bad "[ ! -f '${box}/tmp/pulzr-firmware.img' ]" "the refused copy stayed in RAM"
check bad "grep -q 'dnsmasq start' '${box}/actions'" "services not started again"
check bad "grep -q '^reason=Not a valid image for this gateway: bad image' '${box}/journal/journal'" "no reason in the journal"
rm -rf "${box}"

# Short until services stop: they stop (not log or network), then it flashes.
box="$(run_case tight 3000 20000 | tail -n1)"
check tight "[ -f '${box}/flashed' ]" "not flashed after stopping services"
check tight "grep -q 'dnsmasq stop' '${box}/actions' && grep -q 'wpad stop' '${box}/actions'" "services not stopped"
check tight "! grep -qE '^(log|network) ' '${box}/actions'" "log or network was stopped"
rm -rf "${box}"

# Roomy with a hook: the hook is not asked, since nothing needs freeing.
box="$(run_case roomy-hook 20000 20000 '' 30000 | tail -n1)"
check roomy-hook "[ -f '${box}/flashed' ]" "not flashed"
check roomy-hook "! grep -q '^hook' '${box}/actions'" "the board's hook ran with memory to spare"
rm -rf "${box}"

# Short with the services stopped, enough once the board frees its share (the
# GL-SFT1200's Wi-Fi driver): flashed, and the journal on the flash says how
# much there was before the copy, for a gateway that hangs after it.
box="$(run_case freed 3000 10000 '' 25000 | tail -n1)"
check freed "[ -f '${box}/flashed' ]" "not flashed after the board freed memory"
check freed "grep -q '^hook free' '${box}/actions' && ! grep -q '^hook restore' '${box}/actions'" "the hook was not asked to free, or was asked to restore"
check freed "grep -q '^handoff_available_mb=24$' '${box}/journal/journal'" "the journal lacks the memory before the copy"
check freed "grep -q '^handoff_reserve_mb=16$' '${box}/journal/journal'" "the journal lacks the reserve"
rm -rf "${box}"

# Still short after the board's share: nothing flashed, and the board gets
# its share back (its Wi-Fi uplink) before the services start again.
box="$(run_case freed-short 3000 10000 '' 12000 | tail -n1)"
check freed-short "[ ! -f '${box}/flashed' ]" "flashed without the memory for it"
check freed-short "grep -q '^hook restore' '${box}/actions'" "the board's share was not given back"
check freed-short "[ \"\$(grep -n -E '^(hook restore|dnsmasq start)' '${box}/actions' | head -n1 | cut -d: -f2)\" = 'hook restore' ]" "services started before the board's Wi-Fi"
check freed-short "grep -q '^reason=Not enough memory' '${box}/journal/journal'" "no reason in the journal"
rm -rf "${box}"

# Still short: nothing flashed, services started again, the journal says why.
box="$(run_case short 3000 4000 | tail -n1)"
check short "[ ! -f '${box}/flashed' ]" "flashed without the memory for it"
check short "grep -q 'dnsmasq start' '${box}/actions' && grep -q 'wpad start' '${box}/actions'" "services not started again"
check short "grep -q '^state=failed' '${box}/journal/journal'" "the journal does not say it failed"
check short "grep -q '^reason=Not enough memory' '${box}/journal/journal'" "no reason in the journal"
rm -rf "${box}"

[ "${fail}" -eq 0 ] && echo "ok: handoff stops services, moves to RAM, checks the copy, flashes nothing when it cannot"
exit "${fail}"
