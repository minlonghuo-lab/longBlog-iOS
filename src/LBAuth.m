#import "LBAuth.h"
#import "LBLayout.h"
#import "LBMdStore.h"
#import "LBMemos.h"
#import "LBMemosDiskCache.h"
#import "LBMemosOutbox.h"
#import <AuthenticationServices/AuthenticationServices.h>
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>

NSString *const LBDefaultOwnerGatewayOrigin = @"https://owner-api.ssaw.top";
NSString *const LBAuthCallbackScheme = @"com.huowenlong.longblog.inbox.auth";
NSString *const LBAuthCallbackURI = @"com.huowenlong.longblog.inbox.auth:/callback";
NSString *const LBAuthSessionDidChangeNotification = @"LBAuthSessionDidChangeNotification";
NSString *const LBAuthErrorDomain = @"LBAuthErrorDomain";

static NSString *const kKeychainService = @"com.huowenlong.longblog.inbox";
static NSString *const kUnifiedSessionAccount = @"unified-auth-session-v1";
static NSString *const kGatewayOriginDefaultsKey = @"LBOwnerGatewayOrigin";
static NSString *const kLegacyFallbackDefaultsKey = @"LBAuthLegacyFallbackEnabled";
static NSString *const kLegacyModeExplicitDefaultsKey = @"LBAuthLegacyModeExplicit";
static NSString *const kMigrationSummaryDefaultsKey = @"LBAuthMigrationSummaryV1";
static NSString *const kIdentityEraDefaultsKey = @"LBAuthIdentityEraV1";

static NSError *authErr(NSInteger code, NSString *message) {
  return [NSError errorWithDomain:LBAuthErrorDomain code:code userInfo:@{ NSLocalizedDescriptionKey: message ?: @"身份验证失败" }];
}

static id runOnMainSync(id (^block)(void)) {
  if (NSThread.isMainThread) return block();
  __block id out = nil;
  dispatch_sync(dispatch_get_main_queue(), ^{ out = block(); });
  return out;
}

static NSString *base64URLFromData(NSData *data) {
  NSString *b64 = [data base64EncodedStringWithOptions:0];
  b64 = [b64 stringByReplacingOccurrencesOfString:@"+" withString:@"-"];
  b64 = [b64 stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
  while ([b64 hasSuffix:@"="]) {
    b64 = [b64 substringToIndex:b64.length - 1];
  }
  return b64;
}

static NSString *randomBase64URL(NSUInteger byteCount) {
  NSMutableData *buf = [NSMutableData dataWithLength:byteCount];
  if (SecRandomCopyBytes(kSecRandomDefault, byteCount, buf.mutableBytes) != errSecSuccess) {
    return nil;
  }
  return base64URLFromData(buf);
}

static BOOL constantTimeEqualNSString(NSString *a, NSString *b) {
  if (!a || !b) return NO;
  NSData *da = [a dataUsingEncoding:NSUTF8StringEncoding];
  NSData *db = [b dataUsingEncoding:NSUTF8StringEncoding];
  if (da.length != db.length) return NO;
  const uint8_t *pa = da.bytes;
  const uint8_t *pb = db.bytes;
  uint8_t diff = 0;
  for (NSUInteger i = 0; i < da.length; i++) diff |= (pa[i] ^ pb[i]);
  return diff == 0;
}

@interface LBAuthNoRedirectDelegate : NSObject <NSURLSessionTaskDelegate>
@end
@implementation LBAuthNoRedirectDelegate
- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *_Nullable))completionHandler {
  completionHandler(nil); // Never forward bearer tokens or exchange payloads across redirects.
}
@end

@interface LBAuthSession () <ASWebAuthenticationPresentationContextProviding>
@end

@implementation LBAuthSession {
  NSMutableDictionary *_bundle;
  NSURLSession *_httpSession;
  ASWebAuthenticationSession *_webAuthSession;
  NSString *_signInState;
  __weak UIWindow *_presentingWindow;
  NSMutableArray<void (^)(NSString *_Nullable, NSError *_Nullable)> *_refreshWaiters;
  NSMutableArray<void (^)(NSString *_Nullable, NSError *_Nullable)> *_ticketWaiters;
  NSString *_cachedChatTicket;
  NSTimeInterval _cachedChatTicketExpiresAt;
  NSUInteger _identityEra;
  BOOL _reauthenticationRequired;
}

+ (instancetype)shared {
  static LBAuthSession *inst;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ inst = [LBAuthSession new]; });
  return inst;
}

+ (NSString *)normalizeHTTPSOrigin:(NSString *)raw {
  if (![raw isKindOfClass:NSString.class]) return nil;
  NSString *trimmed = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (!trimmed.length ||
      [trimmed rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound ||
      [trimmed rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) {
    return nil;
  }
  NSURLComponents *c = [NSURLComponents componentsWithString:trimmed];
  if (![c.scheme.lowercaseString isEqualToString:@"https"] || !c.host.length || c.user != nil || c.password != nil ||
      c.query != nil || c.fragment != nil || (c.path.length && ![c.path isEqualToString:@"/"])) {
    return nil;
  }
  if (c.port && (c.port.integerValue < 1 || c.port.integerValue > 65535)) return nil;
  c.scheme = @"https";
  c.host = c.host.lowercaseString;
  c.path = @"";
  if ([c.port isEqual:@443]) c.port = nil;
  return c.URL.absoluteString;
}

+ (NSString *)pkceChallengeForVerifier:(NSString *)verifier {
  NSData *data = [verifier dataUsingEncoding:NSASCIIStringEncoding] ?: [NSData data];
  uint8_t digest[CC_SHA256_DIGEST_LENGTH];
  CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
  return base64URLFromData([NSData dataWithBytes:digest length:sizeof(digest)]);
}

- (instancetype)init {
  if ((self = [super init])) {
    _refreshWaiters = [NSMutableArray array];
    _ticketWaiters = [NSMutableArray array];
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    NSInteger storedEra = [ud integerForKey:kIdentityEraDefaultsKey];
    _identityEra = storedEra > 0 ? (NSUInteger)storedEra : 1;

    NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    cfg.timeoutIntervalForRequest = 20;
    cfg.timeoutIntervalForResource = 90;
    cfg.HTTPCookieStorage = nil;
    cfg.HTTPShouldSetCookies = NO;
    cfg.URLCache = nil;
    cfg.URLCredentialStorage = nil;
    cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    _httpSession = [NSURLSession sessionWithConfiguration:cfg
                                                 delegate:[LBAuthNoRedirectDelegate new]
                                            delegateQueue:NSOperationQueue.mainQueue];

    [self loadBundleFromKeychain];

    // Same-device first-upgrade preservation: if no unified session exists yet,
    // and user hasn't explicitly chosen a mode, preserve pre-existing legacy credentials seamlessly!
    if (!_bundle && ![ud boolForKey:kLegacyModeExplicitDefaultsKey]) {
      BOOL hasLegacy = ([LBKeychain get:@"owner-key"].length > 0 ||
                        [LBKeychain get:@"github-token"].length > 0 ||
                        [LBKeychain get:@"memos-token"].length > 0);
      if (hasLegacy) {
        [ud setBool:YES forKey:kLegacyFallbackDefaultsKey];
      }
    }
  }
  return self;
}

#pragma mark - Keychain Atomic Bundle

- (NSDictionary *)keychainQuery {
  return @{
    (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
    (__bridge id)kSecAttrService: kKeychainService,
    (__bridge id)kSecAttrAccount: kUnifiedSessionAccount,
  };
}

- (void)loadBundleFromKeychain {
  NSMutableDictionary *q = [[self keychainQuery] mutableCopy];
  q[(__bridge id)kSecReturnData] = @YES;
  q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
  CFTypeRef out = NULL;
  if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &out) != errSecSuccess || !out) {
    _bundle = nil;
    return;
  }
  NSData *data = (__bridge_transfer NSData *)out;
  id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if (![obj isKindOfClass:NSDictionary.class]) {
    _bundle = nil;
    return;
  }
  NSDictionary *dict = (NSDictionary *)obj;
  if (![self.gatewayOrigin isEqual:dict[@"gatewayOrigin"]] ||
      ![dict[@"subject"] isKindOfClass:NSString.class] ||
      ![dict[@"refreshToken"] isKindOfClass:NSString.class]) {
    _bundle = nil;
    return;
  }
  _bundle = [dict mutableCopy];
  _reauthenticationRequired = [dict[@"reauthenticationRequired"] isEqual:@YES];
}

- (BOOL)saveBundleToKeychain:(NSDictionary *)bundle {
  NSData *data = [NSJSONSerialization dataWithJSONObject:bundle options:0 error:nil];
  if (!data) return NO;
  NSDictionary *update = @{ (__bridge id)kSecValueData: data };
  OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)[self keychainQuery], (__bridge CFDictionaryRef)update);
  if (status == errSecItemNotFound) {
    NSMutableDictionary *add = [[self keychainQuery] mutableCopy];
    add[(__bridge id)kSecValueData] = data;
    add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    status = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
  }
  return status == errSecSuccess;
}

- (void)deleteBundleFromKeychain {
  SecItemDelete((__bridge CFDictionaryRef)[self keychainQuery]);
}

- (void)bumpIdentityEra {
  _identityEra += 1;
  [NSUserDefaults.standardUserDefaults setInteger:(NSInteger)_identityEra forKey:kIdentityEraDefaultsKey];
  _cachedChatTicket = nil;
  _cachedChatTicketExpiresAt = 0;

  NSArray *waiters = [_refreshWaiters arrayByAddingObjectsFromArray:_ticketWaiters];
  [_refreshWaiters removeAllObjects];
  [_ticketWaiters removeAllObjects];
  if (waiters.count) {
    dispatch_async(dispatch_get_main_queue(), ^{
      NSError *stale = authErr(LBAuthErrorNotSignedIn, @"账号状态已切换");
      for (void (^cb)(NSString *, NSError *) in waiters) cb(nil, stale);
    });
  }
}

- (void)cancelPendingSignIn {
  _signInState = nil;
  ASWebAuthenticationSession *session = _webAuthSession;
  _webAuthSession = nil;
  [session cancel];
}

#pragma mark - Properties

- (NSString *)gatewayOrigin {
  return runOnMainSync(^id{
    NSString *stored = [NSUserDefaults.standardUserDefaults stringForKey:kGatewayOriginDefaultsKey];
    NSString *norm = [LBAuthSession normalizeHTTPSOrigin:stored];
    return norm ?: LBDefaultOwnerGatewayOrigin;
  });
}

- (BOOL)updateGatewayOrigin:(NSString *)origin error:(NSError **)error {
  __block NSError *validationErr = nil;
  BOOL ok = [runOnMainSync(^id{
    NSString *norm = [LBAuthSession normalizeHTTPSOrigin:origin];
    if (!norm) {
      validationErr = authErr(LBAuthErrorInvalidConfig, @"管理网关地址必须是有效的 HTTPS 根域名（不带路径、参数或账号密码）");
      return @NO;
    }
    NSString *current = self.gatewayOrigin;
    if ([current isEqualToString:norm]) return @YES;
    // Never forward existing credentials to a newly entered gateway origin!
    [NSUserDefaults.standardUserDefaults setObject:norm forKey:kGatewayOriginDefaultsKey];
    [self clearSessionStateAndLockLocalCaches];
    return @YES;
  }) boolValue];
  if (!ok && error) *error = validationErr;
  return ok;
}

- (BOOL)legacyFallbackEnabled {
  return [runOnMainSync(^id{
    return @([NSUserDefaults.standardUserDefaults boolForKey:kLegacyFallbackDefaultsKey]);
  }) boolValue];
}

- (void)setLegacyFallbackEnabled:(BOOL)enabled {
  runOnMainSync(^id{
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    BOOL prev = [ud boolForKey:kLegacyFallbackDefaultsKey];
    [ud setBool:YES forKey:kLegacyModeExplicitDefaultsKey];
    if (prev == enabled) return nil;
    [ud setBool:enabled forKey:kLegacyFallbackDefaultsKey];
    [self cancelPendingSignIn];
    [self bumpIdentityEra];
    [LBMemosClient.shared reset];
    [LBSync.shared resetBaseline];
    [LBSiteData.shared resetConnection];
    [NSNotificationCenter.defaultCenter postNotificationName:LBAuthSessionDidChangeNotification object:self];
    return nil;
  });
}

- (BOOL)signedIn {
  return [runOnMainSync(^id{
    return @(self->_bundle != nil && [self->_bundle[@"subject"] length] > 0);
  }) boolValue];
}

- (BOOL)reauthenticationRequired {
  return [runOnMainSync(^id{ return @(self->_reauthenticationRequired); }) boolValue];
}

- (NSUInteger)identityEra {
  return [runOnMainSync(^id{ return @(self->_identityEra); }) unsignedIntegerValue];
}

- (NSString *)publishIdentityID {
  return runOnMainSync(^id{ return self->_bundle[@"publishIdentityID"]; });
}

- (NSString *)siteID { return runOnMainSync(^id{ return self->_bundle[@"siteID"]; }); }
- (NSString *)subject { return runOnMainSync(^id{ return self->_bundle[@"subject"]; }); }
- (NSString *)sessionID { return runOnMainSync(^id{ return self->_bundle[@"sessionID"]; }); }
- (NSString *)memosInstanceID { return runOnMainSync(^id{ return self->_bundle[@"memosInstanceID"]; }); }
- (NSNumber *)memosUserID { return runOnMainSync(^id{ return self->_bundle[@"memosUserID"]; }); }
- (NSNumber *)repositoryID { return runOnMainSync(^id{ return self->_bundle[@"repositoryID"]; }); }
- (NSString *)repository { return runOnMainSync(^id{ return self->_bundle[@"repository"]; }); }
- (NSString *)branch { return runOnMainSync(^id{ return self->_bundle[@"branch"] ?: @"main"; }); }
- (NSString *)memosTransportBase { return runOnMainSync(^id{ return [self->_bundle[@"gatewayOrigin"] stringByAppendingString:@"/v1/memos"]; }); }
- (NSString *)terminalAPIBase { return runOnMainSync(^id{ return self->_bundle[@"terminalAPIBase"]; }); }

- (NSArray<NSString *> *)capabilities {
  return runOnMainSync(^id{
    NSArray *caps = self->_bundle[@"capabilities"];
    return [caps isKindOfClass:NSArray.class] ? caps : @[];
  });
}

- (NSDictionary<NSString *, NSNumber *> *)featureFlags {
  return runOnMainSync(^id{
    NSDictionary *flags = self->_bundle[@"featureFlags"];
    return [flags isKindOfClass:NSDictionary.class] ? flags : @{};
  });
}

- (NSDictionary<NSString *, NSString *> *)migrationSummary {
  return runOnMainSync(^id{
    NSDictionary *m = [NSUserDefaults.standardUserDefaults dictionaryForKey:kMigrationSummaryDefaultsKey];
    return [m isKindOfClass:NSDictionary.class] ? m : @{};
  });
}

- (BOOL)hasCapability:(NSString *)capability {
  return [runOnMainSync(^id{
    if (self.legacyFallbackEnabled || !self->_bundle || self->_reauthenticationRequired) return @NO;
    NSArray *caps = self->_bundle[@"capabilities"];
    if (![caps isKindOfClass:NSArray.class] || ![caps containsObject:capability]) return @NO;
    NSDictionary *flags = self->_bundle[@"featureFlags"];
    if ([capability isEqualToString:@"chat.owner"] && [flags[@"chat_ticket_enabled"] isEqual:@NO]) return @NO;
    if ([capability isEqualToString:@"memos.owner"] && [flags[@"memos_proxy_enabled"] isEqual:@NO]) return @NO;
    return @YES;
  }) boolValue];
}

#pragma mark - Error Parsing

static NSError *parseGatewayHTTPError(NSInteger status, NSData *data) {
  NSDictionary *json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
  NSDictionary *errObj = [json isKindOfClass:NSDictionary.class] && [json[@"error"] isKindOfClass:NSDictionary.class]
      ? json[@"error"] : nil;
  NSString *code = [errObj[@"code"] isKindOfClass:NSString.class] ? errObj[@"code"] : @"";
  NSString *msg = [errObj[@"message"] isKindOfClass:NSString.class] ? errObj[@"message"] : nil;

  if ([code isEqualToString:@"REPO_AUTH_REPAIR_REQUIRED"]) {
    return authErr(LBAuthErrorRepoRepairRequired, msg ?: @"仓库授权需修复：GitHub App 安装状态异常，无需重新登录 App");
  }
  if ([code isEqualToString:@"FEATURE_DISABLED"]) {
    return authErr(LBAuthErrorFeatureDisabled, msg ?: @"该项服务端功能开关当前已关闭");
  }
  if (status == 401) {
    return authErr(401, msg ?: @"站长登录已过期或该设备已被撤销，请重新登录");
  }
  if (status == 403) {
    return authErr(403, msg ?: @"当前 GitHub 账号无本站站长管理权限");
  }
  if (status == 409) {
    return authErr(409, msg ?: @"远端内容或事务状态冲突，请刷新后重试");
  }
  if (status == 413) {
    return authErr(413, msg ?: @"数据大小超出允许上限");
  }
  if (status == 429) {
    return authErr(429, msg ?: @"请求过于频繁，请稍后再试");
  }
  return authErr(status ?: -1, msg ?: [NSString stringWithFormat:@"网关请求失败（%ld）", (long)status]);
}

#pragma mark - ASWebAuthenticationSession + PKCE Login

- (ASPresentationAnchor)presentationAnchorForWebAuthenticationSession:(ASWebAuthenticationSession *)session {
  (void)session;
  if (_presentingWindow) return _presentingWindow;
  UIWindowScene *fallbackScene = nil;
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if ([scene isKindOfClass:UIWindowScene.class]) {
      UIWindowScene *ws = (UIWindowScene *)scene;
      if (!fallbackScene) fallbackScene = ws;
      for (UIWindow *w in ws.windows) if (w.isKeyWindow) return w;
      if (ws.windows.firstObject) return ws.windows.firstObject;
    }
  }
  return [[UIWindow alloc] initWithWindowScene:(UIWindowScene * _Nonnull)fallbackScene];
}

+ (BOOL)validateCallbackURL:(NSURL *)callbackURL
              expectedState:(NSString *)expectedState
                       code:(NSString **)outCode
                      error:(NSError **)outError {
  if (!callbackURL) {
    if (outError) *outError = authErr(LBAuthErrorInvalidCallback, @"未收到有效的授权回跳地址");
    return NO;
  }
  NSURLComponents *comp = [NSURLComponents componentsWithURL:callbackURL resolvingAgainstBaseURL:NO];
  BOOL validScheme = [comp.scheme.lowercaseString isEqualToString:LBAuthCallbackScheme];
  BOOL validPath = ([comp.path isEqualToString:@"/callback"] && !comp.host.length) ||
                   ([comp.host.lowercaseString isEqualToString:@"callback"] && (!comp.path.length || [comp.path isEqualToString:@"/"]));
  if (!validScheme || !validPath) {
    if (outError) *outError = authErr(LBAuthErrorInvalidCallback, @"授权回跳地址不受信任");
    return NO;
  }

  NSString *returnedState = nil;
  NSString *returnedCode = nil;
  NSString *returnedErr = nil;
  for (NSURLQueryItem *item in comp.queryItems) {
    if ([item.name isEqualToString:@"state"]) returnedState = item.value;
    else if ([item.name isEqualToString:@"code"]) returnedCode = item.value;
    else if ([item.name isEqualToString:@"error"]) returnedErr = item.value;
  }

  if (!constantTimeEqualNSString(returnedState, expectedState)) {
    if (outError) *outError = authErr(LBAuthErrorInvalidCallback, @"登录状态校验不匹配，已拒绝建立会话");
    return NO;
  }

  if (returnedErr.length) {
    if ([returnedErr isEqualToString:@"owner_forbidden"]) {
      if (outError) *outError = authErr(LBAuthErrorForbidden, @"该 GitHub 账号未绑定本站站长权限（已拒绝建立会话）");
    } else if ([returnedErr isEqualToString:@"access_denied"]) {
      if (outError) *outError = authErr(LBAuthErrorCancelled, @"已取消 GitHub 登录授权");
    } else {
      if (outError) *outError = authErr(LBAuthErrorInvalidCallback, @"GitHub 授权未能完成，请稍后重试");
    }
    return NO;
  }

  if (!returnedCode.length || returnedCode.length > 256) {
    if (outError) *outError = authErr(LBAuthErrorInvalidCallback, @"缺少有效的一次性兑换码");
    return NO;
  }
  if (outCode) *outCode = returnedCode;
  return YES;
}

- (void)signInFromViewController:(UIViewController *)presentingController
                      completion:(void (^)(NSError *_Nullable))completion {
  if (!NSThread.isMainThread) {
    dispatch_async(dispatch_get_main_queue(), ^{
      [self signInFromViewController:presentingController completion:completion];
    });
    return;
  }
  if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
    completion(authErr(LBAuthErrorCancelled, @"请在回到前台后打开登录页"));
    return;
  }
  if (_signInState) {
    completion(authErr(LBAuthErrorCancelled, @"GitHub 登录已在进行"));
    return;
  }

  NSString *origin = self.gatewayOrigin;
  NSString *verifier = randomBase64URL(32);
  NSString *appState = randomBase64URL(24);
  if (!verifier.length || !appState.length) {
    completion(authErr(LBAuthErrorInvalidConfig, @"无法生成安全随机 PKCE 校验值"));
    return;
  }
  NSString *challenge = [LBAuthSession pkceChallengeForVerifier:verifier];

  NSURLComponents *startComp = [NSURLComponents componentsWithString:[origin stringByAppendingString:@"/auth/start"]];
  startComp.queryItems = @[
    [NSURLQueryItem queryItemWithName:@"code_challenge" value:challenge],
    [NSURLQueryItem queryItemWithName:@"code_challenge_method" value:@"S256"],
    [NSURLQueryItem queryItemWithName:@"state" value:appState],
    [NSURLQueryItem queryItemWithName:@"redirect_uri" value:LBAuthCallbackURI],
  ];
  if (!startComp.URL) {
    completion(authErr(LBAuthErrorInvalidConfig, @"网关登录地址无效"));
    return;
  }

  _presentingWindow = presentingController.view.window;
  _signInState = appState;

  __weak typeof(self) weakSelf = self;
  __block BOOL didFinish = NO;
  void (^finish)(NSError *) = ^(NSError *result) {
    if (didFinish) return;
    didFinish = YES;
    typeof(self) owner = weakSelf;
    if (owner && [owner->_signInState isEqualToString:appState]) owner->_signInState = nil;
    completion(result);
  };
  ASWebAuthenticationSessionCallback *cb = [ASWebAuthenticationSessionCallback callbackWithCustomScheme:LBAuthCallbackScheme];
  ASWebAuthenticationSession *authSession = [[ASWebAuthenticationSession alloc]
      initWithURL:startComp.URL
         callback:cb
completionHandler:^(NSURL *callbackURL, NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      typeof(self) self = weakSelf;
      if (!self) return;
      if (![self->_signInState isEqualToString:appState]) {
        finish(authErr(LBAuthErrorCancelled, @"登录已停止"));
        return;
      }
      self->_webAuthSession = nil;
      if (error) {
        finish(error.code == ASWebAuthenticationSessionErrorCodeCanceledLogin
            ? authErr(LBAuthErrorCancelled, @"已取消登录")
            : authErr(LBAuthErrorNetwork, @"系统浏览器授权未能完成"));
        return;
      }
      NSString *code = nil;
      NSError *parseErr = nil;
      if (![LBAuthSession validateCallbackURL:callbackURL expectedState:appState code:&code error:&parseErr]) {
        finish(parseErr);
        return;
      }
      [self exchangeCode:code verifier:verifier origin:origin state:appState completion:finish];
    });
  }];
  authSession.presentationContextProvider = self;
  authSession.prefersEphemeralWebBrowserSession = NO;
  _webAuthSession = authSession;
  if (![authSession start]) {
    _webAuthSession = nil;
    finish(authErr(LBAuthErrorInvalidConfig, @"无法启动系统安全登录会话"));
  }
}

- (void)exchangeCode:(NSString *)code
            verifier:(NSString *)verifier
              origin:(NSString *)origin
               state:(NSString *)state
          completion:(void (^)(NSError *_Nullable))completion {
  NSURL *exchangeURL = [NSURL URLWithString:[origin stringByAppendingString:@"/v1/session/exchange"]];
  NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:exchangeURL];
  req.HTTPMethod = @"POST";
  [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
  [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
  NSDictionary *payload = @{
    @"code": code,
    @"code_verifier": verifier,
    @"device_name": UIDevice.currentDevice.name ?: @"iPhone",
  };
  req.HTTPBody = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];

  [[_httpSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *netErr) {
    if (![self->_signInState isEqualToString:state]) {
      completion(authErr(LBAuthErrorCancelled, @"登录已停止"));
      return;
    }
    if (netErr) {
      completion(authErr(LBAuthErrorNetwork, @"兑换设备会话时网络异常，请重试"));
      return;
    }
    NSInteger st = [(NSHTTPURLResponse *)resp statusCode];
    if (st < 200 || st >= 300) {
      completion(parseGatewayHTTPError(st, data));
      return;
    }
    NSDictionary *ex = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSString *accessToken = [ex isKindOfClass:NSDictionary.class] ? ex[@"access_token"] : nil;
    NSString *refreshToken = [ex isKindOfClass:NSDictionary.class] ? ex[@"refresh_token"] : nil;
    NSString *sessionId = [ex isKindOfClass:NSDictionary.class] ? ex[@"session_id"] : nil;
    NSNumber *expiresIn = [ex isKindOfClass:NSDictionary.class] ? ex[@"expires_in"] : nil;
    if (![accessToken isKindOfClass:NSString.class] || !accessToken.length ||
        ![refreshToken isKindOfClass:NSString.class] || !refreshToken.length ||
        ![sessionId isKindOfClass:NSString.class] || !sessionId.length) {
      completion(authErr(LBAuthErrorInvalidCallback, @"网关返回的设备会话凭据不完整"));
      return;
    }

    // Verify /v1/me profile & capabilities BEFORE committing Keychain bundle
    NSURL *meURL = [NSURL URLWithString:[origin stringByAppendingString:@"/v1/me"]];
    NSMutableURLRequest *meReq = [NSMutableURLRequest requestWithURL:meURL];
    meReq.HTTPMethod = @"GET";
    [meReq setValue:[@"Bearer " stringByAppendingString:accessToken] forHTTPHeaderField:@"Authorization"];
    [meReq setValue:@"application/json" forHTTPHeaderField:@"Accept"];

    [[self->_httpSession dataTaskWithRequest:meReq completionHandler:^(NSData *meData, NSURLResponse *meResp, NSError *meNetErr) {
      if (![self->_signInState isEqualToString:state]) {
        completion(authErr(LBAuthErrorCancelled, @"登录已停止"));
        return;
      }
      if (meNetErr) {
        completion(authErr(LBAuthErrorNetwork, @"读取站长身份信息失败，请重试"));
        return;
      }
      NSInteger meStatus = [(NSHTTPURLResponse *)meResp statusCode];
      if (meStatus < 200 || meStatus >= 300) {
        completion(parseGatewayHTTPError(meStatus, meData));
        return;
      }
      NSDictionary *me = meData.length ? [NSJSONSerialization JSONObjectWithData:meData options:0 error:nil] : nil;
      if (![me isKindOfClass:NSDictionary.class] || ![sessionId isEqual:me[@"session_id"]]) {
        completion(authErr(LBAuthErrorInvalidCallback, @"站长身份信息格式异常"));
        return;
      }
      NSError *commitErr = [self commitVerifiedLoginWithExchange:ex expiresIn:expiresIn meProfile:me origin:origin];
      completion(commitErr);
    }] resume];
  }] resume];
}

- (NSError *)commitVerifiedLoginWithExchange:(NSDictionary *)ex
                                   expiresIn:(NSNumber *)expiresIn
                                   meProfile:(NSDictionary *)me
                                      origin:(NSString *)origin {
  NSString *siteId = [me[@"site_id"] isKindOfClass:NSString.class] ? me[@"site_id"] : @"";
  NSString *subject = [me[@"subject"] isKindOfClass:NSString.class] ? me[@"subject"] : @"";
  NSString *memosInstance = [LBAuthSession normalizeHTTPSOrigin:me[@"memos_instance_id"]];
  NSNumber *memosUid = [me[@"memos_user_id"] isKindOfClass:NSNumber.class] ? me[@"memos_user_id"] : nil;
  NSNumber *repoId = [me[@"repository_id"] isKindOfClass:NSNumber.class] ? me[@"repository_id"] : nil;
  NSString *repoName = [me[@"repository"] isKindOfClass:NSString.class] ? me[@"repository"] : @"";
  NSArray *caps = [me[@"capabilities"] isKindOfClass:NSArray.class] ? me[@"capabilities"] : @[];
  NSDictionary *services = [me[@"services"] isKindOfClass:NSDictionary.class] ? me[@"services"] : @{};
  NSDictionary *features = [me[@"features"] isKindOfClass:NSDictionary.class] ? me[@"features"] : @{};

  NSString *terminalBase = [services[@"terminal_api_base"] isKindOfClass:NSString.class]
      ? services[@"terminal_api_base"]
      : LBDefaultAPIBase;

  if (!siteId.length || !subject.length || !memosInstance.length || !memosUid || !repoId || !repoName.length) {
    return authErr(LBAuthErrorInvalidCallback, @"站长绑定字段不完整，请联系部署者核对网关 D1 配置");
  }

  BOOL sameAccountAsBefore = (_bundle != nil &&
                              [_bundle[@"gatewayOrigin"] isEqualToString:origin] &&
                              [_bundle[@"siteID"] isEqualToString:siteId] &&
                              [_bundle[@"subject"] isEqualToString:subject]);

  // Preserve stable publishIdentityID when re-authenticating the exact same (origin, siteId, subject)
  NSString *publishIdentityID = sameAccountAsBefore && [_bundle[@"publishIdentityID"] isKindOfClass:NSString.class]
      ? _bundle[@"publishIdentityID"]
      : [NSString stringWithFormat:@"unified-%@-%@-%@", siteId, subject, NSUUID.UUID.UUIDString.lowercaseString];

  NSTimeInterval ttl = [expiresIn isKindOfClass:NSNumber.class] && expiresIn.doubleValue > 0 ? expiresIn.doubleValue : 900.0;
  NSTimeInterval accessExp = NSDate.date.timeIntervalSince1970 + ttl;

  NSMutableDictionary *nextBundle = [@{
    @"gatewayOrigin": origin,
    @"siteID": siteId,
    @"subject": subject,
    @"sessionID": ex[@"session_id"],
    @"accessToken": ex[@"access_token"],
    @"accessExpiresAt": @(accessExp),
    @"refreshToken": ex[@"refresh_token"],
    @"memosInstanceID": memosInstance,
    @"memosUserID": memosUid,
    @"repositoryID": repoId,
    @"repository": repoName,
    @"branch": [me[@"branch"] isKindOfClass:NSString.class] ? me[@"branch"] : @"main",
    @"terminalAPIBase": terminalBase,
    @"capabilities": caps,
    @"featureFlags": features,
    @"publishIdentityID": publishIdentityID,
  } mutableCopy];

  if (![self saveBundleToKeychain:nextBundle]) {
    return authErr(LBAuthErrorKeychainFailed, @"本机钥匙串保存站长会话失败，请检查应用签名权限");
  }

  if (!sameAccountAsBefore && _bundle) {
    [LBMemosDiskCache revokeSubjectBindingForBase:_bundle[@"memosInstanceID"] subject:_bundle[@"subject"]];
  }
  [self bumpIdentityEra];
  _bundle = nextBundle;
  _reauthenticationRequired = NO;

  // Switch off legacy fallback automatically upon successful unified GitHub login
  NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
  [ud setBool:NO forKey:kLegacyFallbackDefaultsKey];
  [ud setBool:YES forKey:kLegacyModeExplicitDefaultsKey];

  // Run same-device upgrade migration reconciler (preserving legacy Keychain items untouched until explicit retirement)
  [self reconcileSameDeviceMigrationWithMeProfile:me];
  LBStore.repo = repoName;
  [self resetAuthenticatedServices];

  // Bind Memos offline subject identity & trigger service refreshes
  [LBMemosDiskCache saveSubjectBindingForBase:memosInstance subject:subject userID:memosUid done:^(NSError *err) {
    (void)err;
  }];

  [LBMemosClient.shared validate:^(NSDictionary *u, NSError *e) {
    (void)u;
    if (!e) [LBMemoOutboxManager.shared resumePendingIfNeeded];
  }];
  [self prefetchChatTicketIfNeeded];
  [LBSync.shared refresh:nil];
  [LBSiteData.shared refreshAll:nil];
  if ([self hasCapability:@"github.publish"]) {
    [LBMdStore.shared syncFromGitHub:^(NSError *e) { (void)e; }];
  }

  [NSNotificationCenter.defaultCenter postNotificationName:LBAuthSessionDidChangeNotification object:self];
  return nil;
}

- (void)reconcileSameDeviceMigrationWithMeProfile:(NSDictionary *)me {
  NSMutableDictionary<NSString *, NSString *> *summary = [NSMutableDictionary dictionary];
  NSString *boundRepo = [me[@"repository"] isKindOfClass:NSString.class] ? me[@"repository"] : @"";
  NSString *prevRepo = LBStore.repo ?: @"";
  if ([prevRepo.lowercaseString isEqualToString:boundRepo.lowercaseString]) {
    summary[@"github"] = @"已核对一致（接续本地文章工作区）";
  } else {
    summary[@"github"] = [NSString stringWithFormat:@"仓库由 %@ 切换为 %@（原暂存予以隔离保护）", prevRepo, boundRepo];
  }

  NSString *boundMemos = [LBAuthSession normalizeHTTPSOrigin:me[@"memos_instance_id"]] ?: @"";
  NSString *prevMemos = [LBAuthSession normalizeHTTPSOrigin:[NSUserDefaults.standardUserDefaults stringForKey:@"LBMemosBaseURL"] ?: @"https://shuoshuo.ssaw.top"] ?: @"";
  if ([prevMemos isEqualToString:boundMemos]) {
    summary[@"memos"] = @"已核对一致（接续原实例草稿、缓存与待发队列）";
  } else {
    summary[@"memos"] = @"新实例空间（原实例缓存独立保留）";
  }

  summary[@"chat"] = @"已启用上海终端短期票据直连";

  [NSUserDefaults.standardUserDefaults setObject:summary forKey:kMigrationSummaryDefaultsKey];
}

#pragma mark - Coalesced Refresh & Ticket Providers

- (NSString *)currentImmediateAccessToken {
  return runOnMainSync(^id{
    if (self.legacyFallbackEnabled || !self->_bundle || self->_reauthenticationRequired) return nil;
    NSString *token = self->_bundle[@"accessToken"];
    NSTimeInterval exp = [self->_bundle[@"accessExpiresAt"] doubleValue];
    if (token.length && exp - NSDate.date.timeIntervalSince1970 > 45.0) {
      return token;
    }
    return nil;
  });
}

- (void)invalidateAccessTokenIfCurrent:(NSString *)accessToken {
  runOnMainSync(^id{
    if (accessToken.length && [self->_bundle[@"accessToken"] isEqual:accessToken]) {
      self->_bundle[@"accessExpiresAt"] = @0;
    }
    return nil;
  });
}

- (void)markReauthenticationRequired {
  _reauthenticationRequired = YES;
  _bundle[@"reauthenticationRequired"] = @YES;
  [self saveBundleToKeychain:_bundle];
  [self bumpIdentityEra];
  [self resetAuthenticatedServices];
  [NSNotificationCenter.defaultCenter postNotificationName:LBAuthSessionDidChangeNotification object:self];
}

- (void)getValidAccessToken:(void (^)(NSString *_Nullable, NSError *_Nullable))completion {
  if (!NSThread.isMainThread) {
    dispatch_async(dispatch_get_main_queue(), ^{ [self getValidAccessToken:completion]; });
    return;
  }
  if (!_bundle || self.legacyFallbackEnabled) {
    completion(nil, authErr(LBAuthErrorNotSignedIn, @"尚未登录站长账号"));
    return;
  }
  if (_reauthenticationRequired) {
    completion(nil, authErr(LBAuthErrorNotSignedIn, @"登录状态已失效，请回到设置页重新验证"));
    return;
  }

  NSString *token = _bundle[@"accessToken"];
  NSTimeInterval exp = [_bundle[@"accessExpiresAt"] doubleValue];
  NSTimeInterval now = NSDate.date.timeIntervalSince1970;
  if (token.length && exp - now > 45.0) {
    completion(token, nil);
    return;
  }

  [_refreshWaiters addObject:[completion copy]];
  if (_refreshWaiters.count > 1) return; // Single-flight coalescing

  NSString *refreshToken = _bundle[@"refreshToken"];
  NSString *origin = _bundle[@"gatewayOrigin"] ?: self.gatewayOrigin;
  NSUInteger eraAtStart = _identityEra;

  NSURL *url = [NSURL URLWithString:[origin stringByAppendingString:@"/v1/session/refresh"]];
  NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
  req.HTTPMethod = @"POST";
  [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
  [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
  req.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{ @"refresh_token": refreshToken ?: @"" } options:0 error:nil];

  [[_httpSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *netErr) {
    if (eraAtStart != self->_identityEra) return;
    NSArray *waiters = [self->_refreshWaiters copy];
    [self->_refreshWaiters removeAllObjects];

    if (netErr) {
      NSError *e = authErr(LBAuthErrorNetwork, @"网络暂不可用，稍后自动重试续期");
      for (void (^cb)(NSString *, NSError *) in waiters) cb(nil, e);
      return;
    }

    NSInteger st = [(NSHTTPURLResponse *)resp statusCode];
    if (st == 401 || st == 403) {
      // Session revoked or expired: pause background tasks, clear in-memory private views, and preserve local files!
      [self markReauthenticationRequired];
      NSError *authFailed = parseGatewayHTTPError(st, data);
      for (void (^cb)(NSString *, NSError *) in waiters) cb(nil, authFailed);
      return;
    }
    if (st < 200 || st >= 300) {
      NSError *upstream = parseGatewayHTTPError(st, data);
      for (void (^cb)(NSString *, NSError *) in waiters) cb(nil, upstream);
      return;
    }

    NSDictionary *j = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSString *newAccess = [j isKindOfClass:NSDictionary.class] ? j[@"access_token"] : nil;
    NSString *newRefresh = [j isKindOfClass:NSDictionary.class] ? j[@"refresh_token"] : nil;
    NSNumber *expiresIn = [j isKindOfClass:NSDictionary.class] ? j[@"expires_in"] : nil;

    if (![newAccess isKindOfClass:NSString.class] || !newAccess.length ||
        ![newRefresh isKindOfClass:NSString.class] || !newRefresh.length ||
        ![self->_bundle[@"sessionID"] isEqual:j[@"session_id"]]) {
      NSError *badFmt = authErr(LBAuthErrorNetwork, @"会话续期响应格式异常");
      for (void (^cb)(NSString *, NSError *) in waiters) cb(nil, badFmt);
      return;
    }

    NSTimeInterval ttl = [expiresIn isKindOfClass:NSNumber.class] && expiresIn.doubleValue > 0 ? expiresIn.doubleValue : 900.0;
    NSMutableDictionary *updated = [self->_bundle mutableCopy];
    updated[@"accessToken"] = newAccess;
    updated[@"accessExpiresAt"] = @(NSDate.date.timeIntervalSince1970 + ttl);
    updated[@"refreshToken"] = newRefresh;

    // Atomic single-item Keychain update; identityEra and publishIdentityID remain UNCHANGED!
    if (![self saveBundleToKeychain:updated]) {
      NSError *kcErr = authErr(LBAuthErrorKeychainFailed, @"无法写入钥匙串续期凭据");
      for (void (^cb)(NSString *, NSError *) in waiters) cb(nil, kcErr);
      return;
    }
    self->_bundle = updated;
    for (void (^cb)(NSString *, NSError *) in waiters) {
      if (eraAtStart == self->_identityEra) cb(newAccess, nil);
      else cb(nil, authErr(LBAuthErrorNotSignedIn, @"账号状态已切换"));
    }
  }] resume];
}

- (void)invalidateCachedChatTicketIfCurrent:(NSString *)ticket {
  runOnMainSync(^id{
    if ([self->_cachedChatTicket isEqual:ticket]) {
      self->_cachedChatTicket = nil;
      self->_cachedChatTicketExpiresAt = 0;
    }
    return nil;
  });
}

- (void)prefetchChatTicketIfNeeded {
  if (![self hasCapability:@"chat.owner"]) return;
  [self getValidChatTicket:^(NSString *ticket, NSError *error) {
    (void)ticket; (void)error;
  }];
}

- (void)getValidChatTicket:(void (^)(NSString *_Nullable, NSError *_Nullable))completion {
  if (!NSThread.isMainThread) {
    dispatch_async(dispatch_get_main_queue(), ^{ [self getValidChatTicket:completion]; });
    return;
  }
  if (![self hasCapability:@"chat.owner"]) {
    completion(nil, authErr(LBAuthErrorNotSignedIn, @"尚未登录站长账号或终端能力未开启"));
    return;
  }

  NSTimeInterval now = NSDate.date.timeIntervalSince1970;
  if (_cachedChatTicket.length && _cachedChatTicketExpiresAt - now > 45.0) {
    completion(_cachedChatTicket, nil);
    return;
  }

  [_ticketWaiters addObject:[completion copy]];
  if (_ticketWaiters.count > 1) return; // Single-flight coalescing

  NSUInteger eraAtStart = _identityEra;
  [self performGatewayJSON:@"POST" path:@"/v1/chat-ticket" query:nil body:nil idempotent:YES completion:^(NSDictionary *json, NSInteger status, NSError *error) {
    (void)status;
    if (eraAtStart != self->_identityEra) return;
    NSArray *waiters = [self->_ticketWaiters copy];
    [self->_ticketWaiters removeAllObjects];

    NSString *ticket = [json[@"token"] isKindOfClass:NSString.class] ? json[@"token"] : nil;
    NSNumber *expAt = [json[@"expires_at"] isKindOfClass:NSNumber.class] ? json[@"expires_at"] : nil;
    if (!error && (!ticket.length || !expAt || expAt.doubleValue <= NSDate.date.timeIntervalSince1970)) {
      error = authErr(LBAuthErrorNetwork, @"终端票据格式异常或已过期，请检查设备时间");
    }
    if (!error) {
      self->_cachedChatTicket = [ticket copy];
      self->_cachedChatTicketExpiresAt = expAt.doubleValue;
    }
    for (void (^cb)(NSString *, NSError *) in waiters) {
      if (eraAtStart == self->_identityEra) cb(error ? nil : ticket, error);
      else cb(nil, authErr(LBAuthErrorNotSignedIn, @"账号状态已切换"));
    }
  }];
}

#pragma mark - Gateway Requests

- (void)performGatewayRaw:(NSString *)method
                     path:(NSString *)path
                    query:(NSDictionary<NSString *, NSString *> *)query
                     body:(NSData *)body
              contentType:(NSString *)contentType
               idempotent:(BOOL)idempotent
                  timeout:(NSTimeInterval)timeout
               completion:(void (^)(NSData *_Nullable, NSHTTPURLResponse *_Nullable, NSError *_Nullable))completion {
  [self performGatewayRawInternal:method path:path query:query body:body contentType:contentType idempotent:idempotent timeout:timeout allowRefreshRetry:YES completion:completion];
}

- (void)performGatewayRawInternal:(NSString *)method
                             path:(NSString *)path
                            query:(NSDictionary<NSString *, NSString *> *)query
                             body:(NSData *)body
                      contentType:(NSString *)contentType
                       idempotent:(BOOL)idempotent
                          timeout:(NSTimeInterval)timeout
                allowRefreshRetry:(BOOL)allowRetry
                       completion:(void (^)(NSData *_Nullable, NSHTTPURLResponse *_Nullable, NSError *_Nullable))completion {
  NSUInteger era = self.identityEra;
  [self getValidAccessToken:^(NSString *accessToken, NSError *tokenErr) {
    if (tokenErr || !accessToken.length) {
      completion(nil, nil, tokenErr ?: authErr(LBAuthErrorNotSignedIn, @"尚未登录"));
      return;
    }
    if (era != self.identityEra) {
      completion(nil, nil, authErr(-999, @"站长账号状态已变更，操作已停止"));
      return;
    }

    NSString *origin = self.gatewayOrigin;
    NSURLComponents *comp = [NSURLComponents componentsWithString:[origin stringByAppendingString:path]];
    if (query.count) {
      NSMutableArray *items = [NSMutableArray arrayWithCapacity:query.count];
      for (NSString *k in [query.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [items addObject:[NSURLQueryItem queryItemWithName:k value:query[k]]];
      }
      comp.queryItems = items;
    }
    if (!comp.URL) {
      completion(nil, nil, authErr(LBAuthErrorInvalidConfig, @"网关请求路径无效"));
      return;
    }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:comp.URL];
    req.HTTPMethod = method;
    req.timeoutInterval = timeout > 0 ? timeout : 25.0;
    req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    req.HTTPShouldHandleCookies = NO;
    [req setValue:[@"Bearer " stringByAppendingString:accessToken] forHTTPHeaderField:@"Authorization"];
    [req setValue:@"no-store" forHTTPHeaderField:@"Cache-Control"];
    if (contentType.length) [req setValue:contentType forHTTPHeaderField:@"Content-Type"];
    if (body) req.HTTPBody = body;

    [[self->_httpSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *netErr) {
      if (era != self.identityEra) {
        completion(nil, nil, authErr(-999, @"站长账号状态已变更，操作已停止"));
        return;
      }
      NSHTTPURLResponse *http = [resp isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)resp : nil;
      if (netErr) {
        completion(nil, http, authErr(LBAuthErrorNetwork, @"管理网关网络连接失败，请稍后重试"));
        return;
      }
      if (http.statusCode == 401) {
        [self invalidateAccessTokenIfCurrent:accessToken];
        if (allowRetry && idempotent) {
          [self performGatewayRawInternal:method path:path query:query body:body contentType:contentType idempotent:idempotent timeout:timeout allowRefreshRetry:NO completion:completion];
          return;
        }
      }
      if (http.statusCode < 200 || http.statusCode >= 300) {
        completion(data, http, parseGatewayHTTPError(http.statusCode, data));
        return;
      }
      completion(data, http, nil);
    }] resume];
  }];
}

- (void)performGatewayJSON:(NSString *)method
                      path:(NSString *)path
                     query:(NSDictionary<NSString *, NSString *> *)query
                      body:(NSDictionary *)body
                idempotent:(BOOL)idempotent
                completion:(void (^)(NSDictionary *_Nullable, NSInteger, NSError *_Nullable))completion {
  NSData *encoded = body ? [NSJSONSerialization dataWithJSONObject:body options:0 error:nil] : nil;
  [self performGatewayRaw:method
                     path:path
                    query:query
                     body:encoded
              contentType:body ? @"application/json" : nil
               idempotent:idempotent
                  timeout:25.0
               completion:^(NSData *data, NSHTTPURLResponse *http, NSError *error) {
    NSInteger st = http.statusCode;
    NSDictionary *json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![json isKindOfClass:NSDictionary.class]) json = nil;
    if (error) {
      completion(json, st, error);
      return;
    }
    if (!json) {
      completion(nil, st, authErr(500, @"网关返回了无效的 JSON 数据"));
      return;
    }
    completion(json, st, nil);
  }];
}

- (void)refreshProfileWithCompletion:(void (^)(NSDictionary *_Nullable, NSError *_Nullable))completion {
  if (!self.signedIn || self.legacyFallbackEnabled) {
    if (completion) completion(nil, nil);
    return;
  }
  [self performGatewayJSON:@"GET" path:@"/v1/me" query:nil body:nil idempotent:YES completion:^(NSDictionary *me, NSInteger status, NSError *error) {
    (void)status;
    if (!error && me && self->_bundle) {
      NSMutableDictionary *updated = [self->_bundle mutableCopy];
      if ([me[@"capabilities"] isKindOfClass:NSArray.class]) updated[@"capabilities"] = me[@"capabilities"];
      if ([me[@"features"] isKindOfClass:NSDictionary.class]) updated[@"featureFlags"] = me[@"features"];
      if (![updated isEqualToDictionary:self->_bundle]) {
        BOOL hadChat = [self hasCapability:@"chat.owner"];
        BOOL hadMemos = [self hasCapability:@"memos.owner"];
        BOOL hadRepository = [self hasCapability:@"github.publish"];
        [self saveBundleToKeychain:updated];
        self->_bundle = updated;
        if (hadChat != [self hasCapability:@"chat.owner"] ||
            hadMemos != [self hasCapability:@"memos.owner"] ||
            hadRepository != [self hasCapability:@"github.publish"]) {
          [self bumpIdentityEra];
          [self resetAuthenticatedServices];
        }
        [NSNotificationCenter.defaultCenter postNotificationName:LBAuthSessionDidChangeNotification object:self];
      }
    }
    if (completion) completion(me, error);
  }];
}

#pragma mark - Device Management & Sign-Out

- (void)fetchDevices:(void (^)(NSArray<NSDictionary *> *_Nullable, NSString *_Nullable, NSError *_Nullable))completion {
  [self performGatewayJSON:@"GET" path:@"/v1/devices" query:nil body:nil idempotent:YES completion:^(NSDictionary *json, NSInteger status, NSError *error) {
    (void)status;
    if (error) {
      completion(nil, nil, error);
      return;
    }
    NSArray *devices = [json[@"devices"] isKindOfClass:NSArray.class] ? json[@"devices"] : @[];
    NSString *notice = [json[@"revocation_notice"] isKindOfClass:NSString.class] ? json[@"revocation_notice"] : nil;
    completion(devices, notice, nil);
  }];
}

- (void)revokeDevice:(NSString *)sessionID completion:(void (^)(BOOL, NSError *_Nullable))completion {
  if (!sessionID.length) {
    completion(NO, authErr(400, @"无效的设备会话标识"));
    return;
  }
  NSString *encoded = [sessionID stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
  NSString *path = [@"/v1/devices/" stringByAppendingString:encoded ?: sessionID];
  [self performGatewayJSON:@"DELETE" path:path query:nil body:nil idempotent:YES completion:^(NSDictionary *json, NSInteger status, NSError *error) {
    (void)status;
    if (error) {
      completion(NO, error);
      return;
    }
    BOOL current = [json[@"signed_out_current"] boolValue] || [sessionID isEqualToString:self.sessionID ?: @""];
    if (current) {
      [self signOutLocally];
    }
    completion(current, nil);
  }];
}

- (void)clearSessionStateAndLockLocalCaches {
  [self cancelPendingSignIn];
  NSString *oldInstance = _bundle[@"memosInstanceID"];
  NSString *oldSubject = _bundle[@"subject"];
  if (oldInstance.length && oldSubject.length) {
    [LBMemosDiskCache revokeSubjectBindingForBase:oldInstance subject:oldSubject];
  }
  [self deleteBundleFromKeychain];
  _bundle = nil;
  _reauthenticationRequired = NO;
  [self bumpIdentityEra];
  [self resetAuthenticatedServices];
  [NSNotificationCenter.defaultCenter postNotificationName:LBAuthSessionDidChangeNotification object:self];
}

- (void)resetAuthenticatedServices {
  [UNUserNotificationCenter.currentNotificationCenter removeAllDeliveredNotifications];
  [UNUserNotificationCenter.currentNotificationCenter setBadgeCount:0 withCompletionHandler:nil];
  [LBSync.shared resetBaseline];
  [LBMemosClient.shared reset];
  [LBSiteData.shared resetConnection];
}

- (void)signOutLocally {
  runOnMainSync(^id{
    [self clearSessionStateAndLockLocalCaches];
    return nil;
  });
}

@end

#pragma mark - Native Devices Sheet (LBDevicesViewController)

@interface LBDevicesViewController () <UITableViewDataSource, UITableViewDelegate>
@end

@implementation LBDevicesViewController {
  UITableView *_table;
  NSArray<NSDictionary *> *_devices;
  NSString *_revocationNotice;
  NSError *_loadError;
  BOOL _loading;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.title = @"已登录设备";
  self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                                         target:self
                                                                                         action:@selector(closeSheet)];
  self.navigationItem.rightBarButtonItem.style = UIBarButtonItemStyleProminent;

  _devices = @[];
  _table = LBGlassTable(self, self);
  _table.estimatedRowHeight = 96;
  UIRefreshControl *rc = [UIRefreshControl new];
  [rc addTarget:self action:@selector(reloadDevices) forControlEvents:UIControlEventValueChanged];
  _table.refreshControl = rc;

  [self buildFooterNotice];
  [self reloadDevices];
}

- (void)buildFooterNotice {
  UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 118)];
  UIVisualEffectView *glass = [LBTheme glassWithTint:[LBTheme.accentSoft colorWithAlphaComponent:0.55] interactive:NO];
  glass.cornerConfiguration = [UICornerConfiguration configurationWithUniformRadius:[UICornerRadius fixedRadius:18]];
  glass.translatesAutoresizingMaskIntoConstraints = NO;
  [wrap addSubview:glass];

  UILabel *text = [UILabel new];
  text.translatesAutoresizingMaskIntoConstraints = NO;
  text.numberOfLines = 0;
  text.font = [LBTheme wenkai:12.5 weight:UIFontWeightRegular];
  text.textColor = LBTheme.muted;
  text.text = @"撤销说明：撤销某台设备后，网关会立即拒绝该设备的管理请求、会话续期与新票据签发。为兼顾大陆直连上海 CloudBase 的低延迟本地验签，该设备已持有的终端短期票据最长在 5 分 30 秒内自动失效。";
  [glass.contentView addSubview:text];

  [NSLayoutConstraint activateConstraints:@[
    [glass.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
    [glass.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-12],
    [glass.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:16],
    [glass.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-16],
    [text.topAnchor constraintEqualToAnchor:glass.contentView.topAnchor constant:12],
    [text.bottomAnchor constraintEqualToAnchor:glass.contentView.bottomAnchor constant:-12],
    [text.leadingAnchor constraintEqualToAnchor:glass.contentView.leadingAnchor constant:14],
    [text.trailingAnchor constraintEqualToAnchor:glass.contentView.trailingAnchor constant:-14],
  ]];
  _table.tableFooterView = wrap;
}

- (void)closeSheet {
  [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)reloadDevices {
  if (_loading) return;
  _loading = YES;
  _loadError = nil;
  [self updateEmptyState];
  __weak typeof(self) weakSelf = self;
  [LBAuthSession.shared fetchDevices:^(NSArray<NSDictionary *> *devices, NSString *notice, NSError *error) {
    typeof(self) self = weakSelf;
    if (!self) return;
    self->_loading = NO;
    [self->_table.refreshControl endRefreshing];
    self->_loadError = error;
    if (!error) {
      self->_devices = devices ?: @[];
      self->_revocationNotice = notice;
    }
    [self updateEmptyState];
    [self->_table reloadData];
  }];
}

- (void)updateEmptyState {
  __weak typeof(self) weakSelf = self;
  if (_loading && !_devices.count) {
    _table.backgroundView = LBNotice(@"iphone.gen3", @"正在读取设备列表…", @"正在向管理网关核对当前站长账号下的有效设备会话。", nil, nil);
  } else if (_loadError && !_devices.count) {
    _table.backgroundView = LBNotice(@"exclamationmark.triangle", @"读取设备失败", _loadError.localizedDescription, @"重试", ^{ [weakSelf reloadDevices]; });
  } else if (!_devices.count) {
    _table.backgroundView = LBNotice(@"checkmark.shield", @"暂无在线设备", @"当前没有处于有效期内的设备会话。", nil, nil);
  } else {
    _table.backgroundView = nil;
  }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
  return (NSInteger)_devices.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
  LBCardCell *cell = [tableView dequeueReusableCellWithIdentifier:@"card" forIndexPath:indexPath];
  NSDictionary *d = _devices[(NSUInteger)indexPath.row];
  BOOL isCurrent = [d[@"current"] boolValue];
  NSString *name = [d[@"device_name"] isKindOfClass:NSString.class] && [d[@"device_name"] length] ? d[@"device_name"] : @"iOS 设备";
  long long lastUsedSec = [d[@"last_used_at"] longLongValue];
  long long createdSec = [d[@"created_at"] longLongValue];

  cell.titleLabel.text = name;
  cell.titleLabel.font = [LBTheme rounded:15 weight:UIFontWeightSemibold];
  cell.metaLabel.text = lastUsedSec > 0 ? [NSString stringWithFormat:@"最近活跃：%@", LBRelativeTime(lastUsedSec * 1000)] : @"刚刚登录";
  cell.metaLabel.font = [LBTheme wenkai:12 weight:UIFontWeightRegular];
  cell.bodyLabel.text = createdSec > 0 ? [NSString stringWithFormat:@"首次授权：%@", LBDateText([NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)createdSec])] : nil;
  cell.bodyLabel.font = [LBTheme mono:11 weight:UIFontWeightRegular];
  cell.bodyLabel.textColor = LBTheme.muted;

  if (isCurrent) {
    [cell setCardTint:LBTheme.accentSoft];
    [cell.extraStack addArrangedSubview:LBChip(@"本机当前会话", UIColor.systemGreenColor)];
  } else {
    [cell.extraStack addArrangedSubview:LBChip(@"支持左滑或点按撤销", LBTheme.muted)];
  }
  [cell.extraStack addArrangedSubview:[UIView new]];

  UIButtonConfiguration *btnCfg = [UIButtonConfiguration glassButtonConfiguration];
  btnCfg.title = isCurrent ? @"退出" : @"撤销";
  btnCfg.baseForegroundColor = UIColor.systemRedColor;
  btnCfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
  __weak typeof(self) weakSelf = self;
  NSString *sid = [d[@"session_id"] isKindOfClass:NSString.class] ? d[@"session_id"] : @"";
  UIButton *revokeBtn = [LBHitButton buttonWithConfiguration:btnCfg primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
    [weakSelf confirmRevokeSessionID:sid deviceName:name isCurrent:isCurrent];
  }]];
  cell.trailingView = revokeBtn;
  [cell finishConfiguration];
  return cell;
}

- (void)tableView:(UITableView *)tableView willBeginEditingRowAtIndexPath:(NSIndexPath *)indexPath {
  LBStyleSwipeActions(tableView);
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
  NSDictionary *d = _devices[(NSUInteger)indexPath.row];
  BOOL isCurrent = [d[@"current"] boolValue];
  NSString *sid = [d[@"session_id"] isKindOfClass:NSString.class] ? d[@"session_id"] : @"";
  NSString *name = [d[@"device_name"] isKindOfClass:NSString.class] ? d[@"device_name"] : @"设备";
  __weak typeof(self) weakSelf = self;
  UIContextualAction *act = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
                                                                    title:isCurrent ? @"退出本机" : @"撤销设备"
                                                                  handler:^(UIContextualAction *action, UIView *sourceView, void (^completionHandler)(BOOL)) {
    [weakSelf confirmRevokeSessionID:sid deviceName:name isCurrent:isCurrent];
    completionHandler(NO);
  }];
  return [UISwipeActionsConfiguration configurationWithActions:@[ act ]];
}

- (void)confirmRevokeSessionID:(NSString *)sid deviceName:(NSString *)name isCurrent:(BOOL)isCurrent {
  if (!sid.length) return;
  NSString *title = isCurrent ? @"退出当前设备登录？" : [NSString stringWithFormat:@"撤销「%@」的登录权限？", name];
  NSString *msg = isCurrent
      ? @"退出后将清除本机站长会话与内存票据，并锁定私密缓存入口；本地草稿与文章目录保留在设备中不会丢失。"
      : @"撤销后网关立即拒绝该设备的管理请求与续期；其已签发的上海终端短期票据最长在 5 分 30 秒内失效。";
  UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
  __weak typeof(self) weakSelf = self;
  [alert addAction:[UIAlertAction actionWithTitle:isCurrent ? @"退出本机" : @"确认撤销" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
    [LBAuthSession.shared revokeDevice:sid completion:^(BOOL signedOutCurrent, NSError *error) {
      typeof(self) self = weakSelf;
      if (!self) return;
      if (error) {
        UIAlertController *errAlert = [UIAlertController alertControllerWithTitle:@"操作未能完成" message:error.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
        [errAlert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:errAlert animated:YES completion:nil];
        return;
      }
      [[UINotificationFeedbackGenerator feedbackGeneratorForView:self.view] notificationOccurred:UINotificationFeedbackTypeSuccess];
      if (signedOutCurrent) {
        [self dismissViewControllerAnimated:YES completion:nil];
      } else {
        [self reloadDevices];
      }
    }];
  }]];
  [self presentViewController:alert animated:YES completion:nil];
}

@end

void LBStartUnifiedSignIn(UIViewController *from) {
  if (!from) return;
  UIViewController *top = from;
  while (top.presentedViewController) top = top.presentedViewController;
  __weak UIViewController *weakTop = top;
  [LBAuthSession.shared signInFromViewController:top completion:^(NSError *error) {
    UIViewController *host = weakTop;
    if (!host) return;
    if (!error) {
      [[UINotificationFeedbackGenerator feedbackGeneratorForView:host.view] notificationOccurred:UINotificationFeedbackTypeSuccess];
      return;
    }
    if (error.code == LBAuthErrorCancelled) return;
    [[UINotificationFeedbackGenerator feedbackGeneratorForView:host.view] notificationOccurred:UINotificationFeedbackTypeError];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"统一登录未完成"
                                                                   message:error.localizedDescription
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
    UIViewController *presenter = host;
    while (presenter.presentedViewController) presenter = presenter.presentedViewController;
    [presenter presentViewController:alert animated:YES completion:nil];
  }];
}
