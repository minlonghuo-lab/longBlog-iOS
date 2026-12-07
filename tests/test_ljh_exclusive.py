#!/usr/bin/env python3
"""Contracts for the LJH exclusive settings section and persistent system-font toggle."""
from pathlib import Path
import os
import shutil
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / 'src'


class LJHExclusiveContracts(unittest.TestCase):
    def test_ljh_group_parallel_to_account_preferences_and_site(self):
        settings = (SRC / 'LBSettings.m').read_text()
        account_idx = settings.index('LBSettingsGroup(@"账号"')
        pref_idx = settings.index('LBSettingsGroup(@"偏好"')
        site_idx = settings.index('LBSettingsGroup(@"站点"')
        ljh_idx = settings.index('LBSettingsGroup(@"LJH专属"')
        self.assertLess(account_idx, pref_idx)
        self.assertLess(pref_idx, site_idx)
        self.assertLess(site_idx, ljh_idx)
        self.assertIn('LBSettingsPageLJH', settings)
        self.assertIn('[self buildLJHPage];', settings)
        self.assertIn('UISwitch', settings)
        self.assertIn('[LBTheme setUsesSystemFont:sender.isOn];', settings)

    def test_theme_persists_system_font_and_updates_reader_and_memos(self):
        header = (SRC / 'LB.h').read_text()
        theme = (SRC / 'LBTheme.m').read_text()
        reader_m = (SRC / 'LBPostReader.m').read_text()
        memo_m = (SRC / 'LBMemoContentView.m').read_text()
        reader_js = (ROOT / 'resources/Reader/reader.js').read_text()
        adapter_css = (ROOT / 'resources/Reader/article-adapter.css').read_text()
        memo_css = (ROOT / 'resources/Reader/memo-detail.css').read_text()

        self.assertIn('+ (BOOL)usesSystemFont;', header)
        self.assertIn('+ (void)setUsesSystemFont:(BOOL)usesSystemFont;', header)
        self.assertIn('lb_ljh_system_font', theme)
        self.assertIn('if ([self usesSystemFont])', theme)
        self.assertIn('[UIFont systemFontOfSize:s weight:w]', theme)
        self.assertIn('[UIFont preferredFontForTextStyle:style]', theme)
        self.assertIn('@"systemFont":@(LBTheme.usesSystemFont)', reader_m)
        self.assertIn('@"systemFont":@(LBTheme.usesSystemFont)', memo_m)
        self.assertIn("doc.documentElement.dataset.font = 'system'", reader_js)
        self.assertIn("html.lb-article-reader[data-font='system']", adapter_css)
        self.assertIn("html[data-font='system']", memo_css)

    def test_strict_sdk_26_compilation(self):
        sdk = Path(os.environ.get('IOS_SDK', Path.home() / '.ios-sdk/iPhoneOS26.5.sdk'))
        if not shutil.which('clang') or not sdk.is_dir():
            self.skipTest('clang/iPhoneOS SDK not installed')
        for name in ('LBTheme.m', 'LBSettings.m', 'LBPostReader.m', 'LBMemoContentView.m'):
            result = subprocess.run([
                'clang', '-target', 'arm64-apple-ios26.0', '-isysroot', str(sdk),
                '-F', str(sdk / 'System/Library/SubFrameworks'), '-fobjc-arc',
                '-I', str(SRC), '-Wall', '-Wextra', '-Werror',
                '-Wno-unused-parameter', '-Wno-nullability-completeness',
                '-fsyntax-only', str(SRC / name)
            ], text=True, capture_output=True, timeout=180)
            self.assertEqual(result.returncode, 0, name + ': ' + result.stdout + result.stderr)


if __name__ == '__main__':
    unittest.main(verbosity=2)
