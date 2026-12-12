#import <objc/runtime.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import "LBNavigationController.h"
#import "LB.h"
#import "LBMotion.h"

@interface LBCardNavigationTarget : NSObject
@property (nonatomic, weak) UIViewController *list;
@property (nonatomic, copy) LBCardZoomSource source;
@property (nonatomic, copy) LBNavigationAnimatorProvider provider;
@property (nonatomic) BOOL allowsReverseSwipe;
@property (nonatomic) BOOL leftSwipeEnabled;
@property (nonatomic) BOOL preservesRowActions;
@end

@implementation LBCardNavigationTarget
@end

/// Slide the outgoing content over a stationary, live background. The
/// navigation bar and Liquid Glass keep sampling the same surface during a drag.
@interface LBInteractiveListBack : NSObject <UIViewControllerAnimatedTransitioning>
- (instancetype)initWithDirection:(CGFloat)direction;
@end

@implementation LBInteractiveListBack {
  CGFloat _direction;
  BOOL _reduce;
  UIViewPropertyAnimator *_animator;
}
- (instancetype)initWithDirection:(CGFloat)direction {
  if ((self = [super init])) {
    _direction = direction;
    _reduce = UIAccessibilityIsReduceMotionEnabled();
  }
  return self;
}
- (NSTimeInterval)transitionDuration:(id<UIViewControllerContextTransitioning>)context {
  return _reduce ? .15 : LBMotionValuesForKind(LBMotionNavigation).duration * .78;
}
- (void)animateTransition:(id<UIViewControllerContextTransitioning>)context {
  [[self interruptibleAnimatorForTransition:context] startAnimation];
}
- (id<UIViewImplicitlyAnimating>)interruptibleAnimatorForTransition:(id<UIViewControllerContextTransitioning>)context {
  if (_animator) return _animator;
  UIView *container = context.containerView;
  UIView *from = [context viewForKey:UITransitionContextFromViewKey];
  UIView *to = [context viewForKey:UITransitionContextToViewKey];
  UIViewController *destination = [context viewControllerForKey:UITransitionContextToViewControllerKey];
  CGRect frame = [context finalFrameForViewController:destination];
  if (!CGRectIsEmpty(frame)) to.frame = frame;
  if (from.superview == container) [container insertSubview:to belowSubview:from];
  else [container insertSubview:to atIndex:0];
  [container layoutIfNeeded];
  [to layoutIfNeeded];

  BOOL reduce = _reduce;
  UIColor *paper = from.backgroundColor;
  BOOL opaque = from.opaque, clipped = from.clipsToBounds;
  CGFloat alpha = from.alpha;
  CGFloat offset = _direction * CGRectGetWidth(container.bounds);
  LBAuroraView *backdrop = nil;
  NSMutableArray<UIView *> *content = [NSMutableArray array];
  NSMutableArray<NSValue *> *positions = [NSMutableArray array];
  for (UIView *view in from.subviews) {
    if ([view isKindOfClass:LBAuroraView.class]) {
      backdrop = (LBAuroraView *)view;
      continue;
    }
    [content addObject:view];
    [positions addObject:[NSValue valueWithCGAffineTransform:view.transform]];
  }
  CGFloat backdropAlpha = backdrop.alpha;
  if (!reduce && backdrop) {
    // The opaque aurora still covers the original page, so removing the
    // redundant backing color does not change the first rendered frame.
    from.backgroundColor = UIColor.clearColor;
    from.opaque = NO;
    from.clipsToBounds = YES;
  }
  _animator = [[UIViewPropertyAnimator alloc] initWithDuration:[self transitionDuration:context] timingParameters:LBMotionNavigationCurve()];
  _animator.scrubsLinearly = YES;
  [_animator addAnimations:^{
    if (reduce || !backdrop) {
      from.alpha = 0;
      return;
    }
    backdrop.alpha = 0;
    [content enumerateObjectsUsingBlock:^(UIView *view, NSUInteger index, BOOL *stop) {
      view.transform = CGAffineTransformTranslate(positions[index].CGAffineTransformValue, offset, 0);
    }];
  }];
  __weak typeof(self) weakSelf = self;
  [_animator addCompletion:^(UIViewAnimatingPosition position) {
    BOOL cancelled = context.transitionWasCancelled;
    [UIView performWithoutAnimation:^{
      [(cancelled ? to : from) removeFromSuperview];
      from.alpha = alpha;
      from.backgroundColor = paper;
      from.opaque = opaque;
      from.clipsToBounds = clipped;
      backdrop.alpha = backdropAlpha;
      if (!reduce && backdrop) {
        [content enumerateObjectsUsingBlock:^(UIView *view, NSUInteger index, BOOL *stop) {
          view.transform = positions[index].CGAffineTransformValue;
        }];
      }
    }];
    [context completeTransition:!cancelled];
    typeof(self) self = weakSelf;
    if (self) self->_animator = nil;
  }];
  return _animator;
}
@end

@interface LBArchiveEdgePan : UIPanGestureRecognizer
@end

@implementation LBArchiveEdgePan
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)other {
  // UIKit allows its open row action's dismissal recognizer to take the
  // touch before a regular pan begins. The reserved edge owns only horizontal
  // back drags, so it can continue tracking while dismissal is recognized.
  return NO;
}
@end

static CGPoint LBBackSwipeStartVector(UIPanGestureRecognizer *gesture) {
  CGPoint distance = [gesture translationInView:gesture.view];
  if (hypot(distance.x, distance.y) >= 6) return distance;
  return [gesture velocityInView:gesture.view];
}

static BOOL LBAllowsBackAlongsideScroll(UIGestureRecognizer *other) {
  if (![other.view isKindOfClass:UIScrollView.class]) return NO;
  UIScrollView *scroll = (UIScrollView *)other.view;
  return other == scroll.panGestureRecognizer && ([scroll isKindOfClass:UITableView.class] ||
      scroll.contentSize.width <= CGRectGetWidth(scroll.bounds) + 1);
}

@interface LBNavigationController () <UIGestureRecognizerDelegate>
- (void)enableLeftSwipeForController:(UIViewController *)destination from:(UIViewController *)source
                preservingRowActions:(BOOL)preservesRowActions;
@end

@implementation LBNavigationController {
  NSMapTable<UIViewController *, LBCardNavigationTarget *> *_cardTargets;
  UIPanGestureRecognizer *_cardReturnPan;
  LBArchiveEdgePan *_archiveBackEdge;
  UIPercentDrivenInteractiveTransition *_cardReturnInteraction;
  id<UIViewControllerAnimatedTransitioning> _cardReturnAnimator;
  CGFloat _returnDirection;
  BOOL _continuousReturn, _leftSwipeReturn, _stationaryBackdropReturn;
  BOOL _reservedBackEdge;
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

- (void)enableLeftSwipeForController:(UIViewController *)destination from:(UIViewController *)source
                preservingRowActions:(BOOL)preservesRowActions {
  if (!_cardTargets) _cardTargets = [NSMapTable weakToStrongObjectsMapTable];
  LBCardNavigationTarget *target = [_cardTargets objectForKey:destination] ?: [LBCardNavigationTarget new];
  target.list = source;
  target.leftSwipeEnabled = YES;
  target.allowsReverseSwipe = YES;
  target.preservesRowActions = preservesRowActions;
  [_cardTargets setObject:target forKey:destination];
}
- (BOOL)handlesLeftSwipeForController:(UIViewController *)controller {
  return [_cardTargets objectForKey:controller].leftSwipeEnabled;
}

- (void)setArchiveEdgeEnabled:(BOOL)enabled {
  UIWindow *window = enabled ? self.viewIfLoaded.window : nil;
  if (_archiveBackEdge.view != window) {
    [_archiveBackEdge.view removeGestureRecognizer:_archiveBackEdge];
    if (window) [window addGestureRecognizer:_archiveBackEdge];
  }
  _archiveBackEdge.enabled = window != nil;
}

- (void)viewDidAppear:(BOOL)animated {
  [super viewDidAppear:animated];
  [self reconcileCardZoomForController:self.topViewController];
}
- (void)viewDidDisappear:(BOOL)animated {
  [super viewDidDisappear:animated];
  [self setArchiveEdgeEnabled:NO];
}

- (void)reconcileCardZoomForController:(UIViewController *)shown {
  LBCardNavigationTarget *target = [_cardTargets objectForKey:shown];
  BOOL enabled = target.list != nil && (target.leftSwipeEnabled || !UIAccessibilityIsReduceMotionEnabled());
  BOOL edgeEnabled = enabled && target.preservesRowActions;
  if (enabled == _cardReturnGesturesActive) {
    [self setArchiveEdgeEnabled:edgeEnabled];
    return;
  }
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
      _archiveBackEdge = [[LBArchiveEdgePan alloc] initWithTarget:self action:@selector(handleCardReturn:)];
      _archiveBackEdge.maximumNumberOfTouches = 1;
      _archiveBackEdge.delegate = self;
    }
  } else {
    self.interactivePopGestureRecognizer.enabled = _edgePopEnabled;
    self.interactiveContentPopGestureRecognizer.enabled = _contentPopEnabled;
  }
  _cardReturnGesturesActive = enabled;
  _cardReturnPan.enabled = enabled;
  [self setArchiveEdgeEnabled:edgeEnabled];
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
  BOOL edge = gesture == _archiveBackEdge;
  if (gesture != _cardReturnPan && !edge) return YES;
  if (edge && (self.viewIfLoaded.window != gesture.view || self.tabBarController.presentedViewController ||
      self.tabBarController.selectedTab.viewController != self)) return NO;
  if (!_cardReturnGesturesActive || self.transitionCoordinator || self.presentedViewController ||
      self.viewControllers.count < 2) return NO;
  UIViewController *detail = self.topViewController;
  LBCardNavigationTarget *target = [_cardTargets objectForKey:detail];
  if (target.list != self.viewControllers[self.viewControllers.count - 2] || detail.presentedViewController ||
      (UIAccessibilityIsReduceMotionEnabled() && !target.leftSwipeEnabled)) return NO;
  UIPanGestureRecognizer *pan = (UIPanGestureRecognizer *)gesture;
  UIView *view = detail.view;
  CGPoint location = [pan locationInView:view];
  CGPoint velocity = [pan velocityInView:view];
  BOOL rtl = view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
  CGFloat edgeDistance = rtl ? CGRectGetWidth(view.bounds) - location.x : location.x;
  CGFloat dx = rtl ? -velocity.x : velocity.x;
  CGFloat dy = fabs(velocity.y);
  if (target.leftSwipeEnabled) {
    CGPoint start = LBBackSwipeStartVector(pan);
    return (!edge || start.x < 0) && fabs(start.x) > fabs(start.y) * 1.35;
  }
  if (target.allowsReverseSwipe && dx < 0) return -dx > 80 && -dx > dy * 1.35;
  return edgeDistance <= 44 ? dx > 0 && dx + 20 >= dy : dx > 80 && dx > dy * 1.35;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
  if (gesture == _archiveBackEdge) {
    CGFloat x = [touch locationInView:self.view].x;
    return self.viewIfLoaded.window == gesture.view && self.tabBarController.selectedTab.viewController == self &&
        x >= CGRectGetWidth(self.view.bounds) - 36;
  }
  if (gesture != _cardReturnPan) return YES;
  LBCardNavigationTarget *target = [_cardTargets objectForKey:self.topViewController];
  if (!target.leftSwipeEnabled && !target.provider) return YES;
  _reservedBackEdge = NO;
  if (target.leftSwipeEnabled) {
    CGFloat x = [touch locationInView:self.view].x;
    _reservedBackEdge = x <= 36 || x >= CGRectGetWidth(self.view.bounds) - 36;
    if (_reservedBackEdge) return !target.preservesRowActions || x <= 36;
  }
  for (UIView *view = touch.view; view && view != self.view; view = view.superview) {
    if ([view isKindOfClass:UITextView.class]) return NO;
    if (target.preservesRowActions && [view isKindOfClass:UITableViewCell.class]) return NO;
    if (target.leftSwipeEnabled) {
      if ([view isKindOfClass:UISlider.class] || [view isKindOfClass:UISwitch.class] ||
          [view isKindOfClass:UISegmentedControl.class]) return NO;
    } else if ([view isKindOfClass:UIControl.class]) return NO;
  }
  return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
  if (gesture == _cardReturnPan && [self.topViewController isKindOfClass:LBSiteConfigViewController.class]) return NO;
  return (gesture == _cardReturnPan || gesture == _archiveBackEdge) &&
      [self handlesLeftSwipeForController:self.topViewController] && LBAllowsBackAlongsideScroll(other);
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
  if (gesture == _archiveBackEdge) {
    // An expanded row installs its own touch handling above the table.
    // Give the reserved screen edge priority, even while those actions are open.
    return other.view.window == gesture.view && !LBAllowsBackAlongsideScroll(other);
  }
  // Let the direction test decide first. Once a horizontal return starts,
  // the settings table must not track the vertical component of the same drag.
  if (gesture == _cardReturnPan && [self.topViewController isKindOfClass:LBSiteConfigViewController.class] &&
      [self handlesLeftSwipeForController:self.topViewController] && LBAllowsBackAlongsideScroll(other) &&
      [other.view isDescendantOfView:self.topViewController.view]) return YES;
  if (gesture != _cardReturnPan || other == _archiveBackEdge || !_reservedBackEdge ||
      ![self handlesLeftSwipeForController:self.topViewController]) return NO;
  return [other.view isDescendantOfView:self.topViewController.view] &&
      !LBAllowsBackAlongsideScroll(other) &&
      ([other isKindOfClass:UIPanGestureRecognizer.class] || [other isKindOfClass:UISwipeGestureRecognizer.class]);
}

- (void)handleCardReturn:(UIPanGestureRecognizer *)pan {
  UIView *view = self.view;
  if (pan.state == UIGestureRecognizerStateBegan) {
    LBCardNavigationTarget *target = [_cardTargets objectForKey:self.topViewController];
    _leftSwipeReturn = target.leftSwipeEnabled;
    BOOL rtl = view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    _returnDirection = rtl ? -1 : 1;
    CGFloat initial = _leftSwipeReturn ? LBBackSwipeStartVector(pan).x : [pan velocityInView:view].x;
    if (pan == _archiveBackEdge) _returnDirection = -1;
    else if (target.allowsReverseSwipe && initial * _returnDirection < 0) _returnDirection *= -1;
    _stationaryBackdropReturn = _leftSwipeReturn && (!target.source || _returnDirection < 0);
    _continuousReturn = target.provider != nil || _stationaryBackdropReturn;
    _cardReturnInteraction = [UIPercentDrivenInteractiveTransition new];
    _cardReturnInteraction.completionCurve = UIViewAnimationCurveEaseOut;
    if (![self popViewControllerAnimated:YES]) _cardReturnInteraction = nil;
    return;
  }
  if (!_cardReturnInteraction) return;
  CGFloat direction = _returnDirection;
  CGFloat dx = MAX(0, [pan translationInView:view].x * direction);
  CGFloat velocity = [pan velocityInView:view].x * direction;
  CGFloat width = MAX(1, CGRectGetWidth(view.bounds));
  CGFloat progress = _continuousReturn ? MIN(0.98, dx / width) : MIN(0.78, dx / width * 0.90);
  id<LBNavigationSwipeAdjusting> adjustment = [_cardReturnAnimator conformsToProtocol:@protocol(LBNavigationSwipeAdjusting)]
      ? (id<LBNavigationSwipeAdjusting>)_cardReturnAnimator : nil;
  LBCardZoom *memoZoom = !_continuousReturn ? (LBCardZoom *)_cardReturnAnimator : nil;
  if (pan.state == UIGestureRecognizerStateChanged) {
    [_cardReturnInteraction updateInteractiveTransition:progress];
    [adjustment moveWithSwipeOffset:CGPointMake(dx * direction, 0) progress:progress];
    [memoZoom moveWithSwipeOffset:CGPointMake(MIN(dx, width * 0.84) * 0.68 * direction, 0)];
  } else {
    BOOL finish = pan.state == UIGestureRecognizerStateEnded &&
        (_leftSwipeReturn ? (dx >= MIN(width * .27, 110) || (dx >= 26 && velocity > 350))
                         : _continuousReturn ? progress + MAX(-0.18, MIN(0.33, velocity * 0.19 / width)) > 0.47
                           : (progress >= 0.40 || (progress >= 0.10 && velocity > 650)));
    if (_continuousReturn) {
      _cardReturnInteraction.completionSpeed = MAX(0.85, MIN(1.8, 0.85 + fabs(velocity) / width * 0.2));
      [adjustment settleSwipeCommitting:finish progress:progress velocity:velocity * direction];
    }
    if (memoZoom) {
      [memoZoom settleSwipeCommitting:finish progress:progress velocity:CGPointMake(velocity * direction * .68, 0)];
    }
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
  if (!animator && !opening && _cardReturnInteraction && _stationaryBackdropReturn)
    animator = [[LBInteractiveListBack alloc] initWithDirection:_returnDirection];
  if (!animator && target.source)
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

void LBEnableLeftSwipeForPush(UIViewController *destination, UIViewController *source, BOOL preservesRowActions) {
  if (![source.navigationController isKindOfClass:LBNavigationController.class]) return;
  LBNavigationController *navigation = (LBNavigationController *)source.navigationController;
  [navigation enableLeftSwipeForController:destination from:source preservingRowActions:preservesRowActions];
}

@interface LBLeftBackGesture : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIViewController *owner;
@property (nonatomic, copy) BOOL (^canReturn)(void);
@property (nonatomic, copy) dispatch_block_t returnAction;
@end

@implementation LBLeftBackGesture
- (BOOL)gestureRecognizerShouldBegin:(UIPanGestureRecognizer *)gesture {
  CGPoint direction = LBBackSwipeStartVector(gesture);
  return self.canReturn() && direction.x < 0 && -direction.x > 1.3 * fabs(direction.y);
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
  // On the right edge, a deliberate inward swipe still works when an editor
  // covers the page. Elsewhere leave text selection and controls to UIKit.
  if ([touch locationInView:gesture.view].x >= CGRectGetWidth(gesture.view.bounds) - 24) return YES;
  for (UIView *view = touch.view; view && view != gesture.view; view = view.superview) {
    if ([view isKindOfClass:UISwitch.class] || [view isKindOfClass:UISlider.class] ||
        [view isKindOfClass:UISegmentedControl.class] || [view conformsToProtocol:@protocol(UITextInput)]) return NO;
  }
  return YES;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
  UIViewController *owner = self.owner;
  UINavigationController *navigation = [owner isKindOfClass:UINavigationController.class] ?
      (UINavigationController *)owner : owner.navigationController;
  // Resolve priority for this visible page only. A left swipe is ours, and a
  // right swipe can still go through UIKit's native interactive back gesture.
  return self.canReturn() && (other == navigation.interactivePopGestureRecognizer ||
      other == navigation.interactiveContentPopGestureRecognizer);
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
  return LBAllowsBackAlongsideScroll(other);
}
- (void)handlePan:(UIPanGestureRecognizer *)gesture {
  if (gesture.state != UIGestureRecognizerStateEnded || !self.canReturn()) return;
  CGPoint distance = [gesture translationInView:gesture.view];
  CGPoint velocity = [gesture velocityInView:gesture.view];
  if ((distance.x <= -42 || (distance.x <= -20 && velocity.x < -420)) &&
      -distance.x > 1.25 * fabs(distance.y)) self.returnAction();
}
@end

void LBInstallLeftSwipeBack(UIViewController *owner, BOOL (^canReturn)(void), dispatch_block_t returnAction) {
  LBLeftBackGesture *handler = [LBLeftBackGesture new];
  handler.owner = owner;
  handler.canReturn = canReturn;
  handler.returnAction = returnAction;
  UIPanGestureRecognizer *gesture = [[UIPanGestureRecognizer alloc] initWithTarget:handler action:@selector(handlePan:)];
  gesture.maximumNumberOfTouches = 1;
  gesture.delegate = handler;
  objc_setAssociatedObject(gesture, @selector(handlePan:), handler, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  [owner.view addGestureRecognizer:gesture];
}
