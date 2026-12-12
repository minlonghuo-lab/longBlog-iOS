"""Exercise real Swift production code with an offline URLProtocol."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class TerminalTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which('swiftc'), 'Swift 6 compiler not installed')
    def test_terminal_fixtures(self):
        with tempfile.TemporaryDirectory() as work:
            binary = Path(work) / 'terminal-fixtures'
            subprocess.run(['swiftc', '-swift-version', '6', '-warnings-as-errors', '-O',
                            *sorted((ROOT / 'src/Swift').glob('*.swift')),
                            ROOT / 'tests/TerminalFixtures.swift', '-o', binary], check=True)
            subprocess.run([binary], check=True, timeout=30)
