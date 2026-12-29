"""Query OSV with public dependency names and versions only, without saved keys."""
import json
from pathlib import Path
import re
import sys
from urllib.request import Request, urlopen

root = Path(__file__).resolve().parents[1]
lock = (root / 'app/pubspec.lock').read_text(encoding='utf-8')
packages = []
for name, body in re.findall(r'^  ([a-zA-Z0-9_]+):\n((?:    .*\n)+)', lock, re.M):
    if 'source: hosted' not in body:
        continue
    if 'url: "https://pub.dev"' not in body or 'sha256:' not in body:
        sys.exit('Unexpected package source or missing integrity hash.')
    version = re.search(r'version: "([^"]+)"', body)[1]
    packages.append(('Pub', name, version))
if not packages or len(packages) != lock.count('source: hosted'):
    sys.exit('Cannot verify every hosted package in pubspec.lock.')
gradle = (root / 'app/android/app/build.gradle.kts').read_text(encoding='utf-8')
for name, version in re.findall(r'"([\w.-]+:[\w.-]+):([\d.]+)"', gradle):
    packages.append(('Maven', name, version))
issues = []
for start in range(0, len(packages), 80):
    batch = packages[start:start+80]
    data = {'queries': [{'package': {'ecosystem': eco, 'name': name}, 'version': version}
                        for eco, name, version in batch]}
    req = Request('https://api.osv.dev/v1/querybatch', data=json.dumps(data).encode(),
                  headers={'Content-Type': 'application/json'})
    with urlopen(req, timeout=30) as response:
        rows = json.load(response)['results']
    for package, row in zip(batch, rows, strict=True):
        if row.get('next_page_token'):
            sys.exit('Additional advisories require manual review.')
        for vuln in row.get('vulns', []):
            issues.append((*package, vuln['id']))
print('OSV queries completed', len(packages), 'advisory matches', len(issues))
for issue in issues:
    print(*issue)
sys.exit(1 if issues else 0)
