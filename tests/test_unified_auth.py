import hashlib
import base64
import json
import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def read_src(rel: str) -> str:
    return (ROOT / rel).read_text(encoding='utf-8')


class UnifiedAuthNativeLogicTests(unittest.TestCase):
    """Compiles and runs pure Objective-C PKCE, origin normalization, and callback validation helpers on macOS."""

    @classmethod
    def setUpClass(cls):
        cls.tmpdir = tempfile.TemporaryDirectory(prefix='lb-unified-auth-test-')
        harness_path = pathlib.Path(cls.tmpdir.name) / 'AuthHarness.m'
        bin_path = pathlib.Path(cls.tmpdir.name) / 'auth_harness'

        # Extract pure helper implementations from LBAuth.m to run deterministically on macOS Foundation
        lb_auth = read_src('src/LBAuth.m')
        c_funcs = lb_auth[lb_auth.index('static NSString *base64URLFromData'):lb_auth.index('@interface LBAuthNoRedirectDelegate')]
        class_methods = lb_auth[lb_auth.index('+ (NSString *)normalizeHTTPSOrigin:'):lb_auth.index('- (instancetype)init {')]
        cb_method = lb_auth[lb_auth.index('+ (BOOL)validateCallbackURL:'):lb_auth.index('- (void)signInFromViewController:')]

        harness_code = f"""
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>

static NSString *const LBAuthCallbackScheme = @"com.huowenlong.longblog.inbox.auth";
static NSString *const LBAuthErrorDomain = @"LBAuthError";
typedef NS_ENUM(NSInteger, LBAuthErrorCode) {{
  LBAuthErrorForbidden = 403,
  LBAuthErrorCancelled = 1001,
  LBAuthErrorInvalidCallback = 1002,
}};

static NSError *authErr(NSInteger code, NSString *msg) {{
  return [NSError errorWithDomain:LBAuthErrorDomain code:code userInfo:@{{ NSLocalizedDescriptionKey: msg ?: @"错误" }}];
}}

{c_funcs}

@interface LBAuthHarness : NSObject
+ (NSString *)normalizeHTTPSOrigin:(NSString *)raw;
+ (NSString *)pkceChallengeForVerifier:(NSString *)verifier;
+ (BOOL)validateCallbackURL:(NSURL *)callbackURL
              expectedState:(NSString *)expectedState
                       code:(NSString **)outCode
                      error:(NSError **)outError;
@end

@implementation LBAuthHarness
{class_methods}
{cb_method}
@end

int main(void) {{
  @autoreleasepool {{
    // 1. RFC 7636 Appendix B S256 test vector
    NSString *rfcVerifier = @"dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk";
    NSString *rfcChallenge = [LBAuthHarness pkceChallengeForVerifier:rfcVerifier];
    if (![rfcChallenge isEqualToString:@"E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"]) return 10;

    // 2. HTTPS origin normalization & rejection of path/query/userinfo/http
    if (![[LBAuthHarness normalizeHTTPSOrigin:@"HTTPS://Owner-API.SSAW.TOP:443/"] isEqualToString:@"https://owner-api.ssaw.top"]) return 11;
    if ([LBAuthHarness normalizeHTTPSOrigin:@"http://owner-api.ssaw.top"] != nil) return 12;
    if ([LBAuthHarness normalizeHTTPSOrigin:@"https://user:pass@owner-api.ssaw.top"] != nil) return 13;
    if ([LBAuthHarness normalizeHTTPSOrigin:@"https://owner-api.ssaw.top/v1"] != nil) return 14;
    if ([LBAuthHarness normalizeHTTPSOrigin:@"https://owner-api.ssaw.top?x=1"] != nil) return 15;

    // 3. Callback URL validation
    NSString *code = nil;
    NSError *err = nil;
    NSURL *good = [NSURL URLWithString:@"com.huowenlong.longblog.inbox.auth:/callback?code=exc_12345&state=st_abc"];
    if (![LBAuthHarness validateCallbackURL:good expectedState:@"st_abc" code:&code error:&err]) return 20;
    if (![code isEqualToString:@"exc_12345"]) return 21;

    // Wrong state rejected
    NSURL *badState = [NSURL URLWithString:@"com.huowenlong.longblog.inbox.auth:/callback?code=exc_12345&state=wrong"];
    if ([LBAuthHarness validateCallbackURL:badState expectedState:@"st_abc" code:&code error:&err]) return 22;
    if (err.code != LBAuthErrorInvalidCallback) return 23;

    // Wrong scheme rejected
    NSURL *badScheme = [NSURL URLWithString:@"https://owner-api.ssaw.top/callback?code=exc_12345&state=st_abc"];
    if ([LBAuthHarness validateCallbackURL:badScheme expectedState:@"st_abc" code:&code error:&err]) return 24;

    // Non-owner GitHub account rejected with 403
    NSURL *forbidden = [NSURL URLWithString:@"com.huowenlong.longblog.inbox.auth:/callback?error=owner_forbidden&state=st_abc"];
    if ([LBAuthHarness validateCallbackURL:forbidden expectedState:@"st_abc" code:&code error:&err]) return 25;
    if (err.code != LBAuthErrorForbidden) return 26;

    // Cancelled OAuth mapped to LBAuthErrorCancelled
    NSURL *denied = [NSURL URLWithString:@"com.huowenlong.longblog.inbox.auth:/callback?error=access_denied&state=st_abc"];
    if ([LBAuthHarness validateCallbackURL:denied expectedState:@"st_abc" code:&code error:&err]) return 27;
    if (err.code != LBAuthErrorCancelled) return 28;

    return 0;
  }}
}}
"""
        harness_path.write_text(harness_code, encoding='utf-8')
        subprocess.run(
            ['clang', '-fobjc-arc', '-framework', 'Foundation', '-framework', 'Security', str(harness_path), '-o', str(bin_path)],
            check=True,
        )
        cls.bin_path = bin_path

    @classmethod
    def tearDownClass(cls):
        cls.tmpdir.cleanup()

    def test_compiled_pkce_origin_and_callback_validation(self):
        proc = subprocess.run([str(self.bin_path)], capture_output=True, text=True)
        self.assertEqual(proc.returncode, 0, f'Harness failed with exit code {proc.returncode}: {proc.stderr}')

    def test_delayed_refresh_does_not_revoke_a_replacement_session_or_consume_its_waiters(self):
        auth = read_src('src/LBAuth.m')
        def slice_between(start, end):
            return auth[auth.index(start):auth.index(end)]
        with tempfile.TemporaryDirectory(prefix='lb-auth-race-') as tmp:
            tmp = pathlib.Path(tmp)
            (tmp / 'AuthSessionMethods.inc').write_text(
                slice_between('static NSError *authErr', 'static NSString *base64URLFromData')
                + slice_between('static NSError *parseGatewayHTTPError', '#pragma mark - ASWebAuthenticationSession')
                + slice_between('- (void)bumpIdentityEra', '- (void)cancelPendingSignIn')
                + slice_between('- (NSString *)currentImmediateAccessToken', '- (void)invalidateCachedChatTicketIfCurrent'),
                encoding='utf-8',
            )
            binary = tmp / 'race-fixture'
            subprocess.run(
                ['clang', '-fobjc-arc', '-Wno-nullability-completeness', '-framework', 'Foundation', '-I', str(tmp),
                 str(ROOT / 'tests/AuthSessionRaceFixtures.m'), '-o', str(binary)],
                check=True,
            )
            proc = subprocess.run([str(binary)], capture_output=True, text=True, timeout=5)
            self.assertEqual(proc.returncode, 0, proc.stderr)


class UnifiedAuthArchitectureContracts(unittest.TestCase):
    def test_project_yaml_declares_auth_url_scheme_and_framework(self):
        proj = read_src('project.yaml')
        self.assertIn('AuthenticationServices', proj)
        self.assertIn('com.huowenlong.longblog.inbox.auth', proj)
        self.assertIn('CFBundleURLSchemes:', proj)

    def test_atomic_keychain_session_and_stable_identity_era_on_refresh(self):
        auth = read_src('src/LBAuth.m')
        self.assertIn('unified-auth-session-v1', auth)
        self.assertIn('kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly', auth)
        self.assertIn('prefersEphemeralWebBrowserSession = NO', auth)

        # Refresh rotation updates accessToken/refreshToken atomically WITHOUT bumping identityEra
        refresh_start = auth.index('- (void)getValidAccessToken:')
        refresh_end = auth.index('- (void)invalidateCachedChatTicket')
        refresh_body = auth[refresh_start:refresh_end]
        self.assertIn('/v1/session/refresh', refresh_body)
        self.assertIn('[self saveBundleToKeychain:updated]', refresh_body)
        self.assertNotIn('[self bumpIdentityEra]', refresh_body)
        self.assertNotIn('clearSessionStateAndLockLocalCaches', refresh_body)

        # Ticket cache lives only in memory (_cachedChatTicket), never written to Keychain or NSUserDefaults
        ticket_start = auth.index('- (void)getValidChatTicket:')
        ticket_end = auth.index('#pragma mark - Gateway Requests')
        ticket_body = auth[ticket_start:ticket_end]
        self.assertIn('/v1/chat-ticket', ticket_body)
        self.assertNotIn('saveBundleToKeychain', ticket_body)
        self.assertNotIn('standardUserDefaults', ticket_body)

    def test_gateway_switch_and_signout_isolate_private_state_without_deleting_local_files(self):
        auth = read_src('src/LBAuth.m')
        clear_start = auth.index('- (void)clearSessionStateAndLockLocalCaches')
        clear_end = auth.index('- (void)signOutLocally')
        clear_body = auth[clear_start:clear_end]
        self.assertIn('[self deleteBundleFromKeychain]', clear_body)
        self.assertIn('[self bumpIdentityEra]', clear_body)
        self.assertIn('[LBMemosClient.shared reset]', clear_body)
        self.assertIn('[LBSync.shared resetBaseline]', clear_body)
        self.assertIn('[LBSiteData.shared resetConnection]', clear_body)
        # Never deletes user's Markdown articles or drafts
        self.assertNotIn('removeItemAtURL:', clear_body)
        self.assertNotIn('removeItemAtPath:', clear_body)

    def test_memos_separates_logical_base_from_transport_base_and_guards_outbox_replay(self):
        client = read_src('src/LBMemosClient.m')
        self.assertIn('- (NSString *)transportBaseURL', client)
        self.assertIn('LBAuthSession.shared.memosTransportBase', client)
        self.assertIn('loadSubjectBindingForBase:base subject:LBAuthSession.shared.subject', client)

        media = read_src('src/LBMemoMedia.m')
        self.assertIn('[LBMemosClient.shared resolveBearerToken:', media)

        outbox = read_src('src/LBMemosOutbox.m')
        self.assertIn('job.state == LBMemoOutboxStatePublishing', outbox)
        self.assertIn('job.state = LBMemoOutboxStateUnknownOutcome', outbox)

    def test_transactional_publish_persists_checkpoint_before_apply_and_handles_202_unknown(self):
        site = read_src('src/LBSite.m')
        unified = site[site.index('- (void)startUnified {'):site.index('#pragma mark - Site data cache')]
        prep_idx = unified.index('/prepare')
        ckpt_idx = unified.index('self.prepared(pending, &checkpointError)')
        apply_idx = unified.index('/apply')
        self.assertLess(prep_idx, ckpt_idx)
        self.assertLess(ckpt_idx, apply_idx)
        self.assertIn('status == 202', unified)
        self.assertIn('confirmPending:pending', unified)

    def test_terminal_api_uses_short_lived_ticket_and_never_logs_secrets(self):
        api = read_src('src/LBAPI.m')
        self.assertIn('getValidChatTicket:', api)
        self.assertIn('invalidateCachedChatTicket', api)
        for src_file in ('src/LBAuth.m', 'src/LBAPI.m', 'src/LBMemosClient.m', 'src/LBSite.m', 'src/LBSettings.m'):
            content = read_src(src_file)
            self.assertNotIn('NSLog(', content, f'Unexpected NSLog in {src_file}')

    def test_fresh_device_exposes_direct_github_login(self):
        settings = read_src('src/LBSettings.m')
        self.assertIn('if (![LBAuthSession.shared.gatewayOrigin isEqualToString:LBDefaultOwnerGatewayOrigin])', settings)
        self.assertIn('使用 GitHub 统一登录', settings)
        self.assertIn('signInFromViewController:', settings)
        credentials = ('owner-key', 'github-token', 'memos-token', 'legacyFallbackEnabled')
        for source in ('LBAuth.m', 'LBAuth.h', 'LBAPI.m', 'LBSettings.m', 'LBSite.m', 'LBConfig.m', 'LBMemosClient.m', 'LBMemosViews.m'):
            code = read_src(f'src/{source}')
            for name in credentials:
                self.assertNotIn(name, code, f'Old credential path in {source}')

        for view_file in ('src/LBDashboard.m', 'src/LBInbox.m', 'src/LBContent.m', 'src/LBMemosTimeline.m', 'src/LBConfig.m'):
            code = read_src(view_file)
            self.assertIn('使用 GitHub 统一登录', code, f'Missing unified login button in {view_file}')
            self.assertIn('LBStartUnifiedSignIn(', code, f'Missing direct sign-in trigger in {view_file}')
            self.assertIn('_navHeaderView.translatesAutoresizingMaskIntoConstraints = NO;', code, f'Missing Auto Layout header sizing in {view_file}')
            self.assertIn('[_navHeaderView.heightAnchor constraintGreaterThanOrEqualToConstant:40]', code, f'Missing header height floor in {view_file}')

    def test_unauthenticated_tabs_hide_all_information_and_prevent_notice_overlap(self):
        dash = read_src('src/LBDashboard.m')
        for hidden_view in ('_heroCard.hidden = !authed;', '_statsRowTop.hidden = !authed;',
                            '_statsRowBottom.hidden = !authed;', '_deployHeader.hidden = !authed;',
                            '_deployCard.hidden = !authed;', '_certHeader.hidden = !authed;',
                            '_certCard.hidden = !authed;'):
            self.assertIn(hidden_view, dash)

        inbox = read_src('src/LBInbox.m')
        self.assertIn('if (configured) _displaySessions = [s.sessions copy];', inbox)
        self.assertIn('else _displaySessions = @[];', inbox)
        self.assertIn('NSString *status = !configured ? nil', inbox)
        self.assertNotIn('_statusPill', inbox)

        content = read_src('src/LBContent.m')
        self.assertIn('NSArray *all = configured ? (_articles ?: @[]) : @[];', content)

        memos = read_src('src/LBMemosTimeline.m')
        self.assertIn('if (!configured && _rows.count) _rows = @[];', memos)
        self.assertIn('BOOL showOutbox = configured && [_state isEqualToString:@"NORMAL"]', memos)

        cfg = read_src('src/LBConfig.m')
        self.assertIn('_sections = (configured && _file) ? [_file sections] : @[];', cfg)


if __name__ == '__main__':
    unittest.main()
