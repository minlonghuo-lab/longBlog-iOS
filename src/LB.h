// LongBlog Inbox — shared declarations.
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>

#if LB_SWIFT_CORE
#import "LongBlogCore-Swift.h"
#endif

NS_ASSUME_NONNULL_BEGIN

extern NSString *const LBDefaultAPIBase;
extern NSString *const LBRefreshTaskID;
extern NSString *const LBSyncDidChange;        // posted on main queue after every sync
extern NSString *const LBOpenSessionRequest;   // userInfo[@"sessionId"]
extern NSString *const LBAppearanceDidChange;  // posted on main queue when light/dark/system mode changes
extern NSString *const LBFontModeDidChange;    // posted on main queue when LJH system-font mode changes

typedef NS_ENUM(NSInteger, LBAppearanceMode) {
  LBAppearanceSystem = 0,
  LBAppearanceLight = 1,
  LBAppearanceDark = 2,
};

#pragma mark - Theme (blog palette: paper + terracotta)
@interface LBTheme : NSObject
+ (UIColor *)accent;
+ (UIColor *)accentSoft;
+ (UIColor *)paper;
+ (UIColor *)surface;
+ (UIColor *)ink;
+ (UIColor *)muted;
+ (UIFont *)mono:(CGFloat)size weight:(UIFontWeight)w;
+ (UIFont *)rounded:(CGFloat)size weight:(UIFontWeight)w;
+ (UIFont *)wenkai:(CGFloat)size weight:(UIFontWeight)w;
+ (UIFont *)textStyle:(UIFontTextStyle)style;
+ (void)registerAppFonts;
+ (BOOL)usesSystemFont;
+ (void)setUsesSystemFont:(BOOL)usesSystemFont;
+ (LBAppearanceMode)appearanceMode;
+ (void)setAppearanceMode:(LBAppearanceMode)mode;
+ (UIUserInterfaceStyle)resolvedInterfaceStyle;
+ (void)applyAppearanceToWindow:(nullable UIWindow *)window;
+ (void)applyAppearanceToAllWindows;
/// Stable warm gradient per session, so avatars stay recognisable.
+ (NSArray *)gradientForSession:(NSString *)sid;
+ (UIVisualEffectView *)glassWithTint:(nullable UIColor *)tint interactive:(BOOL)interactive;
@end

/// Slowly drifting aurora blobs — the content the glass refracts.
@interface LBAuroraView : UIView
@end

@interface LBAvatarView : UIView
- (void)setSession:(NSString *)sid;
@end

/// Button that guarantees at least a 44x44 pt touch hit region per Apple HIG,
/// even when its visual pill/icon bounds are more compact.
@interface LBHitButton : UIButton
@end

#pragma mark - Data
#if !LB_SWIFT_CORE
@interface LBMessage : NSObject
@property (nonatomic, copy) NSString *mid, *sender, *text;
@property (nonatomic) long long createdAt;
@property (nonatomic) NSInteger sequence;
@property (nonatomic) BOOL pending, failed;
+ (nullable instancetype)fromJSON:(NSDictionary *)d;
- (BOOL)fromVisitor;
@end

@interface LBSession : NSObject
@property (nonatomic, copy) NSString *sessionId;
@property (nonatomic) long long createdAt, expiresAt;
@property (nonatomic) BOOL archived;
@property (nonatomic) long long archivedAt, archiveExpiresAt;
@property (nonatomic) NSInteger sequence, lastUserSequence;
@property (nonatomic, strong) LBMessage *last;
+ (nullable instancetype)fromJSON:(NSDictionary *)d;
- (NSString *)shortId;
@end

#endif

#pragma mark - Terminal API
@interface LBAPI : NSObject
+ (instancetype)shared;
@property (nonatomic, copy, readonly) NSString *baseURL;
@property (nonatomic, readonly) NSUInteger connectionRevision;
- (BOOL)configured;
- (void)fetchSessions:(void (^)(NSArray<LBSession *> *_Nullable s, NSError *_Nullable e))done;
- (void)fetchArchivedSessions:(nullable NSString *)cursor
                        done:(void (^)(NSArray<LBSession *> *_Nullable sessions, NSString *_Nullable nextCursor, NSError *_Nullable e))done;
- (void)deleteArchivedSession:(NSString *)sid done:(void (^)(NSError *_Nullable error))done;
- (void)fetchSessionContact:(NSString *)sid done:(void (^)(NSDictionary *_Nullable contact, NSError *_Nullable error))done;
- (void)fetchArchivedMessages:(NSString *)sid after:(NSInteger)cursor
                         done:(void (^)(NSArray<LBMessage *> *_Nullable messages, NSInteger cursor, NSError *_Nullable e))done;
- (void)fetchMessages:(NSString *)sid after:(NSInteger)cursor
                 done:(void (^)(NSArray<LBMessage *> *_Nullable m, NSInteger cursor, NSError *_Nullable e))done;
- (void)reply:(NSString *)sid messageId:(NSString *)mid text:(NSString *)text
         done:(void (^)(LBMessage *_Nullable m, NSError *_Nullable e))done;
+ (NSString *)randomHex:(NSUInteger)bytes;
@end

#pragma mark - Sync engine: polling, unread state, local notifications
@interface LBSync : NSObject
+ (instancetype)shared;
@property (nonatomic, readonly) NSArray<LBSession *> *sessions;
@property (nonatomic, readonly, nullable) NSError *lastError;
@property (nonatomic, readonly, nullable) NSDate *lastSync;
@property (nonatomic, readonly, getter=isSyncing) BOOL syncing;
@property (nonatomic) BOOL inboxVisible;
@property (nonatomic, copy, nullable) NSString *activeSession; // no banners for the open chat
- (void)refresh:(nullable void (^)(BOOL newData))done;
- (BOOL)isUnread:(LBSession *)s;
- (NSSet<NSString *> *)unreadSessionIDs;
- (NSInteger)unreadCount;
- (void)markRead:(NSString *)sid upTo:(NSInteger)userSequence;
- (void)startForegroundPolling;
- (void)stopForegroundPolling;
- (void)scheduleBackgroundRefresh;
- (void)resetBaseline;
@end

#pragma mark - Controllers
@interface LBInboxViewController : UIViewController
- (void)openSession:(NSString *)sid animated:(BOOL)animated;
@end
@interface LBChatViewController : UIViewController
- (instancetype)initWithSession:(LBSession *)s;
@property (nonatomic, readonly) NSString *sessionId;
@end
@interface LBSettingsViewController : UIViewController
@end

@interface LBAppDelegate : UIResponder <UIApplicationDelegate, UNUserNotificationCenterDelegate>
@end
@interface LBSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong, nullable) UIWindow *window;
@end

NSString *LBRelativeTime(long long ms);
NSString *LBRemaining(long long expiresAtMs);

#pragma mark - Site management (dashboard / posts / shuoshuo / site config)
extern NSString *const LBSiteDataDidChange;

@interface LBKeychain : NSObject
+ (nullable NSString *)get:(NSString *)account;
+ (void)set:(nullable NSString *)value account:(NSString *)account;
@end

/// Non-secret preferences.
@interface LBStore : NSObject
+ (NSString *)siteURL;            // https://huowenlong.com
+ (void)setSiteURL:(NSString *)v;
+ (NSString *)repo;               // owner/name
+ (void)setRepo:(NSString *)v;
+ (NSArray<NSString *> *)certHosts;
+ (void)setCertHosts:(NSString *)commaSeparated;
@end

@interface LBHTTP : NSObject
+ (void)JSON:(NSString *)method url:(NSURL *)url headers:(nullable NSDictionary *)headers body:(nullable NSDictionary *)body
        done:(void (^)(id _Nullable json, NSInteger status, NSError *_Nullable e))done;
+ (void)certificateExpiry:(NSString *)host done:(void (^)(NSDate *_Nullable expiry, NSError *_Nullable e))done;
+ (void)image:(NSURL *)url done:(void (^)(UIImage *_Nullable img))done;
@end

@interface LBGitHub : NSObject
+ (instancetype)shared;
- (BOOL)configured;
/// Capture the bound repository and active session identity for an asynchronous operation.
- (instancetype)initWithRepository:(NSString *)repository;
@property (nonatomic, readonly) NSString *repository;
/// On a transaction-scoped client, count only files verified against the gateway digest.
@property (nonatomic, copy, nullable) void (^articleUploadProgress)(NSUInteger completed, NSUInteger total);
- (void)getArticleDataAtPath:(NSString *)path head:(NSString *)head expectedSHA:(nullable NSString *)expectedSHA
                        done:(void (^)(NSData *_Nullable data, NSString *_Nullable sha, NSError *_Nullable e))done;
/// Immutable main snapshot: head, treeSHA, files (path -> Git tree entry). Truncation is an error.
- (void)articleSnapshot:(void (^)(NSDictionary *_Nullable snapshot, NSError *_Nullable e))done;
/// NSData updates and NSNull deletions are sent in a single gateway publish transaction.
- (void)commitChanges:(NSDictionary<NSString *, id> *)changes snapshot:(NSDictionary *)snapshot message:(NSString *)message
                 done:(void (^)(NSDictionary *_Nullable result, NSError *_Nullable e))done;
/// prepared runs synchronously on main before the gateway applies the transaction. Persist pending
/// {repository,credentialID,base,commit,shas}; return NO to stop without updating the ref.
/// Pending must survive errors/account changes until a read-only recovery confirms it.
- (void)commitChanges:(NSDictionary<NSString *, id> *)changes snapshot:(NSDictionary *)snapshot message:(NSString *)message
             prepared:(BOOL (^_Nullable)(NSDictionary *pending, NSError *_Nullable *_Nullable error))prepared
                 done:(void (^)(NSDictionary *_Nullable result, NSError *_Nullable e))done;
/// Required before recovering persisted pending. Random Keychain credentialID
/// identifies the session lineage or the same device’s pre-upgrade checkpoint.
/// NO means preserve pending and require manual reconciliation, never replay it.
- (BOOL)matchesPendingIdentity:(NSDictionary *)pending;
/// Read-only recovery: {state:applied|unchanged|conflict,head}. Applied includes a
/// descendant of desired commit. Unchanged is NOT permission to resend a write.
/// Unknown=-2; identity changed=-999. Never force, rebase or recreate the article.
- (void)confirmPending:(NSDictionary *)pending
                  done:(void (^)(NSDictionary *_Nullable result, NSError *_Nullable e))done;
- (void)publishSiteConfigChanges:(NSDictionary *)changes baseHead:(NSString *)baseHead baseBlob:(NSString *)baseBlob message:(NSString *)message
                            done:(void (^)(NSString *_Nullable commitSha, NSError *_Nullable e))done;
- (void)headCommit:(void (^)(NSDictionary *_Nullable commit, NSError *_Nullable e))done;
@end

@interface LBEnvLine : NSObject
@property (nonatomic, copy) NSString *raw;
@property (nonatomic, copy, nullable) NSString *key, *value;
@end

/// Line-preserving editor for the site's `.env` (dotenv as read by Vite).
/// Untouched lines are written back byte-for-byte; edited lines become KEY=<quoted>.
@interface LBEnvFile : NSObject
+ (instancetype)parse:(NSString *)text;
@property (nonatomic, readonly) NSMutableArray<LBEnvLine *> *lines;
- (nullable NSString *)valueFor:(NSString *)key;
/// Returns an error message, or nil on success.
- (nullable NSString *)updateValue:(NSString *)value forKey:(NSString *)key;
- (NSString *)serialize;
- (NSDictionary<NSString *, NSString *> *)values;
/// [{title, help, keys:[{key, help}], friends:BOOL}]
- (NSArray<NSDictionary *> *)sections;
- (NSArray<NSNumber *> *)friendIndexes;
- (NSInteger)addFriend;
- (void)removeFriend:(NSInteger)index;
- (NSArray<NSString *> *)validate;
+ (NSString *)labelFor:(NSString *)key;
+ (BOOL)isBoolean:(NSString *)key;
@end

@interface LBSiteData : NSObject
+ (instancetype)shared;
@property (nonatomic, readonly, nullable) NSDictionary *publicArticleStats; // deployed RSS count and latest publication
@property (nonatomic, readonly, nullable) NSArray<NSDictionary *> *posts;   // newest first
@property (nonatomic, readonly, nullable) NSArray<NSDictionary *> *memos;   // newest first
@property (nonatomic, readonly, nullable) NSDictionary *memosVersion;
@property (nonatomic, readonly, nullable) NSString *envText, *envSha, *envHead;
@property (nonatomic, readonly, nullable) NSDictionary *head;   // sha, message, date, url
@property (nonatomic, readonly, nullable) NSDictionary *build;  // commit, builtAt
@property (nonatomic, readonly) NSDictionary<NSString *, id> *certs; // host -> NSDate | NSError
@property (nonatomic, readonly) NSDictionary<NSString *, NSError *> *errors;
- (void)resetConnection;
- (void)refreshAll:(nullable void (^)(void))done;
- (void)refreshPublicArticles:(nullable void (^)(void))done;
- (void)refreshPosts:(nullable void (^)(void))done;
- (void)refreshMemos:(nullable void (^)(void))done;
- (void)refreshEnv:(nullable void (^)(void))done;
- (void)refreshDeploy:(nullable void (^)(void))done;
- (void)didCommitEnv:(NSString *)text commit:(NSString *)commitSha;
/// Human-readable deploy state; *pending is YES while a build is expected.
- (NSString *)deployState:(UIColor *__nullable *__nullable)color pending:(BOOL *__nullable)pending;
@end

/// Glass card table cell shared by every list in the app.
@interface LBCardCell : UITableViewCell
@property (nonatomic, readonly) UILabel *titleLabel, *metaLabel, *bodyLabel;
@property (nonatomic, readonly) UIStackView *extraStack;   // thumbnails / chips
@property (nonatomic, readonly) UIStackView *mediaStack;   // thumbnail grid / media host
@property (nonatomic, strong, nullable) UIView *trailingView;
@property (nonatomic, readonly) UIView *zoomSourceView;
@property (nonatomic, readonly) UIView *zoomContentView;
@property (nonatomic, readonly) UIColor *zoomGlassTint;
@property (nonatomic, readonly) UIColor *zoomBorderColor;
- (void)setCardTint:(nullable UIColor *)tint;
- (void)finishConfiguration; // Set arranged-view visibility BEFORE automatic row sizing.
- (void)resetCardContent;    // Clear content before an in-place reconfigure.
@end
/// Clip a table's swipe-action strip to the glass card shape (call from willBeginEditingRow).
void LBStyleSwipeActions(UITableView *table);

@interface LBDashboardViewController : UIViewController
- (nullable UILabel *)launchTitleLabel;
@end
@interface LBPostsViewController : UIViewController
@end
@interface LBMemosViewController : UIViewController
@end
@interface LBSiteConfigViewController : UIViewController
@property (nonatomic, copy, nullable) void (^returnToPreviousTab)(void);
@end

void LBOpenURL(UIViewController *from, NSURL *url);
NSString *LBDateText(NSDate *date);
UILabel *LBChip(NSString *text, UIColor *color);
UITableView *LBGlassTable(UIViewController *vc, id<UITableViewDataSource, UITableViewDelegate> owner);
UIView *LBNotice(NSString *icon, NSString *title, NSString *body, NSString *_Nullable button, void (^_Nullable action)(void));
/// Presents the account and personal settings sheet.
void LBPresentSettings(UIViewController *from);
void LBPresentSettingsFromBarButton(UIViewController *from, UIBarButtonItem *_Nullable sourceItem);
UIBarButtonItem *LBAccountBarButton(UIViewController *controller);

BOOL LBNavigationDeletionActive(UIViewController *controller);
dispatch_block_t LBBeginNavigationDeletion(UIViewController *controller, dispatch_block_t _Nullable refreshHeader);
void LBSetNavigationActivitySymbol(UIImageView *icon, NSString *symbol, BOOL rotating, BOOL bounce);

NS_ASSUME_NONNULL_END
