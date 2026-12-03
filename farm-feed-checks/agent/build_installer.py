"""Builds FarmFeedCheck-Setup.zip: the installer that goes on a farm PC.

    python build_installer.py --url https://your-site.vercel.app --out ../../farm-feed-dashboard/FarmFeedCheck-Setup.zip
    python build_installer.py --url ... --folder some/dir      (unzipped copy, used by the tests)
"""
import argparse, json, os, shutil, zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)  # farm-feed-checks
FILES = {
    'Setup.cmd': os.path.join(HERE, 'Setup.cmd'),
    'Uninstall.cmd': os.path.join(HERE, 'Uninstall.cmd'),
    'Install-FarmAgent.ps1': os.path.join(HERE, 'Install-FarmAgent.ps1'),
    'run-hidden.vbs': os.path.join(HERE, 'run-hidden.vbs'),
    'Find-ImportData.ps1': os.path.join(HERE, 'Find-ImportData.ps1'),
    'Find-ImportData.cmd': os.path.join(HERE, 'Find-ImportData.cmd'),
    'FarmCheck.ps1': os.path.join(ROOT, 'FarmCheck.ps1'),
    'FarmCheck.Core.ps1': os.path.join(ROOT, 'FarmCheck.Core.ps1'),
    'Run-FarmCheck.bat': os.path.join(ROOT, 'Run-FarmCheck.bat'),
    'templates/farm-config.delpro.json': os.path.join(ROOT, 'templates', 'farm-config.delpro.json'),
    'templates/farm-config.afimilk.json': os.path.join(ROOT, 'templates', 'farm-config.afimilk.json'),
}

def crlf(data: bytes) -> bytes:
    return data.replace(b'\r\n', b'\n').replace(b'\n', b'\r\n')

def contents(url):
    for name, src in FILES.items():
        with open(src, 'rb') as f:
            yield name, crlf(f.read())
    settings = {'_help': 'Default website for the installer.', 'dashboardUrl': url}
    yield 'settings.json', crlf(json.dumps(settings, indent=2).encode())

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--url', required=True)
    ap.add_argument('--out')
    ap.add_argument('--folder')
    a = ap.parse_args()
    if a.out:
        with zipfile.ZipFile(a.out, 'w', zipfile.ZIP_DEFLATED) as z:
            for name, data in contents(a.url):
                z.writestr('FarmFeedCheck/' + name, data)
        print('wrote', a.out)
    if a.folder:
        shutil.rmtree(a.folder, ignore_errors=True)
        for name, data in contents(a.url):
            dest = os.path.join(a.folder, *name.split('/'))
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            with open(dest, 'wb') as f:
                f.write(data)
        print('wrote', a.folder)

if __name__ == '__main__':
    main()
