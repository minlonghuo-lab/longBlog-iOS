#import "LBTransferProgressView.h"
#import "LB.h"

@implementation LBTransferProgressView {
  CALayer *_fill;
  NSUInteger _completed, _total;
  CGFloat _segmentTravel;
}
- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.clipsToBounds = YES;
    self.layer.cornerRadius = 1.5;
    self.userInteractionEnabled = NO;
    _fill = [CALayer layer];
    _fill.cornerRadius = 1.5;
    [self.layer addSublayer:_fill];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(motionPreferenceChanged:)
        name:UIAccessibilityReduceMotionStatusDidChangeNotification object:nil];
  }
  return self;
}
- (CGSize)intrinsicContentSize { return CGSizeMake(128, 3); }
- (void)setCompleted:(NSUInteger)completed total:(NSUInteger)total {
  NSUInteger count = MIN(completed, total);
  if (_completed == count && _total == total) return;
  _completed = count;
  _total = total;
  [self setNeedsLayout];
}
- (void)setHidden:(BOOL)hidden {
  if (self.hidden == hidden) return;
  [super setHidden:hidden];
  if (hidden) [_fill removeAnimationForKey:@"transferSweep"];
  else [self setNeedsLayout];
}
- (void)didMoveToWindow {
  [super didMoveToWindow];
  if (!self.window) [_fill removeAnimationForKey:@"transferSweep"];
  else [self setNeedsLayout];
}
- (void)motionPreferenceChanged:(NSNotification *)notification { [self setNeedsLayout]; }
- (void)layoutSubviews {
  [super layoutSubviews];
  CGFloat width = CGRectGetWidth(self.bounds);
  CGFloat height = CGRectGetHeight(self.bounds);
  CGFloat fillWidth = _total ? width * (CGFloat)_completed / _total : width * .28;
  BOOL sweep = !_total && self.window && !self.hidden && width > 0 && !UIAccessibilityIsReduceMotionEnabled();
  CGFloat travel = width + fillWidth;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  self.backgroundColor = [LBTheme.muted colorWithAlphaComponent:.18];
  _fill.backgroundColor = [LBTheme.accent resolvedColorWithTraitCollection:self.traitCollection].CGColor;
  _fill.frame = CGRectMake(0, 0, fillWidth, height);
  [CATransaction commit];
  if (!sweep) {
    [_fill removeAnimationForKey:@"transferSweep"];
  } else if (![_fill animationForKey:@"transferSweep"] || _segmentTravel != travel) {
    _segmentTravel = travel;
    CABasicAnimation *animation = [CABasicAnimation animationWithKeyPath:@"transform.translation.x"];
    animation.fromValue = @(-fillWidth);
    animation.toValue = @(width);
    animation.duration = 1.15;
    animation.repeatCount = HUGE_VALF;
    [_fill addAnimation:animation forKey:@"transferSweep"];
  }
}
@end
