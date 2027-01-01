"""Attachment inventory and deletion guards in a temporary folder. Linux runs it directly, Windows through Claude-WSL."""
from pathlib import Path
import subprocess
import sys

root=Path(__file__).resolve().parents[3]
source=(root/'modules/projects/linux/preview-imports.py').read_text(encoding='utf-8').split("if __name__")[0]
source+="""
import tempfile
with tempfile.TemporaryDirectory() as d:
    base=Path(d)
    outside=base/'original'
    outside.write_text('keep')
    imports=base/'Imports'
    batch=imports/('20261228-121212-'+'f'*32)
    batch.mkdir(parents=True)
    (batch/'link').symlink_to(outside)
    (batch/'sub').symlink_to(base)
    (batch/'hard').hardlink_to(outside)
    (imports/'unmanaged').write_text('other')
    short=imports/'20261228-121215-12345678'
    short.mkdir()
    b=short/'中文.png'
    b.write_text('123')
    with directory(None,imports) as fd:
        row,=inventory(fd,set())
        assert row['batch']==short.name
    import io
    from contextlib import redirect_stdout
    real_directory=directory
    def directory(parent,name):
        return real_directory(parent,base if parent is None and name=='/home/claude' else name)
    def call(ids,confirmed,locked):
        global busy
        busy=lambda: locked
        sys.stdin=io.StringIO(json.dumps(dict(ids=ids,confirmed=confirmed)))
        output=io.StringIO()
        with redirect_stdout(output):
            main()
        return json.loads(output.getvalue())
    assert call([],False,False)['rows']==[]
    (base/'Downloads').mkdir()
    imports.rename(base/'Downloads'/'Imports')
    imports=base/'Downloads'/'Imports'
    batch=imports/batch.name
    b=imports/short.name/b.name
    for ids,confirmed,locked in [([row['id']],False,False),([row['id']],True,True),(['stale'],True,False)]:
        try:
            call(ids,confirmed,locked)
        except PermissionError:
            pass
        else:
            raise AssertionError('unsafe deletion')
        assert b.exists()
    assert call([row['id']],True,False)['rows']==[] and not b.exists()
    print('PASS empty inventory, short batch, confirmation, active lock, stale ID, manual deletion')
    a=batch/'中文.png'
    a.write_text('123')
    with directory(None,imports) as fd:
        record,=inventory(fd,set())
        assert record['size']==3
        a.write_text('changed')
        inventory(fd,{record['id']},True)
        assert a.exists()
        record,=inventory(fd,set())
        inventory(fd,{record['id']},True)
        assert not a.exists() and outside.read_text()=='keep' and (imports/'unmanaged').exists()
print('inventory: stale selection, links, unrelated files, selected deletion passed')
"""
command=[sys.executable,'-IB','-']
if sys.platform=='win32':
    command=['wsl.exe','-d','Claude-WSL','-u','root','--cd','/','--exec','/usr/bin/unshare','--net',
             '/usr/sbin/runuser','-u','claude','--','/usr/bin/python3','-IB','-']
subprocess.run(command,input=source.encode(),check=True)
