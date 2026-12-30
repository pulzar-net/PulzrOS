# The manager a gateway answers to, from a JSON object that names one: the
# checks and the uci lines, all or nothing. Sourced.
#
#   . /usr/share/pulzr/manager.sh
#   manager_uci "<JSON with a .manager object>"
#   manager_tls      before calling it with curl: trust its own CA, if it has one
#
# Prints the uci batch lines for pulzr.manager, or nothing when the JSON
# names no manager; fails with the reason alone on stderr when it names one
# badly. pulzr-adopt takes the object from an adoption bundle (its header,
# THE MANAGER, says what each field replaces). A first-boot seed is meant to
# take the same object through the same function. Nothing it prints holds a
# quote: every value is checked against a character set first.
#
# Needs jsonfilter and openssl.

# An ed25519 public key's base64: "ssh-ed25519" and 32 bytes, 68 characters.
ED25519_BLOB='AAAAC3NzaC1lZDI1NTE5AAAAI[A-Za-z0-9+/]{43}'
# Without a length: musl's regcomp refuses a count over 255. 544 characters is
# 3072 bits, net-api's floor for an RSA key.
RSA_BLOB='AAAAB3NzaC1yc2E[A-Za-z0-9+/]+={0,2}'
P256_BLOB='AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABB[A-Za-z0-9+/]{87}='
MANAGER_URL='https://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?'

# key_blob <line> <type>...: the base64 of an OpenSSH public key line of one
# of these types, if its blob is what its type says it is.
key_blob() {
    local line="$1" type blob t
    shift
    type="$(printf '%s' "${line}" | awk '{ print $1 }')"
    blob="$(printf '%s' "${line}" | awk '{ print $2 }')"
    for t in "$@"; do
        [ "${type}" = "${t}" ] || continue
        case "${t}" in
            ssh-ed25519) printf '%s' "${blob}" | grep -qxE "${ED25519_BLOB}" ;;
            ssh-rsa) printf '%s' "${blob}" | grep -qxE "${RSA_BLOB}" && [ "${#blob}" -ge 544 ] ;;
            ecdsa-sha2-nistp256) printf '%s' "${blob}" | grep -qxE "${P256_BLOB}" ;;
            *) false ;;
        esac && { echo "${blob}"; return 0; }
    done
    return 1
}

# manager_uci <bundle>: the uci lines for the bundle's manager, nothing when
# it names none. Fails, with why on stderr, when it names one badly.
manager_uci() {
    local response="$1" url line blob cas="" ca console
    [ -n "$(echo "${response}" | jsonfilter -e '@.manager' 2>/dev/null)" ] || return 0

    url="$(echo "${response}" | jsonfilter -e '@.manager.url' 2>/dev/null)"
    url="${url%/}"
    printf '%s' "${url}" | grep -qxE "${MANAGER_URL}" \
        || { echo "the manager's URL is not an https:// URL" >&2; return 1; }
    echo "set pulzr.manager=manager"
    echo "set pulzr.manager.url='${url}'"

    # One line per element; jsonfilter prints nothing for a missing list.
    while IFS= read -r line; do
        [ -n "${line}" ] || continue
        blob="$(key_blob "${line}" ssh-ed25519)" \
            || { echo "an SSH user CA from the manager is not one ssh-ed25519 key" >&2; return 1; }
        cas="${cas} ${blob}"
        echo "add_list pulzr.manager.ssh_ca='${blob}'"
    done <<EOF
$(echo "${response}" | jsonfilter -e '@.manager.sshUserCAs[*]' 2>/dev/null)
EOF

    while IFS= read -r line; do
        [ -n "${line}" ] || continue
        blob="$(key_blob "${line}" ssh-ed25519 ssh-rsa ecdsa-sha2-nistp256)" \
            || { echo "a fleet key from the manager is not an ssh-ed25519, ssh-rsa or ecdsa-sha2-nistp256 key" >&2; return 1; }
        # As build.sh refuses it: a CA in authorized_keys is every gateway.
        for ca in ${cas}; do
            [ "${ca}" != "${blob}" ] || { echo "a fleet key from the manager is its SSH CA" >&2; return 1; }
        done
        echo "add_list pulzr.manager.fleet_key='${blob}'"
    done <<EOF
$(echo "${response}" | jsonfilter -e '@.manager.fleetKeys[*]' 2>/dev/null)
EOF

    console="$(echo "${response}" | jsonfilter -e '@.manager.consoleCa' 2>/dev/null)" || console=""
    if [ -n "${console}" ]; then
        printf '%s' "${console}" | grep -qxE '[A-Za-z0-9+/]+={0,2}' \
            && printf '%s' "${console}" | openssl base64 -d -A 2>/dev/null \
                | openssl x509 -inform DER -noout 2>/dev/null \
            || { echo "the manager's console CA is not a base64 DER certificate" >&2; return 1; }
        echo "set pulzr.manager.console_ca='${console}'"
    fi

    console="$(echo "${response}" | jsonfilter -e '@.manager.tlsCa' 2>/dev/null)" || console=""
    if [ -n "${console}" ]; then
        printf '%s' "${console}" | grep -qxE '[A-Za-z0-9+/]+={0,2}' \
            && printf '%s' "${console}" | openssl base64 -d -A 2>/dev/null \
                | openssl x509 -inform DER -noout 2>/dev/null \
            || { echo "the manager's HTTPS CA is not a base64 DER certificate" >&2; return 1; }
        echo "set pulzr.manager.tls_ca='${console}'"
    fi
}

# A manager may have an HTTPS certificate from a CA of its own (tlsCa). Every
# curl from here on then trusts that CA and no other: a public one that signed
# a certificate for the manager's name would be somebody in between. Through a
# curlrc, because the image's curl is built with a directory of public CAs
# that --cacert, or CURL_CA_BUNDLE, adds to rather than replaces. In RAM and
# made from uci each time it differs, so nothing can be left behind.
#
# A CA that cannot be written out leaves a file with none in it, and curl
# refuses every connection. The file has to be there: curl warns about a
# curlrc naming one that is not, skips it, and goes on with the public CAs.
manager_tls() {
    local ca dir="${PULZR_RUN_DIR:-/var/run/pulzr}/manager-tls"
    ca="$(uci -q get pulzr.manager.tls_ca)" || ca=""
    if [ -z "${ca}" ]; then
        unset CURL_HOME
        return 0
    fi
    if [ "$(cat "${dir}/from" 2>/dev/null)" != "${ca}" ]; then
        rm -rf "${dir}"
        mkdir -p "${dir}/none"
        printf 'cacert = "%s/ca.pem"\ncapath = "%s/none"\n' "${dir}" "${dir}" > "${dir}/.curlrc"
        printf '%s' "${ca}" | openssl base64 -d -A 2>/dev/null \
            | openssl x509 -inform DER -out "${dir}/ca.new" 2>/dev/null || rm -f "${dir}/ca.new"
        if [ -s "${dir}/ca.new" ]; then
            mv "${dir}/ca.new" "${dir}/ca.pem"
            printf '%s' "${ca}" > "${dir}/from"
        else
            echo "no CA" > "${dir}/ca.pem"
        fi
    fi
    export CURL_HOME="${dir}"
}
