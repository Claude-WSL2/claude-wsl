#!/bin/bash
# Sourced on a disposable Linux Docker host. Bind only to the Docker bridge.
start_apt_fixture() {
    local tests bridge
    tests=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
    bridge=$(docker network inspect bridge -f '{{(index .IPAM.Config 0).Gateway}}') || return 1
    fixture=$(mktemp -d) || return 1
    trap 'rm -rf -- "$fixture"' EXIT
    openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=test \
        -addext 'subjectAltName=DNS:api.ipify.org,DNS:ipv4.icanhazip.com' \
        -keyout "$fixture/tls.key" -out "$fixture/tls.crt" 2>/dev/null || return 1
    echo 8.8.8.8 >"$fixture/reply"
    touch "$fixture/packages"
    python3 "$tests/fake-proxy.py" "$bridge" "$fixture" dynamic &
    fixture_pid=$!
    trap 'kill "$fixture_pid" 2>/dev/null || true; rm -rf -- "$fixture"' EXIT
    for _ in {1..100}; do
        [[ -s "$fixture/port" ]] && break
        sleep 0.1
    done
    [[ -s "$fixture/port" ]] || return 1
    export APT_FIXTURE="http://$bridge:$(cat "$fixture/port")" APT_CERT="$fixture/tls.crt"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    set -euo pipefail
    start_apt_fixture
    docker run --rm --privileged -v "$PWD:/src:ro" -e APT_FIXTURE \
        -v "$APT_CERT:/usr/local/share/ca-certificates/apt-test.crt:ro" \
        -v /etc/ssl/certs/ca-certificates.crt:/tmp/host-ca.crt:ro \
        ubuntu:24.04 bash /src/work/tests/guest-e2e.sh "$@"
fi
