"""Offline source contracts for Memos through the shared owner settings.
Run: python3 -m unittest discover -s tests -p 'test_memos_settings.py'
UIKit/Keychain/network behavior still requires device testing. SDK compilation is
strict when clang + IOS_SDK (or the standard local 26.5 SDK) are available.
"""
from pathlib import Path
import os
import re
import shutil
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'src/LBSettings.m'
CODE = SOURCE.read_text()


def method(name):
    match = re.search(r'^- \([^\n]+\)' + re.escape(name) + r'(?=[:\s{])', CODE, re.M)
    if not match:
        raise AssertionError('Missing settings method: ' + name)
    start = CODE.index('{', match.start())
    end = re.search(r'^- \(', CODE[start + 1:], re.M)
    return CODE[start:start + 1 + end.start()] if end else CODE[start:]



class MemosSettingsContracts(unittest.TestCase):
    def test_only_shared_owner_settings_open_from_memos(self):
        views = (ROOT / 'src/LBMemosViews.m').read_text()
        self.assertIn('LBPresentSettings(from);', views)
        for retired in ('configureBaseURL:', '_memosToken', '_memosBase', 'LBMemosConnection'):
            self.assertNotIn(retired, CODE + views)
        self.assertIn('secureTextEntry = secure', method('field'))
        self.assertIn('_aiKey = [self field:', method('viewDidLoad'))
        self.assertNotIn('removeDraft', CODE)

    def test_health_check_requires_memos_capability_and_balances_stale_results(self):
        check = method('runUnifiedHealthCheckWithPrefix')
        branch = check.split('hasCapability:@"memos.owner"', 1)[1].split('NSString *aiModel', 1)[0]
        self.assertEqual(CODE.count('[memos validate:'), 1)
        self.assertEqual(branch.count('dispatch_group_enter(g)'), 1)
        self.assertEqual(branch.count('dispatch_group_leave(g)'), 1)
        self.assertIn('dispatch_async(dispatch_get_main_queue()', branch)
        gate = branch.index('revision == self->_saveGeneration && memosGen == memos.generation')
        self.assertLess(branch.index('}', gate), branch.index('dispatch_group_leave(g)'))
        self.assertIn('memosFailure(error)', branch)
        self.assertNotIn('user[@', branch)
        self.assertNotIn('localizedDescription', branch)

    def test_edits_and_close_invalidate_old_results(self):
        self.assertIn('UIControlEventEditingChanged', method('field'))
        edited = method('settingsEdited')
        self.assertIn('_saveGeneration++', edited)
        self.assertIn('[self setTesting:NO]', edited)
        self.assertIn('_saveGeneration++', method('close'))
        self.assertIn('_saveGeneration++', method('viewDidDisappear'))
        self.assertIn('self.navigationController.isBeingDismissed', method('viewDidDisappear'))
        save = method('saveAndTest')
        self.assertIn('if (!NSThread.isMainThread)', save)
        self.assertIn('if (_testing) return;', save)
        check = method('runUnifiedHealthCheckWithPrefix')
        self.assertIn('NSUInteger revision = ++_saveGeneration', check)
        notify = check.split('dispatch_group_notify')[1]
        self.assertLess(notify.index('revision != self->_saveGeneration'), notify.index('[self setTesting:NO]'))

    def test_open_site_and_ai_settings_remain_available_before_sign_in(self):
        save = method('saveAndTest')
        self.assertLess(save.index('saveCommonPreferencesAndAIWithError:'), save.index('!LBAuthSession.shared.signedIn'))
        self.assertIn('normalizeHTTPSOrigin:', save)
        self.assertIn('[LBSiteData.shared refreshAll:nil]', save)
        common = method('saveCommonPreferencesAndAIWithError')
        for fragment in ('if (!https(site))', 'LBStore.siteURL = site', 'LBStore.certHosts',
                         'LBAI.shared.baseURL', 'LBAI.shared.apiKey'):
            self.assertIn(fragment, common)
        for logging in ('NSLog(', 'printf(', 'os_log(', 'printenv'):
            self.assertNotIn(logging, CODE)

    def test_native_scroll_keyboard_and_weak_button_capture(self):
        load = method('viewDidLoad')
        for fragment in ('scroll.contentLayoutGuide', 'scroll.frameLayoutGuide',
                         'self.view.keyboardLayoutGuide.topAnchor',
                         'UIScrollViewKeyboardDismissModeInteractive',
                         '__weak typeof(self) weakSelf = self', '[weakSelf saveAndTest]'):
            self.assertIn(fragment, load)
        self.assertNotIn('WKWebView', CODE)

    def test_strict_sdk_26_compilation(self):
        sdk = Path(os.environ.get('IOS_SDK', Path.home() / '.ios-sdk/iPhoneOS26.5.sdk'))
        if not shutil.which('clang') or not sdk.is_dir():
            self.skipTest('clang/iPhoneOS SDK not installed; source contracts still run')
        command = ['clang', '-target', 'arm64-apple-ios26.0', '-isysroot', str(sdk),
                   '-F', str(sdk / 'System/Library/SubFrameworks'), '-fobjc-arc',
                   '-I', str(ROOT / 'src'), '-Wall', '-Wextra', '-Werror',
                   '-Wno-unused-parameter', '-Wno-nullability-completeness',
                   '-fsyntax-only', str(SOURCE)]
        result = subprocess.run(command, text=True, capture_output=True, timeout=180)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stderr, '')


if __name__ == '__main__':
    unittest.main()
