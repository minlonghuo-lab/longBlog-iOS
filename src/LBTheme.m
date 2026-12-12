#import "LBResourcePolicy.h"
#import "LBMotion.h"
#import <objc/runtime.h>
#import <Symbols/NSSymbolEffect.h>
#import "LB.h"
#import "LBLayout.h"
#import "LBAuth.h"
#import <CoreText/CoreText.h>

NSString *const LBAppearanceDidChange = @"LBAppearanceDidChange";
NSString *const LBFontModeDidChange = @"LBFontModeDidChange";
static NSString *const LBAppearanceModeKey = @"lb_appearance_mode";
static NSString *const LBLJHSystemFontKey = @"lb_ljh_system_font";

@interface LBGlassCardView : UIVisualEffectView
@end

@implementation LBGlassCardView
- (instancetype)initWithEffect:(UIVisualEffect *)effect {
  if ((self = [super initWithEffect:effect])) {
    self.translatesAutoresizingMaskIntoConstraints = NO;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.borderWidth = 0.5;
    [self applyBorderAppearance];
    [self registerForTraitChanges:@[ UITraitUserInterfaceStyle.class ] withAction:@selector(applyBorderAppearance)];
  }
  return self;
}
- (void)applyBorderAppearance {
  BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
  self.layer.borderColor = (dark ? [UIColor colorWithWhite:1.0 alpha:0.18] : [UIColor colorWithWhite:1.0 alpha:0.35]).CGColor;
}
@end

@implementation LBTheme
static UIColor *dyn(UInt32 light, UInt32 dark) {
  UIColor *(^c)(UInt32) = ^(UInt32 v) {
    return [UIColor colorWithRed:((v >> 16) & 255) / 255.0 green:((v >> 8) & 255) / 255.0 blue:(v & 255) / 255.0 alpha:1];
  };
  UIColor *l = c(light), *d = c(dark);
  return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *t) {
    return t.userInterfaceStyle == UIUserInterfaceStyleDark ? d : l;
  }];
}
+ (UIColor *)accent { return dyn(0x98583e, 0xd5a182); }
+ (UIColor *)accentSoft { return [[self accent] colorWithAlphaComponent:0.16]; }
+ (UIColor *)paper { return dyn(0xf4efe6, 0x1d1b18); }
+ (UIColor *)surface { return dyn(0xfcfaf6, 0x2b2823); }
+ (UIColor *)ink { return dyn(0x302b25, 0xefe8dc); }
+ (UIColor *)muted { return dyn(0x80766a, 0xa69c8e); }
static UIFontWeight LBResolvedFontWeight(UIFont *font) {
  NSDictionary *traits = font.fontDescriptor.fontAttributes[UIFontDescriptorTraitsAttribute];
  NSNumber *weightValue = [traits isKindOfClass:NSDictionary.class] ? traits[UIFontWeightTrait] : nil;
  if (weightValue) return (UIFontWeight)weightValue.doubleValue;
  NSString *name = font.fontName ?: @"";
  if ([name localizedCaseInsensitiveContainsString:@"Bold"]) return UIFontWeightBold;
  if ([name localizedCaseInsensitiveContainsString:@"Semibold"]) return UIFontWeightSemibold;
  if ([name localizedCaseInsensitiveContainsString:@"Medium"]) return UIFontWeightMedium;
  return UIFontWeightRegular;
}

static UIFont *LBRemappedFont(UIFont *font) {
  if (!font) return nil;
  CGFloat size = font.pointSize > 0 ? font.pointSize : 16.0;
  return [LBTheme wenkai:size weight:LBResolvedFontWeight(font)];
}

static NSAttributedString *LBRemappedAttributedText(NSAttributedString *attributed) {
  if (!attributed.length) return attributed;
  NSMutableAttributedString *copy = [attributed mutableCopy];
  __block BOOL mutated = NO;
  [attributed enumerateAttribute:NSFontAttributeName inRange:NSMakeRange(0, attributed.length) options:0
                      usingBlock:^(id value, NSRange range, BOOL *stop) {
    (void)stop;
    if (![value isKindOfClass:UIFont.class]) return;
    UIFont *mapped = LBRemappedFont((UIFont *)value);
    if (mapped && ![mapped isEqual:value]) {
      [copy addAttribute:NSFontAttributeName value:mapped range:range];
      mutated = YES;
    }
  }];
  return mutated ? copy : attributed;
}

static void LBRefreshFontsInViewTree(UIView *view) {
  if (!view) return;
  if ([view isKindOfClass:UINavigationBar.class]) {
    UINavigationBar *bar = (UINavigationBar *)view;
    for (NSString *key in @[ @"standardAppearance", @"compactAppearance" ]) {
      UINavigationBarAppearance *existing = [bar valueForKey:key];
      if (!existing) continue;
      UINavigationBarAppearance *updated = [existing copy];
      updated.titleTextAttributes = @{
        NSFontAttributeName: [LBTheme wenkai:17 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: LBTheme.ink
      };
      updated.largeTitleTextAttributes = @{
        NSFontAttributeName: [LBTheme wenkai:28 weight:UIFontWeightBold],
        NSForegroundColorAttributeName: LBTheme.ink
      };
      updated.buttonAppearance.normal.titleTextAttributes = @{
        NSFontAttributeName: [LBTheme wenkai:16 weight:UIFontWeightRegular]
      };
      updated.prominentButtonAppearance.normal.titleTextAttributes = @{
        NSFontAttributeName: [LBTheme wenkai:16 weight:UIFontWeightSemibold]
      };
      [bar setValue:updated forKey:key];
    }
    [bar setNeedsLayout];
  } else if ([view isKindOfClass:UITabBar.class]) {
    UITabBar *tabBar = (UITabBar *)view;
    NSDictionary *tabNormal = @{
      NSFontAttributeName: [LBTheme wenkai:10 weight:UIFontWeightMedium],
      NSForegroundColorAttributeName: LBTheme.ink
    };
    NSDictionary *tabSelected = @{
      NSFontAttributeName: [LBTheme wenkai:10 weight:UIFontWeightSemibold],
      NSForegroundColorAttributeName: LBTheme.accent
    };
    for (NSString *key in @[ @"standardAppearance", @"scrollEdgeAppearance" ]) {
      UITabBarAppearance *existing = [tabBar valueForKey:key];
      if (!existing) continue;
      UITabBarAppearance *updated = [existing copy];
      for (UITabBarItemAppearance *layout in @[ updated.stackedLayoutAppearance, updated.inlineLayoutAppearance, updated.compactInlineLayoutAppearance ]) {
        layout.normal.titleTextAttributes = tabNormal;
        layout.selected.titleTextAttributes = tabSelected;
      }
      [tabBar setValue:updated forKey:key];
    }
    [tabBar setNeedsLayout];
  } else if ([view isKindOfClass:UISegmentedControl.class]) {
    UISegmentedControl *seg = (UISegmentedControl *)view;
    [seg setTitleTextAttributes:@{ NSFontAttributeName: [LBTheme wenkai:13 weight:UIFontWeightMedium] } forState:UIControlStateNormal];
    [seg setNeedsLayout];
  } else if ([view isKindOfClass:UILabel.class]) {
    UILabel *label = (UILabel *)view;
    if (label.attributedText.length) {
      label.attributedText = LBRemappedAttributedText(label.attributedText);
    }
    if (label.font) {
      label.font = LBRemappedFont(label.font);
    }
    [label invalidateIntrinsicContentSize];
  } else if ([view isKindOfClass:UITextField.class]) {
    UITextField *field = (UITextField *)view;
    if (field.font) field.font = LBRemappedFont(field.font);
  } else if ([view isKindOfClass:UITextView.class]) {
    UITextView *tv = (UITextView *)view;
    if (!tv.editable && tv.attributedText.length) {
      tv.attributedText = LBRemappedAttributedText(tv.attributedText);
    } else if (tv.font) {
      tv.font = LBRemappedFont(tv.font);
    }
  }
  if ([view isKindOfClass:UITableView.class]) {
    UITableView *table = (UITableView *)view;
    [UIView performWithoutAnimation:^{ [table reloadData]; }];
  }
  for (UIView *subview in view.subviews) {
    LBRefreshFontsInViewTree(subview);
  }
}

+ (void)ensureFontsRegistered {
  static dispatch_once_t fontOnce;
  dispatch_once(&fontOnce, ^{
    NSURL *fontsDir = [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@"Fonts" isDirectory:YES];
    for (NSString *file in @[ @"LXGWWenKaiLite-Regular.ttf", @"LXGWWenKaiLite-Medium.ttf" ]) {
      // UIAppFonts registers bundled fonts on iOS. Only invoke Core Text
      // if that registration is missing (for example in a host fixture).
      if ([UIFont fontWithName:file.stringByDeletingPathExtension size:16]) continue;
      NSURL *url = [fontsDir URLByAppendingPathComponent:file];
      if ([NSFileManager.defaultManager fileExistsAtPath:url.path]) {
        CTFontManagerRegisterFontsForURL((__bridge CFURLRef)url, kCTFontManagerScopeProcess, NULL);
      }
    }
  });
}
+ (void)applyGlobalFontAppearance {
  UIFont *navTitle = [self wenkai:17 weight:UIFontWeightSemibold];
  UIFont *barBtn = [self wenkai:16 weight:UIFontWeightRegular];
  UIFont *tabItem = [self wenkai:10 weight:UIFontWeightMedium];
  UIFont *searchFont = [self wenkai:15 weight:UIFontWeightRegular];
  UINavigationBar.appearance.titleTextAttributes = @{ NSFontAttributeName: navTitle, NSForegroundColorAttributeName: self.ink };
  [UIBarButtonItem.appearance setTitleTextAttributes:@{ NSFontAttributeName: barBtn } forState:UIControlStateNormal];
  [UIBarButtonItem.appearance setTitleTextAttributes:@{ NSFontAttributeName: barBtn } forState:UIControlStateHighlighted];
  [UITabBarItem.appearance setTitleTextAttributes:@{ NSFontAttributeName: tabItem } forState:UIControlStateNormal];
  [UITabBarItem.appearance setTitleTextAttributes:@{ NSFontAttributeName: [self wenkai:10 weight:UIFontWeightSemibold] } forState:UIControlStateSelected];
  [UISegmentedControl.appearance setTitleTextAttributes:@{ NSFontAttributeName: [self wenkai:13 weight:UIFontWeightMedium] } forState:UIControlStateNormal];
  UITextField *searchField = [UITextField appearanceWhenContainedInInstancesOfClasses:@[ UISearchBar.class ]];
  searchField.font = searchFont;
}
+ (void)registerAppFonts {
  if (![self usesSystemFont]) [self ensureFontsRegistered];
  [self applyGlobalFontAppearance];
}
+ (BOOL)usesSystemFont {
  return [NSUserDefaults.standardUserDefaults boolForKey:LBLJHSystemFontKey];
}
+ (void)setUsesSystemFont:(BOOL)usesSystemFont {
  if ([self usesSystemFont] == usesSystemFont) return;
  [NSUserDefaults.standardUserDefaults setBool:usesSystemFont forKey:LBLJHSystemFontKey];
  [self applyGlobalFontAppearance];
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene isKindOfClass:UIWindowScene.class]) continue;
    for (UIWindow *window in ((UIWindowScene *)scene).windows) {
      LBRefreshFontsInViewTree(window);
      [window setNeedsLayout];
    }
  }
  [NSNotificationCenter.defaultCenter postNotificationName:LBFontModeDidChange object:nil];
}
+ (UIFont *)wenkai:(CGFloat)s weight:(UIFontWeight)w {
  if ([self usesSystemFont]) {
    return [UIFont systemFontOfSize:s weight:w];
  }
  [self ensureFontsRegistered];
  NSString *name = (w >= UIFontWeightMedium) ? @"LXGWWenKaiLite-Medium" : @"LXGWWenKaiLite-Regular";
  UIFont *f = [UIFont fontWithName:name size:s];
  if (!f) f = [UIFont fontWithName:@"LXGWWenKaiLite-Regular" size:s];
  return f ?: [UIFont systemFontOfSize:s weight:w];
}
+ (UIFont *)textStyle:(UIFontTextStyle)style {
  if ([self usesSystemFont]) {
    return [UIFont preferredFontForTextStyle:style];
  }
  UIFontDescriptor *desc = [UIFontDescriptor preferredFontDescriptorWithTextStyle:style];
  CGFloat size = desc.pointSize > 0 ? desc.pointSize : 17.0;
  BOOL boldish = [style isEqualToString:UIFontTextStyleHeadline] ||
                 [style isEqualToString:UIFontTextStyleTitle1] ||
                 [style isEqualToString:UIFontTextStyleTitle2] ||
                 [style isEqualToString:UIFontTextStyleTitle3];
  UIFont *base = [self wenkai:size weight:boldish ? UIFontWeightSemibold : UIFontWeightRegular];
  return [[UIFontMetrics metricsForTextStyle:style] scaledFontForFont:base];
}
+ (UIFont *)mono:(CGFloat)s weight:(UIFontWeight)w { return [self wenkai:s weight:w]; }
+ (UIFont *)rounded:(CGFloat)s weight:(UIFontWeight)w { return [self wenkai:s weight:w]; }
+ (LBAppearanceMode)appearanceMode {
  id stored = [NSUserDefaults.standardUserDefaults objectForKey:LBAppearanceModeKey];
  if (!stored) return LBAppearanceLight;
  NSInteger v = [stored integerValue];
  if (v == LBAppearanceSystem || v == LBAppearanceLight || v == LBAppearanceDark) return (LBAppearanceMode)v;
  return LBAppearanceLight;
}
+ (UIUserInterfaceStyle)resolvedInterfaceStyle {
  LBAuthSession *auth = LBAuthSession.shared;
  if (!auth.signedIn || auth.reauthenticationRequired) return UIUserInterfaceStyleUnspecified;
  switch ([self appearanceMode]) {
    case LBAppearanceLight: return UIUserInterfaceStyleLight;
    case LBAppearanceDark: return UIUserInterfaceStyleDark;
    case LBAppearanceSystem:
    default: return UIUserInterfaceStyleUnspecified;
  }
}
+ (void)applyAppearanceToWindow:(UIWindow *)window {
  if (!window) return;
  UIUserInterfaceStyle style = [self resolvedInterfaceStyle];
  if (window.overrideUserInterfaceStyle == style) return;
  window.overrideUserInterfaceStyle = style;
}
+ (void)applyAppearanceToAllWindows {
  UIUserInterfaceStyle style = [self resolvedInterfaceStyle];
  BOOL animate = !UIAccessibilityIsReduceMotionEnabled();
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene isKindOfClass:UIWindowScene.class]) continue;
    for (UIWindow *window in ((UIWindowScene *)scene).windows) {
      if (window.overrideUserInterfaceStyle == style) continue;
      if (animate) {
        [UIView transitionWithView:window duration:0.24 options:(UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction) animations:^{
          window.overrideUserInterfaceStyle = style;
        } completion:nil];
      } else {
        window.overrideUserInterfaceStyle = style;
      }
    }
  }
}
+ (void)setAppearanceMode:(LBAppearanceMode)mode {
  if (mode != LBAppearanceSystem && mode != LBAppearanceLight && mode != LBAppearanceDark) mode = LBAppearanceLight;
  [NSUserDefaults.standardUserDefaults setInteger:mode forKey:LBAppearanceModeKey];
  [self applyAppearanceToAllWindows];
  [NSNotificationCenter.defaultCenter postNotificationName:LBAppearanceDidChange object:nil];
}
+ (NSArray *)gradientForSession:(NSString *)sid {
  unsigned h = 5381;
  for (NSUInteger i = 0; i < sid.length; i++) h = h * 33 + [sid characterAtIndex:i];
  CGFloat hue = (h % 360) / 360.0;
  // Keep hues warm-ish but distinct; saturation tuned for both appearances.
  UIColor *a = [UIColor colorWithHue:hue saturation:0.55 brightness:0.92 alpha:1];
  UIColor *b = [UIColor colorWithHue:fmod(hue + 0.09, 1) saturation:0.70 brightness:0.70 alpha:1];
  return @[ (id)a.CGColor, (id)b.CGColor ];
}
+ (UIVisualEffectView *)glassWithTint:(UIColor *)tint interactive:(BOOL)interactive {
  UIGlassEffect *g = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
  g.interactive = interactive;
  g.tintColor = tint;
  LBGlassCardView *v = [[LBGlassCardView alloc] initWithEffect:g];
  return v;
}
@end

#pragma mark - Aurora
// Views can attach at different times. One clock keeps identical gradients
// aligned when navigation reveals a previously detached screen.
static CFTimeInterval LBAuroraDriftOrigin(void) {
  static CFTimeInterval origin;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ origin = CACurrentMediaTime(); });
  return origin;
}

@implementation LBAuroraView {
  NSArray<CALayer *> *_blobs;
  BOOL _driftSuspended;
  NSMutableArray *_powerObservers;
}
- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.userInteractionEnabled = NO;
    self.opaque = YES;
    self.backgroundColor = LBTheme.paper;
    NSMutableArray *a = [NSMutableArray array];
    UInt32 colors[] = {0xe9a27c, 0xc9785a, 0xf1cf9a, 0x9fb7a5};
    for (int i = 0; i < 4; i++) {
      CAGradientLayer *l = [CAGradientLayer layer];
      l.type = kCAGradientLayerRadial;
      UInt32 v = colors[i];
      UIColor *c = [UIColor colorWithRed:((v >> 16) & 255) / 255.0 green:((v >> 8) & 255) / 255.0 blue:(v & 255) / 255.0 alpha:1];
      l.colors = @[ (id)[c colorWithAlphaComponent:0.55].CGColor, (id)[c colorWithAlphaComponent:0].CGColor ];
      l.startPoint = CGPointMake(0.5, 0.5);
      l.endPoint = CGPointMake(1, 1);
      [self.layer addSublayer:l];
      [a addObject:l];
    }
    _blobs = a;
    _powerObservers = [NSMutableArray array];
    [self registerForTraitChanges:@[ UITraitUserInterfaceStyle.class ] withAction:@selector(applyAppearance)];
    for (NSString *name in @[ UIApplicationWillResignActiveNotification, UISceneWillDeactivateNotification ])
      [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(suspendDrift:) name:name object:nil];
    for (NSString *name in @[ UIApplicationDidBecomeActiveNotification, UISceneDidActivateNotification, UIAccessibilityReduceMotionStatusDidChangeNotification ])
      [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(resumeDrift:) name:name object:nil];
    for (NSString *name in @[ NSProcessInfoPowerStateDidChangeNotification, NSProcessInfoThermalStateDidChangeNotification ]) {
      __weak typeof(self) weakSelf = self;
      id observer = [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
          usingBlock:^(NSNotification *note) { [weakSelf setNeedsLayout]; }];
      [_powerObservers addObject:observer];
    }
  }
  return self;
}
- (void)stopDrift {
  for (CALayer *layer in _blobs) [layer removeAnimationForKey:@"drift"];
}
- (void)suspendDrift:(NSNotification *)note {
  if ([note.object isKindOfClass:UIScene.class] && note.object != self.window.windowScene) return;
  _driftSuspended = YES;
  [self stopDrift];
}
- (void)resumeDrift:(NSNotification *)note {
  if ([note.object isKindOfClass:UIScene.class] && note.object != self.window.windowScene) return;
  _driftSuspended = NO;
  if (UIAccessibilityIsReduceMotionEnabled()) [self stopDrift];
  [self setNeedsLayout];
}
- (void)dealloc {
  [NSNotificationCenter.defaultCenter removeObserver:self];
  for (id observer in _powerObservers) [NSNotificationCenter.defaultCenter removeObserver:observer];
}
- (void)layoutSubviews {
  [super layoutSubviews];
  BOOL animate = self.window && !_driftSuspended && LBAllowsExtraWork() && !UIAccessibilityIsReduceMotionEnabled() &&
    UIApplication.sharedApplication.applicationState == UIApplicationStateActive &&
    self.window.windowScene.activationState == UISceneActivationStateForegroundActive;
  if (!animate) [self stopDrift];
  CGSize s = self.bounds.size;
  CGFloat d = MAX(s.width, s.height) * 0.85;
  CGPoint centers[] = {{0.15, 0.08}, {0.95, 0.30}, {0.25, 0.75}, {0.85, 0.95}};
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  for (NSUInteger i = 0; i < _blobs.count; i++) {
    CALayer *l = _blobs[i];
    l.bounds = CGRectMake(0, 0, d, d);
    l.position = CGPointMake(centers[i].x * s.width, centers[i].y * s.height);
    if (animate && ![l animationForKey:@"drift"]) {
      CABasicAnimation *m = [CABasicAnimation animationWithKeyPath:@"transform"];
      CGFloat dx = (i % 2 ? -1 : 1) * s.width * 0.18, dy = (i < 2 ? 1 : -1) * s.height * 0.10;
      m.toValue = [NSValue valueWithCATransform3D:CATransform3DScale(CATransform3DMakeTranslation(dx, dy, 0), 1.15, 1.15, 1)];
      m.duration = 9 + i * 2.5;
      m.beginTime = [l convertTime:LBAuroraDriftOrigin() fromLayer:nil];
      m.autoreverses = YES;
      m.repeatCount = HUGE_VALF;
      m.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
      [l addAnimation:m forKey:@"drift"];
    }
  }
  [CATransaction commit];
}
- (void)applyAppearance {
  BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
  for (CALayer *l in _blobs) l.opacity = dark ? 0.45 : 1.0;
}
- (void)didMoveToWindow {
  [super didMoveToWindow];
  [self applyAppearance];
  // Detached views can remain retained by navigation/tab controllers.
  if (!self.window) [self stopDrift];
  else _driftSuspended = UIApplication.sharedApplication.applicationState != UIApplicationStateActive ||
    self.window.windowScene.activationState != UISceneActivationStateForegroundActive;
  [self setNeedsLayout];
}
@end

#pragma mark - Avatar
@implementation LBAvatarView {
  CAGradientLayer *_g;
  UILabel *_l;
}
- (instancetype)initWithFrame:(CGRect)f {
  if ((self = [super initWithFrame:f])) {
    _g = [CAGradientLayer layer];
    _g.startPoint = CGPointMake(0, 0);
    _g.endPoint = CGPointMake(1, 1);
    [self.layer addSublayer:_g];
    _l = [UILabel new];
    _l.font = [LBTheme mono:13 weight:UIFontWeightBold];
    _l.textColor = UIColor.whiteColor;
    _l.textAlignment = NSTextAlignmentCenter;
    [self addSubview:_l];
    self.clipsToBounds = YES;
  }
  return self;
}
- (void)setSession:(NSString *)sid {
  // Cell reuse changes identity, not a user-requested color transition.
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _g.colors = [LBTheme gradientForSession:sid];
  [CATransaction commit];
  _l.text = [[sid substringToIndex:MIN(2, sid.length)] uppercaseString];
}
- (void)layoutSubviews {
  [super layoutSubviews];
  _g.frame = self.bounds;
  _l.frame = self.bounds;
  self.layer.cornerRadius = self.bounds.size.width / 2;
}
@end

@implementation LBHitButton
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
  if (self.hidden || !self.userInteractionEnabled || self.alpha < 0.01) return NO;
  CGFloat dx = MIN(0.0, (self.bounds.size.width - 44.0) * 0.5);
  CGFloat dy = MIN(0.0, (self.bounds.size.height - 44.0) * 0.5);
  return CGRectContainsPoint(CGRectInset(self.bounds, dx, dy), point);
}
@end

NSString *LBRelativeTime(long long ms) {
  NSTimeInterval d = [NSDate date].timeIntervalSince1970 - ms / 1000.0;
  if (d < 60) return @"刚刚";
  if (d < 3600) return [NSString stringWithFormat:@"%d 分钟前", (int)(d / 60)];
  NSDate *date = [NSDate dateWithTimeIntervalSince1970:ms / 1000.0];
  // Creating a formatter per call was measurable while scrolling the memo list.
  static NSDateFormatter *today, *other;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    today = [NSDateFormatter new]; today.dateFormat = @"HH:mm";
    other = [NSDateFormatter new]; other.dateFormat = @"M月d日 HH:mm";
    for (NSDateFormatter *f in @[ today, other ]) {
      f.locale = NSLocale.autoupdatingCurrentLocale;
      f.timeZone = NSTimeZone.localTimeZone; // auto-updating
    }
  });
  return [([[NSCalendar currentCalendar] isDateInToday:date] ? today : other) stringFromDate:date];
}

NSString *LBRemaining(long long expiresAtMs) {
  NSTimeInterval d = expiresAtMs / 1000.0 - [NSDate date].timeIntervalSince1970;
  if (d <= 0) return @"已过期";
  if (d < 3600) return [NSString stringWithFormat:@"剩 %d 分钟", (int)(d / 60) + 1];
  return [NSString stringWithFormat:@"剩 %d 小时", (int)(d / 3600)];
}

void LBSetNavigationActivitySymbol(UIImageView *icon, NSString *symbol, BOOL rotating, BOOL bounce) {
  [icon removeAllSymbolEffects];
  if (icon.image && LBShouldAnimate(YES)) {
    [icon setSymbolImage:[UIImage systemImageNamed:symbol] withContentTransition:[NSSymbolReplaceContentTransition replaceDownUpTransition]];
  } else icon.image = [UIImage systemImageNamed:symbol];
  if (!LBShouldAnimate(YES)) return;
  if (rotating) [icon addSymbolEffect:[NSSymbolRotateEffect rotateClockwiseEffect]
      options:[NSSymbolEffectOptions optionsWithRepeatBehavior:[NSSymbolEffectOptionsRepeatBehavior behaviorContinuous]]];
  else if (bounce) [icon addSymbolEffect:[NSSymbolBounceEffect effect] options:[NSSymbolEffectOptions optionsWithNonRepeating]];
}

static const void *LBDeletionKey = &LBDeletionKey;
BOOL LBNavigationDeletionActive(UIViewController *controller) {
  return objc_getAssociatedObject(controller, LBDeletionKey) != nil;
}

dispatch_block_t LBBeginNavigationDeletion(UIViewController *controller, dispatch_block_t refreshHeader) {
  if (LBNavigationDeletionActive(controller)) return ^{};
  NSObject *token = [NSObject new];
  objc_setAssociatedObject(controller, LBDeletionKey, token, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  UIView *previous = controller.navigationItem.subtitleView;
  UIStackView *status = nil;
  if (refreshHeader) refreshHeader();
  else {
    UIImageView *icon = [UIImageView new];
    icon.tintColor = LBTheme.accent;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    [icon.widthAnchor constraintEqualToConstant:13].active = YES;
    [icon.heightAnchor constraintEqualToConstant:13].active = YES;
    UILabel *label = [UILabel new];
    label.text = @"正在删除中";
    label.font = [LBTheme rounded:12 weight:UIFontWeightMedium];
    label.textColor = LBTheme.muted;
    status = [[UIStackView alloc] initWithArrangedSubviews:@[icon, label]];
    status.spacing = 5;
    status.alignment = UIStackViewAlignmentCenter;
    controller.navigationItem.subtitleView = status;
    LBSetNavigationActivitySymbol(icon, @"arrow.triangle.2.circlepath", YES, NO);
    __weak UIView *weakStatus = status;
    dispatch_async(dispatch_get_main_queue(), ^{ LBAnimateStatusEntry(weakStatus); });
  }
  NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
  __weak UIViewController *weakController = controller;
  return ^{
    // Very fast local deletes still receive a short, legible confirmation.
    NSTimeInterval delay = MAX(0, .32 - (NSProcessInfo.processInfo.systemUptime - started));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      UIViewController *controller = weakController;
      if (objc_getAssociatedObject(controller, LBDeletionKey) != token) return;
      objc_setAssociatedObject(controller, LBDeletionKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      if (refreshHeader) refreshHeader();
      else if (controller.navigationItem.subtitleView == status) controller.navigationItem.subtitleView = previous;
    });
  };
}
