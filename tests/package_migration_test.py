#!/usr/bin/env python3
"""Exercise the actual preinst in isolated preference directories."""
from pathlib import Path
import plistlib
import subprocess
import tempfile

script = Path('layout/DEBIAN/preinst').read_text()
subprocess.run(['sh', '-n', 'layout/DEBIAN/preinst'], check=True)
old = 'io.github.ratnik00.liquidglass16'
new = 'io.github.ratnik00.auraglass'
with tempfile.TemporaryDirectory(prefix='auraglass-migration-') as temporary:
    root = Path(temporary)
    locations = [root / 'rootless', root / 'mobile']
    for path in locations:
        path.mkdir()
        for suffix in ('.plist', '.rendererprefs.plist'):
            (path / (old + suffix)).write_bytes(plistlib.dumps({'GlassLevel': 65, 'GlassTint': 80}))
    test_script = root / 'preinst'
    test_script.write_text(script.replace('/var/jb/var/mobile/Library/Preferences', str(locations[0]))
                          .replace('/var/mobile/Library/Preferences', str(locations[1])))
    # Install imports both files from either location; original files survive.
    subprocess.run(['sh', str(test_script), 'install'], check=True)
    for path in locations:
        for suffix in ('.plist', '.rendererprefs.plist'):
            assert (path / (old + suffix)).read_bytes() == (path / (new + suffix)).read_bytes()
            (path / (new + suffix)).write_bytes(plistlib.dumps({'GlassLevel': 20}))
    # Repeated upgrade must preserve an existing new domain.
    subprocess.run(['sh', str(test_script), 'upgrade'], check=True)
    for path in locations:
        for suffix in ('.plist', '.rendererprefs.plist'):
            assert plistlib.loads((path / (new + suffix)).read_bytes()) == {'GlassLevel': 20}
    # No settings is valid for a fresh installation; unrelated files survive.
    for path in locations:
        for child in path.iterdir():
            child.unlink()
        (path / 'unrelated.plist').write_text('unchanged')
    subprocess.run(['sh', str(test_script), 'install'], check=True)
    assert all(list(path.iterdir()) == [path / 'unrelated.plist'] for path in locations)
print('package migration: passed')
