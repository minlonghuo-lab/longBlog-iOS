// Linked only by --simulator-smoke. Exercise the real app launch on a fresh
// device, then present the SwiftUI hosts with deterministic, offline values.
#import "LB.h"
#if !TARGET_OS_SIMULATOR || !LB_SWIFT_CORE
#error Simulator fixtures must never ship in the app.
#endif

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
    NSDictionary *report = @{@"firstActivationMs":@(activation), @"lockedTabs":@5, @"swiftUIHosts":@3};
    [[NSJSONSerialization dataWithJSONObject:report options:0 error:nil] writeToURL:reportURL(@"smoke.json") atomically:YES];
  });
}
@end
