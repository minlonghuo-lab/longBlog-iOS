#import "LBCardZoom.h"
#import "LBNavigationController.h"
#import "LB.h"

static NSTimeInterval const LBCardOpenDuration = 0.56;
static NSTimeInterval const LBCardReturnDuration = 0.54;

void LBInstallCardZoom(UIViewController *detail, UIViewController *list, LBCardZoomSource source) {
  if ([list.navigationController isKindOfClass:LBNavigationController.class]) {
    [(LBNavigationController *)list.navigationController registerCardZoomForDetail:detail fromList:list source:source];
  }
}

static CGRect LBScaledCardContent(CGRect content, CGSize cardSize, CGSize fullSize) {
  CGFloat scale = fullSize.width / cardSize.width;
  return CGRectMake(content.origin.x * scale, content.origin.y * scale,
                    content.size.width * scale, content.size.height * scale);
}

static UIImageView *LBCardSummarySnapshot(UIView *summary) {
  UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:summary.bounds.size];
  UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
    [summary.layer renderInContext:context.CGContext];
  }];
  return [[UIImageView alloc] initWithImage:image];
}

@implementation LBCardZoom {
  LBCardZoomSource _source;
  BOOL _opening;
  UIViewPropertyAnimator *_motion;
  UIView *_swipeCarrier;
  UIView *_swipePage;
  UIView *_swipeSummary;
}

- (instancetype)initWithSource:(LBCardZoomSource)source opening:(BOOL)opening {
  if ((self = [super init])) {
    _source = [source copy];
    _opening = opening;
  }
  return self;
}

- (NSTimeInterval)transitionDuration:(id<UIViewControllerContextTransitioning>)transitionContext {
  return _opening ? LBCardOpenDuration : LBCardReturnDuration;
}

- (void)animateTransition:(id<UIViewControllerContextTransitioning>)context {
  [[self interruptibleAnimatorForTransition:context] startAnimation];
}

- (id<UIViewImplicitlyAnimating>)interruptibleAnimatorForTransition:(id<UIViewControllerContextTransitioning>)context {
  if (_motion) return _motion;

  UIView *container = context.containerView;
  UIView *from = [context viewForKey:UITransitionContextFromViewKey];
  UIView *to = [context viewForKey:UITransitionContextToViewKey];
  UIViewController *destination = [context viewControllerForKey:UITransitionContextToViewControllerKey];
  CGRect finalFrame = [context finalFrameForViewController:destination];
  if (!CGRectIsEmpty(finalFrame)) to.frame = finalFrame;
  if (_opening || from.superview != container) [container addSubview:to];
  else [container insertSubview:to belowSubview:from];
  [container layoutIfNeeded];
  [to layoutIfNeeded];

  UIView *page = _opening ? to : from;
  UIView *list = _opening ? from : to;
  LBCardCell *cell = _source();
  UIView *card = cell.zoomSourceView;
  UIView *summary = cell.zoomContentView;
  CGRect small = [card convertRect:card.bounds toView:container];
  CGRect full = [page convertRect:page.bounds toView:container];
  BOOL hasCard = [card isDescendantOfView:list] && !CGRectIsEmpty(small) &&
      !CGRectIsEmpty(full) && CGRectIntersectsRect(container.bounds, small) &&
      !CGRectIsEmpty(summary.bounds);
  // The reader may still render its first WebKit frame while the card
  // opens. Keep the actual destination inside the shell at full layout size
  // so a snapshot taken before that frame cannot leave an empty card.
  UIView *pageStage = nil;
  if (hasCard) {
    pageStage = _opening ? [UIView new] : [page snapshotViewAfterScreenUpdates:NO];
  }
  CGRect pageFrame = page.frame;
  CGFloat oldPageAlpha = page.alpha;
  CGFloat oldCardAlpha = card.alpha;
  NSTimeInterval duration = [self transitionDuration:context];
  BOOL interactive = context.isInteractive;
  if (!pageStage) {
    // If the list changed while reading, keep a usable return without inventing a target.
    page.alpha = _opening ? 0 : oldPageAlpha;
    _motion = [[UIViewPropertyAnimator alloc] initWithDuration:duration curve:UIViewAnimationCurveEaseInOut animations:^{
      page.alpha = self->_opening ? oldPageAlpha : 0;
    }];
  } else {
    const CGRect start = _opening ? small : full;
    const CGRect end = _opening ? full : small;
    CGFloat cardRadius = card.layer.cornerRadius;

    // The carrier only moves with the finger. All visible pixels of the
    // transition, including the material and outline, are clipped by the shell.
    _swipeCarrier = [[UIView alloc] initWithFrame:container.bounds];
    _swipeCarrier.userInteractionEnabled = NO;
    _swipeCarrier.accessibilityElementsHidden = YES;
    UIView *shell = [[UIView alloc] initWithFrame:start];
    shell.clipsToBounds = YES;
    shell.layer.cornerCurve = card.layer.cornerCurve;
    shell.layer.maskedCorners = card.layer.maskedCorners;
    shell.layer.cornerRadius = _opening ? cardRadius : 0;
    shell.layer.borderColor = cell.zoomBorderColor.CGColor;
    shell.layer.borderWidth = _opening ? 0.5 : 0;
    [_swipeCarrier addSubview:shell];

    UIVisualEffectView *glass = [LBTheme glassWithTint:cell.zoomGlassTint interactive:NO];
    glass.frame = shell.bounds;
    glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    glass.cornerConfiguration = [UICornerConfiguration configurationWithUniformRadius:[UICornerRadius fixedRadius:cardRadius]];
    [shell addSubview:glass];

    CGRect expandedPage = (CGRect){CGPointZero, full.size};
    CGFloat pageScale = small.size.width / full.size.width;
    CGFloat topGap = MAX(0, page.safeAreaInsets.top - 16);
    CGRect foldedPage = CGRectMake(0, -topGap * pageScale, small.size.width, full.size.height * pageScale);
    CGPoint foldedCenter = CGPointMake(CGRectGetMidX(foldedPage), CGRectGetMidY(foldedPage));
    CGPoint expandedCenter = CGPointMake(CGRectGetMidX(expandedPage), CGRectGetMidY(expandedPage));
    CGAffineTransform foldedScale = CGAffineTransformMakeScale(pageScale, pageScale);
    pageStage.bounds = expandedPage;
    pageStage.center = _opening ? foldedCenter : expandedCenter;
    pageStage.transform = _opening ? foldedScale : CGAffineTransformIdentity;
    pageStage.alpha = _opening ? 0 : 1;
    [shell addSubview:pageStage];
    if (_opening) {
      [pageStage addSubview:page];
      page.frame = pageStage.bounds;
    }

    CGRect foldedSummary = [summary convertRect:summary.bounds toView:card];
    CGRect expandedSummary = LBScaledCardContent(foldedSummary, small.size, full.size);
    UIImageView *summaryShot = LBCardSummarySnapshot(summary);
    summaryShot.frame = _opening ? foldedSummary : expandedSummary;
    summaryShot.alpha = _opening ? 1 : 0;
    [shell addSubview:summaryShot];
    if (interactive) {
      _swipePage = pageStage;
      _swipeSummary = summaryShot;
    }

    [container addSubview:_swipeCarrier];
    if (!_opening) page.alpha = 0;
    card.alpha = 0;

    _motion = [[UIViewPropertyAnimator alloc] initWithDuration:duration curve:UIViewAnimationCurveEaseInOut animations:^{
      shell.frame = end;
      if (self->_opening) shell.layer.cornerRadius = 0;
      shell.layer.borderWidth = self->_opening ? 0 : 0.5;
      pageStage.center = self->_opening ? expandedCenter : foldedCenter;
      pageStage.transform = self->_opening ? CGAffineTransformIdentity : foldedScale;
      summaryShot.frame = self->_opening ? expandedSummary : foldedSummary;
      // Both views share the shell but keep separate fades, so two titles
      // never compete at the moment the body gives way to the summary.
      if (!self->_opening || !interactive) {
        [UIView animateKeyframesWithDuration:duration delay:0
            options:UIViewKeyframeAnimationOptionCalculationModeLinear animations:^{
          if (!self->_opening) {
            [UIView addKeyframeWithRelativeStartTime:0 relativeDuration:0.56 animations:^{
              shell.layer.cornerRadius = cardRadius;
            }];
          }
          if (interactive) return;
          [UIView addKeyframeWithRelativeStartTime:self->_opening ? 0.31 : 0.54
              relativeDuration:0.20 animations:^{
            if (self->_opening) summaryShot.alpha = 0;
            else pageStage.alpha = 0;
          }];
          [UIView addKeyframeWithRelativeStartTime:self->_opening ? 0.51 : 0.74
              relativeDuration:0.20 animations:^{
            if (self->_opening) pageStage.alpha = 1;
            else summaryShot.alpha = 1;
          }];
        } completion:nil];
      }
    }];
  }

  __weak typeof(self) weakSelf = self;
  UIView *carrier = _swipeCarrier;
  BOOL restoreLivePage = _opening && carrier != nil;
  [_motion addCompletion:^(UIViewAnimatingPosition position) {
    BOOL cancelled = context.transitionWasCancelled;
    [UIView performWithoutAnimation:^{
      if (restoreLivePage && !cancelled) {
        [container insertSubview:page belowSubview:carrier];
        page.frame = pageFrame;
      }
      [carrier removeFromSuperview];
      page.alpha = oldPageAlpha;
      card.alpha = oldCardAlpha;
      if (cancelled) [to removeFromSuperview];
    }];
    [context completeTransition:!cancelled];
    typeof(self) owner = weakSelf;
    if (owner) {
      owner->_swipeCarrier = nil;
      owner->_swipePage = nil;
      owner->_swipeSummary = nil;
      owner->_motion = nil;
    }
  }];
  return _motion;
}

- (void)moveWithSwipeOffset:(CGPoint)offset {
  [UIView performWithoutAnimation:^{
    self->_swipeCarrier.transform = CGAffineTransformMakeTranslation(offset.x, offset.y);
  }];
}

- (void)settleSwipeCommitting:(BOOL)commit progress:(CGFloat)progress {
  NSTimeInterval duration = MAX(0.12, LBCardReturnDuration * (commit ? 1 - progress : progress));
  [UIView animateWithDuration:duration delay:0
      usingSpringWithDamping:0.92 initialSpringVelocity:0
      options:UIViewAnimationOptionBeginFromCurrentState
      animations:^{ self->_swipeCarrier.transform = CGAffineTransformIdentity; } completion:nil];

  // Keep the live gesture legible for as long as the finger is down. Only
  // fade from the cropped page to the summary once the user commits the pop.
  if (commit && _swipePage) {
    [UIView animateKeyframesWithDuration:duration delay:0
        options:UIViewKeyframeAnimationOptionCalculationModeLinear animations:^{
      [UIView addKeyframeWithRelativeStartTime:0.24 relativeDuration:0.36 animations:^{
        self->_swipePage.alpha = 0;
      }];
      [UIView addKeyframeWithRelativeStartTime:0.60 relativeDuration:0.40 animations:^{
        self->_swipeSummary.alpha = 1;
      }];
    } completion:nil];
  }
}

@end
