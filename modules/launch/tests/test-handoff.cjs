// Windows only. Exercise the launcher handoff without invoking WSL or any desktop.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const project = path.resolve(__dirname, '../../..');

test('saved panel settings reach only the wrapped desktop and WSLENV is restored', t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), '临时 安装-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  for (const name of ['outputs/Launch.ps1', 'outputs/Wslg-Pointer.ps1', 'panel/launch.cjs',
    'modules/launch/panel/launch.cjs', 'modules/launch/windows/Wslg-Pointer.ps1']) {
    const target = path.join(root, name);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.copyFileSync(path.join(project, name), target);
  }
  fs.mkdirSync(path.join(root, 'runtime'));
  const launch = require(path.join(root, 'panel/launch.cjs'));
  assert.ok(launch.save(root, { ...launch.read(root, {}).defaults, pointerSize: 31, nativeDialogs: true }));

  // Only run the argument/environment block. Replace both dispatch branches with a capture.
  const source = fs.readFileSync(path.join(project, 'outputs/Start-Claude-WSL.ps1'), 'utf8');
  const start = source.indexOf('$savedWslEnv =');
  const end = source.indexOf('    if ($nativeDialogs)', start);
  const cleanup = source.indexOf('} finally {', end);
  assert.ok(start > 0 && end > start && cleanup > end);
  const block = source.slice(start, end) + String.raw`
    $capture = @{ pointer=$env:CLAUDE_WSLG_POINTER; pass=$env:WSLENV; argv=$workspaceArgs }
` + source.slice(cleanup);
  assert.doesNotMatch(block, /wsl\.exe|RunPrepared/i);
  const script = String.raw`
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Launch.ps1')
$taskLinuxCommand = @('/usr/local/bin/claude-desktop')
$taskAction = 'run'
$taskGateway = '192.0.2.1'
$plan = Get-LaunchPlan Run $taskLinuxCommand $args[0]
$nativeDialogs = $plan.NativeDialogs
` + block + String.raw`
if ($env:WSLENV -cne 'KEEP/u' -or $env:CLAUDE_WSLG_POINTER -cne '17') { throw 'Environment leak' }
$capture | ConvertTo-Json -Compress
`;
  fs.writeFileSync(path.join(root, 'outputs/capture.ps1'), script);
  const git = execFileSync('where.exe', ['git.exe'], { encoding: 'utf8' }).split(/\r?\n/)[0];
  const bash = path.resolve(path.dirname(git), '../bin/bash.exe');
  const entry = fs.readFileSync(path.join(project, 'work/linux/workspace-launch'), 'utf8');
  const stop = entry.indexOf('source /etc/claude-workspace/profile.sh');
  assert.ok(stop > 0);
  const filter = entry.slice(0, stop)
    .replace('source /usr/local/libexec/claude-wslg-pointer', 'source modules/launch/linux/wslg-pointer');
  assert.doesNotMatch(filter, /exec "\$@"|source \//);
  const manager = fs.readFileSync(path.join(project, 'modules/workspace/linux/workspace-manager'), 'utf8');
  assert.match(manager, /setpriv --reuid=claude --regid=claude --init-groups[^']+--no-new-privs --bounding-set=-all[^']+env -i [^']+workspace-launch "\$\{XCURSOR_SIZE:-\$\{CLAUDE_WSLG_POINTER:-\}\}" "\$@"/);
  for (const [size, option, expected] of [['', '', '31'], ['37', '', '37'], ['37', 'pointerSize=43', '43']]) {
    const env = { ...process.env, WSLENV: 'KEEP/u', CLAUDE_WSLG_POINTER: '17', XCURSOR_SIZE: size };
    delete env.CLAUDE_NO_NATIVE_DIALOGS;
    const result = JSON.parse(execFileSync('powershell.exe',
      ['-NoProfile', '-NonInteractive', '-File', 'outputs/capture.ps1', option], { cwd: root, env }));
    assert.equal(result.pass, 'KEEP/u:CLAUDE_WSLG_POINTER/u');
    const argv = result.argv.slice(-3);
    assert.deepEqual(argv, ['/usr/bin/env', 'CLAUDE_NATIVE_DIALOGS=1', '/usr/local/bin/claude-desktop']);
    const actual = execFileSync(bash, ['--noprofile', '--norc', '-c',
      filter + '\nprintf "%s" "$XCURSOR_SIZE"', 'workspace-launch', result.pointer, ...argv],
    { cwd: project, env: { SystemRoot: process.env.SystemRoot, PATH: process.env.PATH }, encoding: 'utf8' });
    assert.equal(actual, expected);
  }
});
