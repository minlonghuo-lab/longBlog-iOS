#!/usr/bin/env python3
"""Compile serially on iSH (parallel clang can leave empty .o), then run ios-dev mk.py.
Usage: python3 tools/build_local.py [path/to/ios-dev/scripts/mk.py]
"""
import glob
import os
from pathlib import Path
import subprocess
import sys
import hashlib
import tempfile
from ios_sdk import select_sdk
import yaml

root = Path(__file__).resolve().parent.parent
config = yaml.safe_load((root / 'project.yaml').read_text())
sdk = select_sdk(config['sdk'])
print(f'Building against {sdk}', flush=True)
objects = root / 'build' / 'obj'
objects.mkdir(parents=True, exist_ok=True)
flags = ['clang', '-target', f"arm64-apple-ios{config['min_ios']}", '-isysroot', str(sdk),
         '-F', str(sdk / 'System/Library/SubFrameworks'), '-fobjc-arc', '-I', str(root / 'src')]
flags += config.get('cflags', [])
hdrs = list((root / 'src').glob('*.h'))
# mk.py uses mtimes. Keep independent content keys so future-dated objects
# or an SDK/compiler change cannot silently skip the serial compile.
key = hashlib.sha256(repr(flags).encode())
key.update(subprocess.check_output(['clang', '--version']))
key.update(str(sdk.stat().st_mtime_ns).encode())
for header in sorted(hdrs):
    key.update(header.name.encode())
    key.update(header.read_bytes())
for pattern in config['sources']:
    for source in sorted(glob.glob(str(root / pattern))):
        obj = objects / (os.path.relpath(source, root).replace('/', '_') + '.o')
        digest = key.copy()
        digest.update(Path(source).read_bytes())
        stamp = obj.with_suffix('.sha256')
        if obj.exists() and obj.stat().st_size > 0 and stamp.exists() and stamp.read_text() == digest.hexdigest():
            continue
        success = False
        for attempt in range(4):
            if obj.exists():
                obj.unlink()
            result = subprocess.run(flags + ['-c', source, '-o', str(obj)], check=False)
            if result.returncode == 0 and obj.exists() and obj.stat().st_size > 0:
                stamp.write_text(digest.hexdigest())
                success = True
                break
            if obj.exists():
                obj.unlink()
        if not success:
            raise SystemExit(f'Empty object file from clang for {source}; rerun this script.')

# Keep the checked-in project intact. mk.py reads the resolved SDK from
# a temporary project view and shares the regular build output directory.
mk = Path(sys.argv[1]) if len(sys.argv) > 1 else Path('/var/minis/skills/ios-dev/scripts/mk.py')
with tempfile.TemporaryDirectory(prefix='longBlog-') as staging:
    project = Path(staging)
    for name in ('src', 'resources', 'build'):
        (project / name).symlink_to(root / name, target_is_directory=True)
    config['sdk'] = str(sdk)
    (project / 'project.yaml').write_text(yaml.safe_dump(config, sort_keys=False))
    for obj in objects.glob('*.o'):
        os.utime(obj)
    subprocess.run([sys.executable, str(mk), str(project)], check=True)
