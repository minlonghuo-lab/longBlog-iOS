#import "LBLaunchTransition.h"
#import "LB.h"
#import <CoreText/CoreText.h>

static const NSTimeInterval LBInkLeadIn = .06;
static const NSTimeInterval LBInkWritingDuration = 1.64;
static const NSTimeInterval LBLaunchMaximumDuration = 2.10;

// The bundled geometry is the fixed longBlog wordmark, generated offline from
// Tegaki's LXGW WenKai pen data. Guides reveal the variable-width ink outlines.
static CGPathRef LBCreateInkPath(NSArray<NSArray<NSArray<NSNumber *> *> *> *rings, BOOL close) {
  CGMutablePathRef path = CGPathCreateMutable();
  for (NSArray<NSArray<NSNumber *> *> *points in rings) {
    BOOL first = YES;
    for (NSArray<NSNumber *> *point in points) {
      CGFloat x = point[0].doubleValue, y = point[1].doubleValue;
      if (first) CGPathMoveToPoint(path, NULL, x, y);
      else CGPathAddLineToPoint(path, NULL, x, y);
      first = NO;
    }
    if (close && !first) CGPathCloseSubpath(path);
  }
  return path;
}

static CGRect LBDashboardTitleInkRect(UILabel *title, UIView *host) {
  CGRect textRect = [title textRectForBounds:title.bounds limitedToNumberOfLines:title.numberOfLines];
  if (CGRectIsEmpty(textRect)) return CGRectZero;
  NSAttributedString *text = [[NSAttributedString alloc] initWithString:title.text attributes:@{NSFontAttributeName:title.font}];
  CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)text);
  CGFloat ascent = 0, descent = 0;
  CTLineGetTypographicBounds(line, &ascent, &descent, NULL);
  CGRect glyphs = CTLineGetBoundsWithOptions(line, kCTLineBoundsUseGlyphPathBounds);
  CFRelease(line);

  // Core Text measures from a y-up baseline. The label's draw rect is y-down.
  CGFloat baseline = CGRectGetMidY(textRect) + (ascent - descent) / 2;
  CGRect ink = CGRectMake(CGRectGetMinX(textRect) + CGRectGetMinX(glyphs), baseline - CGRectGetMaxY(glyphs),
      CGRectGetWidth(glyphs), CGRectGetHeight(glyphs));
  return [title convertRect:ink toView:host];
}

@implementation LBLaunchTransition {
  __weak UILabel *_dashboardTitle;
  UIView *_backdrop;
  UIView *_ink;
  CGRect _artworkInkBounds;
  UIViewPropertyAnimator *_reveal;
  NSTimer *_writingTimer, *_deadlineTimer;
  CFTimeInterval _startedAt;
  CGFloat _titleAlpha;
  BOOL _writesWordmark, _titleSuppressed;
}

- (instancetype)initWithFrame:(CGRect)frame dashboardTitle:(UILabel *)title {
  if ((self = [super initWithFrame:frame])) {
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.accessibilityElementsHidden = YES;
    _dashboardTitle = title;
    _writesWordmark = title && !UIAccessibilityIsReduceMotionEnabled() && !UIAccessibilityIsVoiceOverRunning();
    _backdrop = title ? [[LBAuroraView alloc] initWithFrame:self.bounds] : [[UIView alloc] initWithFrame:self.bounds];
    _backdrop.backgroundColor = LBTheme.paper;
    _backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self addSubview:_backdrop];
  }
  return self;
}

- (BOOL)startWriting {
  NSURL *url = [NSBundle.mainBundle URLForResource:@"LaunchWordmark" withExtension:@"json"];
  NSData *bytes = url ? [NSData dataWithContentsOfURL:url] : nil;
  NSDictionary *artwork = bytes ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil] : nil;
  NSArray<NSDictionary *> *strokes = artwork[@"strokes"];
  NSArray<NSNumber *> *size = artwork[@"size"];
  if (!strokes.count || size.count != 2 || size[0].doubleValue <= 0 || size[1].doubleValue <= 0) return NO;

  _ink = [[UIView alloc] initWithFrame:CGRectMake(0, 0, size[0].doubleValue, size[1].doubleValue)];
  _artworkInkBounds = CGRectNull;
  [self addSubview:_ink];
  [self positionInk];
  UIColor *pen = [LBTheme.ink resolvedColorWithTraitCollection:self.traitCollection];
  NSTimeInterval totalWeight = 0;
  for (NSDictionary *stroke in strokes) totalWeight += [stroke[@"weight"] doubleValue];
  NSTimeInterval gap = .014;
  NSTimeInterval finishingStrokeTime = .055;
  NSTimeInterval inkTime = LBInkWritingDuration - gap * (strokes.count - 1) - finishingStrokeTime;
  CAMediaTimingFunction *penMotion = [CAMediaTimingFunction functionWithControlPoints:.25 :.10 :.58 :.94];
  CAMediaTimingFunction *penLift = [CAMediaTimingFunction functionWithControlPoints:.25 :.10 :.25 :1.0];
  CFTimeInterval nextStroke = _startedAt + LBInkLeadIn;
  for (NSDictionary *stroke in strokes) {
    CAShapeLayer *ink = [CAShapeLayer layer];
    ink.frame = _ink.bounds;
    CGPathRef outline = LBCreateInkPath(stroke[@"ink"], YES);
    _artworkInkBounds = CGRectUnion(_artworkInkBounds, CGPathGetPathBoundingBox(outline));
    ink.path = outline;
    CGPathRelease(outline);
    ink.fillColor = pen.CGColor;
    ink.fillRule = kCAFillRuleEvenOdd;
    CAShapeLayer *guide = [CAShapeLayer layer];
    guide.frame = ink.bounds;
    CGPathRef centerline = LBCreateInkPath(@[stroke[@"guide"]], NO);
    guide.path = centerline;
    CGPathRelease(centerline);
    guide.fillColor = nil;
    guide.strokeColor = UIColor.whiteColor.CGColor;
    guide.lineCap = kCALineCapRound;
    guide.lineJoin = kCALineJoinRound;
    guide.lineWidth = [stroke[@"width"] doubleValue];
    guide.strokeEnd = 1;
    ink.mask = guide;
    [_ink.layer addSublayer:ink];

    CABasicAnimation *write = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
    write.fromValue = @0;
    write.toValue = @1;
    write.beginTime = [guide convertTime:nextStroke fromLayer:nil];
    BOOL finishingStroke = stroke == strokes.lastObject;
    write.duration = inkTime * [stroke[@"weight"] doubleValue] / totalWeight + (finishingStroke ? finishingStrokeTime : 0);
    write.fillMode = kCAFillModeBackwards;
    write.timingFunction = finishingStroke ? penLift : penMotion;
    [guide addAnimation:write forKey:@"write"];
    nextStroke += write.duration + gap;
  }
  return YES;
}

- (void)positionInk {
  if (!_ink) return;
  CGFloat scale = MIN(240, CGRectGetWidth(self.bounds) * .56) / CGRectGetWidth(_ink.bounds);
  _ink.center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds) - 14);
  _ink.transform = CGAffineTransformMakeScale(scale, scale);
}

- (void)layoutSubviews {
  [super layoutSubviews];
  if (!_reveal) [self positionInk];
}

- (void)play {
  if (_startedAt || !self.window) return;
  [self.superview bringSubviewToFront:self];
  _startedAt = CACurrentMediaTime();
  if (!_writesWordmark || UIAccessibilityIsReduceMotionEnabled() || UIAccessibilityIsVoiceOverRunning() || ![self startWriting]) {
    [self revealDashboardWithDuration:.15];
    return;
  }

  UILabel *title = _dashboardTitle;
  if ([title.text isEqualToString:@"longBlog"]) {
    _titleAlpha = title.alpha;
    _titleSuppressed = YES;
    title.alpha = 0;
  }

  __weak typeof(self) weakSelf = self;
  _writingTimer = [self timerAtElapsed:LBInkLeadIn + LBInkWritingDuration block:^{
    [weakSelf dockWordmark];
  }];
  _deadlineTimer = [self timerAtElapsed:LBLaunchMaximumDuration block:^{
    [weakSelf finish];
  }];
}

- (NSTimer *)timerAtElapsed:(NSTimeInterval)elapsed block:(dispatch_block_t)block {
  NSTimeInterval remaining = _startedAt + elapsed - CACurrentMediaTime();
  NSTimer *timer = [NSTimer timerWithTimeInterval:MAX(0, remaining) repeats:NO block:^(NSTimer *unused) { block(); }];
  [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
  return timer;
}

- (void)dockWordmark {
  if (_reveal || !self.window) return;
  [self.window layoutIfNeeded];
  NSTimeInterval remaining = _startedAt + LBLaunchMaximumDuration - CACurrentMediaTime();
  if (remaining <= 0) { [self finish]; return; }

  UILabel *title = _dashboardTitle;
  CGRect target = _titleSuppressed && title.window == self.window && [title.text isEqualToString:@"longBlog"]
      ? LBDashboardTitleInkRect(title, self) : CGRectZero;
  if (CGRectIsEmpty(target) || CGRectIsEmpty(_artworkInkBounds)) {
    [self restoreDashboardTitle];
    [self revealDashboardWithDuration:MIN(.20, remaining)];
    return;
  }
  CGFloat sx = CGRectGetWidth(target) / CGRectGetWidth(_artworkInkBounds);
  CGFloat sy = CGRectGetHeight(target) / CGRectGetHeight(_artworkInkBounds);
  UIView *ink = _ink, *backdrop = _backdrop;
  CGPoint center = CGPointMake(
      CGRectGetMidX(target) + (CGRectGetMidX(ink.bounds) - CGRectGetMidX(_artworkInkBounds)) * sx,
      CGRectGetMidY(target) + (CGRectGetMidY(ink.bounds) - CGRectGetMidY(_artworkInkBounds)) * sy);
  // The same vector artwork moves while the backdrop clears. Only its actual
  // destination label is suppressed, so the title slot is already laid out.
  _reveal = [[UIViewPropertyAnimator alloc] initWithDuration:remaining controlPoint1:CGPointMake(.38, .10)
                                              controlPoint2:CGPointMake(.26, 1) animations:^{
    backdrop.alpha = 0;
    ink.center = center;
    ink.transform = CGAffineTransformMakeScale(sx, sy);
  }];
  __weak typeof(self) weakSelf = self;
  [_reveal addCompletion:^(UIViewAnimatingPosition position) { [weakSelf finish]; }];
  [_reveal startAnimation];
}

- (void)revealDashboardWithDuration:(NSTimeInterval)duration {
  if (_reveal || !self.superview) return;
  __weak typeof(self) weakSelf = self;
  _reveal = [[UIViewPropertyAnimator alloc] initWithDuration:duration curve:UIViewAnimationCurveEaseInOut animations:^{
    weakSelf.alpha = 0;
  }];
  [_reveal addCompletion:^(UIViewAnimatingPosition position) { [weakSelf finish]; }];
  [_reveal startAnimation];
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
  // Give the first touch to the dashboard even while the opening is visible.
  if (event && event.type == UIEventTypeTouches) {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf finish]; });
  }
  return nil;
}

- (void)finish {
  [_writingTimer invalidate];
  [_deadlineTimer invalidate];
  if (_reveal.state == UIViewAnimatingStateActive) [_reveal stopAnimation:YES];
  _reveal = nil;
  [UIView performWithoutAnimation:^{
    [self restoreDashboardTitle];
    [self removeFromSuperview];
  }];
}

- (void)restoreDashboardTitle {
  if (_titleSuppressed) _dashboardTitle.alpha = _titleAlpha;
  _titleSuppressed = NO;
}
@end
