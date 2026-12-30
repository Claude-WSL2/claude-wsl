import ipaddress, json, re, subprocess, sys, time
from pathlib import Path

def read(*args):
    return json.loads(subprocess.check_output(args, timeout=3))

def valid_lease(text, gateway):
    # nft omits the per-element timeout when it matches the set default.
    match = re.fullmatch(
        r'\s*table inet claude_egress\s*\{\s*set application_lease\s*\{\s*'
        r'type ipv4_addr\s+(?:flags timeout\s+)?(?:(timeout 12s)\s+)?'
        r'elements\s*=\s*\{\s*' + re.escape(gateway) +
        r'(?: (timeout 12s))? expires (?:(\d{1,2})s)?(?:(\d{1,3})ms)?\s*\}\s*\}\s*\}\s*',
        text, re.ASCII)
    if not match or not (match[1] or match[2]):
        return False
    seconds, millis = (int(part or 0) for part in match.group(3, 4))
    return 0 < seconds * 1000 + millis <= 12000

def verified():
    routes = read('/usr/sbin/ip', '-j', 'route')
    gateway = next(r['gateway'] for r in routes if r.get('dst') == 'default' and r.get('gateway'))
    gateway = str(ipaddress.IPv4Address(gateway))
    pin = str(ipaddress.IPv4Address(Path('/etc/claude-workspace/expected-egress-ip').read_text().strip()))
    relay = Path('/run/claude-workspace/gateway').read_text().strip()
    status = read('/usr/local/sbin/claude-egress-guard', 'status')
    probes = status['probes']
    sites = {'https://api.ipify.org', 'https://ipv4.icanhazip.com', 'https://checkip.amazonaws.com'}
    good = {p['endpoint'] for p in probes if p.get('endpoint') in sites and p.get('ok') is True and p.get('ip') == pin}
    if not (status['open'] is True and status['monitor_alive'] is True and status['reason'] == 'verified'
            and status['gateway'] == gateway == relay and status['expected_ip'] == pin
            and 0 <= time.time() - status['verified_at'] < 12 and len(good) >= 2
            and not any(p.get('ip') and p['ip'] != pin for p in probes)
            and valid_lease(status['kernel_lease'], gateway)):
        raise SystemExit(1)
    return gateway, pin
