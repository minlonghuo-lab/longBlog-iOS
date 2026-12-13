// Linked only by --simulator-smoke. Exercise the real app launch on a fresh
// device, then present the SwiftUI hosts with deterministic, offline values.
#import "LB.h"
#import "LBAuth.h"
#import "LBMemos.h"
#import "LBMdStore.h"
#import "LBPostEditor.h"
@interface LBPostEditor (Smoke)
- (void)savePressed;
@end
#import <Security/Security.h>
#import "LBNavigationController.h"
#if !TARGET_OS_SIMULATOR || !LB_SWIFT_CORE
#error Simulator fixtures must never ship in the app.
#endif

@interface LBMemosTimelineController (Smoke)
- (void)installSnapshot:(NSArray<NSDictionary *> *)rows;
- (BOOL)snapshotDiffersFromLatest:(NSDictionary *)latest;
- (void)applyTagFilter:(NSString *)input;
- (NSArray<NSString *> *)suggestedTags;
- (void)changed:(NSNotification *)note;
- (void)refresh;
@end

// Only the presentation state is overridden. The real client stays signed out.
@interface LBOfflineTimeline : LBMemosTimelineController
@end
@implementation LBOfflineTimeline
- (BOOL)timelineConfigured { return YES; }
@end

@interface LBFixtureFeed : LBSiteData
@property (nonatomic, copy) void (^reply)(id, NSInteger, NSError *);
@property (nonatomic, copy) NSString *requestedFile;
@property (nonatomic) NSUInteger requests;
@end
@implementation LBFixtureFeed
- (void)loadPublicMemoFile:(NSString *)file done:(void (^)(id, NSInteger, NSError *))done {
  self.requests++;
  self.requestedFile = file;
  self.reply = done;
}
@end

@interface LBFixtureMemos : LBMemosClient
@property (nonatomic, strong) id response;
@end
@implementation LBFixtureMemos
- (BOOL)configured { return YES; }
- (NSDictionary *)user { return @{@"id":@42}; }
- (void)cacheLoadBoundIdentity {}
- (NSURLSessionTask *)request:(NSString *)method path:(NSString *)path query:(NSArray<NSURLQueryItem *> *)query
    json:(id)json bodyFile:(NSURL *)file contentType:(NSString *)type download:(NSURL *)output mutation:(BOOL)mutation
    progress:(void (^)(double))progress done:(void (^)(id, NSInteger, NSError *))done {
  NSAssert(!mutation && [method isEqual:@"GET"] && [[query valueForKey:@"name"] containsObject:@"ownerSync"], @"Unexpected probe");
  done(self.response, 200, nil);
  return nil;
}
@end

@interface LBSync (Smoke)
- (BOOL)sessionsUnchanged:(NSArray<LBSession *> *)list;
@end

@interface LBInboxViewController (Smoke)
- (void)renderInboxAnimated:(BOOL)animated sync:(LBSync *)sync configured:(BOOL)configured;
@end

@interface LBOfflineInbox : LBInboxViewController
@property (nonatomic) BOOL retried;
@end
@implementation LBOfflineInbox
- (void)pull:(id)sender { self.retried = YES; }
@end

@interface LBOfflineDevices : LBDevicesViewController
@end
@implementation LBOfflineDevices
- (void)reloadDevices {
  long long now = (long long)NSDate.date.timeIntervalSince1970;
  [self setValue:@[
    @{@"device_name":@"iPhone", @"current":@YES, @"last_used_at":@(now), @"created_at":@(now-86400)},
    @{@"device_name":@"longBlogDev", @"last_used_at":@(now-240), @"created_at":@(now)},
    @{@"device_name":@"Long Mac", @"last_used_at":@(now-86400), @"created_at":@(now-86400)}
  ] forKey:@"devices"];
}
@end

static void checkKeychain(void) {
  NSDictionary *key = @{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,
                        (__bridge id)kSecAttrService:@"longblog.smoke.probe",
                        (__bridge id)kSecAttrAccount:NSUUID.UUID.UUIDString};
  NSMutableDictionary *item = key.mutableCopy;
  item[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
  NSData *sample = [@"offline" dataUsingEncoding:NSUTF8StringEncoding];
  item[(__bridge id)kSecValueData] = sample;
  OSStatus added = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
  NSCAssert(added == errSecSuccess, @"Keychain add %d", (int)added);
  NSMutableDictionary *query = key.mutableCopy;
  query[(__bridge id)kSecReturnData] = @YES;
  CFTypeRef value = NULL;
  OSStatus read = SecItemCopyMatching((__bridge CFDictionaryRef)query, &value);
  OSStatus removed = SecItemDelete((__bridge CFDictionaryRef)key);
  NSCAssert(read == 0 && removed == 0 && [CFBridgingRelease(value) isEqual:sample], @"Keychain round trip");
}

@interface LBSimulatorChecks : NSObject
@end

@implementation LBSimulatorChecks
static CFTimeInterval started;
static NSURL *reportURL(NSString *name) {
  return [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:name];
}
static void capture(UIWindow *window, NSString *name) {
  [window layoutIfNeeded];
  UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:window.bounds];
  NSData *data = [renderer PNGDataWithActions:^(UIGraphicsImageRendererContext *ctx) {
    [window drawViewHierarchyInRect:window.bounds afterScreenUpdates:YES];
  }];
  NSCAssert(data.length > 1000 && [data writeToURL:reportURL(name) atomically:YES], @"No screenshot");
}
+ (void)load {
  started = CACurrentMediaTime();
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(active:)
      name:UIApplicationDidBecomeActiveNotification object:nil];
}
+ (void)active:(NSNotification *)note {
  [NSNotificationCenter.defaultCenter removeObserver:self];
  NSInteger activation = (NSInteger)((CACurrentMediaTime() - started) * 1000);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 700 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
    UIWindow *window = scene.keyWindow;
    UITabBarController *tabs = (UITabBarController *)window.rootViewController;
    NSAssert([tabs isKindOfClass:UITabBarController.class] && tabs.tabs.count == 5, @"Missing workspace");
    capture(window, @"launch.png");
    UIViewController *first = tabs.selectedTab.viewController;
    for (UITab *tab in tabs.tabs) {
      tabs.selectedTab = tab;
      UINavigationController *nav = (UINavigationController *)tab.viewController;
      [nav.topViewController loadViewIfNeeded];
      NSAssert([NSStringFromClass(nav.topViewController.class) isEqual:@"LBLockedTabViewController"], @"Private tab exposed");
      NSAssert([nav.topViewController.navigationItem.rightBarButtonItem.accessibilityIdentifier isEqual:@"longblog.account"], @"Missing sign in");
    }
    tabs.selectedTab = tabs.tabs.firstObject;
    NSAssert(first == tabs.selectedTab.viewController, @"Tab state was lost");
    LBDashboardStats *stats = [[LBDashboardStats alloc] initWithInk:LBTheme.ink muted:LBTheme.muted
        accent:LBTheme.accent systemFont:NO select:^(NSString *tab) {}];
    [stats update:0 value:@"128" detail:@"最近发布于 3 分钟前"];
    [stats update:1 value:@"56" detail:@"最近更新于昨天"];
    [stats update:2 value:@"12" detail:@"3 个会话有新消息"];
    [stats update:3 value:@"18" detail:@"已启用"];
    [stats setUnread:YES];
    UIViewController *page = [UIViewController new];
    page.view.backgroundColor = LBTheme.paper;
    [page addChildViewController:stats.controller];
    UIView *grid = stats.controller.view;
    grid.translatesAutoresizingMaskIntoConstraints = NO;
    [page.view addSubview:grid];
    [NSLayoutConstraint activateConstraints:@[
      [grid.leadingAnchor constraintEqualToAnchor:page.view.leadingAnchor constant:18],
      [grid.trailingAnchor constraintEqualToAnchor:page.view.trailingAnchor constant:-18],
      [grid.centerYAnchor constraintEqualToAnchor:page.view.centerYAnchor]
    ]];
    [stats.controller didMoveToParentViewController:page];
    window.rootViewController = page;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      capture(window, @"dashboard.png");
      NSAssert(grid.bounds.size.height > 180 && grid.bounds.size.height < page.view.bounds.size.height, @"Unexpected stats sizing");
      [self presentPreferences:NO inWindow:window activation:activation];
    });
  });
}
+ (void)presentPreferences:(BOOL)font inWindow:(UIWindow *)window activation:(NSInteger)activation {
  LBPreferences *settings = [[LBPreferences alloc] initWithFontPage:font accent:LBTheme.accent
      surface:LBTheme.surface ink:LBTheme.ink muted:LBTheme.muted onAppearance:^(NSInteger mode) {} onFont:^(BOOL enabled) {}];
  [settings updateAppearance:font ? 2 : 1 systemFont:font];
  settings.controller.view.backgroundColor = LBTheme.paper;
  window.overrideUserInterfaceStyle = font ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
  window.rootViewController = [[UINavigationController alloc] initWithRootViewController:settings.controller];
  settings.controller.title = font ? @"LJH专属" : @"外观";
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    capture(window, font ? @"font.png" : @"appearance.png");
    if (!font) { [self presentPreferences:YES inWindow:window activation:activation]; return; }
    checkKeychain();
    window.rootViewController = [[UINavigationController alloc] initWithRootViewController:[LBOfflineDevices new]];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      capture(window, @"devices.png");
      [self checkSessionRoutingInWindow:window activation:activation];
    });
  });
}

+ (void)checkOfflineUpdate:(dispatch_block_t)done {
  NSAssert(!LBGitHub.shared.configured, @"Disposable test device must be signed out");
  LBMdStore *store = LBMdStore.shared;
  NSString *note = [store generateUniqueNoteID];
  NSURL *url = [store.articlesFolderURL URLByAppendingPathComponent:[note stringByAppendingString:@".md"]];
  NSString *source = [LBMdStore serializeFrontmatter:@{@"id":note, @"title":@"Before", @"publish":@YES} body:@"Offline"];
  BOOL wrote = [source writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:nil];
  NSAssert(wrote && [[store loadArticle:note][@"publish"] boolValue], @"Published fixture unavailable");
  __block BOOL saved = NO, began = NO;
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  id progress = [center addObserverForName:LBArticleOperationProgressDidChange object:store queue:nil usingBlock:^(NSNotification *n) {
    if ([store.articleOperationProgress[@"publishing"] boolValue]) began = YES;
  }];
  __block id result = [center addObserverForName:LBPostEditorDidFinish object:store queue:nil usingBlock:^(NSNotification *n) {
    [NSNotificationCenter.defaultCenter removeObserver:progress];
    [NSNotificationCenter.defaultCenter removeObserver:result];
    result = nil;
    NSAssert(saved && began && !store.articleOperationProgress && n.userInfo[@"error"], @"Unexpected offline completion");
    NSAssert([[store loadArticle:note][@"title"] isEqual:@"After"], @"Lost local change after failed update");
    done();
  }];
  LBPostEditor *editor = [[LBPostEditor alloc] initWithPost:[store loadArticle:note] saved:^(NSDictionary *post) {
    saved = [post[@"title"] isEqual:@"After"] && [post[@"publish"] boolValue];
  }];
  [editor loadViewIfNeeded];
  UITextField *title = [editor valueForKey:@"titleField"];
  title.text = @"After";
  [editor savePressed];
  NSAssert(saved && [[editor valueForKey:@"closed"] boolValue] && !began, @"Editor waited for network");
}

+ (void)checkPublicFeed {
  LBFixtureFeed *feed = [LBFixtureFeed new];
  NSString *a = [@"" stringByPaddingToLength:64 withString:@"a" startingAtIndex:0];
  NSString *b = [@"" stringByPaddingToLength:64 withString:@"b" startingAtIndex:0];
  NSDictionary *row = @{@"visibility":@"PUBLIC", @"rowStatus":@"NORMAL", @"content":@"first"};
  NSDictionary *snapshot = @{@"complete":@YES, @"revision":a, @"memos":@[row]};
  __block NSInteger callbacks = 0;
  [feed refreshMemos:^{ callbacks++; }];
  [feed refreshMemos:^{ callbacks++; }];
  NSAssert(feed.requests == 1 && [feed.requestedFile isEqual:@"snapshot.json"], @"Cold requests not coalesced");
  feed.reply(snapshot, 200, nil);
  NSAssert(callbacks == 2 && feed.memos.count == 1, @"Missing cold snapshot");
  NSArray *cached = feed.memos;
  [feed refreshMemos:nil];
  NSAssert([feed.requestedFile isEqual:@"version.json"], @"Warm list skipped revision probe");
  feed.reply(@{@"revision":a, @"count":@1, @"checkedAt":@12}, 200, nil);
  NSAssert(feed.requests == 2 && feed.memos == cached, @"Unchanged list downloaded again");
  [feed refreshMemos:nil];
  feed.reply(@{@"revision":b, @"count":@0, @"checkedAt":@13}, 200, nil);
  NSAssert([feed.requestedFile isEqual:@"snapshot.json"], @"Changed marker ignored");
  feed.reply(snapshot, 200, nil);
  NSAssert([feed.memosVersion[@"revision"] isEqual:a], @"Old snapshot assigned new revision");
  [feed refreshMemos:nil];
  feed.reply(nil, 503, [NSError errorWithDomain:@"offline" code:503 userInfo:nil]);
  NSAssert([feed.requestedFile isEqual:@"snapshot.json"], @"Missing fallback");
  feed.reply(@{@"complete":@YES, @"revision":b, @"memos":@[]}, 200, nil);
  NSAssert(feed.memos.count == 0 && [feed.memosVersion[@"revision"] isEqual:b], @"Empty feed not applied");
  [feed refreshMemos:^{ callbacks++; }];
  [feed resetConnection];
  feed.reply(snapshot, 200, nil);
  NSAssert(callbacks == 3 && !feed.memos, @"Stale feed crossed connection change");
  feed.reply = nil;
}

+ (void)checkVersionProtocol {
  LBFixtureMemos *client = [LBFixtureMemos new];
  NSString *token = @"0123456789abcdef0123456789abcdef";
  client.response = @{@"creatorId":@42, @"NORMAL":token, @"ARCHIVED":@"0"};
  LBMemosTimelineController *timeline = [[LBMemosTimelineController alloc] initWithArchived:NO];
  __block NSUInteger checks = 0;
  [client checkLatestMemoState:@"NORMAL" done:^(NSDictionary *pair, NSError *err) {
    NSAssert(!err && [timeline snapshotDiffersFromLatest:pair], @"Cold snapshot needs a baseline");
    [timeline setValue:pair forKey:@"snapshotVersions"];
    NSAssert(![timeline snapshotDiffersFromLatest:pair], @"Unchanged versions");
    NSMutableDictionary *changed = pair.mutableCopy;
    changed[@"ARCHIVED"] = token;
    NSAssert([timeline snapshotDiffersFromLatest:changed], @"Lost archive update");
    changed[@"ARCHIVED"] = @"0"; changed[@"NORMAL"] = @"0";
    NSAssert([timeline snapshotDiffersFromLatest:changed], @"Lost non-head update");
    checks++;
  }];
  for (id value in @[@{@"creatorId":@42, @"rowStatus":@"NORMAL", @"revision":token, @"memos":@[]},
                     @[], @{@"creatorId":@7, @"rowStatus":@"NORMAL", @"revision":token, @"memos":@[]},
                     @{@"creatorId":@42, @"rowStatus":@"NORMAL", @"revision":@"bad", @"memos":@[]}]) {
    client.response = value;
    [client allState:@"NORMAL" text:@"" tag:@"" done:^(NSArray *rows, NSString *revision, NSError *err) {
      if (checks == 1) NSAssert(!err && rows && [revision isEqual:token], @"Missing snapshot revision");
      else if (checks == 2) NSAssert(!err && rows && !revision, @"Legacy fallback");
      else NSAssert(err && !rows && !revision, @"Invalid snapshot accepted");
      checks++;
    }];
  }
  NSAssert(checks == 5, @"Client callbacks missing");
}

+ (void)checkMemoFilters {
  LBMemosTimelineController *timeline = [[LBOfflineTimeline alloc] initWithArchived:NO];
  [timeline loadViewIfNeeded];
  [timeline setValue:@YES forKey:@"visible"];
  NSDictionary *recent = @{@"id":@2, @"content":@"春天", @"updatedTs":@20, @"pinned":@NO, @"tagList":@[@"旅行", @"照片"]};
  NSDictionary *pin = @{@"id":@1, @"content":@"冬天", @"updatedTs":@10, @"pinned":@YES, @"tagList":@[@"照片"]};
  [timeline installSnapshot:@[recent, pin]];
  NSArray *rows = [timeline valueForKey:@"rows"];
  NSAssert(rows.firstObject == pin && ![timeline snapshotDiffersFromLatest:recent], @"Local pin reordered server probe");
  NSAssert([timeline snapshotDiffersFromLatest:pin] && [timeline snapshotDiffersFromLatest:nil], @"Lost head change");
  NSMutableDictionary *edited = recent.mutableCopy;
  edited[@"updatedTs"] = @21;
  NSAssert([timeline snapshotDiffersFromLatest:edited], @"Lost edit");
  NSAssert(([[timeline suggestedTags] isEqual:@[@"照片", @"旅行"]]), @"Tag order or duplication");
  [timeline setValue:@(LBMemosClient.shared.generation) forKey:@"context"];
  [timeline setValue:@YES forKey:@"loading"];
  [timeline setValue:@42 forKey:@"request"];
  [timeline applyTagFilter:@" #旅行 "];
  NSAssert([[timeline valueForKey:@"tag"] isEqual:@"旅行"], @"Tag normalization");
  NSAssert([[timeline valueForKey:@"display"] isEqual:@[recent]], @"Wrong tag results");
  [timeline setValue:@"冬天" forKey:@"query"];
  [timeline applyTagFilter:@"不存在"];
  UITableView *table = [timeline valueForKey:@"table"];
  UIStackView *notice = (UIStackView *)table.backgroundView.subviews.firstObject;
  UIButton *clear = (UIButton *)notice.arrangedSubviews.lastObject;
  NSAssert([clear isKindOfClass:UIButton.class] && [clear.configuration.title isEqual:@"清除标签筛选"], @"Missing clear action");
  [clear sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
  NSAssert([[timeline valueForKey:@"display"] isEqual:@[pin]], @"Clear tag should retain search");
  [timeline applyTagFilter:@"旅行"];
  [timeline refresh];
  NSAssert([[timeline valueForKey:@"request"] isEqual:@42], @"Duplicate refresh replaced active request");
  [timeline setValue:@"private" forKey:@"query"];
  [timeline setValue:@"private" forKey:@"nextQuery"];
  [timeline setValue:@0 forKey:@"context"];
  [timeline changed:[NSNotification notificationWithName:LBMemosDidChange object:nil]];
  for (NSString *key in @[@"tag", @"query", @"nextQuery"])
    NSAssert([[timeline valueForKey:key] isEqual:@""], @"Filter survived account change");
  NSAssert(![timeline suggestedTags].count && ![timeline snapshotDiffersFromLatest:nil], @"Stale snapshot");
}

+ (void)checkMemoSwipes {
  LBMemosTimelineController *timeline = [[LBMemosTimelineController alloc] initWithArchived:NO];
  [timeline setValue:@(LBMemosClient.shared.generation) forKey:@"context"];
  [timeline setValue:@[@{}] forKey:@"outboxJobs"];
  [timeline setValue:@[@{@"pinned":@NO}, @{@"pinned":@YES}, @{@"rowStatus":@"ARCHIVED"}] forKey:@"display"];
  id<UITableViewDelegate> delegate = (id)timeline;
  UITableView *table = [UITableView new];
  for (NSInteger i = 0; i < 4; i++) {
    NSIndexPath *path = [NSIndexPath indexPathForRow:i inSection:0];
    UISwipeActionsConfiguration *left = [delegate tableView:table trailingSwipeActionsConfigurationForRowAtIndexPath:path];
    UISwipeActionsConfiguration *right = [delegate tableView:table leadingSwipeActionsConfigurationForRowAtIndexPath:path];
    if (!i) { NSAssert(!left && !right, @"Outbox must not expose memo actions"); continue; }
    NSAssert(left.actions.count == 3 && !left.performsFirstActionWithFullSwipe, @"Unsafe memo swipe");
    NSAssert([left.actions[1].title isEqual:(i == 3 ? @"恢复" : @"归档")], @"Missing archive or restore");
    NSAssert(left.actions.lastObject.style == UIContextualActionStyleDestructive &&
             [left.actions.lastObject.image isEqual:[UIImage systemImageNamed:@"trash"]], @"Missing trash");
    if (i == 3) NSAssert(!right, @"Archived pin");
    else NSAssert(right.performsFirstActionWithFullSwipe &&
                  [right.actions.firstObject.title isEqual:(i == 1 ? @"置顶" : @"取消置顶")], @"Missing pin toggle");
  }
}

+ (void)checkInboxRetry {
  LBOfflineInbox *inbox = [LBOfflineInbox new];
  [inbox loadViewIfNeeded];
  [inbox setValue:@YES forKey:@"visible"];
  LBSync *sync = [LBSync new];
  [sync setValue:@YES forKey:@"inFlight"];
  [inbox renderInboxAnimated:NO sync:sync configured:YES];
  NSTimer *timer = [inbox valueForKey:@"slowReadTimer"];
  NSAssert(timer.valid, @"Missing slow read timer");
  [timer invalidate];
  [inbox renderInboxAnimated:NO sync:sync configured:YES];
  UILabel *body = [inbox valueForKey:@"emptyBody"];
  NSAssert([body.text containsString:@"响应较慢"], @"Missing slow read feedback");
  [sync setValue:@NO forKey:@"inFlight"];
  [sync setValue:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut userInfo:nil] forKey:@"lastError"];
  [inbox renderInboxAnimated:NO sync:sync configured:YES];
  UIButton *retry = [inbox valueForKey:@"retryButton"];
  NSAssert(!retry.hidden && ![inbox valueForKey:@"slowReadTimer"], @"Retry not available");
  [retry sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
  NSAssert(inbox.retried, @"Retry did not trigger refresh");
  [inbox renderInboxAnimated:NO sync:sync configured:NO];
  NSAssert(retry.hidden, @"Retry after sign-out");
}

+ (void)checkSessionRoutingInWindow:(UIWindow *)window activation:(NSInteger)activation {
  [self checkInboxRetry];
  [self checkPublicFeed];
  [self checkVersionProtocol];
  [self checkMemoFilters];
  [self checkMemoSwipes];
  // The real navigation stack detaches the inbox view while a chat covers it.
  // Seed only the in-memory snapshot on this disposable, signed-out device.
  LBSession *a = [LBSession new], *b = [LBSession new];
  a.sessionId = @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
  b.sessionId = @"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
  a.expiresAt = b.expiresAt = (long long)(NSDate.date.timeIntervalSince1970 * 1000) + 60000;
  [LBSync.shared setValue:@[a, b] forKey:@"sessions"];
  LBSession *same = [LBSession new];
  same.sessionId = a.sessionId; same.expiresAt = a.expiresAt;
  NSAssert(([LBSync.shared sessionsUnchanged:@[same,b]]), @"Quiet list should back off");
  same.sequence++;
  NSAssert((![LBSync.shared sessionsUnchanged:@[same,b]] && ![LBSync.shared sessionsUnchanged:@[b]]), @"New activity must restore cadence");
  LBInboxViewController *inbox = [LBInboxViewController new];
  UINavigationController *nav = [[LBNavigationController alloc] initWithRootViewController:inbox];
  window.rootViewController = nav;
  [nav pushViewController:[[LBChatViewController alloc] initWithSession:a] animated:NO];
  dispatch_async(dispatch_get_main_queue(), ^{
    NSAssert(nav.view.window && !inbox.viewIfLoaded.window, @"Expected a covered inbox");
    [inbox openSession:b.sessionId animated:NO];
    LBChatViewController *chat = (LBChatViewController *)nav.topViewController;
    NSAssert([chat isKindOfClass:LBChatViewController.class] && [chat.sessionId isEqual:b.sessionId],
             @"Notification did not switch from A to B");
    [inbox openSession:b.sessionId animated:NO];
    NSAssert(nav.topViewController == chat && nav.viewControllers.count == 2, @"Duplicate chat");
    [nav popViewControllerAnimated:NO];
    NSAssert(nav.topViewController == inbox, @"Unexpected pending notification on return");
    [LBSync.shared setValue:@[] forKey:@"sessions"];
    [self checkOfflineUpdate:^{
      NSDictionary *report = @{@"firstActivationMs":@(activation), @"lockedTabs":@5, @"swiftUIHosts":@3,
                               @"offlineUpdate":@YES, @"revisionProtocol":@YES, @"publicFeed":@YES, @"quietPolling":@YES, @"inboxRetry":@YES, @"memoFiltersAndProbe":@YES, @"memoSwipes":@YES, @"sessionSwitch":@YES, @"keychain":@YES};
      [[NSJSONSerialization dataWithJSONObject:report options:0 error:nil] writeToURL:reportURL(@"smoke.json") atomically:YES];
    }];
  });
}
@end
