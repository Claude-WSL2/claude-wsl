"""Check the installed proxy defaults. No build tool, WSL or network."""
import json
from pathlib import Path
import runpy
import unittest
import xml.etree.ElementTree as ElementTree

ROOT = Path(__file__).resolve().parents[3]
GUEST = ROOT / 'work/rebuild/guest'
ROWS = json.loads((GUEST / 'files.json').read_bytes())
SOURCES = runpy.run_path(str(GUEST / 'deploy.py'))['source_names'](ROWS)
TARGETS = {r['path']: r for r in ROWS}
MAVEN = '/home/claude/.m2/settings.xml'
GRADLE = '/home/claude/.gradle/gradle.properties'
LOOPBACK = {'localhost', '127.0.0.1'}


def source(path):
    return ROOT / SOURCES[TARGETS[path]['source']]


class DevTools(unittest.TestCase):
    def test_maven(self):
        space = '{http://maven.apache.org/SETTINGS/1.0.0}'
        root = ElementTree.parse(source(MAVEN)).getroot()
        self.assertEqual((root.tag, [e.tag for e in root]), (space + 'settings', [space + 'proxies']))
        proxies = [{e.tag.removeprefix(space): e.text for e in proxy} for proxy in root.iter(space + 'proxy')]
        self.assertEqual({p['protocol'] for p in proxies}, {'http', 'https'})
        for proxy in proxies:
            # An exact set also keeps user names and passwords out.
            self.assertEqual(set(proxy), {'id', 'active', 'protocol', 'host', 'port', 'nonProxyHosts'})
            self.assertEqual((proxy['active'], proxy['host'], proxy['port']), ('true', '127.0.0.1', '3128'))
            self.assertEqual(set(proxy['nonProxyHosts'].split('|')), LOOPBACK)

    def test_gradle(self):
        values = dict(line.split('=', 1) for line in source(GRADLE).read_text().splitlines())
        direct = values.pop('systemProp.http.nonProxyHosts')
        self.assertEqual(set(direct.split('|')), LOOPBACK)
        self.assertEqual(values, {f'systemProp.{scheme}.proxy{key}': value for scheme in ('http', 'https')
                                  for key, value in (('Host', '127.0.0.1'), ('Port', '3128'))})

    def test_components(self):
        # The settings come with the base, the optional component only adds packages.
        for path in (MAVEN, GRADLE):
            row = TARGETS[path]
            self.assertEqual([row[k] for k in ('component', 'owner', 'mode')], ['core', 'claude', '600'])
        self.assertNotIn('devtools', {r['component'] for r in ROWS})
        component = json.loads((GUEST / 'components.json').read_bytes())['devtools']
        self.assertEqual((component['requires'], component['packages']), (['core'], ['build-essential', 'python3-pip']))


if __name__ == '__main__':
    unittest.main()
