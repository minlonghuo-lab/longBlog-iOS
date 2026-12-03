#import <objc/runtime.h>
#import "LBNavigationController.h"
#import "LB.h"

@interface LBCardNavigationTarget : NSObject
@property (nonatomic, weak) UIViewController *list;
@property (nonatomic, copy) LBCardZoomSource source;
@property (nonatomic, copy) LBNavigationAnimatorProvider provider;
@property (nonatomic) BOOL allowsReverseSwipe;
@end

@implementation LBCardNavigationTarget
@end

@interface LBNavigationController () <UIGestureRecognizerDelegate>
@end

@implementation LBNavigationController {
  NSMapTable<UIViewController *, LBCardNavigationTarget *> *_cardTargets;
  UIPanGestureRecognizer *_cardReturnPan;
  UIPercentDrivenInteractiveTransition *_cardReturnInteraction;
  id<UIViewControllerAnimatedTransitioning> _cardReturnAnimator;
  CGFloat _returnDirection;
  BOOL _continuousReturn;
  BOOL _cardReturnGesturesActive, _edgePopEnabled, _contentPopEnabled;
}

- (void)registerNavigationMotionForDetail:(UIViewController *)detail
                                 fromList:(UIViewController *)list
                       allowsReverseSwipe:(BOOL)reverse
                         animatorProvider:(LBNavigationAnimatorProvider)provider {
  if (!_cardTargets) _cardTargets = [NSMapTable weakToStrongObjectsMapTable];
  LBCardNavigationTarget *target = [LBCardNavigationTarget new];
  target.list = list;
  target.provider = provider;
  target.allowsReverseSwipe = reverse;
  [_cardTargets setObject:target forKey:detail];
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
  if (target.allowsReverseSwipe && dx < 0) return -dx > 80 && -dx > dy * 1.35;
  return edgeDistance <= 44 ? dx > 0 && dx + 20 >= dy : dx > 80 && dx > dy * 1.35;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
  if (gesture != _cardReturnPan || ![_cardTargets objectForKey:self.topViewController].provider) return YES;
  for (UIView *view = touch.view; view && view != self.view; view = view.superview) {
    if ([view isKindOfClass:UIControl.class] || [view isKindOfClass:UITextView.class]) return NO;
  }
  return YES;
}

- (void)handleCardReturn:(UIPanGestureRecognizer *)pan {
  UIView *view = self.view;
  if (pan.state == UIGestureRecognizerStateBegan) {
    LBCardNavigationTarget *target = [_cardTargets objectForKey:self.topViewController];
    _continuousReturn = target.provider != nil;
    BOOL rtl = view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    _returnDirection = rtl ? -1 : 1;
    if (target.allowsReverseSwipe && [pan velocityInView:view].x * _returnDirection < 0) _returnDirection *= -1;
    _cardReturnInteraction = [UIPercentDrivenInteractiveTransition new];
    _cardReturnInteraction.completionCurve = UIViewAnimationCurveEaseOut;
    if (![self popViewControllerAnimated:YES]) _cardReturnInteraction = nil;
    return;
  }
  if (!_cardReturnInteraction) return;
  CGFloat direction = _returnDirection;
  CGPoint translation = [pan translationInView:view];
  CGFloat dx = MAX(0, translation.x * direction);
  CGFloat velocity = [pan velocityInView:view].x * direction;
  CGFloat width = MAX(1, CGRectGetWidth(view.bounds));
  CGFloat progress = _continuousReturn ? MIN(0.98, dx / width) : MIN(0.78, dx / width * 0.90);
  id<LBNavigationSwipeAdjusting> adjustment = [_cardReturnAnimator conformsToProtocol:@protocol(LBNavigationSwipeAdjusting)]
      ? (id<LBNavigationSwipeAdjusting>)_cardReturnAnimator : nil;
  LBCardZoom *memoZoom = !_continuousReturn ? (LBCardZoom *)_cardReturnAnimator : nil;
  if (pan.state == UIGestureRecognizerStateChanged) {
    [_cardReturnInteraction updateInteractiveTransition:progress];
    [adjustment moveWithSwipeOffset:CGPointMake(dx * direction, translation.y) progress:progress];
    [memoZoom moveWithSwipeOffset:CGPointMake(MIN(dx, width * 0.84) * 0.68 * direction, translation.y * 0.38)];
  } else {
    BOOL finish = pan.state == UIGestureRecognizerStateEnded &&
        (_continuousReturn ? progress + MAX(-0.18, MIN(0.33, velocity * 0.19 / width)) > 0.47
                           : (progress >= 0.40 || (progress >= 0.10 && velocity > 650)));
    if (_continuousReturn) {
      _cardReturnInteraction.completionSpeed = MAX(0.85, MIN(1.8, 0.85 + fabs(velocity) / width * 0.2));
      [adjustment settleSwipeCommitting:finish progress:progress velocity:velocity * direction];
    }
    [memoZoom settleSwipeCommitting:finish progress:progress];
    if (finish) [_cardReturnInteraction finishInteractiveTransition];
    else [_cardReturnInteraction cancelInteractiveTransition];
    _cardReturnInteraction = nil;
    _cardReturnAnimator = nil;
  }
}

- (id<UIViewControllerAnimatedTransitioning>)cardZoomForOperation:(UINavigationControllerOperation)operation
                               from:(UIViewController *)from
                                 to:(UIViewController *)to {
  if (operation == UINavigationControllerOperationNone) return nil;
  BOOL opening = operation == UINavigationControllerOperationPush;
  LBCardNavigationTarget *target = [_cardTargets objectForKey:opening ? to : from];
  if (!target || target.list != (opening ? from : to)) return nil;
  id<UIViewControllerAnimatedTransitioning> animator = target.provider ? target.provider(opening) : nil;
  if (!animator && target.source && !UIAccessibilityIsReduceMotionEnabled())
    animator = [[LBCardZoom alloc] initWithSource:target.source opening:opening];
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

@interface LBLeftBackGesture : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, copy) BOOL (^canReturn)(void);
@property (nonatomic, copy) dispatch_block_t returnAction;
@end

@implementation LBLeftBackGesture
- (BOOL)gestureRecognizerShouldBegin:(UIPanGestureRecognizer *)gesture {
  CGPoint velocity = [gesture velocityInView:gesture.view];
  return self.canReturn() && velocity.x < -40 && -velocity.x > 1.4 * fabs(velocity.y);
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
  // On the right edge, a deliberate inward swipe still works when an editor
  // covers the page. Elsewhere leave text selection and controls to UIKit.
  if ([touch locationInView:gesture.view].x >= CGRectGetWidth(gesture.view.bounds) - 24) return YES;
  for (UIView *view = touch.view; view && view != gesture.view; view = view.superview)
    if ([view isKindOfClass:UIControl.class] || [view conformsToProtocol:@protocol(UITextInput)]) return NO;
  return YES;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
  UIScrollView *scroll = [other.view isKindOfClass:UIScrollView.class] ? (id)other.view : nil;
  return scroll && other == scroll.panGestureRecognizer;
}
- (void)handlePan:(UIPanGestureRecognizer *)gesture {
  if (gesture.state != UIGestureRecognizerStateEnded || !self.canReturn()) return;
  CGPoint distance = [gesture translationInView:gesture.view];
  CGPoint velocity = [gesture velocityInView:gesture.view];
  if ((distance.x <= -54 || (distance.x <= -24 && velocity.x < -550)) &&
      -distance.x > 1.25 * fabs(distance.y)) self.returnAction();
}
@end

void LBInstallLeftSwipeBack(UIView *view, BOOL (^canReturn)(void), dispatch_block_t returnAction) {
  LBLeftBackGesture *handler = [LBLeftBackGesture new];
  handler.canReturn = canReturn;
  handler.returnAction = returnAction;
  UIPanGestureRecognizer *gesture = [[UIPanGestureRecognizer alloc] initWithTarget:handler action:@selector(handlePan:)];
  gesture.maximumNumberOfTouches = 1;
  gesture.delegate = handler;
  objc_setAssociatedObject(gesture, @selector(handlePan:), handler, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  [view addGestureRecognizer:gesture];
}
