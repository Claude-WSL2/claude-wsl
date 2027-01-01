#!/bin/bash
# Install into a fresh Ubuntu 24.04 WSL distribution, straight from a git clone.
# Claude-WSL.cmd setup runs this for you. Rerunning it is safe.
set -euo pipefail
usage() {
    printf 'Usage: bootstrap.sh --ip EXPECTED_EGRESS_IPV4 [--with COMPONENTS] --proxy http://IP:PORT\n' >&2
    printf '       bootstrap.sh --packages-only [--with COMPONENTS]\n' >&2
    exit 2
}
[[ "$EUID" == 0 ]] || { printf 'Run as root.\n' >&2; exit 1; }
expected_ip='' components='' proxy_url='' packages_only=false
while (($#)); do
    case "$1" in
        --packages-only) packages_only=true; shift; continue ;;
        --ip|--with|--proxy|--try-proxy) (($# >= 2)) || usage ;;
        *) usage ;;
    esac
    case "$1" in
        --ip) expected_ip=$2 ;;
        --with) components=$2 ;;
        --proxy|--try-proxy) proxy_url=$2 ;;  # Legacy spelling is also mandatory.
    esac
    shift 2
done
if [[ "$packages_only" == true ]]; then
    # Only claude-workspace admin: keep its namespace, guard and local relay.
    [[ -z "$proxy_url$expected_ip" && /proc/self/ns/net -ef /run/netns/claude-work ]] || usage
    expected_ip=$(cat /etc/claude-workspace/expected-egress-ip)
    proxy_url=http://127.0.0.1:3128
fi
ipv4() {
    local octet
    [[ $1 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    for octet in ${1//./ }; do
        [[ $octet == 0 || $octet != 0* ]] && ((octet <= 255)) || return 1
    done
}
[[ $proxy_url =~ ^http://([0-9.]+):([1-9][0-9]{0,4})$ ]] || usage
((BASH_REMATCH[2] <= 65535)) && ipv4 "${BASH_REMATCH[1]}" && ipv4 "$expected_ip" || usage
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
deploy=$here/../../../work/rebuild/guest/deploy.py
[[ "$(. /etc/os-release; printf '%s' "$ID-$VERSION_ID")" == ubuntu-24.04 ]] ||
    { printf 'Ubuntu 24.04 is required.\n' >&2; exit 1; }

# APT_CONFIG is read before apt.conf.d and apt.conf. Skip both: per-host DIRECT
# and proxy auto-detection take precedence even over a generic -o Proxy.
# Retries use the same proxy. The exit is verified again after every command.
scratch=$(mktemp -d /tmp/claude-apt.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
chmod 0755 "$scratch"
mkdir "$scratch/empty"
install -m 0644 "$here/ubuntu.sources" "$scratch/ubuntu.sources"
unset no_proxy NO_PROXY all_proxy ALL_PROXY CURL_CA_BUNDLE SSL_CERT_FILE SSL_CERT_DIR
export http_proxy="$proxy_url" https_proxy="$proxy_url" HTTP_PROXY="$proxy_url" HTTPS_PROXY="$proxy_url"
export APT_CONFIG="$scratch/apt.conf" DEBIAN_FRONTEND=noninteractive
cat >"$APT_CONFIG" <<EOF
Dir::Etc::parts "$scratch/empty";
Dir::Etc::main "$scratch/empty/apt.conf";
Dir::Etc::sourcelist "$scratch/ubuntu.sources";
Dir::Etc::sourceparts "$scratch/empty";
Acquire::Languages "none";
Acquire::Retries "2";
APT::Update::Error-Mode "any";
Acquire::http::Proxy "$proxy_url";
Acquire::https::Proxy "$proxy_url";
Acquire::http::AllowRedirect "false";
Acquire::https::AllowRedirect "false";
Acquire::http::Timeout "20";
Acquire::https::Timeout "20";
EOF

verify_exit() {
    local probe reply
    for probe in https://api.ipify.org https://ipv4.icanhazip.com; do
        reply=$(curl -q --silent --fail --proto '=https' --max-time 8 --max-filesize 256 \
            --proxy "$proxy_url" --noproxy '' --write-out '\n%{http_code}' "$probe") &&
            [[ $reply == "$expected_ip"$'\n200' || $reply == "$expected_ip"$'\n\n200' ]] || {
                echo 'Fixed exit verification failed. Check the proxy, curl and CA certificates before resuming.' >&2
                exit 1
            }
    done
}
run_apt() {
    verify_exit
    apt-get "$@" || exit 1
    verify_exit
}

verify_exit
# Packages must not start services during installation.
install -m 0755 "$here/policy-rc.d" /usr/sbin/policy-rc.d
# An earlier run can have stopped inside dpkg.
dpkg --configure -a || true
command -v python3 >/dev/null || { run_apt update; run_apt install -y --no-install-recommends python3; }
package_list=$(python3 "$deploy" packages ${components:+--with "$components"})
mapfile -t packages <<<"$package_list"
states=$(dpkg-query -W -f '${db:Status-Abbrev}\n' "${packages[@]}" 2>/dev/null) && ! grep -qv '^ii' <<<"$states" || {
    run_apt update
    # A stop while dpkg replaced a package can leave it marked "reinstallation required", which apt cannot repair.
    mapfile -t damaged < <(dpkg-query -W -f '${db:Status-Abbrev} ${binary:Package}\n' | sed -n 's/^..R //p')
    if ((${#damaged[@]})); then
        archives=$(mktemp -d "$scratch/debs.XXXXXXXX")
        cd -- "$archives"
        run_apt download "${damaged[@]}"
        dpkg --unpack ./*.deb
        cd /
    fi
    run_apt install -y --no-install-recommends --fix-broken
    run_apt install -y --no-install-recommends "${packages[@]}"
}
[[ "$packages_only" == false ]] || exit 0

pin=$(mktemp "$scratch/pin.XXXXXXXX")
printf '%s\n' "$expected_ip" >"$pin"
python3 "$deploy" install --expected-ip-file "$pin" ${components:+--with "$components"}
printf 'Installed. The new boot settings apply after this distribution restarts.\n'
