#!/bin/bash
# Offline: run the real argument parser, probe, apt configuration and cleanup
# in a temporary tree with a mock Ubuntu package manager. No root or WSL.
set -euo pipefail
src=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../linux" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cp "$src/ubuntu.sources" "$tmp/"
sed -e '/^\[\[ "$EUID"/d' -e '/^.*\. \/etc\/os-release/,+1d' \
    -e 's@/tmp/claude-apt@"$tmp"/claude-apt@' "$src/bootstrap.sh" >"$tmp/bootstrap.sh"
export tmp route=http://192.0.2.1:17897 NO_PROXY='*' no_proxy='*' APT_CONFIG=/old
export MSYS2_ARG_CONV_EXCL='*'
curl() {
    [[ $1 == -q && " $* " == *" --proxy $route --noproxy  "* && " $* " == *" --max-time 8 "* &&
       " $* " == *" --proto =https "* && " $* " != *" --location "* ]] || exit 11
    echo "${!#}" >>"$tmp/events"
    case "$scenario:${!#}" in
        timeout:*) return 28 ;;
        wrong:*icanhazip.com) printf '9.9.9.9\n200'; return ;;
        redirect:*) printf '8.8.8.8\n302'; return ;;
        changed:*) if grep -q '^apt' "$tmp/events"; then return 7; fi ;;
    esac
    printf '8.8.8.8\n\n200'
}
apt-get() {
    [[ ! -v no_proxy && ! -v NO_PROXY && $https_proxy == "$route" && $http_proxy == "$route" ]] || exit 12
    for scheme in http https; do
        grep -Fxq "Acquire::$scheme::Proxy \"$route\";" "$APT_CONFIG" || exit 13
        grep -Fxq "Acquire::$scheme::AllowRedirect \"false\";" "$APT_CONFIG" || exit 14
    done
    grep -Fxq 'Acquire::Retries "2";' "$APT_CONFIG" || exit 18
    grep -q 'Dir::Etc::parts ".*/empty";' "$APT_CONFIG" || exit 15
    grep -q 'Dir::Etc::main ".*/empty/apt.conf";' "$APT_CONFIG" || exit 16
    grep -q 'Dir::Etc::sourceparts ".*/empty";' "$APT_CONFIG" || exit 17
    echo "apt $1" >>"$tmp/events"
    [[ $scenario != failed ]]
}
install() { if [[ ${!#} != /usr/sbin/policy-rc.d ]]; then command install "$@"; fi; }
dpkg() { echo dpkg >>"$tmp/events"; }
dpkg-query() { return 1; }
python3() { echo "$2" >>"$tmp/events"; echo example; }
export -f curl apt-get install dpkg dpkg-query python3
check() {
    export scenario=$1
    local code=0
    : >"$tmp/events"
    bash "$tmp/bootstrap.sh" "${@:3}" >"$tmp/log" 2>&1 || code=$?
    if [[ $code != "$2" ]] || compgen -G "$tmp/claude-apt.*" >/dev/null; then
        cat "$tmp/log" "$tmp/events"; echo "FAIL $1, got $code"; exit 1
    fi
}
check missing 2 --ip 8.8.8.8
check missing 2 --proxy "$route"
check direct 2 --ip 8.8.8.8 --proxy DIRECT
check invalid 2 --ip 8.8.8.8 --proxy http://192.0.2.999:80
check override 2 --packages-only --proxy "$route"
for scenario in timeout wrong redirect failed changed ok; do
    check "$scenario" "$([[ $scenario == ok ]] && echo 0 || echo 1)" --ip 8.8.8.8 --try-proxy "$route"
    case "$scenario" in
        wrong) [[ $(cat "$tmp/events") == $'https://api.ipify.org\nhttps://ipv4.icanhazip.com' ]] ;;
        timeout|redirect) [[ $(cat "$tmp/events") == https://api.ipify.org ]] ;;
        failed) [[ $(tail -1 "$tmp/events") == 'apt update' ]] ;;
        changed) [[ $(grep '^apt' "$tmp/events") == 'apt update' && $(tail -1 "$tmp/events") == https://api.ipify.org ]] ;;
        ok) [[ $(grep -c '^apt' "$tmp/events") == 3 && $(tail -1 "$tmp/events") == install &&
               $(grep -c '^https://' "$tmp/events") == 14 ]] ;;
    esac
    echo "ok   apt scenario $scenario"
done
