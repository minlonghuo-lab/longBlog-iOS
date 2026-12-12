"""Offline selection and native confirmation checks for the Swift settings model."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class PreferenceTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler not installed')
    def test_preference_confirmation(self):
        with tempfile.TemporaryDirectory() as work:
            binary = Path(work) / 'preference-fixtures'
            # Swift 6.2 on Linux ships lld alongside libswiftObservation.
            linker = ['-use-ld=lld'] if sys.platform == 'linux' and shutil.which('ld.lld') else []
            subprocess.run(['swiftc', *linker, '-swift-version', '6', '-warnings-as-errors',
                            '-D', 'LB_SETTINGS_TESTS', ROOT / 'src/Swift/Settings.swift',
                            ROOT / 'tests/SettingsFixtures.swift', '-o', binary], check=True)
            subprocess.run([binary], check=True, timeout=30)
