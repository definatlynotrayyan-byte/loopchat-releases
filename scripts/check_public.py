"""Scan the exact Git index. Do not print matching values or file contents."""
from pathlib import Path
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
forbidden = re.compile(
    r'(?i)(?:^|/)(?:\.env(?!\.example$)[^/]*|\.dev\.vars.*|\.tools|reports|node_modules|dist|build|'
    r'\.wrangler|\.dart_tool|\.gradle|\.vscode|xcuserdata|key\.properties|local\.properties|'
    r'google-services\.json|GoogleService-Info\.plist|[^/]*(?:credentials|private.key|service.account)[^/]*)'
    r'(?:/|$)|\.(?:p8|pem|der|p12|pfx|keystore|key|jks|mobileprovision|sqlite\d*|db|enc|log|'
    r'zip|apk|aab|exe|so|dll|jar|ipa|dmg|dump|dmp|bak|local\.json)$')
rules = {
    'private material': rb'-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----[\s\r\n]+[a-zA-Z0-9+/]{16}|<D>[a-zA-Z0-9+/]{24}',
    'provider credential': rb'(?:github_pat_|gh[pousr]_|glpat-|xox[bpars]-|AIza|AKIA|ASIA|sk-(?:prod-|live-|proj-)?)['
                           rb'a-zA-Z0-9_\-]{16,}',
    'credential URL': rb'(?i)(?:https?|wss|postgres(?:ql)?|mongodb(?:\+srv)?)://[^/\s@]+:[^/\s@]+@[^/\s]+',
    'literal credential': rb'''(?i)(?:api[_-]?key|auth[_-]?token|access[_-]?token|api[_-]?secret|storePassword|client_secret|password)['"]?\s*[:=]\s*['"][a-zA-Z0-9_+/=.-]{20,}['"]''',
    'local home': rb'(?i)(?:\b[A-Z]:[\\/]+Users[\\/]+[a-z0-9_.-]+[\\/]+|/(?:Users|home)/[a-z0-9_.-]+/)',
    'webhook': rb'https://(?:hooks\.slack\.com/services|discord(?:app)?\.com/api/webhooks)/[A-Za-z0-9_-]+/',
    'deployment host': rb'(?i)[\w-]+\.[\w-]+\.workers\.dev|(?<!fixture)[a-z0-9-]{10,}\.livekit\.cloud',
}
assets = re.compile(r'^app/(?:assets/audio/(?:mention|ring)\.wav|windows/runner/resources/app_icon\.ico|'
                    r'android/app/src/main/res/(?:mipmap-\w+/ic_launcher\.png|raw/loopchat_(?:mention|ring)\.wav)|'
                    r'(?:ios|macos)/Runner/Assets\.xcassets/[^/]+/[^/]+\.png)$')

def scan(path, data):
    if forbidden.search(path):
        yield 'private or generated file'
    if len(data) > 2_000_000:
        yield 'unexpected size'
    if b'\0' in data and not assets.fullmatch(path):
        yield 'unreviewed binary'
    if path.endswith('public.xml'):
        element = ET.fromstring(data)
        if element.tag != 'RSAKeyValue' or [e.tag for e in element] != ['Modulus', 'Exponent']:
            yield 'unexpected RSA XML'
    for name, pattern in rules.items():
        if re.search(pattern, data) or (b'\0' in data and re.search(pattern, data.replace(b'\0', b''))):
            yield name

def main():
    records = subprocess.check_output(['git','ls-files','--stage','-z'],cwd=root).split(b'\0')
    errors = 0
    with subprocess.Popen(['git','cat-file','--batch'],cwd=root,stdin=subprocess.PIPE,stdout=subprocess.PIPE) as proc:
        for row in filter(None, records):
            meta, raw = row.split(b'\t',1)
            mode, oid, stage = meta.split()
            if mode not in (b'100644', b'100755') or stage != b'0':
                sys.exit('Unexpected path mode or unmerged file')
            path = raw.decode('utf-8')
            proc.stdin.write(oid+b'\n')
            proc.stdin.flush()
            size = int(proc.stdout.readline().split()[2])
            data = proc.stdout.read(size)
            if len(data) != size or proc.stdout.read(1) != b'\n':
                sys.exit('Incomplete Git object')
            for name in scan(path, data):
                print(name, repr(path))
                errors += 1
        proc.stdin.close()
        if proc.wait():
            sys.exit('Git inspection failed')
    print('Scanned', len(records)-1, 'files. Findings', errors)
    return int(errors != 0)

if __name__ == '__main__':
    sys.exit(main())
