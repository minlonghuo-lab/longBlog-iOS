#import "LBMotion.h"
#import "LBDraftCloud.h"
#import "LBLayout.h"
#import "LBAuth.h"
#import "LBMdStore.h"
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
- (void)returnFromConfig;
- (void)cancelTabContentMotion;
@end

@implementation LBTabBarController {
  __weak UIViewController *_registeredReader;
  __weak UINavigationController *_transitionNavigationController;
  __weak UINavigationController *_cardReturningNavigationController;
  BOOL _policyUpdateScheduled;
  BOOL _applyingPolicy;
  NSUInteger _navigationRevision;
  NSString *_tabBeforeConfig;
  __weak UITab *_pendingMotionTab;
  UIView *_pendingTabSnapshot;
  CGRect _pendingTabFrame;
  CGFloat _tabMotionDirection;
  UIViewPropertyAnimator *_tabEnter, *_tabExit;
  __weak UIView *_movingTabPage;
  UIView *_leavingTabSnapshot;
  CGAffineTransform _tabRestingTransform;
  CGFloat _tabRestingAlpha;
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
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(motionPreferenceChanged)
      name:UIAccessibilityReduceMotionStatusDidChangeNotification object:nil];
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }

- (UIViewController *)pageForTab:(UITab *)tab {
  UIViewController *controller = tab.viewController;
  return [controller isKindOfClass:UINavigationController.class] ?
      ((UINavigationController *)controller).topViewController : controller;
}

- (void)cancelTabContentMotion {
  _pendingMotionTab = nil;
  _pendingTabSnapshot = nil;
  if (_tabEnter.state == UIViewAnimatingStateActive) [_tabEnter stopAnimation:YES];
  if (_tabExit.state == UIViewAnimatingStateActive) [_tabExit stopAnimation:YES];
  _tabEnter = nil;
  _tabExit = nil;
  [_leavingTabSnapshot removeFromSuperview];
  _leavingTabSnapshot = nil;
  UIView *page = _movingTabPage;
  if (page) {
    page.alpha = _tabRestingAlpha;
    page.transform = _tabRestingTransform;
  }
  _movingTabPage = nil;
}

- (void)prepareTabContentFrom:(UITab *)previous to:(UITab *)next {
  if (!previous || !next || previous == next || _pendingMotionTab == next || !self.viewIfLoaded.window ||
      self.presentedViewController || _transitionNavigationController) return;
  UIView *page = [self pageForTab:previous].viewIfLoaded;
  if (!page.window || !page.superview || CGRectIsEmpty(page.bounds)) return;
  NSUInteger from = [self.tabs indexOfObjectIdenticalTo:previous], to = [self.tabs indexOfObjectIdenticalTo:next];
  if (from == NSNotFound || to == NSNotFound) return;
  // Freeze what is currently on-screen, including any interrupted tab entrance.
  CALayer *rendered = page.layer.presentationLayer ?: page.layer;
  CGRect visible = CGRectIntersection(page.superview.bounds, rendered.frame);
  if (CGRectIsEmpty(visible)) return;
  UIView *snapshot = [page.superview resizableSnapshotViewFromRect:visible afterScreenUpdates:NO withCapInsets:UIEdgeInsetsZero];
  CGRect frame = [page.superview convertRect:visible toView:self.view];
  [self cancelTabContentMotion];
  _pendingMotionTab = next;
  _pendingTabSnapshot = snapshot;
  _pendingTabFrame = frame;
  BOOL rtl = self.view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
  _tabMotionDirection = (to > from ? 1 : -1) * (rtl ? -1 : 1);
}

- (void)playTabContentFor:(UITab *)tab retry:(BOOL)retry {
  if (!tab || _pendingMotionTab != tab || self.selectedTab != tab) return;
  UIView *page = [self pageForTab:tab].viewIfLoaded;
  if (retry && !page.window) {
    __weak typeof(self) owner = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [owner playTabContentFor:tab retry:NO]; });
    return;
  }
  UIView *snapshot = _pendingTabSnapshot;
  _pendingTabSnapshot = nil;
  _pendingMotionTab = nil;
  if (!page.window || !page.superview || self.presentedViewController || _transitionNavigationController) return;
  CGFloat direction = _tabMotionDirection;
  BOOL reduce = UIAccessibilityIsReduceMotionEnabled();
  LBMotionValues values = LBMotionValuesForKind(LBMotionTab);
  CGFloat offset = reduce ? 0 : values.offset * direction;
  _movingTabPage = page;
  _tabRestingTransform = page.transform;
  _tabRestingAlpha = page.alpha;
  CGAffineTransform end = _tabRestingTransform;
  CGFloat alpha = _tabRestingAlpha;
  page.transform = CGAffineTransformTranslate(end, offset, 0);
  page.alpha = snapshot ? alpha * .78 : alpha * .9;
  if (snapshot) {
    snapshot.userInteractionEnabled = NO;
    snapshot.accessibilityElementsHidden = YES;
    snapshot.frame = [page.superview convertRect:_pendingTabFrame fromView:self.view];
    [page.superview insertSubview:snapshot aboveSubview:page];
    _leavingTabSnapshot = snapshot;
    _tabExit = [[UIViewPropertyAnimator alloc] initWithDuration:reduce ? .15 : values.duration * .5
        curve:UIViewAnimationCurveEaseInOut animations:^{
      snapshot.alpha = 0;
      snapshot.transform = CGAffineTransformMakeTranslation(-offset, 0);
    }];
    [_tabExit addCompletion:^(UIViewAnimatingPosition position) { [snapshot removeFromSuperview]; }];
    [_tabExit startAnimation];
  }
  _tabEnter = [[UIViewPropertyAnimator alloc] initWithDuration:reduce ? .15 : values.duration timingParameters:LBMotionEaseOut()];
  [_tabEnter addAnimations:^{ page.transform = end; }];
  [_tabEnter addAnimations:^{ page.alpha = alpha; }];
  __weak typeof(self) owner = self;
  __weak UIViewPropertyAnimator *current = _tabEnter;
  [_tabEnter addCompletion:^(UIViewAnimatingPosition position) {
    typeof(self) controller = owner;
    if (controller && controller->_tabEnter == current) [controller cancelTabContentMotion];
  }];
#if DEBUG
  __weak UITab *weakTab = tab;
  LBRememberMotionReplay(LBMotionTab, ^BOOL{
    typeof(self) controller = owner;
    if (!controller.viewIfLoaded.window || controller.selectedTab != weakTab) return NO;
    [controller cancelTabContentMotion];
    controller->_pendingMotionTab = weakTab;
    [controller playTabContentFor:weakTab retry:NO];
    return controller->_tabEnter != nil;
  });
#endif
  [_tabEnter startAnimation];
}

- (void)motionPreferenceChanged {
  [self cancelTabContentMotion];
  [self updateMinimizePolicy];
}
- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
  [self cancelTabContentMotion];
  [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
}
- (void)setSelectedTab:(UITab *)selectedTab {
  UITab *previous = self.selectedTab;
  [self prepareTabContentFrom:previous to:selectedTab];
  if (previous != selectedTab && LBShouldAnimate(YES)) {
    UISelectionFeedbackGenerator *feedback = [UISelectionFeedbackGenerator new];
    [feedback selectionChanged];
  }
  [self rememberTabBeforeConfig:previous newTab:selectedTab];
  [super setSelectedTab:selectedTab];
  [self playTabContentFor:self.selectedTab retry:YES];
  [self updateMinimizePolicy];
}
- (void)setSelectedViewController:(UIViewController *)viewController {
  if (self.isViewLoaded) {
    for (UITab *tab in self.tabs) if (tab.viewController == viewController) {
      [self prepareTabContentFrom:self.selectedTab to:tab];
      break;
    }
  }
  [super setSelectedViewController:viewController];
  [self playTabContentFor:self.selectedTab retry:YES];
  [self updateMinimizePolicy];
}
- (void)rememberTabBeforeConfig:(UITab *)previousTab newTab:(UITab *)newTab {
  if ([newTab.identifier isEqualToString:@"config"] &&
      previousTab.identifier.length && ![previousTab.identifier isEqualToString:@"config"]) {
    _tabBeforeConfig = [previousTab.identifier copy];
  }
}
- (void)returnFromConfig {
  if (![self.selectedTab.identifier isEqualToString:@"config"]) return;
  for (UITab *tab in self.tabs) {
    if ([tab.identifier isEqualToString:_tabBeforeConfig ?: @"dashboard"]) {
      self.selectedTab = tab;
      return;
    }
  }
  self.selectedTab = self.tabs.firstObject;
}
- (BOOL)tabBarController:(UITabBarController *)tabs shouldSelectTab:(UITab *)tab {
  [self prepareTabContentFrom:tabs.selectedTab to:tab];
  return YES;
}
- (void)tabBarController:(UITabBarController *)tabs didSelectTab:(UITab *)selectedTab previousTab:(UITab *)previousTab {
  [self rememberTabBeforeConfig:previousTab newTab:selectedTab];
  [self playTabContentFor:selectedTab retry:YES];
  if (selectedTab != previousTab && LBShouldAnimate(YES)) {
    UISelectionFeedbackGenerator *feedback = [UISelectionFeedbackGenerator new];
    [feedback selectionChanged];
  }
  [self updateMinimizePolicy];
}
- (void)navigationController:(UINavigationController *)nav willShowViewController:(UIViewController *)vc animated:(BOOL)animated {
  if (nav != [self activeTabViewController]) return;
  if (_movingTabPage && _movingTabPage != vc.viewIfLoaded) [self cancelTabContentMotion];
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
  id<UIViewControllerAnimatedTransitioning> animator = [(LBNavigationController *)nav cardZoomForOperation:operation from:from to:to];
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

static BOOL LBWorkspaceUnlocked(void) {
  LBAuthSession *auth = LBAuthSession.shared;
  return auth.signedIn && !auth.reauthenticationRequired;
}

UIBarButtonItem *LBAccountBarButton(UIViewController *controller) {
  __weak UIViewController *weakController = controller;
  __block __weak UIBarButtonItem *weakItem = nil;
  UIImage *avatar = [UIImage systemImageNamed:@"person.crop.circle.fill"
                            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightRegular]];
  UIAction *action = [UIAction actionWithTitle:@"" image:avatar identifier:nil handler:^(UIAction *sender) {
    UIViewController *source = weakController;
    if (source) LBPresentSettingsFromBarButton(source, weakItem);
  }];
  UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithPrimaryAction:action];
  weakItem = item;
  item.accessibilityLabel = @"个人账户";
  item.accessibilityIdentifier = @"longblog.account";
  return item;
}

@interface LBLockedTabViewController : UIViewController
@property (nonatomic, copy, nullable) void (^returnToPreviousTab)(void);
@end

@implementation LBLockedTabViewController
- (void)viewDidLoad {
  [super viewDidLoad];
  self.view.backgroundColor = LBTheme.paper;
  self.navigationItem.rightBarButtonItem = LBAccountBarButton(self);
  __weak typeof(self) weakSelf = self;
  BOOL expired = LBAuthSession.shared.reauthenticationRequired;
  UIView *notice = LBNotice(@"lock", expired ? @"请重新验证账号" : @"登录后查看",
      [self.title isEqualToString:@"longBlog"] ? @"使用 GitHub 登录，打开你的工作台。" :
      [NSString stringWithFormat:@"登录站长账号后即可查看%@。", self.title ?: @"此板块"],
      @"打开个人账户", ^{ LBPresentSettings(weakSelf); });
  notice.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:notice];
  UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [notice.topAnchor constraintEqualToAnchor:safe.topAnchor],
    [notice.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
    [notice.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
    [notice.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
  ]];
  if (self.returnToPreviousTab) {
    UISwipeGestureRecognizer *swipe = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(returnFromConfig)];
    swipe.direction = UISwipeGestureRecognizerDirectionLeft;
    [self.view addGestureRecognizer:swipe];
  }
}
- (void)returnFromConfig {
  if (self.returnToPreviousTab) self.returnToPreviousTab();
}
- (BOOL)accessibilityPerformEscape {
  if (!self.returnToPreviousTab) return [super accessibilityPerformEscape];
  [self returnFromConfig];
  return YES;
}
@end

@implementation LBAppDelegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)opts {
  [LBTheme registerAppFonts];
  [LBDraftCloud.shared startWithLocalQueue:dispatch_get_main_queue() allowed:^{ return LBWorkspaceUnlocked(); }];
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
  if (LBWorkspaceUnlocked()) [LBMemoOutboxManager.shared resumePendingIfNeeded];
  return YES;
}
- (UISceneConfiguration *)application:(UIApplication *)app configurationForConnectingSceneSession:(UISceneSession *)s
                              options:(UISceneConnectionOptions *)o {
  UISceneConfiguration *c = [[UISceneConfiguration alloc] initWithName:@"Default Configuration" sessionRole:s.role];
  c.delegateClass = [LBSceneDelegate class]; // compile-time reference: survives dead-strip
  return c;
}
- (void)handleRefresh:(BGAppRefreshTask *)task {
  dispatch_async(dispatch_get_main_queue(), ^{
    if (!LBWorkspaceUnlocked()) {
      [task setTaskCompletedWithSuccess:YES];
      return;
    }
    [LBSync.shared scheduleBackgroundRefresh];
    __block BOOL finished = NO;
    __block BOOL successful = YES;
    __weak BGAppRefreshTask *weakTask = task;
    task.expirationHandler = ^{
      dispatch_async(dispatch_get_main_queue(), ^{
        if (!finished) { finished = YES; [weakTask setTaskCompletedWithSuccess:NO]; }
      });
    };
    dispatch_group_t updates = dispatch_group_create();
    dispatch_group_enter(updates);
    [LBDraftCloud.shared requestSyncWithCompletion:^(BOOL success) {
      successful = successful && success;
      dispatch_group_leave(updates);
    }];
    if (LBAPI.shared.configured) {
      dispatch_group_enter(updates);
      [LBSync.shared refresh:^(BOOL fresh) {
        successful = successful && LBSync.shared.lastError == nil;
        dispatch_group_leave(updates);
      }];
    }
    dispatch_group_notify(updates, dispatch_get_main_queue(), ^{
      if (!finished) { finished = YES; [task setTaskCompletedWithSuccess:successful]; }
    });
  });
}

#pragma mark Notifications
- (void)userNotificationCenter:(UNUserNotificationCenter *)c willPresentNotification:(UNNotification *)n
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))done {
  done(LBWorkspaceUnlocked() ? UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionSound | UNNotificationPresentationOptionList : UNNotificationPresentationOptionNone);
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)c didReceiveNotificationResponse:(UNNotificationResponse *)r
         withCompletionHandler:(void (^)(void))done {
  NSString *sid = r.notification.request.content.userInfo[@"sessionId"];
  if (!LBWorkspaceUnlocked() || ![sid isKindOfClass:NSString.class]) { done(); return; }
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
  LBTabBarController *_tabs;
  UITab *_inboxTab;
  BOOL _showingWorkspace;
  BOOL _hasRenderedWorkspace;
  BOOL _requestedNotificationPermission;
  NSUInteger _workspaceIdentityEra;
  id _openSessionObserver;
  id _syncObserver;
}
static UINavigationController *navFor(UIViewController *vc) {
  LBNavigationController *nav = [[LBNavigationController alloc] initWithRootViewController:vc];
  // Keep the stable title/search geometry from 1.4. Background blending belongs
  // to LBNavigationController, not an abruptly ending navigation-bar rectangle.
  nav.navigationBar.prefersLargeTitles = NO;
  return nav;
}
- (UIViewController *)lockedRootForTabID:(NSString *)identifier title:(NSString *)title {
  LBLockedTabViewController *locked = [LBLockedTabViewController new];
  locked.title = [identifier isEqualToString:@"dashboard"] ? @"longBlog" : title;
  if ([identifier isEqualToString:@"config"]) {
    __weak LBTabBarController *tabs = _tabs;
    locked.returnToPreviousTab = ^{ [tabs returnFromConfig]; };
  }
  return locked;
}

- (void)installTabs {
  NSArray *specs = @[
    @[ @"dashboard", @"仪表盘", @"gauge.with.dots.needle.67percent" ],
    @[ @"inbox", @"留言", @"bubble.left.and.text.bubble.right" ],
    @[ @"posts", @"文章", @"doc.richtext" ],
    @[ @"memos", @"说说", @"text.bubble" ],
    @[ @"config", @"配置", @"slider.horizontal.3" ],
  ];
  NSMutableArray<UITab *> *tabs = [NSMutableArray arrayWithCapacity:specs.count];
  for (NSArray<NSString *> *spec in specs) {
    UIViewController *locked = [self lockedRootForTabID:spec[0] title:spec[1]];
    UINavigationController *navigation = navFor(locked);
    navigation.delegate = _tabs;
    UITab *tab = [[UITab alloc] initWithTitle:spec[1] image:[UIImage systemImageNamed:spec[2]] identifier:spec[0]
                     viewControllerProvider:^UIViewController *(UITab *item) { return navigation; }];
    if ([tab.identifier isEqualToString:@"inbox"]) _inboxTab = tab;
    [tabs addObject:tab];
  }
  _tabs.tabs = tabs;
  _tabs.selectedTab = tabs.firstObject;
}

- (void)dismissWorkspacePresentation {
  UIViewController *active = _tabs.selectedTab.viewController;
  UIViewController *presented = _tabs.presentedViewController ?: active.presentedViewController;
  if (!presented && [active isKindOfClass:UINavigationController.class]) {
    presented = ((UINavigationController *)active).topViewController.presentedViewController;
  }
  UIViewController *modalRoot = [presented isKindOfClass:UINavigationController.class]
      ? ((UINavigationController *)presented).viewControllers.firstObject : presented;
  if (presented && ![modalRoot isKindOfClass:LBSettingsViewController.class]) {
    [presented dismissViewControllerAnimated:NO completion:nil];
  }
}

- (void)rebuildTabsForSession {
  BOOL unlocked = LBWorkspaceUnlocked();
  NSUInteger identityEra = LBAuthSession.shared.identityEra;
  if (_hasRenderedWorkspace && _showingWorkspace == unlocked &&
      _workspaceIdentityEra == identityEra) return;

  BOOL replaceRoots = unlocked || _hasRenderedWorkspace || LBAuthSession.shared.reauthenticationRequired;
  [_tabs cancelTabContentMotion];
  if (_showingWorkspace) [self dismissWorkspacePresentation];
  _hasRenderedWorkspace = YES;
  _showingWorkspace = unlocked;
  _workspaceIdentityEra = identityEra;
  _inbox = nil;
  _inboxTab.badgeValue = nil;
  NSDictionary<NSString *, UIViewController *> *workspace = @{};
  if (unlocked) {
    _inbox = [LBInboxViewController new];
    LBSiteConfigViewController *config = [LBSiteConfigViewController new];
    __weak LBTabBarController *tabs = _tabs;
    config.returnToPreviousTab = ^{ [tabs returnFromConfig]; };
    workspace = @{
      @"dashboard": [LBDashboardViewController new], @"inbox": _inbox, @"posts": [LBPostsViewController new],
      @"memos": [[LBMemosTimelineController alloc] initWithArchived:NO], @"config": config
    };
  }
  if (replaceRoots) {
    for (UITab *tab in _tabs.tabs) {
      UINavigationController *navigation = (UINavigationController *)tab.viewController;
      UIViewController *root = workspace[tab.identifier] ?: [self lockedRootForTabID:tab.identifier title:tab.title];
      [navigation setViewControllers:@[ root ] animated:NO];
    }
  }
  [_tabs updateMinimizePolicy];

  [LBTheme applyAppearanceToWindow:self.window];
  if (!unlocked) {
    [LBSync.shared stopForegroundPolling];
    return;
  }
  [self startChatIfActive];
  __weak typeof(self) weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    typeof(self) owner = weakSelf;
    if (!owner || !owner->_showingWorkspace || owner->_workspaceIdentityEra != identityEra) return;
    if ([LBAuthSession.shared hasCapability:@"github.publish"]) [LBMdStore.shared syncAfterSignIn];
    [LBPostReaderViewController prewarmReader];
    [LBMemoContentView prewarmMemoEngine];
  });
}
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)opts {
  if (![scene isKindOfClass:UIWindowScene.class]) return;
  UIWindowScene *ws = (UIWindowScene *)scene;
  self.window = [[UIWindow alloc] initWithWindowScene:ws];
  [LBTheme applyAppearanceToWindow:self.window];
  self.window.tintColor = LBTheme.accent;
  _tabs = [LBTabBarController new];
  _tabs.tabBarMinimizeBehavior = UITabBarMinimizeBehaviorNever;
  [self installTabs];
  [self rebuildTabsForSession];
  self.window.rootViewController = _tabs;
  [self.window makeKeyAndVisible];

  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  [center addObserver:self selector:@selector(ownerSessionDidChange:) name:LBAuthSessionDidChangeNotification object:nil];
  __weak typeof(self) weakSelf = self;
  _openSessionObserver = [center addObserverForName:LBOpenSessionRequest object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
    typeof(self) owner = weakSelf;
    if (!owner || !LBWorkspaceUnlocked() || !owner->_inbox) return;
    owner->_tabs.selectedTab = owner->_inboxTab;
    [owner->_inbox openSession:n.userInfo[@"sessionId"] animated:LBShouldAnimate(YES)];
  }];
  _syncObserver = [center addObserverForName:LBSyncDidChange object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
    typeof(self) owner = weakSelf;
    if (!owner) return;
    NSInteger unread = LBWorkspaceUnlocked() && LBAPI.shared.configured ? LBSync.shared.unreadCount : 0;
    owner->_inboxTab.badgeValue = unread > 0 ? [NSString stringWithFormat:@"%ld", (long)unread] : nil;
  }];
}
- (void)ownerSessionDidChange:(NSNotification *)notification {
  [self rebuildTabsForSession];
  if (self.window.windowScene.activationState == UISceneActivationStateForegroundActive) [LBDraftCloud.shared requestSync];
}
- (void)startChatIfActive {
  if (self.window.windowScene.activationState != UISceneActivationStateForegroundActive || !LBAPI.shared.configured) return;
  [LBSync.shared startForegroundPolling];
  if (_requestedNotificationPermission) return;
  _requestedNotificationPermission = YES;
  [UNUserNotificationCenter.currentNotificationCenter requestAuthorizationWithOptions:
      UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge completionHandler:^(BOOL ok, NSError *e) {}];
}
- (void)dealloc {
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  [center removeObserver:self];
  if (_openSessionObserver) [center removeObserver:_openSessionObserver];
  if (_syncObserver) [center removeObserver:_syncObserver];
}
- (void)sceneDidBecomeActive:(UIScene *)scene {
  [LBDraftCloud.shared setForeground:YES];
  [_tabs updateMinimizePolicy];
  if (!LBWorkspaceUnlocked()) return;
  [LBAuthSession.shared refreshProfileWithCompletion:nil];
  [LBAuthSession.shared prefetchChatTicketIfNeeded];
  [self startChatIfActive];
  [LBMemoOutboxManager.shared resumePendingIfNeeded];
}
- (void)sceneWillResignActive:(UIScene *)scene { [LBSync.shared stopForegroundPolling]; }
- (void)sceneDidEnterBackground:(UIScene *)scene {
  [LBDraftCloud.shared setForeground:NO];
  if (!LBWorkspaceUnlocked()) return;
  if (LBAPI.shared.configured || LBDraftCloud.shared.enabled) [LBSync.shared scheduleBackgroundRefresh];
  if (!LBDraftCloud.shared.enabled) return;
  UIApplication *app = UIApplication.sharedApplication;
  __block UIBackgroundTaskIdentifier work = UIBackgroundTaskInvalid;
  void (^endWork)(void) = ^{
    if (work == UIBackgroundTaskInvalid) return;
    [app endBackgroundTask:work];
    work = UIBackgroundTaskInvalid;
  };
  work = [app beginBackgroundTaskWithName:@"longBlog.draftSync" expirationHandler:endWork];
  if (work != UIBackgroundTaskInvalid) {
    [LBDraftCloud.shared requestSyncWithCompletion:^(BOOL success) { endWork(); }];
  }
}
@end

int main(int argc, char *argv[]) {
  @autoreleasepool {
    return UIApplicationMain(argc, argv, nil, NSStringFromClass([LBAppDelegate class]));
  }
}
