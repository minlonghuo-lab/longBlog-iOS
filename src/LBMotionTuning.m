#import "LBMotion.h"
#if DEBUG
#import "LB.h"
#import <math.h>

@interface LBMotionSlider : UISlider
@property (nonatomic) float defaultValue;
@end
@implementation LBMotionSlider {
  UIView *_defaultMark;
}
- (void)layoutSubviews {
  [super layoutSubviews];
  if (!_defaultMark) {
    _defaultMark = [UIView new];
    _defaultMark.userInteractionEnabled = NO;
    _defaultMark.backgroundColor = LBTheme.ink;
    [self addSubview:_defaultMark];
  }
  CGRect track = [self trackRectForBounds:self.bounds];
  CGRect thumb = [self thumbRectForBounds:self.bounds trackRect:track value:self.defaultValue];
  _defaultMark.frame = CGRectMake(CGRectGetMidX(thumb) - 1, CGRectGetMidY(track) + 5, 2, 4);
}
@end

@interface LBMotionGraph : UIView
@property (nonatomic) LBMotionKind kind;
@end
@implementation LBMotionGraph
- (void)drawRect:(CGRect)rect {
  LBMotionValues preset = LBMotionTunedValues(self.kind);
  CGFloat width = self.bounds.size.width - 12, height = self.bounds.size.height - 17;
  UIBezierPath *curve = [UIBezierPath bezierPath];
  CGPoint peak = CGPointZero;
  CGFloat peakValue = 0, peakTime = 0;
  for (NSUInteger i = 0; i <= 60; i++) {
    CGFloat t = i / 60.0, x = t, y;
    if (self.kind == LBMotionPreview && preset.damping < .999) {
      CGFloat zeta = preset.damping;
      CGFloat damped = sqrt(1 - zeta * zeta);
      CGFloat phase = 7.5 * t;
      y = 1 - exp(-zeta * phase) * (cos(damped * phase) + zeta / damped * sin(damped * phase));
    } else {
      CGFloat u = 1 - t;
      BOOL navigation = self.kind == LBMotionNavigation;
      x = 3 * u * u * t * (navigation ? .24 : .22) + 3 * u * t * t * (navigation ? .16 : .36) + t*t*t;
      y = navigation ? 3 * u * u * t * .68 + 3 * u * t * t + t*t*t : 1 - u*u*u;
    }
    CGPoint point = CGPointMake(6 + x * width, 4 + height * (1.17 - y) / 1.17);
    if (i == 0) [curve moveToPoint:point]; else [curve addLineToPoint:point];
    if (y > peakValue) { peakValue = y; peak = point; peakTime = x; }
  }
  [LBTheme.accent setStroke];
  curve.lineWidth = 2;
  [curve stroke];
  if (peakValue > 1.002) {
    [LBTheme.accent setFill];
    [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(peak.x - 3, peak.y - 3, 6, 6)] fill];
  }
  NSString *label = [NSString stringWithFormat:@"%.0f ms  ·  峰值 +%.1f%% / %.0f ms",
      preset.duration * 1000 / LBMotionTuningSpeed(), MAX(0, (peakValue - 1) * 100),
      peakTime * preset.duration * 1000 / LBMotionTuningSpeed()];
  [label drawAtPoint:CGPointMake(6, self.bounds.size.height - 15)
      withAttributes:@{NSFontAttributeName:[UIFont monospacedDigitSystemFontOfSize:10 weight:UIFontWeightRegular],
                       NSForegroundColorAttributeName:LBTheme.muted}];
  self.accessibilityLabel = label;
}
@end

@interface LBMotionPanel : UIView
@end
@implementation LBMotionPanel {
  UISegmentedControl *_kinds, *_replaySpeed;
  UIStackView *_rows;
  UIButton *_reset;
  UILabel *_status;
  LBMotionGraph *_graph;
  NSDictionary<NSNumber *, UILabel *> *_readouts;
}
- (UIButton *)button:(NSString *)title selector:(SEL)action {
  UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
  [button setTitle:title forState:UIControlStateNormal];
  [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
  return button;
}
- (instancetype)initWithFrame:(CGRect)frame {
  if (!(self = [super initWithFrame:frame])) return nil;
  self.backgroundColor = LBTheme.paper;
  self.tintColor = LBTheme.accent;
  self.layer.cornerCurve = kCACornerCurveContinuous;
  self.layer.cornerRadius = 20;
  self.layer.borderColor = [LBTheme.muted colorWithAlphaComponent:.35].CGColor;
  self.layer.borderWidth = .5;
  self.layer.shadowOpacity = .20;
  self.layer.shadowRadius = 16;
  self.accessibilityLabel = @"动画调试";
  _kinds = [[UISegmentedControl alloc] initWithItems:@[@"列表", @"折叠", @"抽屉", @"预览", @"标签", @"导航", @"工具"]];
  _kinds.selectedSegmentIndex = 0;
  [_kinds addTarget:self action:@selector(rebuild) forControlEvents:UIControlEventValueChanged];
  _replaySpeed = [[UISegmentedControl alloc] initWithItems:@[@"1×", @"0.25×"]];
  _replaySpeed.selectedSegmentIndex = 0;
  _replaySpeed.accessibilityLabel = @"重播速度";
  _reset = [self button:@"重置" selector:@selector(reset)];
  UIStackView *actions = [[UIStackView alloc] initWithArrangedSubviews:@[
    _replaySpeed, [self button:@"重播" selector:@selector(replay)], _reset, [self button:@"复制" selector:@selector(copyValues)]
  ]];
  actions.spacing = 8;
  actions.alignment = UIStackViewAlignmentCenter;
  UILabel *title = [UILabel new]; title.text = @"动画调试"; title.font = [UIFont boldSystemFontOfSize:16];
  title.accessibilityTraits = UIAccessibilityTraitHeader;
  UIButton *close = [self button:@"关闭" selector:@selector(removeFromSuperview)];
  UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[title, close]];
  _rows = [UIStackView new]; _rows.axis = UILayoutConstraintAxisVertical;
  _graph = [LBMotionGraph new]; _graph.backgroundColor = UIColor.clearColor;
  _graph.contentMode = UIViewContentModeRedraw; _graph.isAccessibilityElement = YES;
  [_graph.heightAnchor constraintEqualToConstant:72].active = YES;
  _status = [UILabel new]; _status.font = [UIFont systemFontOfSize:11];
  _status.textColor = LBTheme.muted; _status.numberOfLines = 0;
  _status.text = @"在应用里触发效果后即可重播";
  UIStackView *layout = [[UIStackView alloc] initWithArrangedSubviews:@[header,_kinds,_rows,actions,_graph,_status]];
  layout.axis = UILayoutConstraintAxisVertical; layout.spacing = 7;
  layout.translatesAutoresizingMaskIntoConstraints = NO;
  UIScrollView *scroll = [UIScrollView new]; scroll.translatesAutoresizingMaskIntoConstraints = NO;
  scroll.showsVerticalScrollIndicator = NO;
  [self addSubview:scroll];
  [scroll addSubview:layout];
  UILayoutGuide *body = scroll.contentLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [scroll.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
    [scroll.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
    [scroll.topAnchor constraintEqualToAnchor:self.topAnchor],
    [scroll.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    [layout.leadingAnchor constraintEqualToAnchor:body.leadingAnchor constant:14],
    [layout.trailingAnchor constraintEqualToAnchor:body.trailingAnchor constant:-14],
    [layout.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-28],
    [layout.topAnchor constraintEqualToAnchor:body.topAnchor constant:10],
    [layout.bottomAnchor constraintEqualToAnchor:body.bottomAnchor constant:-10],
  ]];
  [self rebuild];
  return self;
}
- (LBMotionKind)kind { return (LBMotionKind)_kinds.selectedSegmentIndex; }
- (void)rebuild {
  for (UIView *row in _rows.arrangedSubviews) [row removeFromSuperview];
  LBMotionKind kind = self.kind;
  BOOL preview = kind == LBMotionPreview;
  BOOL hasDamping = preview || kind == LBMotionNavigation;
  LBMotionValues values = LBMotionTunedValues(kind), defaults = LBMotionDefaultValues(kind);
  NSArray *controls = @[
    @[@"时长", @.12, @.70, @(values.duration), @(defaults.duration)],
    @[preview ? @"起始缩放" : @"位移", preview ? @.50 : @0, preview ? @1 : @24, @(values.offset), @(defaults.offset)],
    @[kind == LBMotionList ? @"交错" : @"延迟", @0, @.12, @(values.lag), @(defaults.lag)],
    @[@"速度", @.5, @2, @(LBMotionTuningSpeed()), @1],
    @[@"阻尼比", @.64, @1, @(values.damping), @(defaults.damping)],
  ];
  NSMutableDictionary *readouts = [NSMutableDictionary dictionary];
  for (NSUInteger index = 0; index < (hasDamping ? 5U : 4U); index++) {
    if (index == 2 && (kind == LBMotionTab || kind == LBMotionNavigation)) continue;
    NSArray *entry = controls[index];
    UILabel *label = [UILabel new]; label.text = entry[0]; label.font = [UIFont systemFontOfSize:12];
    [label.widthAnchor constraintEqualToConstant:53].active = YES;
    LBMotionSlider *slider = [LBMotionSlider new]; slider.tag = index;
    slider.accessibilityLabel = entry[0];
    slider.minimumValue = [entry[1] floatValue]; slider.maximumValue = [entry[2] floatValue];
    slider.value = [entry[3] floatValue]; slider.defaultValue = [entry[4] floatValue];
    [slider addTarget:self action:@selector(changed:) forControlEvents:UIControlEventValueChanged];
    [slider addTarget:self action:@selector(replay) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
    UILabel *value = [UILabel new]; value.textAlignment = NSTextAlignmentCenter;
    value.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
    value.layer.cornerRadius = 5; value.clipsToBounds = YES; value.backgroundColor = LBTheme.accentSoft;
    [value.widthAnchor constraintEqualToConstant:56].active = YES;
    readouts[@(index)] = value;
    UIStackView *line = [[UIStackView alloc] initWithArrangedSubviews:@[label,slider,value]];
    line.spacing = 6; line.alignment = UIStackViewAlignmentCenter;
    [_rows addArrangedSubview:line];
  }
  _readouts = [readouts copy];
  [self refreshValues];
}
- (void)refreshValues {
  LBMotionValues values = LBMotionTunedValues(self.kind), defaults = LBMotionDefaultValues(self.kind);
  NSArray *formatted = @[
    [NSString stringWithFormat:@"%.0f ms", values.duration * 1000],
    self.kind == LBMotionPreview ? [NSString stringWithFormat:@"%.0f%%", values.offset * 100] : [NSString stringWithFormat:@"%.0f pt", values.offset],
    [NSString stringWithFormat:@"%.0f ms", values.lag * 1000],
    [NSString stringWithFormat:@"%.2f×", LBMotionTuningSpeed()],
    [NSString stringWithFormat:@"%.2f", values.damping],
  ];
  for (NSNumber *index in _readouts) _readouts[index].text = formatted[index.unsignedIntegerValue];
  _reset.hidden = values.duration == defaults.duration && values.offset == defaults.offset &&
      values.lag == defaults.lag && values.damping == defaults.damping && LBMotionTuningSpeed() == 1;
  _graph.kind = self.kind;
  [_graph setNeedsDisplay];
}
- (void)changed:(LBMotionSlider *)sender {
  LBMotionValues values = LBMotionTunedValues(self.kind);
  switch (sender.tag) {
    case 0: values.duration = round(sender.value * 1000) / 1000; break;
    case 1: values.offset = self.kind == LBMotionPreview ? round(sender.value * 100) / 100 : round(sender.value); break;
    case 2: values.lag = round(sender.value * 1000) / 1000; break;
    case 3: LBSetMotionTuningSpeed(round(sender.value * 100) / 100); break;
    case 4: values.damping = round(sender.value * 100) / 100; break;
  }
  LBSetMotionTunedValues(self.kind, values);
  [self refreshValues];
}
- (void)replay {
  BOOL played = LBReplayMotion(self.kind, _replaySpeed.selectedSegmentIndex ? .25 : 1);
  _status.text = played ? @"正在重播当前界面" : @"先打开对应界面或触发一次效果";
}
- (void)reset {
  LBSetMotionTunedValues(self.kind, LBMotionDefaultValues(self.kind));
  LBSetMotionTuningSpeed(1);
  [self rebuild]; [self replay];
}
- (void)copyValues {
  LBMotionValues values = LBMotionTunedValues(self.kind);
  UIPasteboard.generalPasteboard.string = [NSString stringWithFormat:@"{ %.3f, %.3f, %.3f, %.3f }, /* %@, speed %.2f */",
      values.duration, values.offset, values.lag, values.damping, [_kinds titleForSegmentAtIndex:self.kind], LBMotionTuningSpeed()];
  _status.text = @"已复制参数";
}
@end

void LBPresentMotionTuning(UIViewController *source) {
  UIWindow *window = source.viewIfLoaded.window;
  if (!window) return;
  for (UIView *view in window.subviews) if ([view isKindOfClass:LBMotionPanel.class]) return;
  LBMotionPanel *panel = [LBMotionPanel new];
  panel.translatesAutoresizingMaskIntoConstraints = NO;
  [window addSubview:panel];
  UILayoutGuide *safe = window.safeAreaLayoutGuide;
  NSLayoutConstraint *height = [panel.heightAnchor constraintEqualToConstant:340];
  height.priority = UILayoutPriorityDefaultHigh;
  NSLayoutConstraint *width = [panel.widthAnchor constraintEqualToConstant:312];
  width.priority = UILayoutPriorityDefaultHigh;
  [NSLayoutConstraint activateConstraints:@[
    width, height,
    [panel.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-24],
    [panel.heightAnchor constraintLessThanOrEqualToAnchor:safe.heightAnchor constant:-44],
    [panel.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],
    [panel.topAnchor constraintEqualToAnchor:safe.topAnchor constant:30],
  ]];
}
#endif
