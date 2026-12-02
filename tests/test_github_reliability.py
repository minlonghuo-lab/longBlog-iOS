"""Guard the gateway-only article and site-config workflow without network access."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SITE = (ROOT / 'src/LBSite.m').read_text()
HEADER = (ROOT / 'src/LB.h').read_text()
AUTH = (ROOT / 'src/LBAuth.m').read_text()
GH = SITE[SITE.index('#pragma mark - GitHub'):SITE.index('#pragma mark - Site data cache')]


def source_between(source, begin, end):
    start = source.index(begin)
    return source[start:source.index(end, start + len(begin))]


class NativeGatewayContracts(unittest.TestCase):
    def test_repository_transport_is_gateway_only(self):
        for removed in ('github-token', 'api.github.com/repos/', '/git/refs/heads/',
                        'frozenToken', 'LBGitRequestTask', '- (void)putFile:', '- (void)deleteFile:'):
            self.assertNotIn(removed, GH)
            self.assertNotIn(removed, HEADER)
        for endpoint in ('/v1/site/head', '/v1/articles/file', '/v1/articles/snapshot',
                         '/v1/publishes', '/v1/publishes/%@/apply'):
            self.assertIn(endpoint, GH)
        self.assertIn('willPerformHTTPRedirection:', AUTH)
        self.assertIn('completionHandler(nil)', AUTH)

    def test_frozen_identity_cancels_old_operation(self):
        identity = source_between(GH, '- (BOOL)identityCurrent {', '- (NSString *)repository')
        for guard in ('[auth hasCapability:@"github.publish"]', 'auth.identityEra',
                      'auth.publishIdentityID', 'auth.repository.lowercaseString'):
            self.assertIn(guard, identity)
        for method, end in (('getArticleDataAtPath:', 'headCommit:'),
                            ('headCommit:', 'articleSnapshot:'),
                            ('articleSnapshot:', 'confirmPending:')):
            body = source_between(GH, '- (void)' + method, '- (void)' + end)
            self.assertEqual(body.count('[self identityCurrent]'), 2)

    def test_existing_checkpoint_requires_same_device_label_and_is_only_verified(self):
        identity = source_between(GH, '- (BOOL)matchesPendingIdentity:', '- (BOOL)configured {')
        self.assertIn('pending[@"credentialID"]', identity)
        self.assertIn('pending[@"repository"]', identity)
        self.assertIn('[LBKeychain get:@"github-credential-id"]', identity)
        self.assertIn('!pending[@"publishID"]', identity)
        self.assertNotIn('LBKeychain set:', GH)
        recovery = source_between(GH, '- (void)confirmPending:', '- (void)commitChanges:')
        self.assertIn('performGatewayJSON:@"GET"', recovery)
        self.assertIn('[self matchesPendingIdentity:pending]', recovery)
        self.assertIn('path:@"/v1/publishes/verify-legacy"', recovery)
        self.assertNotIn('/apply', recovery)
        self.assertNotIn('/prepare', recovery)

    def test_checkpoint_precedes_single_apply_and_ambiguity_preserves_pending(self):
        declaration = GH.index('@implementation LBGitCommitTask')
        task = GH[declaration:]
        checkpoint = source_between(task, 'NSDictionary *pending =', 'NSError *checkpointError')
        for key in ('repository', 'credentialID', 'base', 'commit', 'shas', 'publishID', 'operationID'):
            self.assertIn('@"' + key + '"', checkpoint)
        self.assertNotIn('@"token"', checkpoint)
        self.assertIn('if (self.prepared && !self.prepared(pending, &checkpointError))', task)
        self.assertLess(task.index('self.prepared(pending'), task.index('/apply'))
        self.assertEqual(task.count('/apply'), 1)
        self.assertIn('idempotent:NO', task)
        self.assertIn('status == 202', task)
        self.assertIn('confirmPending:pending', task)

    def test_compiled_pending_identity_rejects_account_changes(self):
        production = source_between(GH, '- (BOOL)identityCurrent {', '- (BOOL)configured {')
        fixture = r"""
#import <Foundation/Foundation.h>
static NSString *str(id value) { return [value isKindOfClass:NSString.class] ? value : @""; }
@interface LBAuthSession : NSObject
@property NSUInteger identityEra;
@property BOOL capability;
@property NSString *publishIdentityID, *repository;
+ (instancetype)shared;
- (BOOL)hasCapability:(NSString *)permission;
@end
@implementation LBAuthSession
+ (instancetype)shared { static LBAuthSession *auth; if (!auth) auth = [self new]; return auth; }
- (BOOL)hasCapability:(NSString *)permission { return self.capability && [permission isEqual:@"github.publish"]; }
@end
@interface LBStore : NSObject
+ (NSString *)repo;
@end
@implementation LBStore
+ (NSString *)repo { return @"fixture/repo"; }
@end
@interface LBKeychain : NSObject
+ (NSString *)get:(NSString *)label;
@end
@implementation LBKeychain
+ (NSString *)get:(NSString *)label { return [label isEqual:@"github-credential-id"] ? @"old-device-id" : nil; }
@end
@interface LBGitHub : NSObject
@property NSUInteger frozenIdentityEra;
@property NSString *frozenRepository, *credentialID;
- (instancetype)initWithRepository:(NSString *)repository;
@end
@implementation LBGitHub
- (instancetype)initWithRepository:(NSString *)repository {
    if ((self = [super init])) {
        self.frozenRepository = repository;
        self.frozenIdentityEra = LBAuthSession.shared.identityEra;
        self.credentialID = LBAuthSession.shared.publishIdentityID;
    }
    return self;
}
""" + production + r"""
@end
int main(void) {
    @autoreleasepool {
        LBAuthSession *auth = LBAuthSession.shared;
        auth.capability = YES; auth.identityEra = 1;
        auth.repository = @"fixture/repo"; auth.publishIdentityID = @"session-id";
        LBGitHub *git = [[LBGitHub alloc] initWithRepository:auth.repository];
        NSDictionary *modern = @{@"repository": auth.repository, @"publishID": @"pub_test", @"credentialID": @"session-id"};
        NSDictionary *old = @{@"repository": auth.repository, @"credentialID": @"old-device-id"};
        if (![git matchesPendingIdentity:modern] || ![git matchesPendingIdentity:old]) return 1;
        if ([git matchesPendingIdentity:@{@"repository": @"different/repo", @"credentialID": @"old-device-id"}]) return 2;
        if ([git matchesPendingIdentity:@{@"repository": auth.repository, @"publishID": @"pub_test", @"credentialID": @"old-device-id"}]) return 3;
        auth.identityEra++;
        if ([git matchesPendingIdentity:modern] || [git matchesPendingIdentity:old]) return 4;
        LBGitHub *next = [[LBGitHub alloc] initWithRepository:auth.repository];
        auth.capability = NO;
        if ([next matchesPendingIdentity:modern] || [next matchesPendingIdentity:old]) return 5;
    }
    return 0;
}
"""
        with tempfile.TemporaryDirectory(prefix='longblog-gateway-identity-') as directory:
            source = Path(directory) / 'fixture.m'
            binary = Path(directory) / 'fixture'
            source.write_text(fixture)
            res = subprocess.run(['clang', '-fobjc-arc', '-framework', 'Foundation', str(source), '-o', str(binary)],
                                 capture_output=True, text=True)
            self.assertEqual(res.returncode, 0, res.stderr)
            res = subprocess.run([str(binary)], capture_output=True, text=True)
            self.assertEqual(res.returncode, 0, res.stderr)

    @unittest.skipUnless(os.getenv('LB_GITHUB_STRICT_COMPILE') == '1', 'opt-in real iOS SDK strict compile')
    def test_sdk_compile_site_only(self):
        sdk = subprocess.check_output(['xcrun', '--sdk', 'iphoneos', '--show-sdk-path'], text=True).strip()
        p = subprocess.run(['xcrun', '--sdk', 'iphoneos', 'clang', '-target', 'arm64-apple-ios26.0',
            '-isysroot', sdk, '-fobjc-arc', '-fsyntax-only', '-Wall', '-Wextra', '-Werror',
            '-Wno-unused-parameter', '-Wno-nullability-completeness',
            str(ROOT / 'src/LBSite.m'), str(ROOT / 'src/LBConfig.m')], capture_output=True, text=True)
        self.assertEqual(p.returncode, 0, p.stderr)


if __name__ == '__main__':
    unittest.main()
