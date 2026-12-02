#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const LBDefaultOwnerGatewayOrigin;
extern NSString *const LBAuthCallbackScheme;
extern NSString *const LBAuthCallbackURI;
extern NSString *const LBAuthSessionDidChangeNotification;
extern NSString *const LBAuthErrorDomain;

typedef NS_ENUM(NSInteger, LBAuthErrorCode) {
  LBAuthErrorNotSignedIn = 401,
  LBAuthErrorForbidden = 403,
  LBAuthErrorCancelled = 1001,
  LBAuthErrorInvalidCallback = 1002,
  LBAuthErrorInvalidConfig = 1003,
  LBAuthErrorKeychainFailed = 1004,
  LBAuthErrorRepoRepairRequired = 5031,
  LBAuthErrorFeatureDisabled = 5032,
  LBAuthErrorNetwork = -1,
};

@interface LBAuthSession : NSObject

+ (instancetype)shared;

/// Trusted owner-api HTTPS origin (e.g. https://owner-api.ssaw.top).
/// Changing this origin clears active credentials and isolates local caches.
@property (nonatomic, copy, readonly) NSString *gatewayOrigin;
- (BOOL)updateGatewayOrigin:(NSString *)origin error:(NSError *_Nullable *_Nullable)error;

/// Explicit rollback switch allowing pre-existing legacy per-service tokens to be used.
@property (nonatomic) BOOL legacyFallbackEnabled;

/// YES when an owner unified session is stored in Keychain for the current gatewayOrigin.
@property (nonatomic, readonly) BOOL signedIn;

/// YES when refresh token expired or device was revoked server-side; local data stays intact.
@property (nonatomic, readonly) BOOL reauthenticationRequired;

/// Changes when the active session or connection mode changes, never on ordinary token refresh.
@property (nonatomic, readonly) NSUInteger identityEra;

/// Stable random UUID per (gatewayOrigin, siteId, subject) era for Git publish checkpoints.
@property (nonatomic, copy, readonly, nullable) NSString *publishIdentityID;

@property (nonatomic, copy, readonly, nullable) NSString *siteID;
@property (nonatomic, copy, readonly, nullable) NSString *subject;
@property (nonatomic, copy, readonly, nullable) NSString *sessionID;
@property (nonatomic, copy, readonly, nullable) NSString *memosInstanceID;
@property (nonatomic, strong, readonly, nullable) NSNumber *memosUserID;
@property (nonatomic, strong, readonly, nullable) NSNumber *repositoryID;
@property (nonatomic, copy, readonly, nullable) NSString *repository;
@property (nonatomic, copy, readonly, nullable) NSString *branch;
@property (nonatomic, copy, readonly, nullable) NSString *memosTransportBase;
@property (nonatomic, copy, readonly, nullable) NSString *terminalAPIBase;
@property (nonatomic, copy, readonly) NSArray<NSString *> *capabilities;
@property (nonatomic, copy, readonly) NSDictionary<NSString *, NSNumber *> *featureFlags;
@property (nonatomic, copy, readonly) NSDictionary<NSString *, NSString *> *migrationSummary;

/// True when unified mode is active (not legacyFallbackEnabled), signedIn, not reauthenticationRequired, and capability + feature flag allow it.
- (BOOL)hasCapability:(NSString *)capability;

/// Launches ASWebAuthenticationSession (PKCE S256) from the foreground view controller.
- (void)signInFromViewController:(UIViewController *)presentingController
                      completion:(void (^)(NSError *_Nullable error))completion;

/// Synchronous non-expired access token if >45s validity remains; nil if refresh is needed.
- (nullable NSString *)currentImmediateAccessToken;

/// Coalesced single-flight access token getter; automatically rotates via POST /v1/session/refresh when expiring.
- (void)getValidAccessToken:(void (^)(NSString *_Nullable accessToken, NSError *_Nullable error))completion;
/// Invalidate only the bearer rejected by the server, preserving a concurrently refreshed bearer.
- (void)invalidateAccessTokenIfCurrent:(nullable NSString *)accessToken;

/// Coalesced single-flight 5-minute ES256 terminal chat ticket getter; cached in memory only.
- (void)getValidChatTicket:(void (^)(NSString *_Nullable ticket, NSError *_Nullable error))completion;
- (void)invalidateCachedChatTicketIfCurrent:(NSString *)ticket;
- (void)prefetchChatTicketIfNeeded;

/// Refreshes /v1/me profile & feature flags in foreground when signed in.
- (void)refreshProfileWithCompletion:(nullable void (^)(NSDictionary *_Nullable profile, NSError *_Nullable error))completion;

/// Authenticated JSON/Data gateway request with automatic 1-time token refresh if access token just expired on read.
- (void)performGatewayJSON:(NSString *)method
                      path:(NSString *)path
                     query:(nullable NSDictionary<NSString *, NSString *> *)query
                      body:(nullable NSDictionary *)body
                idempotent:(BOOL)idempotent
                completion:(void (^)(NSDictionary *_Nullable json, NSInteger status, NSError *_Nullable error))completion;

- (void)performGatewayRaw:(NSString *)method
                     path:(NSString *)path
                    query:(nullable NSDictionary<NSString *, NSString *> *)query
                     body:(nullable NSData *)body
              contentType:(nullable NSString *)contentType
               idempotent:(BOOL)idempotent
                  timeout:(NSTimeInterval)timeout
               completion:(void (^)(NSData *_Nullable data, NSHTTPURLResponse *_Nullable response, NSError *_Nullable error))completion;

/// Device session management (/v1/devices).
- (void)fetchDevices:(void (^)(NSArray<NSDictionary *> *_Nullable devices, NSString *_Nullable notice, NSError *_Nullable error))completion;
- (void)revokeDevice:(NSString *)sessionID completion:(void (^)(BOOL signedOutCurrent, NSError *_Nullable error))completion;

/// Clears Keychain unified session & memory tickets, locks private caches, and increments identityEra without deleting local user files.
- (void)signOutLocally;

/// Exposed pure helpers for contract tests.
+ (nullable NSString *)normalizeHTTPSOrigin:(NSString *)raw;
+ (NSString *)pkceChallengeForVerifier:(NSString *)verifier;
+ (BOOL)validateCallbackURL:(nullable NSURL *)callbackURL
              expectedState:(NSString *)expectedState
                       code:(NSString *_Nullable *_Nullable)outCode
                      error:(NSError *_Nullable *_Nullable)outError;

@end

/// Native glass sheet listing signed-in devices with remote revocation & revocation-window notice.
@interface LBDevicesViewController : UIViewController
@end

/// Launches unified GitHub sign-in directly from any view controller without opening manual settings.
void LBStartUnifiedSignIn(UIViewController *from);

NS_ASSUME_NONNULL_END
