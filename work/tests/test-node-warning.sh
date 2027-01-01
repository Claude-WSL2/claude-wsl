#!/bin/bash
# The workspace "node" hides one warning, keeps the others and still uses the proxy. Needs Node.js 20.11 or later.
set -euo pipefail
cd "$(dirname "$0")/../.."
real=$(node -p process.execPath)
tmp=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf -- "$tmp"' EXIT
fail() { echo "FAIL $*" >&2; exit 1; }

# Private copies with their fixed paths moved into the temporary directory.
mkdir -p "$tmp"/{opt/node/bin,shim,home/.local/bin}
ln -s "$real" "$tmp/opt/node/bin/node"
sed "s|/opt/node|$tmp/opt/node|g; s|/usr/local/libexec/claude-node|$tmp/shim|g" modules/workspace/linux/profile.sh >"$tmp/profile"
sed "s|/opt/node|$tmp/opt/node|g" work/linux/claude-node >"$tmp/shim/node"
chmod 755 "$tmp/shim/node"
run() { env -i HOME="$tmp/home" "${extra[@]}" /bin/bash -c 'source "$0"; source "$0"; "$@"' "$tmp/profile" "$@"; }
extra=(A=1)

[[ $(run bash -c 'command -v node') == "$tmp/shim/node" ]] || fail 'the workspace node is not first'
[[ $(run printenv NODE_OPTIONS || true) == '' ]] || fail 'NODE_OPTIONS reaches other Node.js versions'
extra=(NODE_OPTIONS=--title=mine)
[[ $(run node -p 'process.env.NODE_OPTIONS + process.title') == --title=minemine ]] || fail 'NODE_OPTIONS of the user'
extra=(A=1)
[[ $(run node -e 1 2>&1) == '' ]] || fail 'node -e 1 prints something'
status=0
output=$(run node -e 'for (const code of ["UNDICI-EHPA", "OTHER"]) process.emitWarning("text", { code });
    console.log(process.argv.slice(1)); process.exitCode = 7' 'a b' '' 2>&1) || status=$?
[[ $status == 7 && $output == *"[ 'a b', '' ]"* ]] || fail 'arguments or exit status'
[[ $output == *'[OTHER] Warning: text'* && $output != *EHPA* ]] || fail 'wrong warnings hidden'

# Without the managed Node.js, or with one of the user, nothing is put in front.
printf '#!/bin/sh\necho own\n' >"$tmp/home/.local/bin/node"
chmod 755 "$tmp/home/.local/bin/node"
[[ $(run node) == own ]] || fail 'the node of the user is hidden'
rm "$tmp/home/.local/bin/node" "$tmp/opt/node/bin/node"
[[ $(run printenv PATH) != *"$tmp/shim"* ]] || fail 'shim without Node.js'
ln -s "$real" "$tmp/opt/node/bin/node"

# 127.0.0.2 is not in NO_PROXY. A direct request would answer "direct".
if [[ $(node -p 'process.allowedNodeEnvironmentFlags.has("--use-env-proxy")') != true ]]; then
    echo 'skip fetch: this Node.js has no environment proxy'
    exit
fi
"$real" -e 'const http = require("http"), fs = require("fs");
const answer = text => http.createServer((q, r) => r.end(text)).on("connect", (q, s) => {
    s.write("HTTP/1.1 200 OK\r\n\r\n");
    s.once("data", () => s.end("HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: " + text.length + "\r\n\r\n" + text));
});
const site = answer("direct").listen(0, "127.0.0.2", () => {
    const proxy = answer("proxied").listen(0, "127.0.0.1", () => {
        fs.writeFileSync(process.argv[1] + ".new", site.address().port + " " + proxy.address().port);
        fs.renameSync(process.argv[1] + ".new", process.argv[1]);
    });
});' "$tmp/ports" &
for _ in {1..100}; do [[ -e "$tmp/ports" ]] && break; sleep 0.1; done
read -r site proxy <"$tmp/ports" || [[ -n "$proxy" ]]
get="fetch('http://127.0.0.2:$site').then(r => r.text()).then(console.log, () => console.log('failed'))"
[[ $("$real" -e "$get") == direct ]] || fail 'the test site does not answer'
sed -i "s|127.0.0.1:3128|127.0.0.1:$proxy|" "$tmp/profile"
[[ $(run node -e "$get" 2>&1) == proxied ]] || fail 'fetch does not use the proxy'
sed -i "s|127.0.0.1:$proxy|127.0.0.1:1|" "$tmp/profile"
[[ $(run node -e "$get" 2>&1) == failed ]] || fail 'fetch went around a stopped proxy'
echo 'Node.js warning tests passed.'
