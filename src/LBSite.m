#import "LB.h"
#import "LBAuth.h"
#import "LBMdStore.h"
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>

static NSDictionary *dict(id v) { return [v isKindOfClass:NSDictionary.class] ? v : nil; }
static NSString *str(id v) { return [v isKindOfClass:NSString.class] ? v : @""; }
static NSNumber *num(id v) { return [v isKindOfClass:NSNumber.class] ? v : @0; }

NSString *const LBSiteDataDidChange = @"LBSiteDataDidChange";

#pragma mark - Keychain
@implementation LBKeychain
+ (NSDictionary *)query:(NSString *)account {
  return @{ (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrService : @"com.huowenlong.longblog.inbox",
            (__bridge id)kSecAttrAccount : account };
}
+ (NSString *)get:(NSString *)account {
  NSMutableDictionary *q = [[self query:account] mutableCopy];
  q[(__bridge id)kSecReturnData] = @YES;
  q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
  CFTypeRef out = NULL;
  if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &out) != errSecSuccess || !out) return nil;
  return [[NSString alloc] initWithData:(__bridge_transfer NSData *)out encoding:NSUTF8StringEncoding];
}
+ (void)set:(NSString *)value account:(NSString *)account {
  NSString *t = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if ([[self get:account] ?: @"" isEqualToString:t ?: @""]) return;
  if (!t.length) { SecItemDelete((__bridge CFDictionaryRef)[self query:account]); return; }
  NSDictionary *update = @{ (__bridge id)kSecValueData : [t dataUsingEncoding:NSUTF8StringEncoding] };
  OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)[self query:account], (__bridge CFDictionaryRef)update);
  if (status != errSecItemNotFound) return;
  NSMutableDictionary *q = [[self query:account] mutableCopy];
  q[(__bridge id)kSecValueData] = [t dataUsingEncoding:NSUTF8StringEncoding];
  q[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
  SecItemAdd((__bridge CFDictionaryRef)q, NULL);
}
@end

#pragma mark - Preferences
@implementation LBStore
static NSString *pref(NSString *k, NSString *fallback) {
  NSString *v = [NSUserDefaults.standardUserDefaults stringForKey:k];
  return v.length ? v : fallback;
}
static void setPref(NSString *k, NSString *v) {
  NSString *t = [v stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  while ([t hasSuffix:@"/"]) t = [t substringToIndex:t.length - 1];
  if (t.length) [NSUserDefaults.standardUserDefaults setObject:t forKey:k];
  else [NSUserDefaults.standardUserDefaults removeObjectForKey:k];
}
+ (NSString *)siteURL { return pref(@"LBSiteURL", @"https://huowenlong.com"); }
+ (void)setSiteURL:(NSString *)v { setPref(@"LBSiteURL", v); }
+ (NSString *)repo { return pref(@"LBRepo", @"minlonghuo-lab/longBlog"); }
+ (void)setRepo:(NSString *)v { setPref(@"LBRepo", v); }
+ (NSArray<NSString *> *)certHosts {
  NSString *raw = pref(@"LBCertHosts", @"huowenlong.com, shuoshuo.huowenlong.com, shuoshuo.ssaw.top");
  NSMutableArray *out = [NSMutableArray array];
  for (NSString *p in [raw componentsSeparatedByString:@","]) {
    NSString *h = [p stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (h.length && ![out containsObject:h]) [out addObject:h];
  }
  return out;
}
+ (void)setCertHosts:(NSString *)v { setPref(@"LBCertHosts", v); }
@end

#pragma mark - HTTP
@interface LBCertProbe : NSObject <NSURLSessionDelegate, NSURLSessionTaskDelegate>
@property (nonatomic, strong) NSDate *expiry;
@end
@implementation LBCertProbe
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))completion {
  completion(nil); // Measure this host's certificate, not the redirect destination.
}
- (void)URLSession:(NSURLSession *)s didReceiveChallenge:(NSURLAuthenticationChallenge *)c
 completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))done {
  SecTrustRef trust = c.protectionSpace.serverTrust;
  if (trust && [c.protectionSpace.authenticationMethod isEqualToString:NSURLAuthenticationMethodServerTrust]) {
    CFArrayRef chain = SecTrustCopyCertificateChain(trust);
    if (chain && CFArrayGetCount(chain) > 0) {
      SecCertificateRef leaf = (SecCertificateRef)CFArrayGetValueAtIndex(chain, 0);
      CFDateRef d = SecCertificateCopyNotValidAfterDate(leaf);
      if (d) self.expiry = (__bridge_transfer NSDate *)d;
    }
    if (chain) CFRelease(chain);
  }
  // Read the date only; let the system evaluate trust normally.
  done(NSURLSessionAuthChallengePerformDefaultHandling, nil);
}
@end

@implementation LBHTTP
static NSURLSession *sharedSession(void) {
  static NSURLSession *s; static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    c.timeoutIntervalForRequest = 20;
    c.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    s = [NSURLSession sessionWithConfiguration:c];
  });
  return s;
}
static NSError *httpErr(NSInteger code, NSString *msg) {
  return [NSError errorWithDomain:@"LBHTTP" code:code userInfo:@{ NSLocalizedDescriptionKey : msg }];
}
+ (void)JSON:(NSString *)method url:(NSURL *)url headers:(NSDictionary *)headers body:(NSDictionary *)body
        done:(void (^)(id, NSInteger, NSError *))done {
  void (^finish)(id, NSInteger, NSError *) = ^(id j, NSInteger st, NSError *e) {
    dispatch_async(dispatch_get_main_queue(), ^{ done(j, st, e); });
  };
  if (!url || ![url.scheme isEqualToString:@"https"]) return finish(nil, 0, httpErr(400, @"地址必须是 HTTPS"));
  NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:url];
  r.HTTPMethod = method;
  r.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
  [headers enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) { [r setValue:v forHTTPHeaderField:k]; }];
  if (body) {
    r.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    [r setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
  }
  [[sharedSession() dataTaskWithRequest:r completionHandler:^(NSData *data, NSURLResponse *resp, NSError *error) {
    if (error) return finish(nil, 0, httpErr(-1, @"网络不可用"));
    NSInteger st = [(NSHTTPURLResponse *)resp statusCode];
    id j = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (st < 200 || st >= 300) {
      NSString *m = [j isKindOfClass:NSDictionary.class] && [j[@"message"] isKindOfClass:NSString.class] ? j[@"message"] : nil;
      return finish(j, st, httpErr(st, m ? [NSString stringWithFormat:@"%@（%ld）", m, (long)st] : [NSString stringWithFormat:@"请求失败（%ld）", (long)st]));
    }
    if (!j) return finish(nil, st, httpErr(st, @"返回内容不是 JSON"));
    finish(j, st, nil);
  }] resume];
}
+ (void)certificateExpiry:(NSString *)host done:(void (^)(NSDate *, NSError *))done {
  LBCertProbe *probe = [LBCertProbe new];
  NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
  c.timeoutIntervalForRequest = 12;
  c.timeoutIntervalForResource = 15;
  c.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
  NSURLSession *s = [NSURLSession sessionWithConfiguration:c delegate:probe delegateQueue:nil];
  NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"https://%@/", host]]];
  r.HTTPMethod = @"HEAD";
  [[s dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
    NSDate *exp = probe.expiry;
    [s finishTasksAndInvalidate];
    dispatch_async(dispatch_get_main_queue(), ^{
      if (exp && !e) done(exp, nil);
      else done(nil, httpErr(-1, e ? @"无法建立 HTTPS 连接" : @"未读到证书"));
    });
  }] resume];
}
+ (void)image:(NSURL *)url done:(void (^)(UIImage *))done {
  static NSCache *cache; static dispatch_once_t once;
  dispatch_once(&once, ^{ cache = [NSCache new]; cache.countLimit = 120; });
  if (!url) return done(nil);
  UIImage *hit = [cache objectForKey:url];
  if (hit) return done(hit);
  [[sharedSession() dataTaskWithURL:url completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
    UIImage *img = d ? [UIImage imageWithData:d] : nil;
    if (img) [cache setObject:img forKey:url];
    dispatch_async(dispatch_get_main_queue(), ^{ done(img); });
  }] resume];
}
@end

#pragma mark - GitHub
static BOOL GHSafePath(NSString *path) {
  if (![path isKindOfClass:NSString.class] || !path.length || [path hasPrefix:@"/"] || [path containsString:@"\\"] || [path containsString:@"%"] || [path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return NO;
  for (NSString *part in [path componentsSeparatedByString:@"/"])
    if (!part.length || [part isEqual:@"."] || [part isEqual:@".."]) return NO;
  return YES;
}
static BOOL GHSHA(NSString *sha) {
  return [sha isKindOfClass:NSString.class] && sha.length == 40 && [sha rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet]].location == NSNotFound;
}
static NSString *GHBlobSHA(NSData *data) {
  NSString *header = [NSString stringWithFormat:@"blob %lu", (unsigned long)data.length];
  NSMutableData *object = [[header dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
  unsigned char zero = 0; [object appendBytes:&zero length:1]; [object appendData:data];
  unsigned char digest[CC_SHA1_DIGEST_LENGTH]; CC_SHA1(object.bytes, (CC_LONG)object.length, digest);
  NSMutableString *sha = [NSMutableString string];
  for (NSUInteger i = 0; i < sizeof(digest); i++) [sha appendFormat:@"%02x", digest[i]];
  return sha;
}
static NSString *GHSHA256Hex(NSData *data) {
  unsigned char digest[CC_SHA256_DIGEST_LENGTH];
  CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
  NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
  for (NSUInteger i = 0; i < sizeof(digest); i++) [hex appendFormat:@"%02x", digest[i]];
  return hex;
}
@interface LBGitHub ()
@property (nonatomic, copy) NSString *frozenRepository;
@property (nonatomic) NSUInteger frozenIdentityEra;
@property (nonatomic, copy) NSString *credentialID;
- (BOOL)identityCurrent;
@end
@interface LBGitCommitTask : NSObject
@property (nonatomic, strong) LBGitHub *github;
@property (nonatomic, copy) NSDictionary *changes, *snapshot;
@property (nonatomic, copy) NSString *message;
@property (nonatomic, copy) void (^done)(NSDictionary *, NSError *);
@property (nonatomic, copy) BOOL (^prepared)(NSDictionary *, NSError **);
@property (nonatomic, strong) NSArray *paths;
@property (nonatomic, strong) NSMutableDictionary *shas;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSData *> *itemPayloads;
@property (nonatomic, strong) NSArray<NSDictionary *> *pendingUploadItems;
@property (nonatomic, copy) NSString *publishID;
@property (nonatomic, copy) NSString *operationID;
@property (nonatomic) NSUInteger uploadIndex;
- (void)startUnified;
@end
@implementation LBGitHub
+ (instancetype)shared {
  static LBGitHub *g; static dispatch_once_t once;
  dispatch_once(&once, ^{ g = [LBGitHub new]; }); return g;
}
- (instancetype)initWithRepository:(NSString *)repository {
  if ((self = [super init])) {
    _frozenRepository = [repository copy];
    _frozenIdentityEra = LBAuthSession.shared.identityEra;
    _credentialID = [LBAuthSession.shared.publishIdentityID copy] ?: @"";
  }
  return self;
}
- (BOOL)identityCurrent {
  LBAuthSession *auth = LBAuthSession.shared;
  return [auth hasCapability:@"github.publish"] &&
      self.frozenIdentityEra == auth.identityEra &&
      [self.credentialID isEqualToString:auth.publishIdentityID ?: @""] &&
      [self.frozenRepository.lowercaseString isEqualToString:auth.repository.lowercaseString];
}
- (NSString *)repository {
  return self.frozenRepository ?: LBAuthSession.shared.repository ?: LBStore.repo;
}
- (BOOL)matchesPendingIdentity:(NSDictionary *)pending {
  if (!self.frozenRepository) return [[[LBGitHub alloc] initWithRepository:self.repository] matchesPendingIdentity:pending];
  NSString *identity = str(pending[@"credentialID"]);
  if (![self identityCurrent] || !identity.length || ![str(pending[@"repository"]).lowercaseString isEqual:self.repository.lowercaseString]) {
    return NO;
  }
  if ([identity isEqualToString:self.credentialID]) return YES;
  // A pre-upgrade checkpoint can be checked read-only for this device and repository.
  NSString *previousDeviceID = [LBKeychain get:@"github-credential-id"];
  return !pending[@"publishID"] && previousDeviceID.length > 0 && [identity isEqualToString:previousDeviceID];
}
- (BOOL)configured {
  return self.frozenRepository ? [self identityCurrent] : [LBAuthSession.shared hasCapability:@"github.publish"];
}
- (void)getArticleDataAtPath:(NSString *)path head:(NSString *)head expectedSHA:(NSString *)expectedSHA done:(void (^)(NSData *, NSString *, NSError *))done {
  if (!GHSafePath(path) || !GHSHA(head)) return done(nil, nil, httpErr(400, @"读取需要安全路径与固定提交 SHA"));
  if (!self.frozenRepository) { [[[LBGitHub alloc] initWithRepository:self.repository] getArticleDataAtPath:path head:head expectedSHA:expectedSHA done:done]; return; }
  if (![self identityCurrent]) return done(nil, nil, httpErr(-999, @"站长账号或仓库已变更，操作已停止"));

  [LBAuthSession.shared performGatewayRaw:@"GET"
                                     path:@"/v1/articles/file"
                                    query:@{ @"head": head, @"path": path }
                                     body:nil
                              contentType:nil
                               idempotent:YES
                                  timeout:60.0
                               completion:^(NSData *data, NSHTTPURLResponse *http, NSError *error) {
    if (![self identityCurrent]) return done(nil, nil, httpErr(-999, @"站长账号或仓库已变更，操作已停止"));
    if (error) return done(nil, nil, error);
    NSString *headerSha = [http valueForHTTPHeaderField:@"X-LongBlog-Blob-SHA"] ?: @"";
    NSString *computedSha = data ? GHBlobSHA(data) : @"";
    if (!data || !GHSHA(computedSha) || (headerSha.length && ![headerSha isEqualToString:computedSha]) ||
        (expectedSHA.length && ![expectedSHA isEqualToString:computedSha])) {
      return done(nil, nil, httpErr(500, @"网关返回的文件内容摘要校验不匹配"));
    }
    done(data, computedSha, nil);
  }];
}
- (void)headCommit:(void (^)(NSDictionary *, NSError *))done {
  if (!self.frozenRepository) { [[[LBGitHub alloc] initWithRepository:self.repository] headCommit:done]; return; }
  if (![self identityCurrent]) return done(nil, httpErr(-999, @"站长账号或仓库已变更，操作已停止"));
  [LBAuthSession.shared performGatewayJSON:@"GET" path:@"/v1/site/head" query:nil body:nil idempotent:YES completion:^(NSDictionary *headResp, NSInteger st, NSError *e) {
    (void)st;
    if (![self identityCurrent]) return done(nil, httpErr(-999, @"站长账号或仓库已变更，操作已停止"));
    if (e) return done(nil, e);
    if (!GHSHA(headResp[@"sha"]) || !GHSHA(headResp[@"treeSHA"])) return done(nil, httpErr(500, @"提交信息异常"));
    done(@{@"sha":headResp[@"sha"], @"treeSHA":headResp[@"treeSHA"], @"message":str(headResp[@"message"]), @"date":str(headResp[@"date"]), @"url":str(headResp[@"url"])}, nil);
  }];
}
- (void)articleSnapshot:(void (^)(NSDictionary *, NSError *))done {
  if (!self.frozenRepository) { [[[LBGitHub alloc] initWithRepository:self.repository] articleSnapshot:done]; return; }
  if (![self identityCurrent]) return done(nil, httpErr(-999, @"站长账号或仓库已变更，操作已停止"));
  [LBAuthSession.shared performGatewayJSON:@"GET" path:@"/v1/articles/snapshot" query:nil body:nil idempotent:YES completion:^(NSDictionary *j, NSInteger st, NSError *e) {
    (void)st;
    if (![self identityCurrent]) return done(nil, httpErr(-999, @"站长账号或仓库已变更，操作已停止"));
    if (e) return done(nil, e);
    if (!GHSHA(j[@"head"]) || !GHSHA(j[@"treeSHA"]) || ![j[@"files"] isKindOfClass:NSDictionary.class]) {
      return done(nil, httpErr(500, @"文章快照响应格式异常"));
    }
    NSMutableDictionary *files = [NSMutableDictionary dictionary];
    for (NSString *path in j[@"files"]) {
      NSDictionary *entry = dict(j[@"files"][path]);
      if (!entry || !GHSafePath(path) || !GHSHA(entry[@"sha"])) return done(nil, httpErr(400, @"文章快照包含不安全路径"));
      files[path] = entry;
    }
    done(@{@"head":j[@"head"], @"treeSHA":j[@"treeSHA"], @"files":files}, nil);
  }];
}
- (void)confirmPending:(NSDictionary *)pending done:(void (^)(NSDictionary *, NSError *))done {
  if (!self.frozenRepository) { [[[LBGitHub alloc] initWithRepository:self.repository] confirmPending:pending done:done]; return; }
  if (![self identityCurrent]) return done(nil, httpErr(-999, @"站长账号或仓库已变更，操作已停止"));
  NSString *commit = str(pending[@"commit"]), *base = str(pending[@"base"]);
  if (!GHSHA(commit) || !GHSHA(base)) return done(nil, httpErr(400, @"无效恢复提交 SHA"));

  NSString *pubId = str(pending[@"publishID"]);
  if (pubId.length) {
    NSString *enc = [pubId stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
    [LBAuthSession.shared performGatewayJSON:@"GET" path:[@"/v1/publishes/" stringByAppendingString:enc ?: pubId] query:nil body:nil idempotent:YES completion:^(NSDictionary *j, NSInteger st, NSError *e) {
      (void)st;
      if (![self identityCurrent]) return done(nil, httpErr(-999, @"站长账号或仓库已变更，操作已停止"));
      if (e) return done(nil, (e.code == 401 || e.code == 403 || e.code == 5031 || e.code == -999) ? e : httpErr(-2, @"提交结果仍未知；已保留恢复记录，请稍后核对"));
      NSString *status = str(j[@"status"]);
      NSString *head = str(j[@"head"]);
      if ([status isEqualToString:@"applied"]) return done(@{@"state": @"applied", @"head": head}, nil);
      if ([status isEqualToString:@"conflict"]) return done(@{@"state": @"conflict", @"head": head}, nil);
      done(@{@"state": @"unchanged", @"head": head}, nil);
    }];
    return;
  }
  if (![self matchesPendingIdentity:pending]) {
    return done(nil, httpErr(-999, @"恢复记录与当前设备或仓库不匹配"));
  }
  // The gateway checks ancestry for checkpoints created before unified login.
  [LBAuthSession.shared performGatewayJSON:@"POST"
                                      path:@"/v1/publishes/verify-legacy"
                                     query:nil
                                      body:@{ @"base_head": base, @"target_commit": commit, @"repository": self.repository }
                                idempotent:YES
                                completion:^(NSDictionary *j, NSInteger st, NSError *e) {
    (void)st;
    if (![self identityCurrent]) return done(nil, httpErr(-999, @"站长账号或仓库已变更，操作已停止"));
    if (e) return done(nil, (e.code == 401 || e.code == 403 || e.code == 5031 || e.code == -999) ? e : httpErr(-2, @"提交结果仍未知；已保留恢复记录，请稍后核对"));
    NSString *state = str(j[@"state"]);
    NSString *head = str(j[@"head"]);
    if ([state isEqualToString:@"applied"]) return done(@{@"state": @"applied", @"head": head}, nil);
    if ([state isEqualToString:@"conflict"]) return done(@{@"state": @"conflict", @"head": head}, nil);
    done(@{@"state": @"unchanged", @"head": head}, nil);
  }];
}
- (void)commitChanges:(NSDictionary<NSString *,id> *)changes snapshot:(NSDictionary *)snapshot message:(NSString *)message done:(void (^)(NSDictionary *, NSError *))done {
  [self commitChanges:changes snapshot:snapshot message:message prepared:nil done:done];
}
- (void)commitChanges:(NSDictionary<NSString *,id> *)changes snapshot:(NSDictionary *)snapshot message:(NSString *)message prepared:(BOOL (^)(NSDictionary *, NSError **))prepared done:(void (^)(NSDictionary *, NSError *))done {
  if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self commitChanges:changes snapshot:snapshot message:message prepared:prepared done:done]; }); return; }
  LBGitCommitTask *task = [LBGitCommitTask new]; task.github = self.frozenRepository ? self : [[LBGitHub alloc] initWithRepository:self.repository];
  task.changes = changes; task.snapshot = snapshot; task.message = message; task.done = done; task.prepared = prepared;
  task.paths = [[changes allKeys] sortedArrayUsingSelector:@selector(compare:)]; task.shas = [NSMutableDictionary dictionary];
  if (!GHSHA(snapshot[@"head"]) || !GHSHA(snapshot[@"treeSHA"]) || !changes.count) return done(nil, httpErr(400, @"缺少提交基线或变更"));
  for (NSString *path in task.paths) {
    if (!GHSafePath(path) || (![path hasPrefix:@"content/posts/"] && ![path hasPrefix:@"public/assets/"]) || (![changes[path] isKindOfClass:NSData.class] && changes[path] != NSNull.null)) return done(nil, httpErr(400, @"提交路径或数据不安全"));
  }
  [task startUnified];
}
- (void)publishSiteConfigChanges:(NSDictionary *)changes baseHead:(NSString *)baseHead baseBlob:(NSString *)baseBlob message:(NSString *)message done:(void (^)(NSString *, NSError *))done {
  if (!NSThread.isMainThread) {
    dispatch_async(dispatch_get_main_queue(), ^{ [self publishSiteConfigChanges:changes baseHead:baseHead baseBlob:baseBlob message:message done:done]; });
    return;
  }
  if (!self.frozenRepository) {
    [[[LBGitHub alloc] initWithRepository:self.repository] publishSiteConfigChanges:changes baseHead:baseHead baseBlob:baseBlob message:message done:done];
    return;
  }
  if (![self identityCurrent]) return done(nil, httpErr(-999, @"站长账号或仓库已变更，操作已停止"));
  if (!GHSHA(baseHead) || !GHSHA(baseBlob)) return done(nil, httpErr(400, @"缺少有效的站点配置基线 SHA"));

  NSString *opId = [NSString stringWithFormat:@"cfg_%@", [NSUUID.UUID.UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""].lowercaseString];
  NSDictionary *createBody = @{
    @"operation_id": opId,
    @"kind": @"config",
    @"base_head": baseHead,
    @"base_blob": baseBlob,
    @"message": message.length ? message : @"chore: 通过站长 App 更新站点配置",
    @"changes": changes ?: @{},
  };
  [LBAuthSession.shared performGatewayJSON:@"POST" path:@"/v1/publishes" query:nil body:createBody idempotent:YES completion:^(NSDictionary *created, NSInteger st1, NSError *e1) {
    (void)st1;
    if (![self identityCurrent]) return done(nil, httpErr(-999, @"站长账号或仓库已变更，操作已停止"));
    if (e1) return done(nil, e1);
    NSString *publishId = str(created[@"publish_id"]);
    if (!publishId.length) return done(nil, httpErr(500, @"网关未返回配置发布事务 ID"));
    NSString *encPub = [publishId stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet] ?: publishId;

    [LBAuthSession.shared performGatewayJSON:@"POST"
                                        path:[NSString stringWithFormat:@"/v1/publishes/%@/prepare", encPub]
                                       query:nil
                                        body:@{}
                                  idempotent:YES
                                  completion:^(NSDictionary *prep, NSInteger st2, NSError *e2) {
      (void)st2;
      if (![self identityCurrent]) return done(nil, httpErr(-999, @"站长账号或仓库已变更，操作已停止"));
      if (e2) return done(nil, e2);
      NSString *targetCommit = str(prep[@"target_commit"]);
      if (!GHSHA(targetCommit)) return done(nil, httpErr(500, @"网关未返回有效目标提交 SHA"));

      NSData *emptyJSON = [NSJSONSerialization dataWithJSONObject:@{} options:0 error:nil];
      [LBAuthSession.shared performGatewayRaw:@"POST"
                                         path:[NSString stringWithFormat:@"/v1/publishes/%@/apply", encPub]
                                        query:nil
                                         body:emptyJSON
                                  contentType:@"application/json"
                                   idempotent:NO
                                      timeout:30.0
                                   completion:^(NSData *applyData, NSHTTPURLResponse *http, NSError *applyErr) {
        if (![self identityCurrent]) return done(nil, httpErr(-999, @"站长账号或仓库已变更，操作已停止"));
        NSInteger status = http.statusCode;
        NSDictionary *applyJSON = applyData.length ? dict([NSJSONSerialization JSONObjectWithData:applyData options:0 error:nil]) : nil;
        if (!applyErr && status == 200 && [str(applyJSON[@"status"]) isEqualToString:@"applied"]) {
          return done(targetCommit, nil);
        }
        if (!applyErr && status == 202) {
          return done(nil, httpErr(-2, @"配置提交结果暂未确认，请稍后刷新查看远端状态，切勿重复提交"));
        }
        if (applyErr && (status == 401 || status == 403 || status == 409 || status == 422 || applyErr.code == 5031 || applyErr.code == 5032 || applyErr.code == -999)) {
          return done(nil, applyErr);
        }
        [self confirmPending:@{ @"commit": targetCommit, @"base": baseHead, @"publishID": publishId } done:^(NSDictionary *conf, NSError *ce) {
          if (ce) return done(nil, ce);
          if ([conf[@"state"] isEqualToString:@"applied"]) return done(targetCommit, nil);
          if ([conf[@"state"] isEqualToString:@"conflict"]) return done(nil, httpErr(409, @"远端分支已变化且未包含本次配置修改；请重新刷新后再试"));
          done(nil, httpErr(-2, @"分支尚未显示本次配置提交，结果仍未知；请稍后刷新确认"));
        }];
      }];
    }];
  }];
}
@end
@implementation LBGitCommitTask
- (void)finish:(NSDictionary *)result error:(NSError *)error { void (^callback)(NSDictionary *, NSError *) = self.done; self.done = nil; self.prepared = nil; if (callback) callback(result, error); }
- (void)startUnified {
  if (![self.github identityCurrent]) return [self finish:nil error:httpErr(-999, @"站长账号或仓库已变更，操作已停止")];
  self.operationID = [NSString stringWithFormat:@"ios_%@", [NSUUID.UUID.UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""].lowercaseString];
  self.itemPayloads = [NSMutableDictionary dictionary];
  NSDictionary *snapFiles = dict(self.snapshot[@"files"]) ?: @{};
  NSMutableArray *items = [NSMutableArray arrayWithCapacity:self.paths.count];
  for (NSUInteger idx = 0; idx < self.paths.count; idx++) {
    NSString *path = self.paths[idx];
    NSString *itemId = [NSString stringWithFormat:@"item_%lu", (unsigned long)idx];
    NSDictionary *snapEntry = dict(snapFiles[path]);
    NSString *oldSha = str(snapEntry[@"sha"]);
    id expectedOld = GHSHA(oldSha) ? oldSha : NSNull.null;
    id val = self.changes[path];
    if (val == NSNull.null) {
      [items addObject:@{
        @"item_id": itemId,
        @"path": path,
        @"action": @"delete",
        @"expected_old_blob": expectedOld,
      }];
    } else {
      NSData *data = (NSData *)val;
      self.shas[path] = GHBlobSHA(data);
      self.itemPayloads[itemId] = data;
      [items addObject:@{
        @"item_id": itemId,
        @"path": path,
        @"action": @"upsert",
        @"expected_old_blob": expectedOld,
        @"size": @(data.length),
        @"sha256": GHSHA256Hex(data),
      }];
    }
  }
  NSDictionary *body = @{
    @"operation_id": self.operationID,
    @"kind": @"articles",
    @"base_head": self.snapshot[@"head"],
    @"message": self.message ?: @"content: 更新博客文章",
    @"items": items,
  };
  [LBAuthSession.shared performGatewayJSON:@"POST" path:@"/v1/publishes" query:nil body:body idempotent:YES completion:^(NSDictionary *created, NSInteger st, NSError *e) {
    (void)st;
    if (![self.github identityCurrent]) return [self finish:nil error:httpErr(-999, @"站长账号或仓库已变更，操作已停止")];
    if (e) return [self finish:nil error:e];
    NSString *pubId = str(created[@"publish_id"]);
    if (!pubId.length) return [self finish:nil error:httpErr(500, @"网关未返回发布事务 ID")];
    self.publishID = pubId;
    self.pendingUploadItems = [created[@"pending_items"] isKindOfClass:NSArray.class] ? created[@"pending_items"] : @[];
    self.uploadIndex = 0;
    [self uploadNextUnifiedItem];
  }];
}
- (void)uploadNextUnifiedItem {
  if (![self.github identityCurrent]) return [self finish:nil error:httpErr(-999, @"站长账号或仓库已变更，操作已停止")];
  if (self.github.articleUploadProgress)
    self.github.articleUploadProgress(self.uploadIndex, self.pendingUploadItems.count);
  if (self.uploadIndex < self.pendingUploadItems.count) {
    NSDictionary *item = dict(self.pendingUploadItems[self.uploadIndex++]);
    NSString *itemId = str(item[@"item_id"]);
    NSString *path = str(item[@"path"]);
    NSData *payload = self.itemPayloads[itemId];
    if (!itemId.length || !payload) return [self finish:nil error:httpErr(500, @"待上传清单项异常")];
    NSString *encPub = [self.publishID stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet] ?: self.publishID;
    NSString *encItem = [itemId stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet] ?: itemId;
    [LBAuthSession.shared performGatewayRaw:@"PUT"
                                       path:[NSString stringWithFormat:@"/v1/publishes/%@/files/%@", encPub, encItem]
                                      query:nil
                                       body:payload
                                contentType:@"application/octet-stream"
                                 idempotent:YES
                                    timeout:90.0
                                 completion:^(NSData *respData, NSHTTPURLResponse *http, NSError *err) {
      (void)http;
      if (![self.github identityCurrent]) return [self finish:nil error:httpErr(-999, @"站长账号或仓库已变更，操作已停止")];
      if (err) return [self finish:nil error:err];
      NSDictionary *j = respData.length ? dict([NSJSONSerialization JSONObjectWithData:respData options:0 error:nil]) : nil;
      NSString *blobSha = str(j[@"blob_sha"]);
      if (!GHSHA(blobSha) || ![blobSha isEqualToString:GHBlobSHA(payload)]) {
        return [self finish:nil error:httpErr(500, @"网关上传 Blob 摘要校验不匹配")];
      }
      if (path.length) self.shas[path] = blobSha;
      [self uploadNextUnifiedItem];
    }];
    return;
  }
  [self prepareAndApplyUnified];
}
- (void)prepareAndApplyUnified {
  NSString *encPub = [self.publishID stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet] ?: self.publishID;
  [LBAuthSession.shared performGatewayJSON:@"POST"
                                      path:[NSString stringWithFormat:@"/v1/publishes/%@/prepare", encPub]
                                     query:nil
                                      body:@{}
                                idempotent:YES
                                completion:^(NSDictionary *prep, NSInteger st, NSError *e) {
    (void)st;
    if (![self.github identityCurrent]) return [self finish:nil error:httpErr(-999, @"站长账号或仓库已变更，操作已停止")];
    if (e) return [self finish:nil error:e];
    NSString *targetCommit = str(prep[@"target_commit"]);
    NSDictionary *serverShas = dict(prep[@"shas"]) ?: @{};
    if (!GHSHA(targetCommit)) return [self finish:nil error:httpErr(500, @"网关未返回有效的目标提交 SHA")];
    for (NSString *p in self.shas) {
      if (![str(serverShas[p]) isEqualToString:self.shas[p]]) {
        return [self finish:nil error:httpErr(500, @"网关生成的目标提交文件摘要与本地不一致")];
      }
    }
    NSDictionary *pending = @{
      @"repository": self.github.repository.lowercaseString,
      @"credentialID": self.github.credentialID,
      @"base": self.snapshot[@"head"],
      @"commit": targetCommit,
      @"shas": [self.shas copy],
      @"publishID": self.publishID,
      @"operationID": self.operationID,
    };
    NSError *checkpointError = nil;
    if (self.prepared && !self.prepared(pending, &checkpointError)) {
      return [self finish:nil error:checkpointError ?: httpErr(-2, @"未能保存提交恢复记录，尚未更新分支")];
    }
    NSData *emptyJSON = [NSJSONSerialization dataWithJSONObject:@{} options:0 error:nil];
    [LBAuthSession.shared performGatewayRaw:@"POST"
                                       path:[NSString stringWithFormat:@"/v1/publishes/%@/apply", encPub]
                                      query:nil
                                       body:emptyJSON
                                contentType:@"application/json"
                                 idempotent:NO
                                    timeout:35.0
                                 completion:^(NSData *applyData, NSHTTPURLResponse *http, NSError *applyErr) {
      if (![self.github identityCurrent]) return [self finish:nil error:httpErr(-999, @"站长账号或仓库已变更，操作已停止")];
      NSInteger status = http.statusCode;
      NSDictionary *applyJSON = applyData.length ? dict([NSJSONSerialization JSONObjectWithData:applyData options:0 error:nil]) : nil;
      if (!applyErr && status == 200 && [str(applyJSON[@"status"]) isEqualToString:@"applied"]) {
        return [self finish:@{ @"commit": targetCommit, @"shas": self.shas } error:nil];
      }
      if (!applyErr && status == 202) {
        return [self finish:nil error:httpErr(-2, @"分支尚未显示本次提交，结果仍未知；已保留恢复记录")];
      }
      if (applyErr && (status == 401 || status == 403 || status == 409 || status == 422 || applyErr.code == 5031 || applyErr.code == 5032 || applyErr.code == -999)) {
        return [self finish:nil error:applyErr];
      }
      [self.github confirmPending:pending done:^(NSDictionary *confirmation, NSError *confirmErr) {
        if (confirmErr) return [self finish:nil error:confirmErr];
        if ([confirmation[@"state"] isEqual:@"applied"]) return [self finish:@{ @"commit": targetCommit, @"shas": self.shas } error:nil];
        if ([confirmation[@"state"] isEqual:@"conflict"]) return [self finish:nil error:httpErr(409, @"远端分支已变化且未包含本次提交；请核对冲突")];
        [self finish:nil error:httpErr(-2, @"分支尚未显示本次提交，结果仍未知；已保留恢复记录")];
      }];
    }];
  }];
}
@end

#pragma mark - Site data cache
@interface LBSiteData ()
- (void)refreshDeploy:(void (^)(void))done forceCertificates:(BOOL)force active:(BOOL)active;
@end
/// The blog's RSS includes every deployed post; local drafts and staged changes never enter it.
@interface LBPublicArticleFeed : NSObject <NSXMLParserDelegate>
@property (nonatomic) NSUInteger depth, count;
@property (nonatomic) BOOL rss, channel, item;
@property (nonatomic) long long latest;
@property (nonatomic, strong) NSDateFormatter *date;
@property (nonatomic, strong) NSMutableString *publication;
@end

@implementation LBPublicArticleFeed
- (void)parser:(NSXMLParser *)parser didStartElement:(NSString *)element namespaceURI:(NSString *)namespace
 qualifiedName:(NSString *)name attributes:(NSDictionary *)attributes {
  self.depth++;
  if (self.depth == 1) self.rss = [element isEqual:@"rss"];
  if (self.depth == 2 && self.rss && [element isEqual:@"channel"]) self.channel = YES;
  if (self.depth == 3 && self.channel && [element isEqual:@"item"]) {
    self.item = YES;
    self.count++;
  }
  if (self.depth == 4 && self.item && [element isEqual:@"pubDate"]) self.publication = [NSMutableString string];
}
- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)string {
  if (self.publication.length < 80) [self.publication appendString:string];
}
- (void)parser:(NSXMLParser *)parser didEndElement:(NSString *)element namespaceURI:(NSString *)namespace
 qualifiedName:(NSString *)name {
  if (self.depth == 4 && self.publication) {
    if (!self.date) {
      self.date = [NSDateFormatter new];
      self.date.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
      self.date.dateFormat = @"EEE, dd MMM yyyy HH:mm:ss zzz";
    }
    NSDate *date = [self.date dateFromString:[self.publication stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]];
    self.latest = MAX(self.latest, (long long)(date.timeIntervalSince1970 * 1000));
    self.publication = nil;
  }
  if (self.depth == 3) self.item = NO;
  self.depth--;
}
@end

@implementation LBSiteData {
  NSMutableArray *_publicArticleWaiters, *_publicMemoWaiters;
  NSMutableDictionary *_errors, *_certs;
  NSMutableDictionary<NSString *, NSDate *> *_certCheckedAt, *_certAttemptAt;
  NSMutableArray *_deployCompletions;
  NSDate *_deployAttemptAt, *_deployCheckedAt, *_activationAttemptAt;
  BOOL _deployInFlight, _forceCertificatesQueued, _activeCertificatesQueued;
  NSString *_pendingCommit;
  NSDate *_pendingSince;
  NSUInteger _generation;
  NSUInteger _postsRefreshRevision;
  long long _headAtMilliseconds, _builtAtMilliseconds;
}
+ (instancetype)shared {
  static LBSiteData *d; static dispatch_once_t once;
  dispatch_once(&once, ^{ d = [LBSiteData new]; });
  return d;
}
- (instancetype)init {
  if ((self = [super init])) {
    _errors = [NSMutableDictionary dictionary]; _certs = [NSMutableDictionary dictionary];
    _certCheckedAt = [NSMutableDictionary dictionary]; _certAttemptAt = [NSMutableDictionary dictionary];
    _deployCompletions = [NSMutableArray array];
  }
  return self;
}
- (void)resetConnection {
  _generation++;
  _publicArticleStats = nil; _publicArticleWaiters = nil; _publicMemoWaiters = nil;
  _posts = nil; _memos = nil; _memosVersion = nil; _envText = nil; _envSha = nil; _envHead = nil;
  _head = nil; _build = nil; _pendingCommit = nil; _pendingSince = nil;
  _headAtMilliseconds = 0; _builtAtMilliseconds = 0;
  [_errors removeAllObjects]; [_certs removeAllObjects];
  [_certCheckedAt removeAllObjects]; [_certAttemptAt removeAllObjects];
  _deployAttemptAt = nil; _deployCheckedAt = nil; _activationAttemptAt = nil;
  if (_deployInFlight) _forceCertificatesQueued = YES;
  [self changed];
}
- (NSDictionary *)errors { return [_errors copy]; }
- (NSDictionary *)certs { return [_certs copy]; }
- (void)changed { [NSNotificationCenter.defaultCenter postNotificationName:LBSiteDataDidChange object:self]; }
- (void)set:(NSString *)k error:(NSError *)e { if (e) _errors[k] = e; else [_errors removeObjectForKey:k]; }
- (NSURL *)site:(NSString *)path { return [NSURL URLWithString:[LBStore.siteURL stringByAppendingString:path]]; }

static long long msFromDateString(NSString *s) {
  // "2026-10-22 20:00:40.607+0800" or ISO-8601.
  if (![s isKindOfClass:NSString.class] || !s.length) return 0;
  static NSArray<NSDateFormatter *> *fs; static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSMutableArray *a = [NSMutableArray array];
    for (NSString *p in @[ @"yyyy-MM-dd HH:mm:ss.SSSZ", @"yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX", @"yyyy-MM-dd'T'HH:mm:ssXXXXX" ]) {
      NSDateFormatter *f = [NSDateFormatter new];
      f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
      f.dateFormat = p;
      [a addObject:f];
    }
    fs = a;
  });
  for (NSDateFormatter *f in fs) { NSDate *d = [f dateFromString:s]; if (d) return (long long)(d.timeIntervalSince1970 * 1000); }
  return 0;
}

- (void)refreshPublicArticles:(void (^)(void))done {
  if (!NSThread.isMainThread) {
    dispatch_async(dispatch_get_main_queue(), ^{ [self refreshPublicArticles:done]; });
    return;
  }
  NSURL *url = [self site:@"/rss.xml"];
  if (!url.host.length) { if (done) done(); return; }
  if (_publicArticleWaiters) {
    if (done) [_publicArticleWaiters addObject:[done copy]];
    return;
  }
  _publicArticleWaiters = [NSMutableArray array];
  if (done) [_publicArticleWaiters addObject:[done copy]];
  NSMutableArray *waiters = _publicArticleWaiters;
  NSUInteger generation = _generation;
  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestUseProtocolCachePolicy timeoutInterval:15];
  [request setValue:@"application/rss+xml, application/xml, text/xml" forHTTPHeaderField:@"Accept"];
  [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
    LBPublicArticleFeed *feed = [LBPublicArticleFeed new];
    NSInteger status = [(NSHTTPURLResponse *)response statusCode];
    BOOL valid = !error && status == 200 && data.length > 0 && data.length <= 24 * 1024 * 1024;
    if (valid) {
      NSXMLParser *parser = [[NSXMLParser alloc] initWithData:data];
      parser.shouldResolveExternalEntities = NO;
      parser.delegate = feed;
      valid = [parser parse] && feed.rss && feed.channel;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      if (self->_publicArticleWaiters == waiters) self->_publicArticleWaiters = nil;
      if (generation == self->_generation && [url isEqual:[self site:@"/rss.xml"]]) {
        if (valid) self->_publicArticleStats = @{@"count":@(feed.count), @"latest":@(feed.latest)};
        [self set:@"publicArticles" error:valid ? nil : httpErr(500, @"暂时无法读取公开文章数量")];
        [self changed];
      }
      for (void (^callback)(void) in waiters) callback();
    });
  }] resume];
}

- (void)refreshPosts:(void (^)(void))done {
  NSUInteger generation = _generation, revision = ++_postsRefreshRevision;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSArray *posts = [LBMdStore.shared listArticles];
    dispatch_async(dispatch_get_main_queue(), ^{
      if (generation == self->_generation && revision == self->_postsRefreshRevision) {
        self->_posts = posts;
        [self set:@"posts" error:nil];
        [self changed];
      }
      if (done) done();
    });
  });
}

- (void)loadPublicMemoFile:(NSString *)file done:(void (^)(id, NSInteger, NSError *))done {
  NSURL *url = [self site:[@"/api/shuoshuo-feed/" stringByAppendingString:file]];
  [LBHTTP JSON:@"GET" url:url headers:nil body:nil done:done];
}

static NSString *LBFeedRevision(id response) {
  NSString *revision = str(dict(response)[@"revision"]);
  NSCharacterSet *hex = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"];
  return revision.length == 64 && [revision rangeOfCharacterFromSet:hex.invertedSet].location == NSNotFound ? revision : nil;
}

- (void)refreshMemos:(void (^)(void))done {
  if (!NSThread.isMainThread) {
    dispatch_async(dispatch_get_main_queue(), ^{ [self refreshMemos:done]; });
    return;
  }
  if (_publicMemoWaiters) {
    if (done) [_publicMemoWaiters addObject:[done copy]];
    return;
  }
  NSMutableArray *waiters = _publicMemoWaiters = [NSMutableArray array];
  if (done) [waiters addObject:[done copy]];
  NSUInteger generation = _generation;
  void (^finish)(NSError *) = ^(NSError *error) {
    if (generation == self->_generation) {
      self->_publicMemoWaiters = nil;
      [self set:@"memos" error:error];
      [self changed];
    }
    for (dispatch_block_t waiter in waiters) waiter();
  };
  // A cold launch can render the snapshot directly. A warm list only needs
  // the small heartbeat unless its revision changed or the probe failed.
  if (!_memos || !LBFeedRevision(_memosVersion)) {
    [self fetchPublicMemoSnapshot:nil generation:generation finish:finish];
    return;
  }
  [self loadPublicMemoFile:@"version.json" done:^(id value, NSInteger status, NSError *error) {
    if (generation != self->_generation) { finish(nil); return; }
    NSDictionary *version = !error && LBFeedRevision(value) && [value[@"checkedAt"] isKindOfClass:NSNumber.class] ? value : nil;
    if ([version[@"revision"] isEqual:self->_memosVersion[@"revision"]] &&
        [version[@"count"] isEqual:@(self->_memos.count)]) {
      self->_memosVersion = version;
      finish(nil);
      return;
    }
    [self fetchPublicMemoSnapshot:version generation:generation finish:finish];
  }];
}

- (void)fetchPublicMemoSnapshot:(NSDictionary *)version generation:(NSUInteger)generation finish:(void (^)(NSError *))finish {
  [self loadPublicMemoFile:@"snapshot.json" done:^(id j, NSInteger st, NSError *e) {
    if (generation != self->_generation) { finish(nil); return; }
    if (!e && (![dict(j)[@"memos"] isKindOfClass:NSArray.class] || ![num(j[@"complete"]) boolValue] || !LBFeedRevision(j)))
      e = httpErr(500, @"说说快照格式异常");
    if (e) { finish(e); return; }
    NSMutableArray *list = [NSMutableArray array];
    for (NSDictionary *m in j[@"memos"]) {
      if (!dict(m) || ![m[@"content"] isKindOfClass:NSString.class] ||
          ![m[@"visibility"] isEqual:@"PUBLIC"] || ![m[@"rowStatus"] isEqual:@"NORMAL"]) {
        finish(httpErr(500, @"公开说说数据异常")); return;
      }
      NSMutableDictionary *item = [m mutableCopy];
      for (NSString *key in @[ @"pinned", @"displayTs", @"createdTs" ]) item[key] = num(m[key]);
      NSMutableArray *resources = [NSMutableArray array];
      for (id resource in [m[@"resourceList"] isKindOfClass:NSArray.class] ? m[@"resourceList"] : @[]) {
        if (!dict(resource)) continue;
        NSMutableDictionary *res = [resource mutableCopy];
        for (NSString *key in @[ @"type", @"thumbnailUrl", @"filename", @"fileUrl" ]) res[key] = str(resource[key]);
        [resources addObject:res];
      }
      item[@"resourceList"] = resources;
      [list addObject:item];
    }
    [list sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
      if ([a[@"pinned"] boolValue] != [b[@"pinned"] boolValue]) return [a[@"pinned"] boolValue] ? NSOrderedAscending : NSOrderedDescending;
      return [@([b[@"displayTs"] longLongValue] ?: [b[@"createdTs"] longLongValue]) compare:@([a[@"displayTs"] longLongValue] ?: [a[@"createdTs"] longLongValue])];
    }];
    // The two files can cross a publication. Never associate an old body
    // with a newer marker, which would suppress the next refresh.
    BOOL paired = [version[@"revision"] isEqual:j[@"revision"]] && [version[@"count"] isEqual:@(list.count)];
    self->_memos = list.copy;
    self->_memosVersion = paired ? version : @{@"revision":j[@"revision"], @"count":@(list.count)};
    finish(nil);
  }];
}

- (void)refreshEnv:(void (^)(void))done {
  NSUInteger generation = _generation;
  if (![LBAuthSession.shared hasCapability:@"github.publish"]) { if (done) done(); return; }
  [LBAuthSession.shared performGatewayJSON:@"GET" path:@"/v1/site/config" query:nil body:nil idempotent:YES completion:^(NSDictionary *j, NSInteger st, NSError *e) {
    (void)st;
    if (generation != self->_generation) { if (done) done(); return; }
    if (!e) {
      NSString *head = str(j[@"head"]);
      NSString *baseBlob = str(j[@"base_blob"]);
      NSString *pubText = [j[@"public_text"] isKindOfClass:NSString.class] ? j[@"public_text"] : nil;
      if (!GHSHA(head) || !GHSHA(baseBlob) || !pubText) {
        e = httpErr(500, @"网关返回的站点配置格式异常");
      } else {
        self->_envText = pubText;
        self->_envSha = baseBlob;
        self->_envHead = head;
      }
    }
    [self set:@"env" error:e];
    [self changed];
    if (done) done();
  }];
}
- (void)didCommitEnv:(NSString *)text commit:(NSString *)commitSha {
  _envText = text;
  _envSha = nil; // must re-read the new blob sha before the next edit
  _envHead = nil;
  _pendingCommit = commitSha;
  _pendingSince = [NSDate date];
  [self refreshEnv:nil];
  [self refreshDeploy:nil];
}

// Called only by the visible foreground dashboard. No content feeds or .env here.
- (BOOL)wantsFastDeployChecks {
  NSString *head = str(_head[@"sha"]), *built = str(_build[@"commit"]);
  if (built.length >= 7 && [head hasPrefix:built]) return NO;
  NSTimeInterval age = _pendingSince ? -_pendingSince.timeIntervalSinceNow : DBL_MAX;
  if (age >= 0 && age < 20 * 60) return YES;
  long long date = _headAtMilliseconds;
  age = date ? NSDate.date.timeIntervalSince1970 - date / 1000.0 : DBL_MAX;
  return head.length && age >= 0 && age < 20 * 60;
}
- (void)monitorDeploy {
  NSTimeInterval interval = [self wantsFastDeployChecks] ? 5 : 30;
  // A little scheduling slack avoids accidentally turning a 30s timer into 60s.
  if (_deployAttemptAt && -_deployAttemptAt.timeIntervalSinceNow < interval - 0.5) return;
  [self refreshDeploy:nil];
}
- (void)refreshDeployOnActivation {
  // Scene + application activation may arrive together. Coalesce both.
  if (_activationAttemptAt && -_activationAttemptAt.timeIntervalSinceNow < 2) return;
  _activationAttemptAt = [NSDate date];
  [self refreshDeploy:nil forceCertificates:NO active:YES];
}
- (NSDate *)certificateCheckedAt:(NSString *)host { return _certCheckedAt[host]; }
- (NSDate *)deployCheckedAt { return _deployCheckedAt; }
- (void)refreshDeploy:(void (^)(void))done {
  if (!done && _deployAttemptAt && -_deployAttemptAt.timeIntervalSinceNow < 4.5) return;
  [self refreshDeploy:done forceCertificates:NO active:NO];
}
- (void)refreshDeploy:(void (^)(void))done forceCertificates:(BOOL)force active:(BOOL)active {
  if (done) [_deployCompletions addObject:[done copy]];
  if (_deployInFlight) {
    // A manual refresh during an automatic probe must still perform fresh TLS.
    if (force) _forceCertificatesQueued = YES;
    if (active) _activeCertificatesQueued = YES;
    return;
  }
  _deployInFlight = YES;
  _deployAttemptAt = [NSDate date];
  NSUInteger generation = _generation;
  NSString *site = [LBStore.siteURL copy], *repo = [LBGitHub.shared.repository copy];
  NSArray<NSString *> *hosts = [LBStore.certHosts copy];
  BOOL (^current)(void) = ^BOOL {
    return generation == self->_generation && [site isEqualToString:LBStore.siteURL] &&
      [repo isEqualToString:LBGitHub.shared.repository] && [hosts isEqualToArray:LBStore.certHosts];
  };
  dispatch_group_t g = dispatch_group_create();
  if (LBGitHub.shared.configured) {
    dispatch_group_enter(g);
    [LBGitHub.shared headCommit:^(NSDictionary *c, NSError *e) {
      if (current()) {
        [self set:@"head" error:e];
        if (c && !e && ![str(self->_head[@"date"]) isEqualToString:str(c[@"date"])])
          self->_headAtMilliseconds = msFromDateString(str(c[@"date"]));
        if (c && !e) self->_head = c;
      }
      dispatch_group_leave(g);
    }];
  }
  dispatch_group_enter(g);
  NSURL *marker = [NSURL URLWithString:[site stringByAppendingString:@"/build-info.json"]];
  [LBHTTP JSON:@"GET" url:marker headers:@{ @"Cache-Control" : @"no-cache" } body:nil done:^(id j, NSInteger st, NSError *e) {
    if (current()) {
      BOOL valid = dict(j) && [num(j[@"schemaVersion"]) integerValue] == 1 && [j[@"builtAt"] isKindOfClass:NSString.class];
      if (!e && !valid) e = httpErr(500, @"构建信息格式异常");
      [self set:@"build" error:e];
      if (!e && ![str(self->_build[@"builtAt"]) isEqualToString:str(j[@"builtAt"])])
        self->_builtAtMilliseconds = msFromDateString(str(j[@"builtAt"]));
      if (!e) { self->_build = j; self->_deployCheckedAt = [NSDate date]; }
    }
    dispatch_group_leave(g);
  }];
  for (NSString *host in hosts) {
    NSDate *checked = _certCheckedAt[host], *attempt = _certAttemptAt[host];
    id cached = _certs[host];
    BOOL nearExpiry = [cached isKindOfClass:NSDate.class] && [(NSDate *)cached timeIntervalSinceNow] <= 7 * 86400;
    NSTimeInterval ttl = active || nearExpiry ? 5 * 60 : 15 * 60;
    // Failed probes retry at most every five minutes; successful timestamps
    // describe actual verified TLS, never a cached-date read or failed attempt.
    if (!force && attempt && -attempt.timeIntervalSinceNow < 5 * 60) continue;
    if (!force && checked && -checked.timeIntervalSinceNow < ttl) continue;
    _certAttemptAt[host] = [NSDate date];
    dispatch_group_enter(g);
    [LBHTTP certificateExpiry:host done:^(NSDate *exp, NSError *e) {
      if (current()) {
        NSString *key = [@"cert:" stringByAppendingString:host];
        [self set:key error:e];
        if (exp && !e) {
          self->_certs[host] = exp;
          self->_certCheckedAt[host] = [NSDate date];
        } else if (!self->_certs[host]) {
          self->_certs[host] = e ?: httpErr(-1, @"证书复核失败");
        }
      }
      dispatch_group_leave(g);
    }];
  }
  dispatch_group_notify(g, dispatch_get_main_queue(), ^{
    self->_deployInFlight = NO;
    BOOL valid = current();
    if (valid) [self changed];
    BOOL again = self->_forceCertificatesQueued;
    BOOL checkActive = self->_activeCertificatesQueued && UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    self->_forceCertificatesQueued = NO; self->_activeCertificatesQueued = NO;
    if (again || checkActive) {
      [self refreshDeploy:nil forceCertificates:again active:checkActive];
      return;
    }
    NSArray *callbacks = [self->_deployCompletions copy];
    [self->_deployCompletions removeAllObjects];
    for (void (^callback)(void) in callbacks) callback();
  });
}

- (NSString *)deployState:(UIColor **)color pending:(BOOL *)pending {
  NSString *head = _head[@"sha"], *built = [_build[@"commit"] isKindOfClass:NSString.class] ? _build[@"commit"] : nil;
  long long builtAt = _builtAtMilliseconds;
  long long headAt = _headAtMilliseconds;
  BOOL waiting = NO;
  NSString *text;
  UIColor *c = LBTheme.muted;
  if (!_build) { text = @"站点未提供构建信息（下次部署后可用）"; }
  else if (head && built.length >= 7 && [head hasPrefix:built]) { text = @"线上已是最新提交"; c = UIColor.systemGreenColor; }
  else if (head && !built && builtAt && headAt && builtAt >= headAt) { text = @"构建时间已更新，缺少 SHA 无法确认提交"; c = UIColor.systemOrangeColor; }
  else if (head) {
    waiting = YES;
    NSTimeInterval since = NSDate.date.timeIntervalSince1970 - (_pendingSince && [_pendingCommit isEqualToString:head] ? _pendingSince.timeIntervalSince1970 : headAt / 1000.0);
    if (since > 20 * 60) { text = @"最新提交 20 分钟仍未上线，请检查 EdgeOne 构建"; c = UIColor.systemRedColor; waiting = NO; }
    else { text = @"等待 EdgeOne 构建部署…"; c = UIColor.systemOrangeColor; }
  } else { text = @"已部署（未登录站长账号，无法比对提交）"; }
  if (_errors[@"build"] || _errors[@"head"]) {
    text = [text stringByAppendingString:@" · 复核失败（保留上次结果）"];
    c = UIColor.systemOrangeColor;
  }
  if (color) *color = c;
  if (pending) *pending = waiting;
  return text;
}

- (void)refreshAll:(void (^)(void))done {
  dispatch_group_t g = dispatch_group_create();
  for (NSString *part in @[ @"memos", @"deploy", @"posts", @"publicArticles", @"env" ]) {
    if (([part isEqualToString:@"posts"] || [part isEqualToString:@"publicArticles"] || [part isEqualToString:@"env"]) && !LBGitHub.shared.configured) continue;
    dispatch_group_enter(g);
    void (^leave)(void) = ^{ dispatch_group_leave(g); };
    if ([part isEqualToString:@"memos"]) [self refreshMemos:leave];
    else if ([part isEqualToString:@"deploy"]) [self refreshDeploy:leave forceCertificates:YES active:NO];
    else if ([part isEqualToString:@"posts"]) [self refreshPosts:leave];
    else if ([part isEqualToString:@"publicArticles"]) [self refreshPublicArticles:leave];
    else [self refreshEnv:leave];
  }
  dispatch_group_notify(g, dispatch_get_main_queue(), ^{ if (done) done(); });
}
@end

#pragma mark - Helpers
void LBOpenURL(UIViewController *from, NSURL *url) {
  if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}
NSString *LBDateText(NSDate *date) {
  NSDateFormatter *f = [NSDateFormatter new];
  f.dateFormat = @"yyyy年M月d日";
  return [f stringFromDate:date];
}
