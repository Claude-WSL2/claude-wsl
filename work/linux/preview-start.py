"""Run the existing isolated launcher with an in-memory private portal."""
import os, sys, shlex
from pathlib import Path
if not os.getuid() or os.readlink('/proc/self/ns/net') != Path('/run/claude-workspace/netns-id').read_text().strip():
    raise SystemExit(1)
launcher=Path('/usr/local/bin/claude-desktop').read_text()
portal='/usr/local/libexec/claude-native-dialogs'
if launcher.count(portal)!=1:
    raise SystemExit('Update the installed Linux desktop first')
use_xim = False
if use_xim:
    launcher=launcher.replace('/usr/local/bin/claude-input-method','/usr/local/bin/claude-input-method\nexport GTK_IM_MODULE=xim')
code="import base64,gzip;__file__="+repr(portal)+";exec(gzip.decompress(base64.b64decode("+repr(sys.argv[1])+")))"
os.environ['CLAUDE_NATIVE_DIALOGS']='1'
os.execv('/bin/bash',['bash','-c',launcher.replace(portal,'-c '+shlex.quote(code)),'claude-desktop'])
