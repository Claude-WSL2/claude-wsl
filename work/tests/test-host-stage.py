"""Exercise the offline host stage and its consumers, with synthetic external media."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[2]
HOST = Path('work/rebuild/host')
PANEL = r"""
const assert = require('node:assert/strict');
const fs = require('node:fs');
const {createPanel, listen, noteFile} = require('./panel/server.cjs');
require('./panel/system.cjs');
const system = {checks: async () => ({out:'[]'}), distro: async () => 'stopped'};
const {server, token} = createPanel({root:process.cwd(), system});
async function get(path) {
  const res = await fetch('http://127.0.0.1:' + server.address().port + path,
    {headers:{'x-panel-token':token}});
  assert.equal(res.status, 200);
  return path === '/' ? res.text() : res.json();
}
listen(server, 0).then(async () => {
  assert.match(await get('/'), /Claude/);
  await get('/api/launch');
  fs.writeFileSync('runtime/guest-version', 'fixture');
  try {
    const env = await get('/api/environment');
    assert.ok(env.components.length && env.guestOutdated);
  } finally { fs.unlinkSync('runtime/guest-version'); }
  const notes = fs.readdirSync('panel/updates').filter(n => noteFile.test(n));
  assert.equal((await get('/api/updates')).editions.length,
    notes.length + require('./panel/updates.json').length);
}).finally(() => server.close());
"""

# Load the packaged trust implementation, but never read a real owner or
# execute the packaged launcher. Pin against the independent source tree.
REMOTE = r"""
$ErrorActionPreference = 'Stop'
# Python may have inherited PowerShell 7's module search path.
$env:PSModulePath = Join-Path $PSHOME 'Modules'
$env:ProgramData = (Get-Location).Path
. .\programdata\ClaudeWslRemote\Common.ps1
$source = (Resolve-Path -LiteralPath '..\source').Path
$workspace = (Resolve-Path -LiteralPath '.\workspace').Path
$pins = @(Get-RemotePins $source)
foreach ($pin in $pins) {
    $pin.Path = Join-Path $workspace $pin.Path.Substring($source.Length + 1)
}
$owner = [pscustomobject]@{ Workspace = $workspace; PinnedFiles = $pins }
Assert-RemoteBinding $owner $workspace
if ($pins.Count -ne 13) { throw 'Incomplete staged remote dependencies' }
foreach ($file in 'outputs\Launch.ps1','outputs\verified-egress.py','runtime\subscription.cjs',
    'modules\proxy\windows\Proxy.ps1','modules\proxy\windows\prepare-proxy.cjs',
    'modules\subscriptions\windows\subscription.cjs','modules\subscriptions\linux\receive-subscription.py',
    'modules\subscriptions\linux\read-subscription.py') {
    $target = Join-Path $workspace $file
    $original = [IO.File]::ReadAllBytes($target)
    try {
        [IO.File]::AppendAllText($target, '# changed after verification')
        try { Assert-RemoteBinding $owner $workspace; throw "Accepted changed $file" }
        catch { if ($_.Exception.Message -notlike "Pinned dependency changed:*$file") { throw } }
    } finally { [IO.File]::WriteAllBytes($target, $original) }
    Assert-RemoteBinding $owner $workspace
}
Write-Output ("Verified {0} staged remote dependencies and rejected modified launcher and subscription helpers." -f $pins.Count)
"""


def exercise(tmp):
    src = tmp / 'source'
    dest = tmp / 'windows'
    # Never clone the developer's runtime state.
    tracked = subprocess.check_output(['git', 'ls-files', '-z'], cwd=ROOT).decode().split('\0')
    for name in tracked:
        if not name or name.startswith(('work/tests/', '.github/')):
            continue
        target = src / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / name, target)
    release = src / HOST / 'release-files.json'
    spec = json.loads(release.read_text())
    for name in spec['external-sha256']:
        media = src / name
        media.parent.mkdir(parents=True, exist_ok=True)
        media.write_bytes(b'fixture:' + name.encode())
        spec['external-sha256'][name] = hashlib.sha256(media.read_bytes()).hexdigest()
    release.write_text(json.dumps(spec))
    program = src / 'outputs/program-files.list'
    roots = ('modules/example', 'modules/apps/example', 'modules/access/example', 'shared/example')
    runtime = [f'{root}/{name}' for root in roots for name in
               ('launch.cjs', 'LICENSE', 'tests.ps1', 'src/README.md', 'src/tests/run.py')]
    runtime.extend(['modules/apps/tests/run.cjs', 'modules/access/tests/LICENSE'])
    development = [f'{root}/{name}' for root in roots for name in ('README.md', 'tests/unit/run.py')]
    future = src / 'shared/example/launch.cjs'
    for name in runtime + development:
        target = src / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text('// fixture')
    # Exercise Git's archive traversal, including parent directory exclusions.
    def git(*args):
        return subprocess.check_output(['git', *args], cwd=src)

    git('init', '-q')
    git('add', '-f', '.gitattributes', *runtime, *development)
    tree = git('write-tree').decode().strip()
    archive = tmp / 'modules.zip'
    git('archive', '--format=zip', '--prefix=project/', '-o', archive, tree)
    with zipfile.ZipFile(archive) as z:
        assert {n for n in z.namelist() if not n.endswith('/')} == {
            'project/' + name for name in ['.gitattributes', *runtime]}
    original = program.read_text().rstrip() + '\n' + '\n'.join(runtime) + '\n'
    program.write_text(original)
    for name in ['runtime/proxy/config.yaml', 'outputs/local.ps1', 'panel/updates/private.json',
                 'panel/updates/2026-12-29-250000-invalid.json', 'work/tests/dev.py', 'shared/example/local.cjs']:
        (src / name).parent.mkdir(parents=True, exist_ok=True)
        (src / name).write_text('excluded')

    def stage(verify=False, error=None):
        out = dest if verify or not error else tmp / 'rejected'
        cmd = ['pwsh', '-NoProfile', '-File', src / HOST / 'Stage-Host.ps1', '-Destination', out]
        result = subprocess.run(cmd + (['-VerifyOnly'] if verify else []), capture_output=True)
        log = (result.stdout + result.stderr).decode(errors='replace')
        if error:
            assert result.returncode and error in log, log
            assert verify or not out.exists()
        else:
            assert not result.returncode, log

    stage()
    stage(verify=True)
    workspace = dest / 'workspace'
    expected = {p for p in original.splitlines() if p.startswith(
        ('outputs/', 'panel/', 'runtime/', 'work/linux/', 'work/rebuild/guest/', 'modules/', 'shared/'))}
    expected.update(['Claude-WSL.cmd', 'LICENSE', 'version.txt'])
    expected.update(spec['external-sha256'])
    expected.update(p for p in tracked if p.startswith('panel/updates/'))
    files = {f.relative_to(dest).as_posix() for f in dest.rglob('*') if f.is_file()}
    assert files == {'workspace/' + p for p in expected} | set(spec['host']) | {'bundle.json'}
    subprocess.run(['node', '-e', PANEL], cwd=workspace, check=True)

    # Exercise the real ZIP writer and readback with an empty synthetic base.
    if sys.platform == 'win32':
        subprocess.run(['powershell.exe', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
                        '-Command', REMOTE], cwd=dest, check=True)
        stage(verify=True)
        base = src / 'work/rebuild/base'
        (base / 'media').mkdir()
        (base / 'media/tools.tar.gz').write_bytes(b'tools')
        (src / 'work/ubuntu-24.04.wsl').write_bytes(b'seed')
        (base / 'base-lock.json').write_text(json.dumps({
            'seedSha256': hashlib.sha256(b'seed').hexdigest(),
            'toolsSha256': hashlib.sha256(b'tools').hexdigest(), 'packages': [],
        }))
        archive = tmp / 'fixture.zip'
        subprocess.run([sys.executable, '-B', '-c',
                        'import package, rebuild, sys; from pathlib import Path; '
                        'rebuild.SEED_SHA = rebuild.hashfile(rebuild.SEED); package.pack(Path(sys.argv[1]))',
                        archive], cwd=base.parent, check=True)
        with zipfile.ZipFile(archive) as z:
            assert {n[8:] for n in z.namelist() if n.startswith('windows/')} == files

    for bad in [*development, 'shared/loose.cjs']:
        program.write_text(original + bad + '\n')
        stage(error='Unexpected program path')
    for bad, reason in [('shared/example/../LICENSE', 'Invalid release path'),
                        ('shared/example/LAUNCH.cjs', 'Duplicate program path'),
                        ('outputs/../LICENSE', 'Invalid release path'),
                        ('outputs/CON.txt', 'Invalid release path'),
                        ('OUTPUTS/Launch.ps1', 'Duplicate program path'),
                        ('runtime/proxy/config.yaml', 'Unexpected program path'),
                        ('work/tests/dev.py', 'Unexpected program path')]:
        program.write_text(original + bad + '\n')
        stage(error=reason)
    program.write_text(original)
    future.unlink()
    stage(error='launch.cjs')
    future.hardlink_to(src / 'LICENSE')
    stage(error='Linked release path')
    future.unlink()
    future.write_text('// fixture')
    if sys.platform == 'win32':
        folder = future.parent
        real = folder.with_name('real')
        folder.rename(real)
        subprocess.run(['pwsh', '-NoProfile', '-Command',
                        'New-Item -ItemType Junction -Path example -Target (Resolve-Path real).Path | Out-Null'],
                       cwd=real.parent, check=True)
        stage(error='Linked release path')
        folder.rmdir()
        real.rename(folder)
    media = src / 'runtime/proxy/mihomo.exe'
    saved = media.read_bytes()
    media.write_bytes(b'wrong')
    stage(error='Release hash mismatch')
    media.write_bytes(saved)
    extra = workspace / 'extra'
    extra.write_text('unexpected')
    stage(verify=True, error='file list differs')
    extra.unlink()
    index = dest / 'bundle.json'
    saved = index.read_bytes()
    manifest = json.loads(saved)
    manifest['files'][0]['path'] = '../outside'
    index.write_text(json.dumps(manifest))
    stage(verify=True, error='does not describe')
    index.write_bytes(saved)
    (workspace / 'panel/launch.cjs').write_text('tampered')
    stage(verify=True, error='Release hash mismatch')
    print(f'Host stage, VerifyOnly, offline panel and rejection checks passed ({len(files)} files).')


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as folder:
        exercise(Path(folder))
