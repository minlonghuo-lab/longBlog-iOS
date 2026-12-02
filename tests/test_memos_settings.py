"""Source checks for the native account sheet and authenticated Settings routes."""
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


class AccountSettingsContracts(unittest.TestCase):
    def test_share_sheet_from_persistent_presenter(self):
        views = (ROOT / 'src/LBMemosViews.m').read_text()
        self.assertIn('LBPresentSettings(from);', views)
        for retired in ('configureBaseURL:', '_memosToken', '_memosBase', 'LBMemosConnection'):
            self.assertNotIn(retired, CODE + views)
        self.assertIn('from.tabBarController ?: from', CODE)
        self.assertIn('UISheetPresentationControllerDetent.largeDetent', CODE)
        self.assertIn('UIBarButtonSystemItemClose', method('viewDidLoad'))
        self.assertIn('dismissViewControllerAnimated:YES', method('close'))

    def test_signed_out_renders_profile_and_only_repairs_custom_gateway(self):
        refresh = method('refreshStatus')
        locked = refresh.split('if (!LBSettingsOwnerActive())', 1)[1].split('    return;', 1)[0]
        self.assertIn('[self profilePanel]', refresh)
        self.assertIn('LBDefaultOwnerGatewayOrigin', locked)
        self.assertIn('LBSettingsPageGateway', locked)
        for forbidden in ('folderDisplayName', 'LBAI.shared', 'openDevicesPressed', '站点与证书监控'):
            self.assertNotIn(forbidden, locked)
        profile = method('profilePanel')
        self.assertIn('active && auth.repository.length', profile)
        self.assertIn('使用 GitHub 统一登录', profile)
        self.assertIn('重新验证 GitHub 身份', profile)

    def test_detail_guard_locks_open_settings_and_clears_pending_results(self):
        detail = CODE.split('@implementation LBSettingsDetailViewController', 1)[1]
        auth_change = detail.split('- (void)authSessionDidChange:', 1)[1].split('- (UITextField *)field:', 1)[0]
        self.assertIn('LBSettingsOwnerActive()', auth_change)
        self.assertIn('_content.hidden = YES', auth_change)
        self.assertIn('popToRootViewControllerAnimated:NO', auth_change)
        self.assertIn('_requestGeneration++', auth_change)
        self.assertIn('LBDevicesViewController.class', method('authSessionDidChange'))

    def test_memos_check_requires_capability_and_shows_only_service_state(self):
        check = method('runConnectionCheck')
        branch = check.split('hasCapability:@"memos.owner"', 1)[1].split('hasCapability:@"github.publish"', 1)[0]
        self.assertEqual(check.count('[LBMemosClient.shared validate:'), 1)
        self.assertIn('dispatch_group_enter(group)', branch)
        self.assertIn('addResult(@"说说", user != nil && error == nil)', branch)
        self.assertIn('dispatch_group_leave(group)', check)
        self.assertIn('identityEra != LBAuthSession.shared.identityEra', check)
        self.assertNotIn('localizedDescription', check)
        self.assertNotIn('user[@', branch)

    def test_forms_save_separately_and_require_confirmation_on_dismissal(self):
        self.assertIn('UIControlEventEditingChanged', method('field'))
        self.assertIn('setDirty:YES', method('fieldEdited'))
        self.assertIn('self.navigationController.modalInPresentation = dirty', method('setDirty'))
        self.assertIn('popGesture.enabled = NO', method('setDirty'))
        self.assertIn('放弃未保存的修改', method('confirmDiscardAndDismissSheet'))
        self.assertIn('LBAuthSession normalizeHTTPSOrigin:', method('saveGateway'))
        self.assertIn('LBStore.siteURL = site', method('saveMonitoring'))
        self.assertIn('LBStore.certHosts = _hosts.text', method('saveMonitoring'))
        self.assertIn('LBAI.shared.apiKey = key', method('saveAI'))
        self.assertNotIn('removeDraft', CODE)
        for logging in ('NSLog(', 'printf(', 'os_log('):
            self.assertNotIn(logging, CODE)

    def test_native_scroll_respects_keyboard_without_floating_save_bar(self):
        for fragment in ('scroll.contentLayoutGuide', 'scroll.frameLayoutGuide', 'view.keyboardLayoutGuide.topAnchor',
                         'UIScrollViewKeyboardDismissModeInteractive', 'LBTheme glassWithTint:'):
            self.assertIn(fragment, CODE)
        self.assertIn('UIBarButtonItemStyleProminent target:self action:@selector(save)', method('addForm'))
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
