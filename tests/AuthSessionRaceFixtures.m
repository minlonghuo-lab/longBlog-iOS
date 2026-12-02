#import <Foundation/Foundation.h>

static NSString *const kIdentityEraDefaultsKey = @"LBAuthRaceFixtureEra";
static NSString *const LBAuthErrorDomain = @"LBAuthFixtureError";
static NSString *const LBAuthSessionDidChangeNotification = @"LBAuthFixtureSessionDidChange";
static const NSInteger LBAuthErrorNotSignedIn = 401;
static const NSInteger LBAuthErrorNetwork = -1;
static const NSInteger LBAuthErrorKeychainFailed = 1004;
static const NSInteger LBAuthErrorRepoRepairRequired = 5031;
static const NSInteger LBAuthErrorFeatureDisabled = 5032;

typedef void (^TokenCompletion)(NSString *, NSError *);
typedef void (^HTTPCompletion)(NSData *, NSURLResponse *, NSError *);

@interface ControlledTask : NSObject
- (void)resume;
@end

@implementation ControlledTask
- (void)resume {}
@end

@interface ControlledTransport : NSObject
@property (nonatomic, strong) NSMutableArray<HTTPCompletion> *responses;
- (ControlledTask *)dataTaskWithRequest:(NSURLRequest *)request completionHandler:(HTTPCompletion)completion;
@end

@implementation ControlledTransport
- (ControlledTask *)dataTaskWithRequest:(NSURLRequest *)request completionHandler:(HTTPCompletion)completion {
  NSAssert([request.URL.path isEqual:@"/v1/session/refresh"], @"Unexpected fixture endpoint");
  [self.responses addObject:completion];
  return [ControlledTask new];
}
@end

@interface AuthFixture : NSObject
- (void)getValidAccessToken:(TokenCompletion)completion;
- (void)invalidateAccessTokenIfCurrent:(NSString *)accessToken;
- (NSString *)currentImmediateAccessToken;
- (void)setSession:(NSString *)session;
- (void)respond:(NSUInteger)index status:(NSInteger)status session:(NSString *)session;
@end

@implementation AuthFixture {
  NSMutableDictionary *_bundle;
  NSMutableArray<TokenCompletion> *_refreshWaiters;
  NSMutableArray<TokenCompletion> *_ticketWaiters;
  ControlledTransport *_httpSession;
  NSString *_cachedChatTicket;
  NSTimeInterval _cachedChatTicketExpiresAt;
  NSUInteger _identityEra;
  BOOL _reauthenticationRequired;
}

- (instancetype)init {
  if ((self = [super init])) {
    _httpSession = [ControlledTransport new];
    _httpSession.responses = [NSMutableArray array];
    _refreshWaiters = [NSMutableArray array];
    _ticketWaiters = [NSMutableArray array];
  }
  return self;
}

- (NSString *)gatewayOrigin { return @"https://example.test"; }
- (BOOL)legacyFallbackEnabled { return NO; }
- (BOOL)saveBundleToKeychain:(NSDictionary *)bundle { return bundle != nil; }
- (void)resetAuthenticatedServices {}

#include "AuthSessionMethods.inc"

- (void)setSession:(NSString *)session {
  [self bumpIdentityEra];
  _reauthenticationRequired = NO;
  _bundle = [@{@"sessionID": session, @"refreshToken": @"initial", @"accessExpiresAt": @0} mutableCopy];
}

- (void)respond:(NSUInteger)index status:(NSInteger)status session:(NSString *)session {
  NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc]
      initWithURL:[NSURL URLWithString:self.gatewayOrigin] statusCode:status HTTPVersion:@"HTTP/1.1" headerFields:nil];
  NSData *data = [NSJSONSerialization dataWithJSONObject:@{
    @"access_token": [session stringByAppendingString:@"-access"],
    @"refresh_token": [session stringByAppendingString:@"-refresh"],
    @"session_id": session,
  } options:0 error:nil];
  _httpSession.responses[index](data, response, nil);
}
@end

#define CHECK(condition) do { if (!(condition)) { fprintf(stderr, "Failed: %s\n", #condition); return 1; } } while (0)

int main(void) {
  @autoreleasepool {
    AuthFixture *auth = [AuthFixture new];
    __block BOOL oldCancelled = NO;
    __block NSString *activeToken = nil;
    [auth setSession:@"old"];
    [auth getValidAccessToken:^(NSString *token, NSError *error) { oldCancelled = !token && error.code == 401; }];

    [auth setSession:@"new"];
    [auth getValidAccessToken:^(NSString *token, NSError *error) { activeToken = error ? @"error" : token; }];
    [auth respond:0 status:401 session:@"old"];
    CHECK(activeToken == nil);

    [auth respond:1 status:200 session:@"new"];
    CHECK([activeToken isEqual:@"new-access"]);
    [auth invalidateAccessTokenIfCurrent:@"old-access"];
    CHECK([auth.currentImmediateAccessToken isEqual:@"new-access"]);
    [auth invalidateAccessTokenIfCurrent:@"new-access"];
    CHECK(auth.currentImmediateAccessToken == nil);

    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:1];
    while (!oldCancelled && deadline.timeIntervalSinceNow > 0) {
      [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    CHECK(oldCancelled);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kIdentityEraDefaultsKey];
    return 0;
  }
}
