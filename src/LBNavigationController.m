#import "LBNavigationController.h"
#import "LB.h"

@interface LBCardNavigationTarget : NSObject
@property (nonatomic, weak) UIViewController *list;
@property (nonatomic, copy) LBCardZoomSource source;
@end

@implementation LBCardNavigationTarget
@end

@interface LBNavigationController () <UIGestureRecognizerDelegate>
@end

@implementation LBNavigationController {
  NSMapTable<UIViewController *, LBCardNavigationTarget *> *_cardTargets;
  UIPanGestureRecognizer *_cardReturnPan;
  UIPercentDrivenInteractiveTransition *_cardReturnInteraction;
  LBCardZoom *_cardReturnAnimator;
  BOOL _cardReturnGesturesActive, _edgePopEnabled, _contentPopEnabled;
}

- (void)registerCardZoomForDetail:(UIViewController *)detail
                        fromList:(UIViewController *)list
                          source:(LBCardZoomSource)source {
  if (!_cardTargets) _cardTargets = [NSMapTable weakToStrongObjectsMapTable];
  LBCardNavigationTarget *target = [LBCardNavigationTarget new];
  target.list = list;
  target.source = source;
  [_cardTargets setObject:target forKey:detail];
}

- (void)reconcileCardZoomForController:(UIViewController *)shown {
  LBCardNavigationTarget *target = [_cardTargets objectForKey:shown];
  BOOL enabled = target.list != nil && !UIAccessibilityIsReduceMotionEnabled();
  if (enabled == _cardReturnGesturesActive) return;
  if (enabled) {
    _edgePopEnabled = self.interactivePopGestureRecognizer.enabled;
    _contentPopEnabled = self.interactiveContentPopGestureRecognizer.enabled;
    self.interactivePopGestureRecognizer.enabled = NO;
    self.interactiveContentPopGestureRecognizer.enabled = NO;
    if (!_cardReturnPan) {
      _cardReturnPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleCardReturn:)];
      _cardReturnPan.delegate = self;
      _cardReturnPan.maximumNumberOfTouches = 1;
      [self.view addGestureRecognizer:_cardReturnPan];
    }
  } else {
    self.interactivePopGestureRecognizer.enabled = _edgePopEnabled;
    self.interactiveContentPopGestureRecognizer.enabled = _contentPopEnabled;
  }
  _cardReturnGesturesActive = enabled;
  _cardReturnPan.enabled = enabled;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
  if (gesture != _cardReturnPan) return YES;
  if (!_cardReturnGesturesActive || self.transitionCoordinator || self.presentedViewController ||
      self.viewControllers.count < 2 || UIAccessibilityIsReduceMotionEnabled()) return NO;
  UIViewController *detail = self.topViewController;
  LBCardNavigationTarget *target = [_cardTargets objectForKey:detail];
  if (target.list != self.viewControllers[self.viewControllers.count - 2] ||
      detail.presentedViewController) return NO;
  UIPanGestureRecognizer *pan = (UIPanGestureRecognizer *)gesture;
  UIView *view = detail.view;
  CGPoint location = [pan locationInView:view];
  CGPoint velocity = [pan velocityInView:view];
  BOOL rtl = view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
  CGFloat edgeDistance = rtl ? CGRectGetWidth(view.bounds) - location.x : location.x;
  CGFloat dx = rtl ? -velocity.x : velocity.x;
  CGFloat dy = fabs(velocity.y);
  return edgeDistance <= 44 ? dx > 0 && dx + 20 >= dy : dx > 80 && dx > dy * 1.35;
}

- (void)handleCardReturn:(UIPanGestureRecognizer *)pan {
  if (pan.state == UIGestureRecognizerStateBegan) {
    _cardReturnInteraction = [UIPercentDrivenInteractiveTransition new];
    _cardReturnInteraction.completionCurve = UIViewAnimationCurveEaseOut;
    if (![self popViewControllerAnimated:YES]) _cardReturnInteraction = nil;
    return;
  }
  if (!_cardReturnInteraction) return;
  UIView *view = self.view;
  CGFloat direction = view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft ? -1 : 1;
  CGPoint translation = [pan translationInView:view];
  CGFloat dx = MAX(0, translation.x * direction);
  CGFloat velocity = [pan velocityInView:view].x * direction;
  CGFloat width = MAX(1, CGRectGetWidth(view.bounds));
  CGFloat progress = MIN(0.78, dx / width * 0.90);
  if (pan.state == UIGestureRecognizerStateChanged) {
    [_cardReturnInteraction updateInteractiveTransition:progress];
    [_cardReturnAnimator moveWithSwipeOffset:CGPointMake(MIN(dx, width * 0.84) * 0.68 * direction,
                                                        translation.y * 0.38)];
  } else {
    BOOL finish = pan.state == UIGestureRecognizerStateEnded &&
        (progress >= 0.40 || (progress >= 0.10 && velocity > 650));
    [_cardReturnAnimator settleSwipeCommitting:finish progress:progress];
    if (finish) [_cardReturnInteraction finishInteractiveTransition];
    else [_cardReturnInteraction cancelInteractiveTransition];
    _cardReturnInteraction = nil;
    _cardReturnAnimator = nil;
  }
}

- (LBCardZoom *)cardZoomForOperation:(UINavigationControllerOperation)operation
                               from:(UIViewController *)from
                                 to:(UIViewController *)to {
  if (operation == UINavigationControllerOperationNone || UIAccessibilityIsReduceMotionEnabled()) return nil;
  BOOL opening = operation == UINavigationControllerOperationPush;
  LBCardNavigationTarget *target = [_cardTargets objectForKey:opening ? to : from];
  if (!target || target.list != (opening ? from : to)) return nil;
  LBCardZoom *animator = [[LBCardZoom alloc] initWithSource:target.source opening:opening];
  if (!opening && _cardReturnInteraction) _cardReturnAnimator = animator;
  return animator;
}

- (UIPercentDrivenInteractiveTransition *)cardZoomInteractionForAnimator:(id<UIViewControllerAnimatedTransitioning>)animator {
  return animator == _cardReturnAnimator ? _cardReturnInteraction : nil;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.navigationBar.prefersLargeTitles = NO;
  self.navigationBar.translucent = YES;
  UINavigationBarAppearance *standard = [UINavigationBarAppearance new];
  [standard configureWithDefaultBackground];
  standard.shadowColor = UIColor.clearColor;
  standard.titleTextAttributes = @{ NSFontAttributeName: [LBTheme wenkai:17 weight:UIFontWeightSemibold], NSForegroundColorAttributeName: LBTheme.ink };
  standard.largeTitleTextAttributes = @{ NSFontAttributeName: [LBTheme wenkai:28 weight:UIFontWeightBold], NSForegroundColorAttributeName: LBTheme.ink };
  NSDictionary *btnAttrs = @{ NSFontAttributeName: [LBTheme wenkai:16 weight:UIFontWeightRegular] };
  standard.buttonAppearance.normal.titleTextAttributes = btnAttrs;
  standard.prominentButtonAppearance.normal.titleTextAttributes = @{ NSFontAttributeName: [LBTheme wenkai:16 weight:UIFontWeightSemibold] };
  self.navigationBar.standardAppearance = standard;
  self.navigationBar.compactAppearance = standard;
  // Leave scroll-edge selection to UIKit rather than installing a second
  // transparent/opaque appearance or a custom overlap state machine.
  self.navigationBar.scrollEdgeAppearance = nil;
  self.navigationBar.compactScrollEdgeAppearance = nil;
  [self reconcileChrome];
}
- (void)reconcileChrome {
  // Title is leading-aligned (style = Browser) to counterbalance trailing action buttons.
  for (UIViewController *page in self.viewControllers) {
    UINavigationItem *item = page.navigationItem;
    if (!item.titleView) item.titleView = nil;
    item.subtitleView = nil;
    item.style = UINavigationItemStyleBrowser;
    item.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
  }
}
@end
