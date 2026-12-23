// Bluetooth: whether this gateway runs its Bluetooth radio (the pulzr-ble
// add-on, which runs pulzr-edge-ble).

let _m_fs = require('fs');
let readfile = _m_fs.readfile;; let writefile = _m_fs.writefile;
let _m_uci = require('uci');
let cursor = _m_uci.cursor;
let _m_util = loadfile('/usr/share/pulzr/console/lib/util.uc', { raw_mode: true })();

// ucode does not hoist function declarations; see system.uc.
let status, set, macs;

let run = _m_util.run;; let runJson = _m_util.runJson;

// On tmpfs, so the reboot clears it; see the same constant in system.uc.
const REBOOT_REQUIRED = '/var/run/pulzr/reboot-required';
// procd's stop of a service with nothing running logs "Command failed: ubus
// call service delete ... (Not found)": a stopped one is started, not
// restarted, and not stopped again.
const RUNNING = '/etc/init.d/pulzr-ble running >/dev/null 2>&1';
const RESTART = 'if ' + RUNNING + '; then /etc/init.d/pulzr-ble restart; else /etc/init.d/pulzr-ble start; fi';

status = function() {
    const uci = cursor();
    // on, off or absent: what the facts report says, so the console and
    // Pulzr Cloud cannot read the same gateway two ways.
    const state = run('/usr/sbin/pulzr-ble state') ?? 'absent';
    const enabled = uci.get('pulzr', 'ble', 'enabled') == '1';
    const running = run('pgrep -f "pulzr-edge-ble ble"') != null;
    return {
        state,
        enabled,
        // Running is the scanner actually up; enabled and not running after a
        // minute is worth a look at the log.
        running,
        // On, not scanning, and a boot is waiting to wire the chip: only the
        // reboot can fix that.
        rebootRequired: enabled && !running && !!readfile(REBOOT_REQUIRED),
        oui: uci.get('pulzr', 'ble', 'oui') ?? '',
        minRssi: +(uci.get('pulzr', 'ble', 'min_rssi') ?? -100),
        interval: +(uci.get('pulzr', 'ble', 'interval') ?? 10),
        active: uci.get('pulzr', 'ble', 'active') == '1',
        // The LE Coded PHY (long range) scanned as well as 1M, where the
        // controller has it: on unless turned off.
        longRange: uci.get('pulzr', 'ble', 'long_range') != '0',
        macs: macs(uci.get('pulzr', 'ble', 'mac')),
    };
};

// pulzr.ble.mac as upper-case 12-hex MACs (edge-config takes them so).
macs = function(v) {
    return map(type(v) == 'array' ? v : (v ? split(v, ' ') : []),
               (m) => uc(replace(m, /[:-]/g, '')));
};

// enabled, active (scan requests, so scan responses reach the codecs),
// long_range (the LE Coded PHY as well as 1M), oui
// (the address prefixes to send, space-separated hex; empty sends every
// device, for finding one whose address nobody knows yet) and macs (the
// registered devices to send besides those prefixes, the whole list, which
// Pulzr Net writes): any of them, at least one.
set = function(req) {
    if (req.enabled == null && req.active == null && req.long_range == null &&
            req.macs == null && req.oui == null)
        return { error: 'Give enabled, active, long_range, oui or macs.' };
    if (req.oui != null && (type(req.oui) != 'string' ||
            !match(req.oui, /^ *([0-9A-Fa-f]{2}([0-9A-Fa-f]{2}){0,5} *)*$/)))
        return { error: 'oui must be hex address prefixes, separated by spaces.' };
    if (req.enabled != null && type(req.enabled) != 'bool')
        return { error: 'enabled must be true or false.' };
    if (req.active != null && type(req.active) != 'bool')
        return { error: 'active must be true or false.' };
    if (req.long_range != null && type(req.long_range) != 'bool')
        return { error: 'long_range must be true or false.' };
    if (req.macs != null && (type(req.macs) != 'array' || length(req.macs) > 4096 ||
            length(filter(req.macs, (m) => type(m) != 'string' ||
                !match(m, /^[0-9A-Fa-f]{2}([:-]?[0-9A-Fa-f]{2}){5}$/)))))
        return { error: 'macs must be a list of MAC addresses.' };

    const uci = cursor();
    const was = status();
    uci.set('pulzr', 'ble', 'ble');
    if (req.enabled != null) uci.set('pulzr', 'ble', 'enabled', req.enabled ? '1' : '0');
    if (req.active != null) uci.set('pulzr', 'ble', 'active', req.active ? '1' : '0');
    if (req.long_range != null) uci.set('pulzr', 'ble', 'long_range', req.long_range ? '1' : '0');
    if (req.oui != null) uci.set('pulzr', 'ble', 'oui', uc(trim(req.oui)));
    if (req.macs != null) {
        const list = uniq(sort(macs(req.macs)));
        if (length(list)) uci.set('pulzr', 'ble', 'mac', list);
        else uci.delete('pulzr', 'ble', 'mac');
    }
    uci.commit('pulzr');

    // Only scanning changed: the running scanner restarts to take it (a held
    // connection drops; an upload resumes from the sensor's offset).
    if (req.enabled == null) {
        const now = status();
        if (now.enabled && (now.active != was.active || now.longRange != was.longRange ||
                            now.oui != was.oui ||
                            join(',', now.macs) != join(',', was.macs)))
            system(RESTART);
        return { ok: true, enabled: now.enabled, active: now.active, longRange: now.longRange,
                 oui: now.oui, macs: now.macs };
    }

    // The boot files follow the setting either way. They matter only to the
    // next boot, so whether one is needed now is the chip's to say: if it
    // attaches, it is already wired -- turned off and on again, say -- and the
    // changed files are not a reason to reboot. If it does not, on a Pi the
    // UART it needs is wired only at boot. Said, not done, as for the UART role.
    const boot = runJson('/usr/sbin/pulzr-boot-config') ?? {};
    if (!req.enabled) {
        system(RUNNING + ' && /etc/init.d/pulzr-ble stop; /etc/init.d/pulzr-ble disable');
        return { ok: true, enabled: false, rebootRequired: false };
    }
    const attached = system('/usr/sbin/pulzr-ble attach >/dev/null 2>&1') == 0;
    system('/etc/init.d/pulzr-ble enable; ' + RESTART);
    const rebootRequired = !attached && !!boot.changed;
    if (rebootRequired) { _m_fs.mkdir('/var/run/pulzr'); writefile(REBOOT_REQUIRED, ''); }
    return { ok: true, enabled: true, rebootRequired };
};

return { set, status };
