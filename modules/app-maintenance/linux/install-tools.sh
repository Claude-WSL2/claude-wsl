#!/bin/bash
# claude-install-tools node|firefox [--update]
set -euo pipefail
source /etc/claude-workspace/profile.sh
[[ "$EUID" == 0 ]] || exit 1
tool=${1:?Expected node or firefox}
update=${2:-}
download_dir=/var/cache/claude-workspace
install -d -m 0700 "$download_dir"
fetch() { curl --fail --location --silent --show-error --connect-timeout 15 "$@"; }

# Unpack next to the running version, test it, then swap, so a failure keeps the old one.
replace() { # DIRECTORY ARCHIVE PROGRAM
    local next=$1.new
    rm -rf -- "$next"
    install -d -m 0755 "$next"
    tar -xf "$2" --strip-components=1 -C "$next"
    "$next/$3" --version
    rm -rf -- "$1.old"
    if [[ -e "$1" ]]; then mv -T -- "$1" "$1.old"; fi
    mv -T -- "$next" "$1"
    rm -rf -- "$1.old" "$2"
}

case "$tool" in
node)
    if [[ -x /opt/node/bin/node && "$update" != --update ]]; then /opt/node/bin/node --version; exit 0; fi
    base=https://nodejs.org/dist/latest-v22.x
    fetch --retry 3 --retry-all-errors --max-time 180 "$base/SHASUMS256.txt" -o "$download_dir/SHASUMS256.txt"
    read -r digest file < <(awk '$2 ~ /^node-v22\.[0-9]+\.[0-9]+-linux-x64\.tar\.xz$/ {print $1, $2; exit}' "$download_dir/SHASUMS256.txt")
    [[ "$digest" =~ ^[0-9a-f]{64}$ ]]
    if [[ -x /opt/node/bin/node && "node-$(/opt/node/bin/node --version)-linux-x64.tar.xz" == "$file" ]]; then
        printf 'Node.js is current: %s\n' "$(/opt/node/bin/node --version)"
        exit 0
    fi
    fetch --retry 3 --retry-all-errors --max-time 600 "$base/$file" -o "$download_dir/node.tar.xz"
    printf '%s  %s\n' "$digest" "$download_dir/node.tar.xz" | sha256sum --check --status
    replace /opt/node "$download_dir/node.tar.xz" bin/node
    ;;
firefox)
    if [[ -x /opt/firefox/firefox && "$update" != --update ]]; then exit 0; fi
    # https://support.mozilla.org/kb/manually-install-firefox-linux
    key=/etc/apt/keyrings/packages.mozilla.org.asc  # Mozilla's own paths, so a source added by hand does not conflict.
    source=mozilla.sources
    fetch --retry 3 --retry-all-errors --max-time 60 https://packages.mozilla.org/apt/repo-signing-key.gpg -o "$download_dir/mozilla.asc"
    # apt trusts every key in the file, so it must hold this one only.
    if [[ "$(gpg --batch --with-colons --show-keys "$download_dir/mozilla.asc" | awk -F: '$1=="pub" {p=1} $1=="fpr" && p {print $10; p=0}')" != \
          35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3 ]]; then
        printf 'Mozilla 软件源的签名密钥不对，没有安装 Firefox。\n' >&2
        exit 1
    fi
    install -D -m 0644 "$download_dir/mozilla.asc" "$key"
    # Only Firefox comes from Mozilla, and never the Snap placeholder of Ubuntu.
    printf 'Package: %s\nPin: %s\nPin-Priority: %s\n\n' '*' 'origin packages.mozilla.org' -1 \
        'firefox*' 'origin packages.mozilla.org' 1000 'firefox*' 'release o=Ubuntu' -1 >/etc/apt/preferences.d/mozilla
    printf 'Types: deb\nURIs: https://packages.mozilla.org/apt\nSuites: mozilla\nComponents: main\nArchitectures: amd64\nSigned-By: %s\n' \
        "$key" >"$download_dir/$source"
    # Refresh this source alone. Other tools only get to see it once it has worked.
    export DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8
    apt-get -o Dir::Etc::sourcelist="$download_dir/$source" -o Dir::Etc::sourceparts=- \
        -o APT::Get::List-Cleanup=false -o APT::Update::Error-Mode=any update
    install -m 0644 "$download_dir/$source" /etc/apt/sources.list.d/
    installed=$(dpkg-query -W -f='${db:Status-Status} ${Version}' firefox 2>/dev/null || true)
    candidate=$(apt-cache policy firefox | awk '/Candidate:/ {print $2}')
    if [[ "$installed" != "installed $candidate" || "$(readlink /opt/firefox)" != /usr/lib/firefox ]]; then
        # New files under a running Firefox break its open windows. Maintenance may only read command lines.
        if pgrep -f '^(/opt|/usr/lib)/firefox/firefox' >/dev/null; then
            printf 'Firefox 正在运行，这次没有更新它。请先保存工作并关闭 Firefox，再更新一次。\n' >&2
            exit 1
        fi
        apt-get -y --no-install-recommends --allow-downgrades --allow-change-held-packages install firefox
        /usr/lib/firefox/firefox --version
        # Everything starts /opt/firefox. Earlier versions unpacked a download there; profiles are elsewhere.
        rm -rf -- /opt/firefox.old
        if [[ -e /opt/firefox && ! -L /opt/firefox ]]; then mv -T -- /opt/firefox /opt/firefox.old; fi
        ln -sfnT /usr/lib/firefox /opt/firefox
        rm -rf -- /opt/firefox.old
    fi
    # The package's own menu entry starts "firefox". Keep it on the same profile.
    ln -sfn claude-browser /usr/local/bin/firefox
    apt-mark hold firefox  # It only changes here.
    ;;
*) printf 'Expected node or firefox.\n' >&2; exit 2 ;;
esac
