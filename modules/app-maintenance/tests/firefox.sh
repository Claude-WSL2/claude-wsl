#!/bin/bash
# Run the real install-tools and update-apps with the real apt against a signed imitation of Mozilla's source.
# The container has no network. As on a workstation, only the proxy on 127.0.0.1:3128 answers. On a Docker host:
#   bash modules/app-maintenance/tests/firefox.sh
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
export LC_ALL=C.UTF-8

if [[ "${1:-}" != inside ]]; then
    repo=$(mktemp -d)
    trap 'rm -rf -- "${repo:?}"' EXIT
    offer() { # DIRECTORY ORIGIN INDEX POOL PACKAGE VERSION [PACKAGE VERSION]...
        local dir=$repo/$1 origin=$2 index=$3 pool=$4 build
        mkdir -p "$dir"
        shift 4
        while (($#)); do
            build=$(mktemp -d "$repo/build.XXXXXX")
            chmod 755 "$build"
            mkdir "$build/DEBIAN"
            printf 'Package: %s\nVersion: %s\nArchitecture: amd64\nMaintainer: test\nDescription: test\n' "$1" "$2" >"$build/DEBIAN/control"
            if [[ "$1" == firefox && "$2" != *snap* ]]; then
                mkdir -p "$build/usr/lib/firefox" "$build/usr/bin"
                printf '#!/bin/bash\necho "Mozilla Firefox %s"\n' "$2" >"$build/usr/lib/firefox/firefox"
                cp /bin/sleep "$build/usr/lib/firefox/firefox-bin"
                chmod 755 "$build/usr/lib/firefox/"*
                ln -s ../lib/firefox/firefox "$build/usr/bin/firefox"
            fi
            dpkg-deb --root-owner-group -b "$build" "$dir/$1.deb" >/dev/null
            { cat "$build/DEBIAN/control"; printf 'Filename: %s%s.deb\nSize: %s\nSHA256: %s\n\n' "$pool" "$1" \
                "$(stat -c %s "$dir/$1.deb")" "$(sha256sum "$dir/$1.deb" | cut -d ' ' -f 1)"; } >>"$dir/Packages"
            shift 2
        done
        printf 'Origin: %s\nSuite: test\nCodename: test\nDate: %s\nArchitectures: amd64\nComponents: main\nSHA256:\n %s %s %s\n' \
            "$origin" "$(date -Ru)" "$(sha256sum "$dir/Packages" | cut -d ' ' -f 1)" "$(stat -c %s "$dir/Packages")" "$index" >"$dir/Release"
    }
    export GNUPGHOME=$repo/gnupg
    mkdir -m 700 "$GNUPGHOME"
    for name in mozilla stranger; do
        gpg --batch --quiet --passphrase '' --quick-gen-key "$name" ed25519 sign never 2>/dev/null
        gpg --batch --armor --export "$name" >"$repo/$name.asc"
    done
    cat "$repo"/{mozilla,stranger}.asc >"$repo/both.asc"
    for name in mozilla stranger both; do gpg --batch --with-colons --show-keys "$repo/$name.asc" >"$repo/$name.asc.colons"; done
    for version in 162 163 164; do
        offer "mozilla-$version" Mozilla main/binary-amd64/Packages pool/ firefox "$version.0~build1" security-fix 99
        gpg --batch --quiet --local-user mozilla --clearsign -o "$repo/mozilla-$version/InRelease" "$repo/mozilla-$version/Release"
        # Ubuntu's placeholder for the Snap has the higher version number.
        offer "ubuntu-$version" Ubuntu Packages '' firefox 1:1snap1-0ubuntu5 security-fix "$((version - 160))"
    done
    cp -r "$repo/mozilla-164" "$repo/mozilla-forged"
    gpg --batch --quiet --yes --local-user stranger --clearsign -o "$repo/mozilla-forged/InRelease" "$repo/mozilla-forged/Release"
    gpgconf --kill all
    chmod -R a+rX "$repo"/mozilla* "$repo"/ubuntu* "$repo"/*.asc*
    chmod 755 "$repo"
    docker run --rm --network none -v "$here/../../..:/src:ro" -v "$repo:/repo:ro" ubuntu:24.04 \
        bash /src/modules/app-maintenance/tests/firefox.sh inside
    exit
fi

[[ "$EUID" == 0 && -e /.dockerenv ]] || { echo 'Use a disposable Ubuntu 24.04 container.' >&2; exit 1; }
linux=/src/modules/app-maintenance/linux
source=/etc/apt/sources.list.d/mozilla.sources
profile=/home/claude/.mozilla/claude-workspace
tool=/usr/local/sbin/claude-install-tools
useradd -m claude
mkdir -p /run/claude-workspace /etc/claude-workspace "$profile"
echo bookmarks >"$profile/places.sqlite"
touch /etc/claude-workspace/profile.sh
readlink /proc/self/ns/net >/run/claude-workspace/netns-id
rm -f /etc/apt/sources.list.d/ubuntu.sources
echo 'deb [trusted=yes] http://archive.ubuntu.com/ubuntu ./' >/etc/apt/sources.list.d/ubuntu.list
install -m 0644 /src/modules/workspace/linux/apt-proxy.conf /etc/apt/apt.conf.d/99claude-workspace-proxy
echo 'Acquire::Retries "0";' >/etc/apt/apt.conf.d/99test-retries
# The imitation has its own key, and no certificate.
grep -q 35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3 "$linux/install-tools.sh"
expected=$(awk -F: '$1=="fpr" {print $10; exit}' /repo/mozilla.asc.colons)
sed -e "s/35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3/$expected/" -e 's#URIs: https:#URIs: http:#' "$linux/install-tools.sh" >"$tool"
chmod 755 "$tool"
cat >/usr/local/bin/curl <<'STUB'
#!/bin/bash
[[ " $* " == *' https://packages.mozilla.org/apt/repo-signing-key.gpg '* && ! -e /tmp/unreachable ]] || exit 7
cp "/repo/$(cat /tmp/key)" "${!#}"
cp "/repo/$(cat /tmp/key).colons" /tmp/colons
STUB
printf '#!/bin/bash\ncat /tmp/colons\n' >/usr/local/bin/gpg
chmod 755 /usr/local/bin/{curl,gpg}
cat >/tmp/proxy.pl <<'PROXY'
use IO::Socket::INET;
my $server = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 3128, Listen => 20, ReuseAddr => 1) or die;
while (my $client = $server->accept) {
    next if fork;
    while (my $request = <$client>) {
        while (<$client> !~ /^\r?\n$/) {}
        my ($site, $path) = $request =~ m{^GET http://(packages\.mozilla\.org/apt|archive\.ubuntu\.com/ubuntu)/(\S*)} or last;
        my $mozilla = $site =~ /mozilla/;
        last if $mozilla && -e '/tmp/unreachable';
        open(my $choice, '<', $mozilla ? '/tmp/mozilla' : '/tmp/ubuntu'); chomp(my $dir = <$choice>);
        $path =~ s{^dists/mozilla/(main/binary-amd64/)?|^pool/|^\./}{};
        my $body;
        if (open(my $file, '<:raw', "/repo/$dir/$path")) { local $/; $body = <$file> }
        print $client defined $body ? "HTTP/1.1 200 OK\r\nContent-Length: " . length($body) . "\r\n\r\n$body"
            : "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n";
        $client->flush;
    }
    exit;
}
PROXY
perl /tmp/proxy.pl &

label=preparation
fail() { cat /tmp/log; echo "FAIL $label: $1"; exit 1; }
says() { grep -qF -- "$1" /tmp/log || fail "does not say $1"; }
silent() { if grep -qF -- "$1" /tmp/log; then fail "says $1"; fi; }
has() { [[ "$(dpkg-query -W -f '${Version}' "$1" 2>/dev/null)" == "$2" ]] || fail "$1 is not version $2"; }
passed() { echo "ok   $label"; }
serve() { echo "mozilla-$1" >/tmp/mozilla; echo "ubuntu-$2" >/tmp/ubuntu; echo "$3.asc" >/tmp/key; }
run() { # LABEL EXPECTED_EXIT COMMAND...
    local code=0
    label=$1
    "${@:3}" >/tmp/log 2>&1 || code=$?
    [[ "$code" == "$2" ]] || fail "exit $code instead of $2"
}
# Maintenance has no right to inspect the processes of the user.
update() { run "$1" "$2" setpriv --no-new-privs --inh-caps=-all --ambient-caps=-all --bounding-set=-sys_ptrace,-net_raw "${@:3}"; }
start() { setpriv --reuid=claude --regid=claude --clear-groups "$1" 600 & running=$!; sleep 0.2; }
stop() { kill "$running"; wait "$running" 2>/dev/null || true; }
packaged() { # The old path leads to the package, and the bookmarks are untouched.
    [[ "$(readlink /opt/firefox)" == /usr/lib/firefox && ! -e /opt/firefox.old ]] || fail 'the old path does not lead to the package'
    [[ "$(readlink /usr/local/bin/firefox)" == claude-browser ]] || fail 'the menu entry has another profile'
    [[ "$(apt-mark showhold)" == firefox ]] || fail 'firefox is not held'
    [[ "$(cat "$profile/places.sqlite")" == bookmarks ]] || fail 'the profile changed'
}
kept() {
    [[ ! -L /opt/firefox && "$(/opt/firefox/firefox --version)" == 'Mozilla Firefox 161.0' ]] || fail 'the old Firefox is gone'
}
unused() { [[ ! -e "$source" ]] || fail 'a source that never worked is left behind'; }

for _ in {1..50}; do (: </dev/tcp/127.0.0.1/3128) 2>/dev/null && break; sleep 0.1; done
serve 162 162 mozilla
run preparation 0 apt-get update
run preparation 0 apt-get install -y security-fix
# What an earlier version of this program left behind.
mkdir -p /opt/firefox
printf '#!/bin/bash\necho "Mozilla Firefox 161.0"\n' >/opt/firefox/firefox
cp /bin/sleep /opt/firefox/firefox-bin
chmod 755 /opt/firefox/firefox /opt/firefox/firefox-bin

touch /tmp/unreachable
update 'an old download stays while Mozilla cannot be reached' 1 bash "$linux/update-apps"
kept; unused; says '没有更新成功：Firefox'; silent '没有刷新成功的软件源'; passed
rm /tmp/unreachable
for key in stranger both; do
    serve 162 162 "$key"
    update "an old download stays with the wrong key ($key)" 1 "$tool" firefox --update
    kept; unused; says '签名密钥不对'; passed
done
serve forged 162 mozilla
update 'an old download stays when the signature is wrong' 100 "$tool" firefox --update
kept; unused; says 'NO_PUBKEY'; passed
serve 162 162 mozilla
start /opt/firefox/firefox-bin
update 'an old download stays while it is running' 1 "$tool" firefox --update
kept; says '请先保存工作并关闭 Firefox'; passed
stop
update 'an old download becomes the package, with its profile' 0 bash "$linux/update-apps"
packaged; has firefox 162.0~build1; says '  firefox  161.0 -> 162.0~build1'; passed
run 'nothing else comes from Mozilla' 0 apt-cache policy security-fix
says 'Candidate: 2'; says 'packages.mozilla.org'; passed
update 'nothing to update' 0 bash "$linux/update-apps"
packaged; says '没有可更新的内容。'; passed

serve 163 163 mozilla
start /usr/lib/firefox/firefox-bin
update 'a running Firefox keeps nothing else back' 1 bash "$linux/update-apps"
has firefox 162.0~build1; has security-fix 3
says '请先保存工作并关闭 Firefox'; says '没有更新成功：Firefox'; passed
stop
update 'and is updated once it is closed' 0 bash "$linux/update-apps"
packaged; has firefox 163.0~build1; says '  firefox  162.0~build1 -> 163.0~build1'; passed

serve 164 164 mozilla
touch /tmp/unreachable
update 'an unreachable Mozilla keeps nothing else back' 1 bash "$linux/update-apps"
packaged; has firefox 163.0~build1; has security-fix 4
says '没有刷新成功的软件源：mozilla（packages.mozilla.org）'; says '没有更新成功：Firefox'; passed
run 'an installed Firefox needs no download' 0 "$tool" firefox
silent mozilla; passed
rm /tmp/unreachable

run 'a new installation' 0 apt-get purge -y --allow-change-held-packages firefox
rm /opt/firefox "$source" /etc/apt/preferences.d/mozilla /usr/local/bin/firefox
echo 'deb [signed-by=/etc/apt/keyrings/packages.mozilla.org.asc] http://packages.mozilla.org/apt mozilla main' >/etc/apt/sources.list.d/mozilla.list
run 'a new installation beside a source that was added by hand' 0 "$tool" firefox
packaged; has firefox 164.0~build1
run 'a new installation beside a source that was added by hand' 0 apt-get -o APT::Update::Error-Mode=any update
passed
