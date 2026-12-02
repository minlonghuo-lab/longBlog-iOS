#import "LBLayout.h"
#import "LBAuth.h"
#import "LBNavigationController.h"
#import "LBPostReader.h"
#import "LBMemos.h"
#import "LBMemoContentView.h"
#import "LBMemosOutbox.h"
#import <WebKit/WebKit.h>
#import <BackgroundTasks/BackgroundTasks.h>

// One owner for chrome policy, including programmatic tab selections. Never
// inspect UIKit's private bar hierarchy or change a scroll view's delegate.
@interface LBTabBarController : UITabBarController <UINavigationControllerDelegate, UITabBarControllerDelegate>
- (void)updateMinimizePolicy;
@end

@implementation LBTabBarController {
  __weak UIViewController *_registeredReader;
  __weak UINavigationController *_transitionNavigationController;
  __weak UINavigationController *_cardReturningNavigationController;
  BOOL _policyUpdateScheduled;
  BOOL _applyingPolicy;
  NSUInteger _navigationRevision;
}
- (BOOL)shouldHideTabBarForViewController:(UIViewController *)vc {
  return [vc isKindOfClass:LBPostReaderViewController.class] ||
         [vc isKindOfClass:LBMemosDetailController.class];
}
- (UITabBarMinimizeBehavior)desiredMinimizePolicyForViewController:(UIViewController *)vc {
  // Bottom bar strictly hides on detail push and shows on list return; never
  // shrink/collapse into a floating circle.
  BOOL isReader = [vc isKindOfClass:LBPostReaderViewController.class];
  BOOL reader = isReader;
  if (reader && [(LBPostReaderViewController *)vc memoPreview]) reader = NO;
  (void)reader;
  return UITabBarMinimizeBehaviorNever;
}
- (void)applyPolicyForViewController:(UIViewController *)vc {
  if (self.tabBarMinimizeBehavior != UITabBarMinimizeBehaviorNever) {
    self.tabBarMinimizeBehavior = UITabBarMinimizeBehaviorNever;
  }
  BOOL hideTabBar = [self shouldHideTabBarForViewController:vc];
  if (self.isTabBarHidden != hideTabBar) {
    [self setTabBarHidden:hideTabBar animated:LBShouldAnimate(YES)];
  }
  if (!hideTabBar) {
    self.tabBar.alpha = 1.0;
    self.tabBar.userInteractionEnabled = YES;
  }
  if ([vc.navigationController isKindOfClass:LBNavigationController.class]) {
    LBNavigationController *navigation = (LBNavigationController *)vc.navigationController;
    [navigation reconcileChrome];
    [navigation reconcileCardZoomForController:vc];
  }
  BOOL isReader = [vc isKindOfClass:LBPostReaderViewController.class];
  if (!isReader || _registeredReader == vc) return;
  // The reader owns this direct WKWebView child. Use only its public scrollView,
  // not WKContentView/internal subviews. Explicit registration is necessary
  // because its decorative background precedes the web view.
  [vc loadViewIfNeeded];
  for (UIView *content in vc.view.subviews) {
    if (![content isKindOfClass:WKWebView.class]) continue;
    UIScrollView *scroll = ((WKWebView *)content).scrollView;
    [vc setContentScrollView:scroll forEdge:NSDirectionalRectEdgeTop | NSDirectionalRectEdgeBottom];
    scroll.topEdgeEffect.style = UIScrollEdgeEffectStyle.softStyle;
    scroll.topEdgeEffect.hidden = YES;
    scroll.bottomEdgeEffect.hidden = YES;
    _registeredReader = vc;
    if ([vc.navigationController isKindOfClass:LBNavigationController.class])
      [(LBNavigationController *)vc.navigationController reconcileChrome];
    break;
  }
}
- (UIViewController *)activeTabViewController {
  // Prefer the modern UITab API; retain a fallback for legacy selections.
  return self.selectedTab.viewController ?: self.selectedViewController;
}
- (void)updateMinimizePolicy {
  if (!NSThread.isMainThread) {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf updateMinimizePolicy]; });
    return;
  }
  // Defer chrome mutation until UIKit has finished the navigation callback.
  // Coalesce requests and resolve the CURRENT selected stack when it executes.
  if (_policyUpdateScheduled) return;
  _policyUpdateScheduled = YES;
  __weak typeof(self) weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    typeof(self) owner = weakSelf;
    if (!owner) return;
    owner->_policyUpdateScheduled = NO;
    UIViewController *active = [owner activeTabViewController];
    if (![active isKindOfClass:UINavigationController.class]) return;
    UINavigationController *nav = (UINavigationController *)active;
    if (owner->_transitionNavigationController == nav || owner->_applyingPolicy) return;
    UIViewController *visible = nav.topViewController;
    if (!visible) return;
    owner->_applyingPolicy = YES;
    [owner applyPolicyForViewController:visible];
    owner->_applyingPolicy = NO;
  });
}
- (void)viewDidLoad {
  [super viewDidLoad];
  self.delegate = self;
  self.tabBarMinimizeBehavior = UITabBarMinimizeBehaviorNever;
  UITabBarAppearance *appearance = [UITabBarAppearance new];
  [appearance configureWithTransparentBackground];
  appearance.backgroundEffect = nil;
  appearance.backgroundColor = UIColor.clearColor;
  appearance.shadowColor = UIColor.clearColor;
  NSDictionary *tabNormal = @{
    NSFontAttributeName: [LBTheme wenkai:10 weight:UIFontWeightMedium],
    NSForegroundColorAttributeName: LBTheme.ink
  };
  NSDictionary *tabSelected = @{
    NSFontAttributeName: [LBTheme wenkai:10 weight:UIFontWeightSemibold],
    NSForegroundColorAttributeName: LBTheme.accent
  };
  for (UITabBarItemAppearance *layout in @[ appearance.stackedLayoutAppearance, appearance.inlineLayoutAppearance, appearance.compactInlineLayoutAppearance ]) {
    layout.normal.iconColor = LBTheme.ink;
    layout.normal.titleTextAttributes = tabNormal;
    layout.selected.iconColor = LBTheme.accent;
    layout.selected.titleTextAttributes = tabSelected;
  }
  self.tabBar.standardAppearance = appearance;
  self.tabBar.scrollEdgeAppearance = appearance;
  self.tabBar.backgroundColor = UIColor.clearColor;
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateMinimizePolicy)
      name:UIAccessibilityReduceMotionStatusDidChangeNotification object:nil];
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)setSelectedTab:(UITab *)selectedTab {
  if (self.selectedTab != selectedTab && LBShouldAnimate(YES)) {
    UISelectionFeedbackGenerator *feedback = [UISelectionFeedbackGenerator new];
    [feedback selectionChanged];
  }
  [super setSelectedTab:selectedTab];
  [self updateMinimizePolicy];
}
- (void)setSelectedViewController:(UIViewController *)viewController {
  [super setSelectedViewController:viewController];
  [self updateMinimizePolicy];
}
- (void)tabBarController:(UITabBarController *)tabs didSelectTab:(UITab *)selectedTab previousTab:(UITab *)previousTab {
  if (selectedTab != previousTab && LBShouldAnimate(YES)) {
    UISelectionFeedbackGenerator *feedback = [UISelectionFeedbackGenerator new];
    [feedback selectionChanged];
  }
  [self updateMinimizePolicy];
}
- (void)navigationController:(UINavigationController *)nav willShowViewController:(UIViewController *)vc animated:(BOOL)animated {
  if (nav != [self activeTabViewController]) return;
  nav.navigationBar.prefersLargeTitles = NO;
  vc.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
  vc.navigationItem.style = UINavigationItemStyleBrowser;
  BOOL hideTabBar = [self shouldHideTabBarForViewController:vc];
  if (self.isTabBarHidden != hideTabBar && _cardReturningNavigationController != nav) {
    [self setTabBarHidden:hideTabBar animated:LBShouldAnimate(animated)];
  }
  NSUInteger revision = ++_navigationRevision;
  id<UIViewControllerTransitionCoordinator> coordinator = nav.transitionCoordinator;
  if (coordinator) {
    _transitionNavigationController = nav;
    __weak typeof(self) weakSelf = self;
    __weak UINavigationController *weakNav = nav;
    // No live minimize-policy changes or forced layout in a transition's
    // animation block: UIKit owns its tab/scroll geometry until it settles.
    BOOL registered = [coordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
      (void)context;
      typeof(self) owner = weakSelf;
      if (!owner || revision != owner->_navigationRevision) return;
      if (owner->_transitionNavigationController == weakNav) owner->_transitionNavigationController = nil;
      [owner updateMinimizePolicy]; // completed OR cancelled: read actual stack
    }];
    if (!registered) {
      _transitionNavigationController = nil;
      [self updateMinimizePolicy];
    }
  } else {
    _transitionNavigationController = nil;
    [self updateMinimizePolicy];
  }
}
- (id<UIViewControllerAnimatedTransitioning>)navigationController:(UINavigationController *)nav
    animationControllerForOperation:(UINavigationControllerOperation)operation
    fromViewController:(UIViewController *)from toViewController:(UIViewController *)to {
  if (![nav isKindOfClass:LBNavigationController.class]) return nil;
  LBCardZoom *animator = [(LBNavigationController *)nav cardZoomForOperation:operation from:from to:to];
  if (animator && operation == UINavigationControllerOperationPop) _cardReturningNavigationController = nav;
  return animator;
}

- (id<UIViewControllerInteractiveTransitioning>)navigationController:(UINavigationController *)nav
    interactionControllerForAnimationController:(id<UIViewControllerAnimatedTransitioning>)animator {
  if (![nav isKindOfClass:LBNavigationController.class]) return nil;
  return [(LBNavigationController *)nav cardZoomInteractionForAnimator:animator];
}

- (void)navigationController:(UINavigationController *)nav didShowViewController:(UIViewController *)vc animated:(BOOL)animated {
  (void)animated;
  if ([nav isKindOfClass:LBNavigationController.class])
    [(LBNavigationController *)nav reconcileCardZoomForController:vc];
  if (_transitionNavigationController == nav) _transitionNavigationController = nil;
  BOOL cardReturn = _cardReturningNavigationController == nav;
  if (cardReturn) _cardReturningNavigationController = nil;
  if (nav == [self activeTabViewController]) {
    if (cardReturn) {
      [self updateMinimizePolicy];
      return;
    }
    BOOL hideTabBar = [self shouldHideTabBarForViewController:vc];
    if (self.isTabBarHidden != hideTabBar) {
      [self setTabBarHidden:hideTabBar animated:NO];
    }
    if (!hideTabBar) {
      self.tabBar.alpha = 1.0;
      self.tabBar.userInteractionEnabled = YES;
    }
    [self updateMinimizePolicy];
  }
}

@end

@implementation LBAppDelegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)opts {
  [LBTheme registerAppFonts];
  UNUserNotificationCenter *nc = UNUserNotificationCenter.currentNotificationCenter;
  nc.delegate = self;
  // Reply straight from the banner / lock screen.
  UNTextInputNotificationAction *reply =
      [UNTextInputNotificationAction actionWithIdentifier:@"LB_REPLY" title:@"回复"
                                                  options:UNNotificationActionOptionNone
                                                     icon:[UNNotificationActionIcon iconWithSystemImageName:@"arrowshape.turn.up.left.fill"]
                                     textInputButtonTitle:@"发送" textInputPlaceholder:@"回复访客…"];
  UNNotificationCategory *cat = [UNNotificationCategory categoryWithIdentifier:@"LB_MESSAGE" actions:@[ reply ]
                                                             intentIdentifiers:@[] options:UNNotificationCategoryOptionNone];
  [nc setNotificationCategories:[NSSet setWithObject:cat]];

  [BGTaskScheduler.sharedScheduler registerForTaskWithIdentifier:LBRefreshTaskID usingQueue:nil
                                                   launchHandler:^(BGTask *task) { [self handleRefresh:(BGAppRefreshTask *)task]; }];
  [LBMemoOutboxManager.shared resumePendingIfNeeded];
  return YES;
}
- (UISceneConfiguration *)application:(UIApplication *)app configurationForConnectingSceneSession:(UISceneSession *)s
                              options:(UISceneConnectionOptions *)o {
  UISceneConfiguration *c = [[UISceneConfiguration alloc] initWithName:@"Default Configuration" sessionRole:s.role];
  c.delegateClass = [LBSceneDelegate class]; // compile-time reference: survives dead-strip
  return c;
}
- (void)handleRefresh:(BGAppRefreshTask *)task {
  [LBSync.shared scheduleBackgroundRefresh]; // chain the next one first
  __block BOOL finished = NO;
  __weak BGAppRefreshTask *weakTask = task;
  task.expirationHandler = ^{ if (!finished) { finished = YES; [weakTask setTaskCompletedWithSuccess:NO]; } };
  dispatch_async(dispatch_get_main_queue(), ^{
    [LBSync.shared refresh:^(BOOL fresh) {
      if (!finished) { finished = YES; [task setTaskCompletedWithSuccess:LBSync.shared.lastError == nil]; }
    }];
  });
}

#pragma mark Notifications
- (void)userNotificationCenter:(UNUserNotificationCenter *)c willPresentNotification:(UNNotification *)n
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))done {
  done(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionSound | UNNotificationPresentationOptionList);
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)c didReceiveNotificationResponse:(UNNotificationResponse *)r
         withCompletionHandler:(void (^)(void))done {
  NSString *sid = r.notification.request.content.userInfo[@"sessionId"];
  if (![sid isKindOfClass:NSString.class]) { done(); return; }
  if ([r isKindOfClass:UNTextInputNotificationResponse.class]) {
    NSString *text = [((UNTextInputNotificationResponse *)r).userText
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!text.length) { done(); return; }
    if (text.length > 500) text = [text substringToIndex:500];
    UIApplication *app = UIApplication.sharedApplication;
    __block UIBackgroundTaskIdentifier bg = [app beginBackgroundTaskWithExpirationHandler:^{ [app endBackgroundTask:bg]; bg = UIBackgroundTaskInvalid; }];
    [LBAPI.shared reply:sid messageId:[LBAPI randomHex:16] text:text done:^(LBMessage *m, NSError *e) {
      UNMutableNotificationContent *c2 = [UNMutableNotificationContent new];
      c2.title = e ? @"回复未送达" : @"已回复";
      c2.body = e ? [NSString stringWithFormat:@"%@ · 打开 App 重试", e.localizedDescription] : text;
      c2.threadIdentifier = sid;
      c2.userInfo = @{ @"sessionId" : sid };
      [c addNotificationRequest:[UNNotificationRequest requestWithIdentifier:sid content:c2 trigger:nil] withCompletionHandler:nil];
      [LBSync.shared refresh:nil];
      done();
      if (bg != UIBackgroundTaskInvalid) { [app endBackgroundTask:bg]; bg = UIBackgroundTaskInvalid; }
    }];
    return;
  }
  [NSNotificationCenter.defaultCenter postNotificationName:LBOpenSessionRequest object:nil userInfo:@{ @"sessionId" : sid }];
  done();
}
@end

@implementation LBSceneDelegate {
  LBInboxViewController *_inbox;
  UITabBarController *_tabs;
  UITab *_inboxTab;
}
static UINavigationController *navFor(UIViewController *vc) {
  LBNavigationController *nav = [[LBNavigationController alloc] initWithRootViewController:vc];
  // Keep the stable title/search geometry from 1.4. Background blending belongs
  // to LBNavigationController, not an abruptly ending navigation-bar rectangle.
  nav.navigationBar.prefersLargeTitles = NO;
  return nav;
}
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)opts {
  if (![scene isKindOfClass:UIWindowScene.class]) return;
  UIWindowScene *ws = (UIWindowScene *)scene;
  self.window = [[UIWindow alloc] initWithWindowScene:ws];
  [LBTheme applyAppearanceToWindow:self.window];
  self.window.tintColor = LBTheme.accent;
  _inbox = [LBInboxViewController new];
  UINavigationController *inboxNav = navFor(_inbox);
  // View controllers are created eagerly and kept, so each tab keeps its state.
  NSArray *specs = @[
    @[ @"dashboard", @"仪表盘", @"gauge.with.dots.needle.67percent", navFor([LBDashboardViewController new]) ],
    @[ @"inbox", @"留言", @"bubble.left.and.text.bubble.right", inboxNav ],
    @[ @"posts", @"文章", @"doc.richtext", navFor([LBPostsViewController new]) ],
    @[ @"memos", @"说说", @"text.bubble", navFor([[LBMemosTimelineController alloc] initWithArchived:NO]) ],
    @[ @"config", @"配置", @"slider.horizontal.3", navFor([LBSiteConfigViewController new]) ],
  ];
  NSMutableArray *tabs = [NSMutableArray array];
  for (NSArray *s in specs) {
    UIViewController *vc = s[3];
    UITab *t = [[UITab alloc] initWithTitle:s[1] image:[UIImage systemImageNamed:s[2]] identifier:s[0]
                     viewControllerProvider:^UIViewController *(UITab *tab) { return vc; }];
    if ([s[0] isEqualToString:@"inbox"]) _inboxTab = t;
    [tabs addObject:t];
  }
  LBTabBarController *chrome = [LBTabBarController new];
  _tabs = chrome;
  for (NSArray *spec in specs) ((UINavigationController *)spec[3]).delegate = chrome;
  _tabs.tabs = tabs;
  _tabs.tabBarMinimizeBehavior = UITabBarMinimizeBehaviorNever;
  // Land on the inbox when it is the only thing configured, else on the dashboard.
  _tabs.selectedTab = [LBAPI.shared configured] && !LBGitHub.shared.configured ? _inboxTab : tabs.firstObject;
  self.window.rootViewController = _tabs;
  [self.window makeKeyAndVisible];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    [LBPostReaderViewController prewarmReader];
    [LBMemoContentView prewarmMemoEngine];
  });
  // Weak owner: a reconnected scene must not keep the old tab tree alive or act twice.
  __weak typeof(self) weakSelf = self;
  [NSNotificationCenter.defaultCenter addObserverForName:LBOpenSessionRequest object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
    typeof(self) owner = weakSelf; if (!owner) return;
    owner->_tabs.selectedTab = owner->_inboxTab;
    [owner->_inbox openSession:n.userInfo[@"sessionId"] animated:LBShouldAnimate(YES)];
  }];
  [NSNotificationCenter.defaultCenter addObserverForName:LBSyncDidChange object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
    typeof(self) owner = weakSelf; if (!owner) return;
    NSInteger u = [LBAPI.shared configured] ? [LBSync.shared unreadCount] : 0;
    owner->_inboxTab.badgeValue = u ? [NSString stringWithFormat:@"%ld", (long)u] : nil;
  }];
  [UNUserNotificationCenter.currentNotificationCenter requestAuthorizationWithOptions:
      UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge completionHandler:^(BOOL ok, NSError *e) {}];
}
- (void)sceneDidBecomeActive:(UIScene *)scene {
  (void)scene;
  [(LBTabBarController *)_tabs updateMinimizePolicy];
  [LBAuthSession.shared refreshProfileWithCompletion:nil];
  [LBAuthSession.shared prefetchChatTicketIfNeeded];
  [LBSync.shared startForegroundPolling];
  [LBMemoOutboxManager.shared resumePendingIfNeeded];
}
- (void)sceneWillResignActive:(UIScene *)scene { [LBSync.shared stopForegroundPolling]; }
- (void)sceneDidEnterBackground:(UIScene *)scene { [LBSync.shared scheduleBackgroundRefresh]; }
@end

int main(int argc, char *argv[]) {
  @autoreleasepool {
    return UIApplicationMain(argc, argv, nil, NSStringFromClass([LBAppDelegate class]));
  }
}
