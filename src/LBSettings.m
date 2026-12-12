#import "LBMotion.h"
#import "LBLayout.h"
#import "LBTransferProgressView.h"
#import "LBDraftCloud.h"
#import "LB.h"
#import "LBAuth.h"
#import "LBMdStore.h"
#import "LBMemos.h"
#import "LBNavigationController.h"
#import "LBAI.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

typedef NS_ENUM(NSInteger, LBSettingsPage) {
  LBSettingsPageAppearance,
  LBSettingsPageWorkspace,
  LBSettingsPageDraftCloud,
  LBSettingsPageAI,
  LBSettingsPageMonitoring,
  LBSettingsPageGateway,
  LBSettingsPageConnections,
  LBSettingsPageLJH,
  LBSettingsPageAbout,
};

@interface LBSettingsDetailViewController : UIViewController <UITextFieldDelegate, UIDocumentPickerDelegate>
- (instancetype)initWithPage:(LBSettingsPage)page;
- (void)confirmSheetDismissal;
@end

@interface LBSettingsViewController () <UIAdaptivePresentationControllerDelegate>
@property (nonatomic, weak) UIViewController *sourceController;
@property (nonatomic, weak) UIBarButtonItem *sourceBarButtonItem;
- (void)close;
@end

static UIBarButtonItem *LBVisibleSettingsAnchor(UIViewController *source, UIBarButtonItem *item) {
  if (!item || !source.viewIfLoaded.window) return nil;
  UINavigationController *navigation = source.navigationController;
  if (navigation && (navigation.topViewController != source || navigation.navigationBarHidden)) return nil;
  UITabBarController *tabs = source.tabBarController;
  UIViewController *selected = tabs.selectedTab.viewController ?: tabs.selectedViewController;
  if (tabs && selected != (navigation ?: source)) return nil;
  return [source.navigationItem.rightBarButtonItems containsObject:item] ? item : nil;
}

void LBPresentSettings(UIViewController *from) {
  LBPresentSettingsFromBarButton(from, nil);
}

void LBPresentSettingsFromBarButton(UIViewController *from, UIBarButtonItem *sourceItem) {
  UIViewController *top = from.tabBarController ?: from;
  if (!top.viewIfLoaded.window) return;
  while (YES) {
    if ([top isKindOfClass:UINavigationController.class] &&
        [((UINavigationController *)top).viewControllers.firstObject isKindOfClass:LBSettingsViewController.class]) return;
    if (!top.presentedViewController) break;
    top = top.presentedViewController;
  }

  LBSettingsViewController *settings = [LBSettingsViewController new];
  UINavigationController *navigation = [[LBNavigationController alloc] initWithRootViewController:settings];
  navigation.modalPresentationStyle = UIModalPresentationPageSheet;
  navigation.presentationController.delegate = settings;
  navigation.sheetPresentationController.detents = @[ UISheetPresentationControllerDetent.largeDetent ];
  navigation.sheetPresentationController.prefersGrabberVisible = YES;
  if (top == (from.tabBarController ?: from) && LBVisibleSettingsAnchor(from, sourceItem)) {
    settings.sourceController = from;
    settings.sourceBarButtonItem = sourceItem;
  }
  LBPresentStagedSheet(top, navigation, ^{
    if (UIAccessibilityIsVoiceOverRunning() && navigation.presentingViewController && !navigation.isBeingDismissed) {
      UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, settings.navigationItem.rightBarButtonItem);
    }
  });
}

static BOOL LBSettingsOwnerActive(void) {
  LBAuthSession *auth = LBAuthSession.shared;
  return auth.signedIn && !auth.reauthenticationRequired;
}

static UILabel *LBSettingsLabel(NSString *text, UIFont *font, UIColor *color) {
  UILabel *label = [UILabel new];
  label.text = text;
  label.font = [UIFontMetrics.defaultMetrics scaledFontForFont:font];
  label.adjustsFontForContentSizeCategory = YES;
  label.numberOfLines = 0;
  label.textColor = color;
  return label;
}

static UIStackView *LBSettingsStack(NSArray<UIView *> *views, CGFloat spacing) {
  UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:views];
  stack.axis = UILayoutConstraintAxisVertical;
  stack.spacing = spacing;
  return stack;
}

static UIStackView *LBSettingsContent(UIViewController *controller) {
  UIView *view = controller.view;
  view.backgroundColor = LBTheme.paper;

  UIScrollView *scroll = [UIScrollView new];
  scroll.translatesAutoresizingMaskIntoConstraints = NO;
  scroll.alwaysBounceVertical = YES;
  scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentAlways;
  scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
  [view addSubview:scroll];
  [controller setContentScrollView:scroll forEdge:NSDirectionalRectEdgeTop];
  scroll.topEdgeEffect.style = UIScrollEdgeEffectStyle.softStyle;
  scroll.topEdgeEffect.hidden = NO;
  scroll.bottomEdgeEffect.hidden = YES;

  UIStackView *content = LBSettingsStack(@[], 20);
  content.translatesAutoresizingMaskIntoConstraints = NO;
  [scroll addSubview:content];
  UILayoutGuide *frame = scroll.frameLayoutGuide;
  UILayoutGuide *body = scroll.contentLayoutGuide;
  NSLayoutConstraint *preferredWidth = [content.widthAnchor constraintEqualToAnchor:frame.widthAnchor constant:-32];
  preferredWidth.priority = UILayoutPriorityDefaultHigh;
  [NSLayoutConstraint activateConstraints:@[
    [scroll.topAnchor constraintEqualToAnchor:view.topAnchor],
    [scroll.leadingAnchor constraintEqualToAnchor:view.leadingAnchor],
    [scroll.trailingAnchor constraintEqualToAnchor:view.trailingAnchor],
    [scroll.bottomAnchor constraintEqualToAnchor:view.keyboardLayoutGuide.topAnchor],
    [content.topAnchor constraintEqualToAnchor:body.topAnchor constant:12],
    [content.bottomAnchor constraintEqualToAnchor:body.bottomAnchor constant:-32],
    [body.widthAnchor constraintEqualToAnchor:frame.widthAnchor],
    [content.centerXAnchor constraintEqualToAnchor:body.centerXAnchor],
    [content.widthAnchor constraintLessThanOrEqualToConstant:560],
    preferredWidth,
  ]];
  return content;
}

static UIView *LBSettingsPanel(UIView *content, CGFloat padding, BOOL accented) {
  UIColor *tint = accented ? LBTheme.accentSoft : LBTheme.surface;
  UIVisualEffectView *panel = [LBTheme glassWithTint:[tint colorWithAlphaComponent:0.58] interactive:NO];
  panel.cornerConfiguration = [UICornerConfiguration configurationWithUniformRadius:[UICornerRadius fixedRadius:22]];
  content.translatesAutoresizingMaskIntoConstraints = NO;
  [panel.contentView addSubview:content];
  [NSLayoutConstraint activateConstraints:@[
    [content.topAnchor constraintEqualToAnchor:panel.contentView.topAnchor constant:padding],
    [content.bottomAnchor constraintEqualToAnchor:panel.contentView.bottomAnchor constant:-padding],
    [content.leadingAnchor constraintEqualToAnchor:panel.contentView.leadingAnchor constant:padding],
    [content.trailingAnchor constraintEqualToAnchor:panel.contentView.trailingAnchor constant:-padding],
  ]];
  return panel;
}

static UIImageView *LBSettingsSymbol(NSString *symbol, UIColor *tint, CGFloat size, CGFloat pointSize) {
  UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol
      withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:pointSize weight:UIImageSymbolWeightSemibold]]];
  icon.tintColor = tint;
  icon.backgroundColor = [tint colorWithAlphaComponent:0.13];
  icon.contentMode = UIViewContentModeCenter;
  icon.layer.cornerRadius = size * 0.31;
  icon.layer.cornerCurve = kCACornerCurveContinuous;
  [NSLayoutConstraint activateConstraints:@[
    [icon.widthAnchor constraintEqualToConstant:size],
    [icon.heightAnchor constraintEqualToConstant:size],
  ]];
  return icon;
}

static UIButton *LBSettingsRow(NSString *title, NSString *subtitle, NSString *symbol,
                               UIColor *tint, BOOL disclosure, void (^action)(void)) {
  UILabel *name = LBSettingsLabel(title, [LBTheme rounded:16 weight:UIFontWeightSemibold],
                                 disclosure ? LBTheme.ink : tint);
  UIStackView *text = LBSettingsStack(@[ name ], 3);
  if (subtitle.length) {
    [text addArrangedSubview:LBSettingsLabel(subtitle, [LBTheme rounded:12 weight:UIFontWeightRegular], LBTheme.muted)];
  }
  UIStackView *layout = [[UIStackView alloc] initWithArrangedSubviews:@[ LBSettingsSymbol(symbol, tint, 32, 14), text ]];
  layout.alignment = UIStackViewAlignmentCenter;
  layout.spacing = 12;
  if (disclosure) {
    UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.forward"
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold]]];
    chevron.tintColor = LBTheme.muted;
    [chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [chevron setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [layout addArrangedSubview:chevron];
  }
  layout.translatesAutoresizingMaskIntoConstraints = NO;
  layout.userInteractionEnabled = NO;

  UIButton *row = [UIButton buttonWithType:UIButtonTypeCustom];
  row.accessibilityLabel = title;
  row.accessibilityValue = subtitle;
  row.layer.cornerRadius = 14;
  row.layer.cornerCurve = kCACornerCurveContinuous;
  [row addSubview:layout];
  [row addAction:[UIAction actionWithHandler:^(UIAction *item) { action(); }] forControlEvents:UIControlEventTouchUpInside];
  __weak UIButton *weakRow = row;
  row.configurationUpdateHandler = ^(UIButton *button) {
    weakRow.backgroundColor = button.highlighted ? LBTheme.accentSoft : UIColor.clearColor;
  };
  row.configuration = [UIButtonConfiguration plainButtonConfiguration];
  [NSLayoutConstraint activateConstraints:@[
    [row.heightAnchor constraintGreaterThanOrEqualToConstant:54],
    [layout.topAnchor constraintEqualToAnchor:row.topAnchor constant:9],
    [layout.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-9],
    [layout.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:14],
    [layout.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-16],
  ]];
  return row;
}

static UIView *LBSettingsGroup(NSString *title, NSArray<UIButton *> *rows) {
  UIStackView *body = LBSettingsStack(@[], 0);
  for (UIButton *row in rows) {
    if (body.arrangedSubviews.count) {
      UIView *line = [UIView new];
      line.backgroundColor = [LBTheme.muted colorWithAlphaComponent:0.20];
      UIView *separator = [UIView new];
      line.translatesAutoresizingMaskIntoConstraints = NO;
      [separator addSubview:line];
      [NSLayoutConstraint activateConstraints:@[
        [separator.heightAnchor constraintEqualToConstant:0.5],
        [line.topAnchor constraintEqualToAnchor:separator.topAnchor],
        [line.bottomAnchor constraintEqualToAnchor:separator.bottomAnchor],
        [line.leadingAnchor constraintEqualToAnchor:separator.leadingAnchor constant:58],
        [line.trailingAnchor constraintEqualToAnchor:separator.trailingAnchor constant:-14],
      ]];
      [body addArrangedSubview:separator];
    }
    [body addArrangedSubview:row];
  }
  UIView *panel = LBSettingsPanel(body, 3, NO);
  if (!title.length) return panel;
  UILabel *caption = LBSettingsLabel(title, [LBTheme rounded:13 weight:UIFontWeightSemibold], LBTheme.muted);
  caption.accessibilityTraits |= UIAccessibilityTraitHeader;
  UIStackView *heading = LBSettingsStack(@[ caption ], 0);
  heading.layoutMarginsRelativeArrangement = YES;
  heading.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 5, 0, 5);
  return LBSettingsStack(@[ heading, panel ], 7);
}

static UIButton *LBSettingsButton(NSString *title, NSString *symbol, BOOL prominent, void (^action)(void)) {
  UIButtonConfiguration *configuration = prominent ? [UIButtonConfiguration prominentGlassButtonConfiguration]
      : [UIButtonConfiguration glassButtonConfiguration];
  configuration.title = title;
  configuration.image = [UIImage systemImageNamed:symbol];
  configuration.imagePadding = 8;
  configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
  configuration.contentInsets = NSDirectionalEdgeInsetsMake(10, 16, 10, 16);
  if (prominent) configuration.baseBackgroundColor = LBTheme.accent;
  else configuration.baseForegroundColor = LBTheme.accent;
  UIButton *button = [UIButton buttonWithConfiguration:configuration primaryAction:[UIAction actionWithHandler:^(UIAction *item) { action(); }]];
  [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
  return button;
}

static NSString *LBSettingsAppearanceName(void) {
  switch (LBTheme.appearanceMode) {
    case LBAppearanceLight: return @"浅色";
    case LBAppearanceDark: return @"深色";
    default: return @"跟随系统";
  }
}

static NSString *LBSettingsTrim(NSString *text) {
  return [text ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

@implementation LBSettingsViewController {
  UIStackView *_content;
  UIButton *_signInButton;
  NSString *_message;
  BOOL _messageIsError, _signingIn;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.title = @"个人设置";
  self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                                                                                         target:self action:@selector(close)];
  self.navigationItem.rightBarButtonItem.accessibilityLabel = @"关闭个人设置";
  self.navigationItem.backButtonDisplayMode = UINavigationItemBackButtonDisplayModeMinimal;
  _content = LBSettingsContent(self);
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(authSessionDidChange:)
      name:LBAuthSessionDidChangeNotification object:LBAuthSession.shared];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(fontModeDidChange:)
      name:LBFontModeDidChange object:nil];
}

- (void)fontModeDidChange:(NSNotification *)notification {
  (void)notification;
  [self refreshStatus];
}

- (void)viewWillAppear:(BOOL)animated {
  [super viewWillAppear:animated];
  [self refreshStatus];
}

- (void)authSessionDidChange:(NSNotification *)notification {
  [self refreshStatus];
  if (LBSettingsOwnerActive()) return;
  UIViewController *presented = self.navigationController.presentedViewController ?: self.presentedViewController;
  if ([presented isKindOfClass:UINavigationController.class] &&
      [((UINavigationController *)presented).viewControllers.firstObject isKindOfClass:LBDevicesViewController.class]) {
    [presented dismissViewControllerAnimated:NO completion:nil];
  }
}

- (void)close {
  [self dismissViewControllerAnimated:YES completion:^{ [self restorePresentationFocus]; }];
}

- (void)restorePresentationFocus {
  UIBarButtonItem *anchor = LBVisibleSettingsAnchor(self.sourceController, self.sourceBarButtonItem);
  self.sourceController = nil;
  self.sourceBarButtonItem = nil;
  if (anchor && UIAccessibilityIsVoiceOverRunning()) {
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, anchor);
  }
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
  [self restorePresentationFocus];
}

- (void)presentationControllerDidAttemptToDismiss:(UIPresentationController *)presentationController {
  UIViewController *top = self.navigationController.topViewController;
  if ([top isKindOfClass:LBSettingsDetailViewController.class]) {
    [((LBSettingsDetailViewController *)top) confirmSheetDismissal];
  }
}

- (UIView *)profilePanel {
  LBAuthSession *auth = LBAuthSession.shared;
  BOOL active = LBSettingsOwnerActive();
  BOOL reauth = auth.reauthenticationRequired;
  NSString *title = active ? @"站长账号" : (reauth ? @"重新验证" : @"登录 longBlog");
  UILabel *name = LBSettingsLabel(title, [LBTheme rounded:24 weight:UIFontWeightBold], LBTheme.ink);
  name.accessibilityTraits |= UIAccessibilityTraitHeader;
  UIStackView *identityText = LBSettingsStack(@[ name ], 4);
  if (active) {
    NSString *identity = [NSString stringWithFormat:@"GitHub #%@", auth.subject ?: @"—"];
    [identityText addArrangedSubview:LBSettingsLabel(identity, [LBTheme rounded:14 weight:UIFontWeightMedium], LBTheme.muted)];
  }
  if (active && auth.repository.length) {
    [identityText addArrangedSubview:LBSettingsLabel(auth.repository, [LBTheme mono:11 weight:UIFontWeightRegular], LBTheme.muted)];
  }

  UIImageView *avatar = LBSettingsSymbol(active ? @"person.crop.circle.badge.checkmark" : @"person.crop.circle",
                                         LBTheme.muted, 58, 25);
  UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[ avatar, identityText ]];
  header.alignment = UIStackViewAlignmentCenter;
  header.spacing = 14;
  UIStackView *body = LBSettingsStack(@[ header ], 13);

  if (!active) {
    __weak typeof(self) weakSelf = self;
    _signInButton = LBSettingsButton(reauth ? @"重新验证 GitHub 身份" : @"使用 GitHub 统一登录",
        @"arrow.right.circle", YES, ^{ [weakSelf startUnifiedSignIn]; });
    [body addArrangedSubview:_signInButton];
    [self setSigningIn:_signingIn];
  } else {
    _signInButton = nil;
  }
  return LBSettingsPanel(body, 17, NO);
}

- (void)refreshStatus {
  if (!_content) return;
  for (UIView *view in _content.arrangedSubviews) [view removeFromSuperview];
  [_content addArrangedSubview:[self profilePanel]];
  if (_message.length) {
    [_content addArrangedSubview:LBSettingsLabel(_message, [LBTheme rounded:13 weight:UIFontWeightMedium],
        _messageIsError ? UIColor.systemRedColor : LBTheme.muted)];
  }

  __weak typeof(self) weakSelf = self;
  NSMutableArray<UIButton *> *aboutRows = [@[
    LBSettingsRow(@"关于 longBlog", nil, @"info.circle", LBTheme.accent, YES,
      ^{ [weakSelf openPage:LBSettingsPageAbout]; }),
  ] mutableCopy];
#if DEBUG
  [aboutRows addObject:LBSettingsRow(@"动画调试", nil, @"slider.horizontal.3", LBTheme.accent, NO,
      ^{ LBPresentMotionTuning(weakSelf); })];
#endif
  UIView *about = LBSettingsGroup(nil, aboutRows);
  if (!LBSettingsOwnerActive()) {
    if (![LBAuthSession.shared.gatewayOrigin isEqualToString:LBDefaultOwnerGatewayOrigin]) {
      [_content addArrangedSubview:LBSettingsGroup(nil, @[
        LBSettingsRow(@"管理网关", nil, @"network", LBTheme.accent, YES,
          ^{ [weakSelf openPage:LBSettingsPageGateway]; }),
      ])];
    }
    [_content addArrangedSubview:about];
    return;
  }

  [_content addArrangedSubview:LBSettingsGroup(@"账号", @[
    LBSettingsRow(@"已登录设备", @"查看和撤销设备会话", @"iphone", LBTheme.accent, YES,
      ^{ [weakSelf openDevicesPressed]; }),
    LBSettingsRow(@"连接状态", @"检查留言、说说及文章同步", @"checkmark.shield", UIColor.systemTealColor, YES,
      ^{ [weakSelf openPage:LBSettingsPageConnections]; }),
  ])];
  [_content addArrangedSubview:LBSettingsGroup(@"偏好", @[
    LBSettingsRow(@"外观", LBSettingsAppearanceName(), @"circle.lefthalf.filled", LBTheme.accent, YES,
      ^{ [weakSelf openPage:LBSettingsPageAppearance]; }),
    LBSettingsRow(@"iCloud 同步", LBDraftCloud.shared.statusTitle, @"icloud", LBTheme.accent, YES,
      ^{ [weakSelf openPage:LBSettingsPageDraftCloud]; }),
    LBSettingsRow(@"文章工作区", LBMdStore.shared.folderDisplayName, @"folder", UIColor.systemOrangeColor, YES,
      ^{ [weakSelf openPage:LBSettingsPageWorkspace]; }),
    LBSettingsRow(@"AI 写作助手", LBAI.shared.configured ? @"已配置" : @"未配置", @"sparkles", UIColor.systemIndigoColor, YES,
      ^{ [weakSelf openPage:LBSettingsPageAI]; }),
  ])];
  [_content addArrangedSubview:LBSettingsGroup(@"站点", @[
    LBSettingsRow(@"站点与证书监控", nil, @"globe", UIColor.systemTealColor, YES,
      ^{ [weakSelf openPage:LBSettingsPageMonitoring]; }),
    LBSettingsRow(@"管理网关", nil, @"network", LBTheme.accent, YES,
      ^{ [weakSelf openPage:LBSettingsPageGateway]; }),
  ])];
  [_content addArrangedSubview:LBSettingsGroup(@"LJH专属", @[
    LBSettingsRow(@"LJH专属", LBTheme.usesSystemFont ? @"系统默认字体已开启" : @"默认手稿字体",
      @"heart.fill", LBTheme.accent, YES,
      ^{ [weakSelf openPage:LBSettingsPageLJH]; }),
  ])];
  [_content addArrangedSubview:about];
  UIButton *signOut = LBSettingsRow(@"退出本机", nil, @"rectangle.portrait.and.arrow.right",
      UIColor.systemRedColor, NO, ^{ [weakSelf signOutPressed]; });
  [_content addArrangedSubview:LBSettingsGroup(nil, @[ signOut ])];
}

- (void)openPage:(LBSettingsPage)page {
  if (!LBSettingsOwnerActive() && page != LBSettingsPageGateway && page != LBSettingsPageAbout) return;
  [self.navigationController pushViewController:[[LBSettingsDetailViewController alloc] initWithPage:page] animated:YES];
}

- (void)setSigningIn:(BOOL)signingIn {
  _signingIn = signingIn;
  _signInButton.enabled = !signingIn;
  UIButtonConfiguration *configuration = _signInButton.configuration;
  configuration.showsActivityIndicator = signingIn;
  _signInButton.configuration = configuration;
}

- (void)startUnifiedSignIn {
  if (_signingIn || LBSettingsOwnerActive()) return;
  [self setSigningIn:YES];
  __weak typeof(self) weakSelf = self;
  [LBAuthSession.shared signInFromViewController:self completion:^(NSError *error) {
    typeof(self) self = weakSelf;
    if (!self) return;
    [self setSigningIn:NO];
    self->_message = error && error.code != LBAuthErrorCancelled ? error.localizedDescription : nil;
    self->_messageIsError = self->_message.length > 0;
    [self refreshStatus];
  }];
}

- (void)openDevicesPressed {
  if (!LBSettingsOwnerActive()) return;
  UINavigationController *navigation = [[LBNavigationController alloc] initWithRootViewController:[LBDevicesViewController new]];
  navigation.sheetPresentationController.detents = @[
    UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent,
  ];
  navigation.sheetPresentationController.prefersGrabberVisible = YES;
  LBPresentStagedSheet(self, navigation, nil);
}

- (void)signOutPressed {
  NSString *sessionID = LBAuthSession.shared.sessionID;
  if (!sessionID.length || !LBSettingsOwnerActive()) return;
  UIAlertController *prompt = [UIAlertController alertControllerWithTitle:@"退出当前设备？"
      message:@"本地文章、草稿和待发说说会保留。" preferredStyle:UIAlertControllerStyleAlert];
  [prompt addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
  __weak typeof(self) weakSelf = self;
  [prompt addAction:[UIAlertAction actionWithTitle:@"退出" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
    if (![sessionID isEqual:LBAuthSession.shared.sessionID]) return;
    [LBAuthSession.shared revokeDevice:sessionID completion:^(BOOL signedOutCurrent, NSError *error) {
      if (!signedOutCurrent && ![sessionID isEqual:LBAuthSession.shared.sessionID]) return;
      if (!signedOutCurrent) [LBAuthSession.shared signOutLocally];
      typeof(self) self = weakSelf;
      if (!self) return;
      self->_message = error ? @"已退出本机。服务器撤销未确认，可用另一台设备查看设备列表。" : nil;
      self->_messageIsError = NO;
      [self refreshStatus];
    }];
  }]];
  [self presentViewController:prompt animated:YES completion:nil];
}
@end

@implementation LBSettingsDetailViewController {
  LBSettingsPage _page;
#if LB_SWIFT_CORE
  LBPreferences *_preferences;
#endif
  UIStackView *_content;
  UILabel *_feedback;
  UITextField *_site, *_hosts, *_gateway, *_aiBase, *_aiModel, *_aiKey;
  UIButton *_action;
  UILabel *_cloudTitle, *_cloudDetail, *_cloudDate, *_cloudFolder;
  LBTransferProgressView *_cloudProgress;
  UIButton *_cloudFolderButton;
  UISwitch *_cloudSwitch;
  UISwitch *_ljhFontSwitch;
  UILabel *_ljhFontStateLabel;
  NSUInteger _requestGeneration;
  BOOL _dirty, _testing, _popGestureWasEnabled, _openedAsOwner, _changingGateway;
}

- (instancetype)initWithPage:(LBSettingsPage)page {
  if ((self = [super initWithNibName:nil bundle:nil])) {
    _page = page;
    _openedAsOwner = LBSettingsOwnerActive();
  }
  return self;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  __weak typeof(self) weakSelf = self;

  LBInstallLeftSwipeBack(self, ^BOOL{
    typeof(self) self = weakSelf;
    UINavigationController *navigation = self.navigationController;
    return self && navigation.topViewController == self && navigation.viewControllers.count > 1 &&
        !navigation.transitionCoordinator && !navigation.presentedViewController && !self.presentedViewController;
  }, ^{
    typeof(self) self = weakSelf;
    if (self && self->_dirty) [self backPressed];
    else [self.navigationController popViewControllerAnimated:LBShouldAnimate(YES)];
  });

  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(authSessionDidChange:)
      name:LBAuthSessionDidChangeNotification object:LBAuthSession.shared];
#if LB_SWIFT_CORE
  if (_page == LBSettingsPageAppearance || _page == LBSettingsPageLJH) {
    [self buildPreferencePage];
    return;
  }
#endif
  _content = LBSettingsContent(self);
  _feedback = LBSettingsLabel(nil, [LBTheme rounded:13 weight:UIFontWeightMedium], LBTheme.muted);
  _feedback.hidden = YES;
  _feedback.accessibilityTraits |= UIAccessibilityTraitUpdatesFrequently;

  switch (_page) {
    case LBSettingsPageAbout: {
      self.title = @"关于";
      NSBundle *bundle = NSBundle.mainBundle;
      UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"AppIcon320"]];
      icon.translatesAutoresizingMaskIntoConstraints = NO;
      icon.contentMode = UIViewContentModeScaleAspectFit;
      icon.layer.cornerRadius = 20; icon.layer.cornerCurve = kCACornerCurveContinuous; icon.clipsToBounds = YES;
      [icon.widthAnchor constraintEqualToConstant:86].active = YES;
      [icon.heightAnchor constraintEqualToConstant:86].active = YES;
      NSString *version = [NSString stringWithFormat:@"版本 %@ (%@)", [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"—",
                           [bundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"—"];
      UILabel *name = LBSettingsLabel(@"longBlog", [LBTheme rounded:26 weight:UIFontWeightBold], LBTheme.ink);
      UILabel *metadata = LBSettingsLabel(version, [LBTheme rounded:15 weight:UIFontWeightRegular], LBTheme.muted);
      UILabel *description = LBSettingsLabel(@"管理文章、说说与终端留言。", [LBTheme rounded:16 weight:UIFontWeightRegular], LBTheme.muted);
      description.textAlignment = NSTextAlignmentCenter;
      UIStackView *hero = LBSettingsStack(@[icon, name, metadata, description], 10);
      hero.alignment = UIStackViewAlignmentCenter;
      hero.layoutMargins = UIEdgeInsetsMake(32, 10, 28, 10); hero.layoutMarginsRelativeArrangement = YES;
      [_content addArrangedSubview:hero];
      NSString *repository = @"https://github.com/minlonghuo-lab/longBlog-iOS";
      [_content addArrangedSubview:LBSettingsGroup(@"链接", @[
        LBSettingsRow(@"GitHub 仓库", nil, @"link", LBTheme.accent, YES, ^{
          [UIApplication.sharedApplication openURL:[NSURL URLWithString:repository] options:@{} completionHandler:nil];
        }),
        LBSettingsRow(@"报告问题", nil, @"exclamationmark.bubble", LBTheme.accent, YES, ^{
          [UIApplication.sharedApplication openURL:[NSURL URLWithString:[repository stringByAppendingString:@"/issues"]] options:@{} completionHandler:nil];
        })
      ])];
      break;
    }
    case LBSettingsPageAppearance: {
      self.title = @"外观";
      UISegmentedControl *control = [[UISegmentedControl alloc] initWithItems:@[ @"浅色", @"深色", @"跟随系统" ]];
      control.selectedSegmentIndex = LBTheme.appearanceMode == LBAppearanceLight ? 0 :
          (LBTheme.appearanceMode == LBAppearanceDark ? 1 : 2);
      control.accessibilityLabel = @"外观模式";
      [control addTarget:self action:@selector(appearanceChanged:) forControlEvents:UIControlEventValueChanged];
      [control.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
      [_content addArrangedSubview:LBSettingsPanel(control, 16, NO)];
      break;
    }
    case LBSettingsPageDraftCloud: {
      [self buildDraftCloudPage];
      break;
    }
    case LBSettingsPageWorkspace: {
      self.title = @"文章工作区";
      UILabel *folder = LBSettingsLabel(@"本机 · Documents/Posts", [LBTheme rounded:17 weight:UIFontWeightSemibold], LBTheme.ink);
      [_content addArrangedSubview:LBSettingsPanel(folder, 16, NO)];
      NSString *message = LBMdStore.shared.workspaceImportNotice;
      if (message.length) {
        [_content addArrangedSubview:LBSettingsLabel(message, [LBTheme rounded:13 weight:UIFontWeightRegular], LBTheme.muted)];
      }
      break;
    }
    case LBSettingsPageAI: {
      self.title = @"AI 写作助手";
      _aiBase = [self field:@"https://api.openai.com/v1" value:LBAI.shared.baseURL secure:NO url:YES];
      _aiModel = [self field:@"模型名称" value:LBAI.shared.model secure:NO url:NO];
      _aiKey = [self field:@"API Key" value:LBAI.shared.apiKey secure:YES url:NO];
      [self addForm:@[ @"API 地址", @"模型", @"API Key" ] fields:@[ _aiBase, _aiModel, _aiKey ]];
      _action = LBSettingsButton(@"测试模型", @"bolt", NO, ^{ [weakSelf testAI]; });
      [_content addArrangedSubview:_action];
      break;
    }
    case LBSettingsPageMonitoring: {
      self.title = @"站点与证书监控";
      _site = [self field:@"https://example.com" value:LBStore.siteURL secure:NO url:YES];
      _hosts = [self field:@"example.com, www.example.com"
          value:[LBStore.certHosts componentsJoinedByString:@", "] secure:NO url:NO];
      [self addForm:@[ @"公开站点地址", @"证书监控域名" ] fields:@[ _site, _hosts ]];
      [_content addArrangedSubview:LBSettingsLabel(@"多个域名用英文逗号分隔。",
          [LBTheme rounded:13 weight:UIFontWeightRegular], LBTheme.muted)];
      break;
    }
    case LBSettingsPageGateway: {
      self.title = @"管理网关";
      _gateway = [self field:LBDefaultOwnerGatewayOrigin value:LBAuthSession.shared.gatewayOrigin secure:NO url:YES];
      [self addForm:@[ @"管理网关地址" ] fields:@[ _gateway ]];
      [_content addArrangedSubview:LBSettingsLabel(@"修改地址后需要重新登录 GitHub。",
          [LBTheme rounded:13 weight:UIFontWeightRegular], LBTheme.muted)];
      break;
    }
    case LBSettingsPageConnections: {
      self.title = @"连接状态";
      _action = LBSettingsButton(@"检查并同步", @"arrow.clockwise", YES,
          ^{ [weakSelf runConnectionCheck]; });
      [_content addArrangedSubview:_action];
      break;
    }
    case LBSettingsPageLJH: {
      [self buildLJHPage];
      break;
    }
  }
  [_content addArrangedSubview:_feedback];
}

#if LB_SWIFT_CORE
- (void)buildPreferencePage {
  BOOL fontPage = _page == LBSettingsPageLJH;
  self.title = fontPage ? @"LJH专属" : @"外观";
  self.view.backgroundColor = LBTheme.paper;
  __weak typeof(self) weakSelf = self;
  _preferences = [[LBPreferences alloc] initWithFontPage:fontPage accent:LBTheme.accent
      surface:LBTheme.surface ink:LBTheme.ink muted:LBTheme.muted onAppearance:^(NSInteger value) {
    typeof(self) owner = weakSelf;
    if (!owner || owner.navigationController.topViewController != owner || !LBSettingsOwnerActive()) return;
    [LBTheme setAppearanceMode:(LBAppearanceMode)value];
  } onFont:^(BOOL enabled) {
    typeof(self) owner = weakSelf;
    if (!owner || owner.navigationController.topViewController != owner || !LBSettingsOwnerActive()) return;
    if (LBShouldAnimate(YES)) [[UISelectionFeedbackGenerator new] selectionChanged];
    [LBTheme setUsesSystemFont:enabled];
  }];

  // LBTheme owns persistence and updates every window, including WebKit readers.
  for (NSString *name in @[LBAppearanceDidChange, LBFontModeDidChange]) {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshPreferences:)
        name:name object:nil];
  }
  [self refreshPreferences:nil];
  UIViewController *host = _preferences.controller;
  [self addChildViewController:host];
  host.view.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:host.view];
  [NSLayoutConstraint activateConstraints:@[
    [host.view.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
    [host.view.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    [host.view.topAnchor constraintEqualToAnchor:self.view.topAnchor],
    [host.view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
  ]];
  [host didMoveToParentViewController:self];
}

- (void)refreshPreferences:(NSNotification *)notification {
  [_preferences updateAppearance:LBTheme.appearanceMode systemFont:LBTheme.usesSystemFont];
}
#endif

- (void)buildDraftCloudPage {
  self.title = @"iCloud 同步";
  UIImageSymbolConfiguration *configuration = [UIImageSymbolConfiguration configurationWithPointSize:28 weight:UIImageSymbolWeightRegular];
  NSMutableArray *icons = [NSMutableArray array];
  for (NSString *symbol in @[ @"iphone", @"icloud.fill", @"laptopcomputer" ]) {
    UIImageView *image = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol withConfiguration:configuration]];
    image.tintColor = [symbol isEqual:@"icloud.fill"] ? LBTheme.accent : LBTheme.muted;
    image.contentMode = UIViewContentModeScaleAspectFit;
    [image.widthAnchor constraintEqualToConstant:46].active = YES;
    [image.heightAnchor constraintEqualToConstant:48].active = YES;
    [icons addObject:image];
  }
  UIStackView *devices = [[UIStackView alloc] initWithArrangedSubviews:icons];
  devices.alignment = UIStackViewAlignmentCenter;
  devices.spacing = 15;
  devices.isAccessibilityElement = NO;
  UIView *hero = [UIView new];
  devices.translatesAutoresizingMaskIntoConstraints = NO;
  [hero addSubview:devices];
  [NSLayoutConstraint activateConstraints:@[
    [devices.centerXAnchor constraintEqualToAnchor:hero.centerXAnchor],
    [devices.topAnchor constraintEqualToAnchor:hero.topAnchor constant:4],
    [devices.bottomAnchor constraintEqualToAnchor:hero.bottomAnchor constant:-4],
  ]];

  _cloudTitle = LBSettingsLabel(nil, [LBTheme rounded:23 weight:UIFontWeightSemibold], LBTheme.ink);
  _cloudDetail = LBSettingsLabel(nil, [LBTheme rounded:15 weight:UIFontWeightRegular], LBTheme.muted);
  _cloudDate = LBSettingsLabel(nil, [LBTheme rounded:13 weight:UIFontWeightRegular], LBTheme.muted);
  for (UILabel *label in @[ _cloudTitle, _cloudDetail, _cloudDate ]) {
    label.textAlignment = NSTextAlignmentCenter;
    label.lineBreakMode = NSLineBreakByWordWrapping;
  }
  [_content addArrangedSubview:LBSettingsPanel(LBSettingsStack(@[hero, _cloudTitle, _cloudDetail, _cloudDate], 8), 18, NO)];

  UILabel *label = LBSettingsLabel(@"同步文章草稿", [LBTheme rounded:16 weight:UIFontWeightSemibold], LBTheme.ink);
  UILabel *scope = LBSettingsLabel(@"自动同步已保存的正文与草稿附件。", [LBTheme rounded:13 weight:UIFontWeightRegular], LBTheme.muted);
  scope.lineBreakMode = NSLineBreakByWordWrapping;
  _cloudSwitch = [UISwitch new];
  _cloudSwitch.onTintColor = LBTheme.accent;
  _cloudSwitch.accessibilityLabel = @"同步文章草稿";
  [_cloudSwitch addTarget:self action:@selector(draftCloudToggled:) forControlEvents:UIControlEventValueChanged];
  UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[label, _cloudSwitch]];
  row.alignment = UIStackViewAlignmentCenter;
  row.spacing = 14;
  [_cloudSwitch setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
  UILabel *folderLabel = LBSettingsLabel(@"同步文件夹", [LBTheme rounded:16 weight:UIFontWeightSemibold], LBTheme.ink);
  _cloudFolder = LBSettingsLabel(nil, [LBTheme rounded:13 weight:UIFontWeightRegular], LBTheme.muted);
  _cloudFolder.lineBreakMode = NSLineBreakByWordWrapping;
  __weak typeof(self) weakSelf = self;
  _cloudFolderButton = LBSettingsButton(@"选择文件夹", @"folder", NO, ^{ [weakSelf chooseDraftCloudFolder]; });
  [_content addArrangedSubview:LBSettingsPanel(LBSettingsStack(@[folderLabel, _cloudFolder, _cloudFolderButton], 8), 16, NO)];
  [_content addArrangedSubview:LBSettingsPanel(LBSettingsStack(@[row, scope], 6), 16, NO)];

  _cloudProgress = [LBTransferProgressView new];
  _cloudProgress.hidden = YES;
  [_content addArrangedSubview:_cloudProgress];
  _action = LBSettingsButton(@"立即同步", @"arrow.clockwise", YES, ^{ [LBDraftCloud.shared requestSync]; });
  [_content addArrangedSubview:_action];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshDraftCloud:)
      name:LBDraftCloudDidChange object:LBDraftCloud.shared];
  [self refreshDraftCloud:nil];
}

- (void)chooseDraftCloudFolder {
  UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
      initForOpeningContentTypes:@[UTTypeFolder] asCopy:NO];
  picker.delegate = self;
  picker.allowsMultipleSelection = NO;
  [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
  NSURL *folder = urls.firstObject;
  if (!folder || _page != LBSettingsPageDraftCloud || !LBSettingsOwnerActive()) return;
  NSError *error = nil;
  if ([LBDraftCloud.shared selectFolder:folder error:&error]) {
    _feedback.hidden = YES;
  } else {
    _feedback.text = error.localizedDescription;
    _feedback.hidden = NO;
  }
}

- (void)draftCloudToggled:(UISwitch *)sender {
  LBDraftCloud.shared.enabled = sender.isOn;
}

- (void)refreshDraftCloud:(NSNotification *)notification {
  LBDraftCloud *cloud = LBDraftCloud.shared;
  _cloudTitle.text = cloud.statusTitle;
  _cloudProgress.hidden = !cloud.syncing;
  [_cloudProgress setCompleted:cloud.inspectedDrafts total:cloud.totalDrafts];
  _cloudDetail.text = cloud.folderName ? cloud.statusDetail : @"iPhone 和 Mac 请选同一个文件夹。";
  if (cloud.syncing && cloud.totalDrafts) {
    _cloudDetail.text = [_cloudDetail.text stringByAppendingFormat:@" · 已核对 %lu/%lu", (unsigned long)cloud.inspectedDrafts, (unsigned long)cloud.totalDrafts];
  }
  _cloudDate.hidden = cloud.lastSync == nil;
  if (cloud.lastSync) {
    NSString *date = [NSDateFormatter localizedStringFromDate:cloud.lastSync dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle];
    _cloudDate.text = [@"上次同步 · " stringByAppendingString:date];
  }
  _cloudFolder.text = cloud.folderName ?: @"从 iCloud Drive 选一个专用文件夹。";
  UIButtonConfiguration *folderConfig = _cloudFolderButton.configuration;
  folderConfig.title = cloud.folderName ? @"更换文件夹" : @"选择文件夹";
  _cloudFolderButton.configuration = folderConfig;
  _cloudSwitch.enabled = cloud.folderName != nil;
  _cloudSwitch.on = cloud.enabled;
  _action.enabled = cloud.enabled && !cloud.syncing;
  UIButtonConfiguration *config = _action.configuration;
  config.showsActivityIndicator = cloud.syncing;
  _action.configuration = config;
}

- (void)buildLJHPage {
  self.title = @"LJH专属";

  UIImageView *badge = LBSettingsSymbol(@"heart.fill", LBTheme.accent, 54, 24);
  UILabel *heroTitle = LBSettingsLabel(@"LJH 专属空间", [LBTheme rounded:22 weight:UIFontWeightBold], LBTheme.ink);
  UILabel *heroSubtitle = LBSettingsLabel(@"为最特别的人准备的专属定制设置。", [LBTheme rounded:14 weight:UIFontWeightRegular], LBTheme.muted);
  heroTitle.textAlignment = NSTextAlignmentCenter;
  heroSubtitle.textAlignment = NSTextAlignmentCenter;
  UIStackView *heroStack = LBSettingsStack(@[ badge, heroTitle, heroSubtitle ], 8);
  heroStack.alignment = UIStackViewAlignmentCenter;
  [_content addArrangedSubview:LBSettingsPanel(heroStack, 20, YES)];

  UILabel *titleLabel = LBSettingsLabel(@"使用系统默认字体", [LBTheme rounded:16 weight:UIFontWeightSemibold], LBTheme.ink);
  _ljhFontStateLabel = LBSettingsLabel(LBTheme.usesSystemFont ? @"当前：系统默认字体" : @"当前：手稿字体",
      [LBTheme rounded:12 weight:UIFontWeightMedium], LBTheme.accent);
  UIStackView *titleStack = LBSettingsStack(@[ titleLabel, _ljhFontStateLabel ], 3);

  _ljhFontSwitch = [UISwitch new];
  _ljhFontSwitch.onTintColor = LBTheme.accent;
  _ljhFontSwitch.on = LBTheme.usesSystemFont;
  _ljhFontSwitch.accessibilityLabel = @"使用系统默认字体";
  [_ljhFontSwitch addTarget:self action:@selector(ljhSystemFontToggled:) forControlEvents:UIControlEventValueChanged];
  [_ljhFontSwitch setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

  UIStackView *toggleRow = [[UIStackView alloc] initWithArrangedSubviews:@[ titleStack, _ljhFontSwitch ]];
  toggleRow.alignment = UIStackViewAlignmentCenter;
  toggleRow.spacing = 14;

  UILabel *desc = LBSettingsLabel(@"开启后，应用内所有界面、文章正文与说说排版均切换为清爽的系统默认字体；退出并重新进入应用后依然保持。",
      [LBTheme rounded:13 weight:UIFontWeightRegular], LBTheme.muted);
  desc.lineBreakMode = NSLineBreakByWordWrapping;

  [_content addArrangedSubview:LBSettingsPanel(LBSettingsStack(@[ toggleRow, desc ], 10), 16, NO)];

  UILabel *previewHeading = LBSettingsLabel(@"字体实时预览", [LBTheme rounded:13 weight:UIFontWeightSemibold], LBTheme.muted);
  UILabel *previewBody = LBSettingsLabel(@"你好，愿每一次打开这里的阅读都舒心顺眼。",
      [LBTheme wenkai:16 weight:UIFontWeightRegular], LBTheme.ink);
  [_content addArrangedSubview:LBSettingsPanel(LBSettingsStack(@[ previewHeading, previewBody ], 8), 16, NO)];
}

- (void)ljhSystemFontToggled:(UISwitch *)sender {
  if (!LBSettingsOwnerActive()) return;
  if (LBShouldAnimate(YES)) {
    UISelectionFeedbackGenerator *feedback = [UISelectionFeedbackGenerator new];
    [feedback selectionChanged];
  }
  [LBTheme setUsesSystemFont:sender.isOn];
  _ljhFontStateLabel.text = sender.isOn ? @"当前：系统默认字体" : @"当前：手稿字体";
}

- (void)viewWillDisappear:(BOOL)animated {
  [super viewWillDisappear:animated];
  if (self.isMovingFromParentViewController || self.navigationController.isBeingDismissed) {
    _requestGeneration++;
    [self setDirty:NO];
  }
}

- (void)authSessionDidChange:(NSNotification *)notification {
  if (LBSettingsOwnerActive() || self.navigationController.topViewController != self) return;
  if (_page == LBSettingsPageAbout || (_page == LBSettingsPageGateway && (!_openedAsOwner || _changingGateway))) return;
  _requestGeneration++;
  [self setDirty:NO];
  [self.view endEditing:YES];
  _content.hidden = YES;
#if LB_SWIFT_CORE
  _preferences.controller.view.hidden = YES;
#endif
  if (self.presentedViewController) [self.presentedViewController dismissViewControllerAnimated:NO completion:nil];
  [self.navigationController popToRootViewControllerAnimated:NO];
}

- (UITextField *)field:(NSString *)placeholder value:(NSString *)value secure:(BOOL)secure url:(BOOL)url {
  UITextField *field = [UITextField new];
  field.placeholder = placeholder;
  field.text = value;
  field.font = [UIFontMetrics.defaultMetrics scaledFontForFont:[LBTheme mono:14 weight:UIFontWeightRegular]];
  field.adjustsFontForContentSizeCategory = YES;
  field.textColor = LBTheme.ink;
  field.tintColor = LBTheme.accent;
  field.secureTextEntry = secure;
  if (secure) {
    field.textContentType = UITextContentTypePassword;
    UIButton *reveal = [UIButton buttonWithType:UIButtonTypeSystem];
    reveal.frame = CGRectMake(0, 0, 44, 44);
    reveal.tintColor = LBTheme.muted;
    [reveal setImage:[UIImage systemImageNamed:@"eye"] forState:UIControlStateNormal];
    reveal.accessibilityLabel = @"显示密钥";
    __weak UITextField *weakField = field;
    __weak UIButton *weakReveal = reveal;
    [reveal addAction:[UIAction actionWithHandler:^(UIAction *action) {
      UITextField *field = weakField;
      UIButton *button = weakReveal;
      field.secureTextEntry = !field.secureTextEntry;
      [button setImage:[UIImage systemImageNamed:field.secureTextEntry ? @"eye" : @"eye.slash"] forState:UIControlStateNormal];
      button.accessibilityLabel = field.secureTextEntry ? @"显示密钥" : @"隐藏密钥";
    }] forControlEvents:UIControlEventTouchUpInside];
    field.rightView = reveal;
    field.rightViewMode = UITextFieldViewModeAlways;
  }
  field.keyboardType = url ? UIKeyboardTypeURL : UIKeyboardTypeDefault;
  field.autocapitalizationType = UITextAutocapitalizationTypeNone;
  field.autocorrectionType = UITextAutocorrectionTypeNo;
  field.spellCheckingType = UITextSpellCheckingTypeNo;
  field.returnKeyType = UIReturnKeyDone;
  field.clearButtonMode = secure ? UITextFieldViewModeNever : UITextFieldViewModeWhileEditing;
  field.backgroundColor = UIColor.tertiarySystemFillColor;
  field.layer.cornerRadius = 10;
  field.layer.cornerCurve = kCACornerCurveContinuous;
  field.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 1)];
  field.leftViewMode = UITextFieldViewModeAlways;
  field.delegate = self;
  [field addTarget:self action:@selector(fieldEdited:) forControlEvents:UIControlEventEditingChanged];
  [field.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
  return field;
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
  [textField resignFirstResponder];
  return YES;
}

- (void)addForm:(NSArray<NSString *> *)labels fields:(NSArray<UITextField *> *)fields {
  UIStackView *form = LBSettingsStack(@[], 16);
  [fields enumerateObjectsUsingBlock:^(UITextField *field, NSUInteger index, BOOL *stop) {
    NSString *title = labels[index];
    field.accessibilityLabel = title;
    UILabel *label = LBSettingsLabel(title, [LBTheme rounded:13 weight:UIFontWeightMedium], LBTheme.muted);
    [form addArrangedSubview:LBSettingsStack(@[ label, field ], 6)];
  }];
  [_content addArrangedSubview:LBSettingsPanel(form, 16, NO)];
  self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"保存"
      style:UIBarButtonItemStyleProminent target:self action:@selector(save)];
  self.navigationItem.rightBarButtonItem.enabled = NO;
}

- (void)fieldEdited:(UITextField *)field {
  _requestGeneration++;
  [self setTesting:NO];
  [self setDirty:YES];
  [self show:nil error:NO];
}

- (void)setDirty:(BOOL)dirty {
  if (_dirty == dirty) return;
  _dirty = dirty;
  self.navigationController.modalInPresentation = dirty;
  UIGestureRecognizer *popGesture = self.navigationController.interactivePopGestureRecognizer;
  if (dirty) {
    _popGestureWasEnabled = popGesture.enabled;
    popGesture.enabled = NO;
    UIBarButtonItem *back = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"chevron.backward"]
        style:UIBarButtonItemStylePlain target:self action:@selector(backPressed)];
    back.accessibilityLabel = @"返回";
    self.navigationItem.leftBarButtonItem = back;
  } else {
    popGesture.enabled = _popGestureWasEnabled;
    self.navigationItem.leftBarButtonItem = nil;
  }
  self.navigationItem.rightBarButtonItem.enabled = dirty;
}

- (void)backPressed {
  [self confirmDiscardAndDismissSheet:NO];
}

- (void)confirmSheetDismissal {
  if (_dirty) [self confirmDiscardAndDismissSheet:YES];
}

- (void)confirmDiscardAndDismissSheet:(BOOL)dismissSheet {
  if (self.presentedViewController) return;
  [self.view endEditing:YES];
  UIAlertController *prompt = [UIAlertController alertControllerWithTitle:@"放弃未保存的修改？"
      message:nil preferredStyle:UIAlertControllerStyleAlert];
  [prompt addAction:[UIAlertAction actionWithTitle:@"继续编辑" style:UIAlertActionStyleCancel handler:nil]];
  __weak typeof(self) weakSelf = self;
  [prompt addAction:[UIAlertAction actionWithTitle:@"放弃" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
    typeof(self) self = weakSelf;
    if (!self) return;
    [self setDirty:NO];
    if (dismissSheet) {
      LBSettingsViewController *settings = (LBSettingsViewController *)self.navigationController.viewControllers.firstObject;
      [settings close];
    } else {
      [self.navigationController popViewControllerAnimated:YES];
    }
  }]];
  [self presentViewController:prompt animated:YES completion:nil];
}

- (void)setTesting:(BOOL)testing {
  _testing = testing;
  _action.enabled = !testing;
  UIButtonConfiguration *configuration = _action.configuration;
  configuration.showsActivityIndicator = testing;
  _action.configuration = configuration;
}

- (void)show:(NSString *)message error:(BOOL)error {
  _feedback.text = message;
  _feedback.textColor = error ? UIColor.systemRedColor : LBTheme.muted;
  _feedback.hidden = message.length == 0;
}

- (void)appearanceChanged:(UISegmentedControl *)control {
  if (!LBSettingsOwnerActive()) return;
  LBAppearanceMode mode = control.selectedSegmentIndex == 0 ? LBAppearanceLight :
      (control.selectedSegmentIndex == 1 ? LBAppearanceDark : LBAppearanceSystem);
  [LBTheme setAppearanceMode:mode];
}

- (void)save {
  if (!_dirty || (_page != LBSettingsPageGateway && !LBSettingsOwnerActive())) return;
  [self.view endEditing:YES];
  if (_page == LBSettingsPageAI) [self saveAI];
  else if (_page == LBSettingsPageMonitoring) [self saveMonitoring];
  else if (_page == LBSettingsPageGateway) [self saveGateway];
}

- (void)saveAI {
  NSString *base = LBSettingsTrim(_aiBase.text);
  NSString *model = LBSettingsTrim(_aiModel.text);
  NSString *key = LBSettingsTrim(_aiKey.text);
  if (base.length && ![LBAI endpointForBase:base]) {
    [self show:@"AI 接口地址必须是 HTTPS 链接" error:YES];
    return;
  }
  if (key.length && [key rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound) {
    [self show:@"AI 密钥不能包含空格" error:YES];
    return;
  }
  LBAI.shared.apiKey = key;
  if (![LBAI.shared.apiKey ?: @"" isEqualToString:key]) {
    [self show:@"钥匙串保存 AI 密钥失败" error:YES];
    return;
  }
  LBAI.shared.baseURL = base;
  LBAI.shared.model = model;
  [self setDirty:NO];
  [self show:@"已保存" error:NO];
}

- (void)testAI {
  if (_testing || !LBSettingsOwnerActive()) return;
  if (_dirty) { [self show:@"先保存修改，再测试连接。" error:NO]; return; }
  if (!LBAI.shared.configured) { [self show:@"请填写 API 地址、模型和密钥。" error:NO]; return; }
  [self setTesting:YES];
  [self show:@"正在测试模型…" error:NO];
  NSUInteger generation = ++_requestGeneration;
  __weak typeof(self) weakSelf = self;
  [LBAI.shared streamSystem:@"Reply with OK." prompt:@"ping" maxTokens:1 onDelta:^(NSString *text) {} done:^(NSString *text, NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      typeof(self) self = weakSelf;
      if (!self || generation != self->_requestGeneration || !LBSettingsOwnerActive()) return;
      [self setTesting:NO];
      [self show:error.localizedDescription ?: @"模型连接正常" error:error != nil];
    });
  }];
}

- (void)saveMonitoring {
  NSString *site = LBSettingsTrim(_site.text);
  NSURLComponents *components = [NSURLComponents componentsWithString:site];
  if (![components.scheme.lowercaseString isEqualToString:@"https"] || !components.host.length ||
      components.user != nil || components.password != nil) {
    [self show:@"公开站点地址必须是 HTTPS 链接" error:YES];
    return;
  }
  for (NSString *part in [_hosts.text componentsSeparatedByString:@","]) {
    NSString *host = LBSettingsTrim(part);
    if (!host.length) continue;
    if (host.length > 253 || [host rangeOfString:@"^[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?$"
                                         options:NSRegularExpressionSearch].location == NSNotFound) {
      [self show:@"证书监控请只填域名，不带协议、端口或路径" error:YES];
      return;
    }
  }
  LBStore.siteURL = site;
  LBStore.certHosts = _hosts.text;
  [LBSiteData.shared resetConnection];
  [LBSiteData.shared refreshAll:nil];
  [self setDirty:NO];
  [self show:@"已保存" error:NO];
}

- (void)saveGateway {
  NSString *origin = [LBAuthSession normalizeHTTPSOrigin:LBSettingsTrim(_gateway.text)];
  if (!origin) { [self show:@"请输入 HTTPS 根地址，不带路径、参数或账号密码。" error:YES]; return; }
  if ([origin isEqualToString:LBAuthSession.shared.gatewayOrigin]) {
    _gateway.text = origin;
    [self setDirty:NO];
    return;
  }
  if (!LBAuthSession.shared.signedIn) {
    [self changeGatewayTo:origin];
    return;
  }
  UIAlertController *prompt = [UIAlertController alertControllerWithTitle:@"切换管理网关？"
      message:@"切换后会退出当前设备并锁定旧站点的私有缓存。" preferredStyle:UIAlertControllerStyleAlert];
  [prompt addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
  __weak typeof(self) weakSelf = self;
  [prompt addAction:[UIAlertAction actionWithTitle:@"切换网关" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
    [weakSelf changeGatewayTo:origin];
  }]];
  [self presentViewController:prompt animated:YES completion:nil];
}

- (void)changeGatewayTo:(NSString *)origin {
  NSError *error = nil;
  _changingGateway = YES;
  BOOL changed = [LBAuthSession.shared updateGatewayOrigin:origin error:&error];
  _changingGateway = NO;
  if (!changed) {
    [self show:error.localizedDescription ?: @"切换网关失败" error:YES];
    return;
  }
  [self setDirty:NO];
  [self.navigationController popToRootViewControllerAnimated:YES];
}

- (void)runConnectionCheck {
  if (_testing || !LBSettingsOwnerActive()) return;
  NSUInteger generation = ++_requestGeneration;
  NSUInteger identityEra = LBAuthSession.shared.identityEra;
  [self setTesting:YES];
  [self show:@"正在检查连接…" error:NO];

  NSMutableDictionary<NSString *, NSString *> *result = [NSMutableDictionary dictionary];
  dispatch_group_t group = dispatch_group_create();
  void (^addResult)(NSString *, BOOL) = ^(NSString *name, BOOL connected) {
    dispatch_async(dispatch_get_main_queue(), ^{
      result[name] = [NSString stringWithFormat:@"%@  %@", connected ? @"✓" : @"✕", name];
      dispatch_group_leave(group);
    });
  };

  dispatch_group_enter(group);
  [LBAuthSession.shared refreshProfileWithCompletion:^(NSDictionary *profile, NSError *error) {
    addResult(@"站长网关", profile != nil && error == nil);
  }];
  if ([LBAuthSession.shared hasCapability:@"chat.owner"]) {
    dispatch_group_enter(group);
    [LBSync.shared refresh:^(BOOL fresh) {
      addResult(@"终端留言", LBSync.shared.lastError == nil);
    }];
  }
  if ([LBAuthSession.shared hasCapability:@"memos.owner"]) {
    dispatch_group_enter(group);
    [LBMemosClient.shared validate:^(NSDictionary *user, NSError *error) {
      addResult(@"说说", user != nil && error == nil);
    }];
  }
  if ([LBAuthSession.shared hasCapability:@"github.publish"]) {
    dispatch_group_enter(group);
    [LBMdStore.shared syncFromGitHub:^(NSError *error) {
      addResult(@"文章仓库", error == nil);
    }];
  }

  __weak typeof(self) weakSelf = self;
  dispatch_group_notify(group, dispatch_get_main_queue(), ^{
    typeof(self) self = weakSelf;
    if (!self || generation != self->_requestGeneration || identityEra != LBAuthSession.shared.identityEra) return;
    [self setTesting:NO];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    BOOL failed = NO;
    for (NSString *name in @[ @"站长网关", @"终端留言", @"说说", @"文章仓库" ]) {
      NSString *value = result[name];
      if (!value.length) continue;
      [lines addObject:value];
      if ([value hasPrefix:@"✕"]) failed = YES;
    }
    [self show:[lines componentsJoinedByString:@"\n"] error:failed];
  });
}
@end
