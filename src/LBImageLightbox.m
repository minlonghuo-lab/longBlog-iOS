#import <Photos/Photos.h>
#import "LBImageLightbox.h"
#import "LBMotion.h"
#import <objc/runtime.h>

static const char LBLightboxTapKey;
void LBRecordLightboxTap(UITapGestureRecognizer *gesture) {
  UIView *source = gesture.view;
  if (!source) return;
  objc_setAssociatedObject(source, &LBLightboxTapKey, [NSValue valueWithCGPoint:[gesture locationInView:source]], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
NSValue *LBConsumeLightboxTap(UIView *thumbnail) {
  if (!thumbnail) return nil;
  NSValue *point = objc_getAssociatedObject(thumbnail, &LBLightboxTapKey);
  objc_setAssociatedObject(thumbnail, &LBLightboxTapKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  return point;
}

@implementation LBLightboxAnchor {
  CGRect _rect;
  CGSize _sourceSize;
  CGPoint _offset;
}
+ (instancetype)anchorWithView:(UIView *)view rect:(CGRect)rect {
  LBLightboxAnchor *anchor = [self new];
  anchor->_view = view;
  anchor->_rect = rect;
  CGRect viewRect = CGRectIsNull(rect) ? view.bounds : rect;
  anchor.activationPoint = CGPointMake(CGRectGetMidX(viewRect), CGRectGetMidY(viewRect));
  anchor->_sourceSize = view.bounds.size;
  if ([view isKindOfClass:WKWebView.class]) anchor->_offset = ((WKWebView *)view).scrollView.contentOffset;
  return anchor;
}
- (CGPoint)activationPointInView:(UIView *)container {
  UIView *source = self.view;
  CGPoint point = self.activationPoint;
  if ([source isKindOfClass:WKWebView.class]) {
    CGPoint scroll = ((WKWebView *)source).scrollView.contentOffset;
    point.x += _offset.x - scroll.x;
    point.y += _offset.y - scroll.y;
  }
  return [source convertPoint:point toView:container];
}

- (CGRect)visibleRectInView:(UIView *)container {
  UIView *source = self.view;
  if (!source.window || source.window != container.window) return CGRectNull;
  CGRect rect = CGRectIsNull(_rect) ? source.bounds : _rect;
  if ([source isKindOfClass:WKWebView.class]) {
    WKWebView *web = (WKWebView *)source;
    if (!CGSizeEqualToSize(_sourceSize, web.bounds.size)) return CGRectNull;
    CGPoint offset = web.scrollView.contentOffset;
    rect = CGRectOffset(rect, _offset.x - offset.x, _offset.y - offset.y);
  }
  if (CGRectIsEmpty(rect)) return CGRectNull;
  CGRect result = [source convertRect:rect toView:container];
  CGRect visible = CGRectIntersection(result, container.bounds);
  for (UIView *ancestor = source; ancestor; ancestor = ancestor.superview) {
    if (ancestor.hidden || ancestor.alpha <= .01) return CGRectNull;
    if (ancestor.clipsToBounds || ancestor == source || ancestor == source.window) {
      visible = CGRectIntersection(visible, [ancestor convertRect:ancestor.bounds toView:container]);
    }
  }
  // A clipped/off-screen thumbnail would make the return appear to land on another row.
  return CGRectIsEmpty(visible) || !CGRectContainsRect(CGRectInset(visible, -1, -1), result) ? CGRectNull : result;
}
@end

void LBResolveWebLightboxAnchor(WKWebView *web, WKContentWorld *world, void (^completion)(LBLightboxAnchor *)) {
  if (!web.window || UIAccessibilityIsReduceMotionEnabled()) { completion(nil); return; }
  __block BOOL resolved = NO;
  void (^finish)(LBLightboxAnchor *) = ^(LBLightboxAnchor *anchor) {
    if (resolved) return;
    resolved = YES;
    completion(anchor);
  };
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ finish(nil); });
  [web callAsyncJavaScript:@"return window.LBReaderPreviewRect?.() ?? null;" arguments:@{} inFrame:nil inContentWorld:world
      completionHandler:^(id result, NSError *error) {
    if (resolved) return;
    if (error || !web.window || ![result isKindOfClass:NSArray.class] || [result count] != 7) { finish(nil); return; }
    for (id number in result) {
      if (![number isKindOfClass:NSNumber.class] || !isfinite([number doubleValue])) { finish(nil); return; }
    }
    double viewportWidth = [result[4] doubleValue];
    double scale = web.bounds.size.width / MAX(1, viewportWidth);
    CGRect rect = CGRectMake([result[0] doubleValue] * scale, [result[1] doubleValue] * scale,
        [result[2] doubleValue] * scale, [result[3] doubleValue] * scale);
    if (viewportWidth < 1 || rect.size.width < 2 || rect.size.height < 2 || !CGRectContainsRect(web.bounds, rect)) {
      finish(nil); return;
    }
    LBLightboxAnchor *anchor = [LBLightboxAnchor anchorWithView:web rect:rect];
    anchor.activationPoint = CGPointMake([result[5] doubleValue] * scale, [result[6] doubleValue] * scale);
    WKSnapshotConfiguration *configuration = [WKSnapshotConfiguration new];
    configuration.rect = rect;
    configuration.snapshotWidth = @(MIN(680, rect.size.width));
    configuration.afterScreenUpdates = NO;
    [web takeSnapshotWithConfiguration:configuration completionHandler:^(UIImage *image, NSError *snapshotError) {
      anchor.previewImage = image;
      finish(anchor);
    }];
  }];
}

@interface LBLightboxPresentation : UIPresentationController
@property (nonatomic, strong, readonly) UIView *scrim;
@property (nonatomic, strong) UIColor *backdrop;
@end

@implementation LBLightboxPresentation
- (BOOL)shouldRemovePresentersView { return NO; }
- (BOOL)shouldPresentInFullscreen { return YES; }
- (CGRect)frameOfPresentedViewInContainerView { return self.containerView.bounds; }
- (void)presentationTransitionWillBegin {
  [super presentationTransitionWillBegin];
  _scrim = [[UIView alloc] initWithFrame:self.containerView.bounds];
  _scrim.backgroundColor = self.backdrop;
  _scrim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  _scrim.userInteractionEnabled = NO;
  _scrim.accessibilityElementsHidden = YES;
  _scrim.alpha = 0;
  [self.containerView addSubview:_scrim];
}
- (void)presentationTransitionDidEnd:(BOOL)completed {
  [super presentationTransitionDidEnd:completed];
  if (!completed) [_scrim removeFromSuperview];
}
- (void)dismissalTransitionDidEnd:(BOOL)completed {
  [super dismissalTransitionDidEnd:completed];
  if (completed) [_scrim removeFromSuperview];
}
@end

@interface LBImageLightbox : NSObject <UIViewControllerTransitioningDelegate, UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIViewController *preview;
@property (nonatomic, weak) LBLightboxPresentation *presentation;
@property (nonatomic, copy, nullable) LBLightboxAnchorProvider anchor;
@property (nonatomic, copy) UIScrollView *(^viewport)(void);
@property (nonatomic, copy) NSArray<UIView *> *(^controls)(void);
@property (nonatomic, strong) UIColor *backdrop;
@property (nonatomic) CGPoint releaseVelocity;
@property (nonatomic, strong, nullable) UIViewPropertyAnimator *rebound;
- (void)connectPan;
@end

@interface LBLightboxAnimator : NSObject <UIViewControllerAnimatedTransitioning>
@property (nonatomic, strong) LBImageLightbox *lightbox;
@property (nonatomic) BOOL presenting;
@property (nonatomic, strong, nullable) UIViewPropertyAnimator *animator;
@end

static CGFloat LBLightboxClamp(CGFloat value) { return MAX(0, MIN(1, value)); }

static void LBLightboxControls(LBImageLightbox *lightbox, CGFloat alpha) {
  for (UIView *control in lightbox.controls()) control.alpha = alpha;
}

static CGRect LBLightboxImageRect(UIScrollView *scroll, UIView *container) {
  UIView *visual = [scroll.delegate viewForZoomingInScrollView:scroll];
  if (!visual || CGRectIsEmpty(visual.bounds)) return CGRectNull;
  if ([visual isKindOfClass:UIImageView.class] && !((UIImageView *)visual).image) return CGRectNull;
  return [visual convertRect:visual.bounds toView:container];
}

static CGAffineTransform LBLightboxTransform(UIScrollView *scroll, CGPoint imagePoint, CGPoint targetPoint,
                                                     UIView *container, CGFloat scale) {
  CGPoint pivot = [scroll.superview convertPoint:scroll.center toView:container];
  return CGAffineTransformMake(scale, 0, 0, scale,
      targetPoint.x - pivot.x - (imagePoint.x - pivot.x) * scale,
      targetPoint.y - pivot.y - (imagePoint.y - pivot.y) * scale);
}

static NSTimeInterval LBLightboxDuration(BOOL reduce, BOOL presenting) {
  NSTimeInterval duration = LBMotionValuesForKind(LBMotionPreview).duration;
  return reduce ? .15 : (presenting ? duration : duration * .865);
}

@implementation LBLightboxAnimator
- (NSTimeInterval)transitionDuration:(id<UIViewControllerContextTransitioning>)context {
  return LBLightboxDuration(UIAccessibilityIsReduceMotionEnabled(), self.presenting);
}
- (void)animateTransition:(id<UIViewControllerContextTransitioning>)context {
  [[self interruptibleAnimatorForTransition:context] startAnimation];
}
- (id<UIViewImplicitlyAnimating>)interruptibleAnimatorForTransition:(id<UIViewControllerContextTransitioning>)context {
  if (self.animator) return self.animator;
  BOOL presenting = self.presenting;
  BOOL reduce = UIAccessibilityIsReduceMotionEnabled();
  UIView *container = context.containerView;
  LBImageLightbox *lightbox = self.lightbox;
  UIView *view = [context viewForKey:presenting ? UITransitionContextToViewKey : UITransitionContextFromViewKey] ?: lightbox.preview.view;
  UIView *scrim = lightbox.presentation.scrim;
  if (presenting) {
    view.frame = [context finalFrameForViewController:lightbox.preview];
    if (CGRectIsEmpty(view.frame)) view.frame = container.bounds;
    [container addSubview:view];
    view.accessibilityViewIsModal = YES;
    [view layoutIfNeeded];
    [lightbox connectPan];
  }
  UIScrollView *scroll = lightbox.viewport();
  CGAffineTransform current = scroll ? scroll.transform : CGAffineTransformIdentity;
  scroll.transform = CGAffineTransformIdentity;
  CGRect rect = LBLightboxImageRect(scroll, container);
  LBLightboxAnchor *anchor = lightbox.anchor ? lightbox.anchor() : nil;
  CGRect target = [anchor visibleRectInView:container];
  BOOL move = !reduce && scroll && scroll.zoomScale <= 1.02 && !CGRectIsEmpty(rect) && anchor && !CGRectIsEmpty(target);
  BOOL crop = move && [anchor.view isKindOfClass:UIImageView.class] && anchor.view.contentMode == UIViewContentModeScaleAspectFill;
  LBMotionValues values = LBMotionValuesForKind(LBMotionPreview);
  CGFloat scale = 1;
  CGPoint imagePoint = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
  CGPoint tap = CGPointMake(CGRectGetMidX(target), CGRectGetMidY(target));
  if (move) {
    CGFloat sx = target.size.width / rect.size.width, sy = target.size.height / rect.size.height;
    scale = crop ? MAX(sx, sy) : MIN(sx, sy);
  }
  if (move && presenting) {
    CGPoint activation = [anchor activationPointInView:container];
    tap = CGPointMake(MAX(CGRectGetMinX(target), MIN(CGRectGetMaxX(target), activation.x)),
                      MAX(CGRectGetMinY(target), MIN(CGRectGetMaxY(target), activation.y)));
    // Match the touched pixel against the rendered source, including the
    // center-cropped portion of an aspect-fill gallery thumbnail.
    imagePoint.x += (tap.x - CGRectGetMidX(target)) / scale;
    imagePoint.y += (tap.y - CGRectGetMidY(target)) / scale;
    imagePoint.x = MAX(CGRectGetMinX(rect), MIN(CGRectGetMaxX(rect), imagePoint.x));
    imagePoint.y = MAX(CGRectGetMinY(rect), MIN(CGRectGetMaxY(rect), imagePoint.y));
  }
  CGAffineTransform atAnchor = move ? LBLightboxTransform(scroll, imagePoint, tap, container, scale) : CGAffineTransformIdentity;
  BOOL fallbackScale = presenting && !reduce && !move && scroll && scroll.zoomScale <= 1.02;
  CGRect fullMask = scroll.bounds;
  CGRect cropMask = CGRectZero;
  UIView *mask = nil;
  if (crop) {
    CGPoint center = [container convertPoint:CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect)) toView:scroll];
    CGSize size = CGSizeMake(target.size.width / scale, target.size.height / scale);
    cropMask = CGRectMake(center.x - size.width / 2, center.y - size.height / 2, size.width, size.height);
    mask = [UIView new];
    mask.backgroundColor = UIColor.blackColor;
    mask.frame = presenting ? cropMask : fullMask;
    mask.layer.cornerCurve = kCACornerCurveContinuous;
    mask.layer.cornerRadius = presenting ? anchor.view.layer.cornerRadius / scale : 0;
    scroll.maskView = mask;
  }
  scroll.transform = presenting && move ? atAnchor
      : fallbackScale ? CGAffineTransformMakeScale(values.offset, values.offset) : current;
  if (presenting && !move) view.alpha = 0;
  if (presenting && !reduce) LBLightboxControls(lightbox, 0);
  BOOL clipped = scroll.clipsToBounds;
  if (move) scroll.clipsToBounds = NO;
  UICubicTimingParameters *curve = [[UICubicTimingParameters alloc] initWithControlPoint1:CGPointMake(.32, .72) controlPoint2:CGPointMake(0, 1)];
  id<UITimingCurveProvider> timing = reduce ? [[UICubicTimingParameters alloc] initWithAnimationCurve:UIViewAnimationCurveEaseInOut] : curve;
  if (presenting && !reduce) timing = [[UISpringTimingParameters alloc] initWithDampingRatio:values.damping];
  BOOL released = !reduce && !presenting && hypot(lightbox.releaseVelocity.x, lightbox.releaseVelocity.y) > 1;
  if (released && move) {
    CGFloat dx = atAnchor.tx - current.tx, dy = atAnchor.ty - current.ty;
    CGFloat lengthSquared = dx * dx + dy * dy;
    CGFloat initialVelocity = lengthSquared > 1 ? (lightbox.releaseVelocity.x * dx + lightbox.releaseVelocity.y * dy) / lengthSquared : 0;
    CGVector velocity = CGVectorMake(MAX(-3, MIN(5, initialVelocity)), MAX(-3, MIN(5, initialVelocity)));
    timing = [[UISpringTimingParameters alloc] initWithDampingRatio:.86 initialVelocity:velocity];
  }
  UIViewPropertyAnimator *animator = [[UIViewPropertyAnimator alloc] initWithDuration:[self transitionDuration:context] timingParameters:timing];
  [animator addAnimations:^{
    scrim.alpha = presenting ? 1 : 0;
    if (!move) view.alpha = presenting ? 1 : 0;
    if (move) scroll.transform = presenting ? CGAffineTransformIdentity : atAnchor;
    else if (fallbackScale) scroll.transform = CGAffineTransformIdentity;
    if (released && !move) scroll.transform = CGAffineTransformMake(current.a, 0, 0, current.d,
        current.tx + lightbox.releaseVelocity.x * .14, current.ty + MAX(0, lightbox.releaseVelocity.y) * .14);
    if (mask) {
      mask.frame = presenting ? fullMask : cropMask;
      mask.layer.cornerRadius = presenting ? 0 : anchor.view.layer.cornerRadius / scale;
    }
    if (!presenting && !reduce) LBLightboxControls(lightbox, 0);
  }];
  if (presenting && !reduce) [animator addAnimations:^{ LBLightboxControls(lightbox, 1); }
      delayFactor:MIN(.5, values.lag / MAX(.05, values.duration))];
  __weak typeof(self) weakSelf = self;
  [animator addCompletion:^(UIViewAnimatingPosition position) {
    BOOL completed = !context.transitionWasCancelled;
    if (presenting != completed) [view removeFromSuperview];
    scroll.transform = CGAffineTransformIdentity;
    scroll.clipsToBounds = clipped;
    if (mask) scroll.maskView = nil;
    view.alpha = 1;
    scrim.alpha = presenting == completed ? 1 : 0;
    LBLightboxControls(lightbox, 1);
    lightbox.releaseVelocity = CGPointZero;
    weakSelf.animator = nil;
    [context completeTransition:completed];
#if DEBUG
    if (presenting && completed) {
      __weak LBImageLightbox *preview = lightbox;
      LBRememberMotionReplay(LBMotionPreview, ^BOOL{
        LBImageLightbox *current = preview;
        UIScrollView *viewport = current ? current.viewport() : nil;
        if (!viewport.window || viewport.zoomScale > 1.02 || current.preview.isBeingDismissed || UIAccessibilityIsReduceMotionEnabled()) return NO;
        LBMotionValues preset = LBMotionValuesForKind(LBMotionPreview);
        viewport.transform = CGAffineTransformMakeScale(preset.offset, preset.offset);
        LBLightboxControls(current, 0);
        UIViewPropertyAnimator *replay = [[UIViewPropertyAnimator alloc] initWithDuration:preset.duration
            timingParameters:[[UISpringTimingParameters alloc] initWithDampingRatio:preset.damping]];
        [replay addAnimations:^{ viewport.transform = CGAffineTransformIdentity; }];
        [replay addAnimations:^{ LBLightboxControls(current, 1); } delayFactor:MIN(.5, preset.lag / preset.duration)];
        [replay startAnimation];
        return YES;
      });
    }
#endif
    if (!completed || !UIAccessibilityIsVoiceOverRunning()) return;
    UINavigationController *navigation = [lightbox.preview isKindOfClass:UINavigationController.class] ? (UINavigationController *)lightbox.preview : nil;
    id focus = presenting ? (navigation.topViewController.navigationItem.leftBarButtonItem ?: view) : anchor.view;
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, focus);
  }];
  self.animator = animator;
  return animator;
}
@end

@implementation LBImageLightbox {
  UIPanGestureRecognizer *_pan;
  UIScrollView *_activeScroll;
  CGAffineTransform _dragStart;
  CGFloat _startScrim;
}
- (void)connectPan {
  if (_pan) return;
  _pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
  _pan.maximumNumberOfTouches = 1;
  _pan.delegate = self;
  [self.preview.view addGestureRecognizer:_pan];
}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
  UIScrollView *scroll = self.viewport();
  CGPoint v = [_pan velocityInView:self.preview.view];
  return scroll && !scroll.isZooming && scroll.zoomScale <= 1.02 && !self.preview.isBeingPresented && !self.preview.isBeingDismissed &&
      v.y > 0 && v.y > fabs(v.x) * 1.2;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
  // At fit size, vertical drags take precedence over either scroll view's pan;
  // horizontal paging, pinch zoom, and panning a zoomed image stay with UIKit.
  return [other.view isKindOfClass:UIScrollView.class] && other == ((UIScrollView *)other.view).panGestureRecognizer;
}
- (void)handlePan:(UIPanGestureRecognizer *)pan {
  UIView *view = self.preview.view;
  UIView *scrim = self.presentation.scrim;
  CGPoint translation = [pan translationInView:view];
  if (pan.state == UIGestureRecognizerStateBegan) {
    _activeScroll = self.viewport();
    _dragStart = _activeScroll.layer.presentationLayer ? _activeScroll.layer.presentationLayer.affineTransform : _activeScroll.transform;
    _startScrim = scrim.layer.presentationLayer ? scrim.layer.presentationLayer.opacity : scrim.alpha;
    [self.rebound stopAnimation:YES];
    self.rebound = nil;
    self.releaseVelocity = CGPointZero;
  }
  if (!_activeScroll) return;
  CGFloat distance = MAX(0, _dragStart.ty + translation.y);
  CGFloat progress = LBLightboxClamp(distance / MAX(1, view.bounds.size.height * .38));
  BOOL reduce = UIAccessibilityIsReduceMotionEnabled();
  if (pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged) {
    if (!reduce) {
      CGFloat scale = 1 - .18 * progress;
      _activeScroll.transform = CGAffineTransformMake(scale, 0, 0, scale, _dragStart.tx + translation.x, distance);
    }
    scrim.alpha = LBLightboxClamp(_startScrim - translation.y / MAX(1, view.bounds.size.height * .46));
    LBLightboxControls(self, LBLightboxClamp(scrim.alpha * 2 - 1));
    return;
  }
  if (pan.state != UIGestureRecognizerStateEnded && pan.state != UIGestureRecognizerStateCancelled && pan.state != UIGestureRecognizerStateFailed) return;
  CGPoint velocity = [pan velocityInView:view];
  CGFloat threshold = MAX(86, view.bounds.size.height * .14);
  if (pan.state == UIGestureRecognizerStateEnded && distance >= 18 && distance + velocity.y * .18 >= threshold) {
    self.releaseVelocity = velocity;
    _activeScroll = nil;
    [self.preview dismissViewControllerAnimated:YES completion:nil];
    return;
  }
  UIScrollView *scroll = _activeScroll;
  _activeScroll = nil;
  CGFloat speed = distance > 1 ? MAX(-3, MIN(4, -velocity.y / distance)) : 0;
  UISpringTimingParameters *spring = [[UISpringTimingParameters alloc] initWithDampingRatio:.84 initialVelocity:CGVectorMake(speed, speed)];
  self.rebound = reduce ? [[UIViewPropertyAnimator alloc] initWithDuration:.15 curve:UIViewAnimationCurveEaseInOut animations:nil]
                        : [[UIViewPropertyAnimator alloc] initWithDuration:.36 timingParameters:spring];
  __weak typeof(self) weakSelf = self;
  [self.rebound addAnimations:^{
    scroll.transform = CGAffineTransformIdentity;
    scrim.alpha = 1;
    LBLightboxControls(weakSelf, 1);
  }];
  [self.rebound startAnimation];
}
- (UIPresentationController *)presentationControllerForPresentedViewController:(UIViewController *)presented
    presentingViewController:(UIViewController *)presenting sourceViewController:(UIViewController *)source {
  LBLightboxPresentation *controller = [[LBLightboxPresentation alloc] initWithPresentedViewController:presented presentingViewController:presenting];
  controller.backdrop = self.backdrop;
  self.presentation = controller;
  return controller;
}
- (id<UIViewControllerAnimatedTransitioning>)animationControllerForPresentedController:(UIViewController *)presented
    presentingController:(UIViewController *)presenting sourceController:(UIViewController *)source {
  LBLightboxAnimator *animator = [LBLightboxAnimator new];
  animator.lightbox = self;
  animator.presenting = YES;
  return animator;
}
- (id<UIViewControllerAnimatedTransitioning>)animationControllerForDismissedController:(UIViewController *)dismissed {
  if (self.rebound.isRunning) {
    UIScrollView *scroll = self.viewport();
    UIView *scrim = self.presentation.scrim;
    CGAffineTransform transform = scroll.layer.presentationLayer ? scroll.layer.presentationLayer.affineTransform : scroll.transform;
    CGFloat opacity = scrim.layer.presentationLayer ? scrim.layer.presentationLayer.opacity : scrim.alpha;
    [self.rebound stopAnimation:YES];
    scroll.transform = transform;
    scrim.alpha = opacity;
  }
  self.rebound = nil;
  LBLightboxAnimator *animator = [LBLightboxAnimator new];
  animator.lightbox = self;
  return animator;
}
@end

void LBInstallImageLightbox(UIViewController *presented, LBLightboxAnchorProvider anchor,
    UIScrollView *(^viewport)(void), NSArray<UIView *> *(^controls)(void), UIColor *backdrop) {
  static char lightboxKey;
  LBImageLightbox *lightbox = [LBImageLightbox new];
  lightbox.preview = presented;
  lightbox.anchor = anchor;
  lightbox.viewport = viewport;
  lightbox.controls = controls;
  lightbox.backdrop = backdrop;
  presented.modalPresentationStyle = UIModalPresentationCustom;
  presented.transitioningDelegate = lightbox;
  objc_setAssociatedObject(presented, &lightboxKey, lightbox, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void LBImageActionStatus(UIViewController *host, NSString *message) {
  if (!host.viewIfLoaded.window || host.presentedViewController) return;
  UIAlertController *alert = [UIAlertController alertControllerWithTitle:message message:nil preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
  [host presentViewController:alert animated:YES completion:nil];
}

UIMenu *LBImageActions(UIViewController *host, UIBarButtonItem *barItem, UIView *sourceView,
    void (^load)(void (^ready)(UIImage *, NSURL *))) {
  __weak UIViewController *weakHost = host;
  __weak UIBarButtonItem *weakItem = barItem;
  __weak UIView *weakView = sourceView;
  UIAction *save = [UIAction actionWithTitle:@"保存图片" image:[UIImage systemImageNamed:@"square.and.arrow.down"] identifier:nil handler:^(UIAction *action) {
    load(^(UIImage *image, NSURL *file) {
      if (!image || !weakHost.viewIfLoaded.window) { LBImageActionStatus(weakHost, @"图片尚未加载完成"); return; }
      [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelAddOnly handler:^(PHAuthorizationStatus status) {
        if (status != PHAuthorizationStatusAuthorized && status != PHAuthorizationStatusLimited) {
          dispatch_async(dispatch_get_main_queue(), ^{ LBImageActionStatus(weakHost, @"请在系统设置中允许添加照片"); });
          return;
        }
        [PHPhotoLibrary.sharedPhotoLibrary performChanges:^{
          if (file.isFileURL) {
            PHAssetCreationRequest *request = [PHAssetCreationRequest creationRequestForAsset];
            [request addResourceWithType:PHAssetResourceTypePhoto fileURL:file options:nil];
          } else [PHAssetChangeRequest creationRequestForAssetFromImage:image];
        } completionHandler:^(BOOL success, NSError *error) {
          dispatch_async(dispatch_get_main_queue(), ^{ LBImageActionStatus(weakHost, success ? @"已保存到照片" : @"无法保存图片"); });
        }];
      }];
    });
  }];
  UIAction *share = [UIAction actionWithTitle:@"发送图片" image:[UIImage systemImageNamed:@"square.and.arrow.up"] identifier:nil handler:^(UIAction *action) {
    load(^(UIImage *image, NSURL *file) {
      UIViewController *host = weakHost;
      if (!host.viewIfLoaded.window || host.presentedViewController) return;
      if (!image) { LBImageActionStatus(host, @"图片尚未加载完成"); return; }
      UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[file ?: (id)image] applicationActivities:nil];
      if (weakItem) sheet.popoverPresentationController.barButtonItem = weakItem;
      else {
        UIView *anchor = weakView ?: host.view;
        sheet.popoverPresentationController.sourceView = anchor;
        sheet.popoverPresentationController.sourceRect = anchor.bounds;
      }
      [host presentViewController:sheet animated:YES completion:nil];
    });
  }];
  UIAction *copy = [UIAction actionWithTitle:@"复制图片" image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil handler:^(UIAction *action) {
    load(^(UIImage *image, NSURL *file) {
      if (!weakHost.viewIfLoaded.window) return;
      if (!image) { LBImageActionStatus(weakHost, @"图片尚未加载完成"); return; }
      UIPasteboard.generalPasteboard.image = image;
      [[UISelectionFeedbackGenerator new] selectionChanged];
    });
  }];
  return [UIMenu menuWithChildren:@[save, share, copy]];
}
