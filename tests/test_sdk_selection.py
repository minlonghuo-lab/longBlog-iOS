import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from tools.ios_sdk import select_sdk

ROOT = Path(__file__).resolve().parents[1]


class BuildTests(unittest.TestCase):
    def setUp(self):
        work = TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.sdk = self.install('26.5')

    def install(self, version):
        sdk = self.root / f'iPhoneOS{version}.sdk'
        for name in ['System/Library/Frameworks/UIKit.framework/Headers/UIKit.h', 'usr/lib/libSystem.tbd']:
            file = sdk / name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.touch()
        return sdk

    @patch.dict(os.environ, IOS_SDK='')
    def test_latest_complete_numeric_sdk(self):
        old = self.install('18.4')
        self.assertEqual(select_sdk(self.root / 'iPhoneOS27.2.sdk'), self.sdk)
        with patch.dict(os.environ, IOS_SDK=str(old)):
            with self.assertRaises(SystemExit):
                select_sdk(self.sdk)
        self.install('27.2')
        latest = self.install('27.10')
        self.install('28.0-beta')
        (self.root / 'iPhoneOS28.0.sdk').mkdir()
        self.assertEqual(select_sdk(self.sdk), latest)
        with patch.dict(os.environ, IOS_SDK=str(self.sdk)):
            self.assertEqual(select_sdk(self.sdk), self.sdk)
        with patch.dict(os.environ, IOS_SDK='/missing'):
            with self.assertRaises(SystemExit):
                select_sdk(self.sdk)

    def test_minis_uses_same_sdk_and_rebuilds_on_change(self):
        import shutil
        for name in ['src', 'resources', 'tools']:
            (self.root / name).mkdir()
        for name in ['build_local.py', 'ios_sdk.py']:
            shutil.copy(ROOT / 'tools' / name, self.root / 'tools')
        project = self.root / 'project.yaml'
        project.write_text(f'sdk: {self.sdk}\nmin_ios: "26.0"\nsources: [src/*.m]\n')
        source = self.root / 'src/a.m'
        source.write_text('one')
        clang = self.root / 'clang'
        clang.write_text("""#!/usr/bin/env python3
import sys, pathlib
if '--version' not in sys.argv:
    pathlib.Path(sys.argv[-1]).write_text(sys.argv[sys.argv.index('-isysroot')+1] + ':' +
                                         pathlib.Path(sys.argv[-3]).read_text())
""")
        clang.chmod(0o755)
        mk = self.root / 'mk.py'
        mk.write_text("""import sys, yaml, pathlib
root = pathlib.Path(sys.argv[1])
sdk = yaml.safe_load((root/'project.yaml').read_text())['sdk']
assert (root/'build/obj/src_a.m.o').read_text() == sdk + ':' + (root/'src/a.m').read_text()
""")
        for sdk, body in [(self.sdk, 'one'), (self.sdk, 'two'), (self.install('27.0'), 'two')]:
            source.write_text(body)
            subprocess.run([sys.executable, self.root / 'tools/build_local.py', mk],
                           env=dict(os.environ, IOS_SDK=str(sdk), PATH=f"{self.root}:{os.environ['PATH']}"),
                           check=True, stdout=subprocess.PIPE)
            self.assertIn(str(self.sdk), project.read_text())
