#import "LB.h"
#import "LBAuth.h"
#import "LBMdStore.h"
#import "LBMemos.h"
#import "LBNavigationController.h"
#import "LBAI.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface LBSettingsViewController () <UITextFieldDelegate, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate>
@end

void LBPresentSettings(UIViewController *from) {
  UIViewController *top = from;
  while (top.presentedViewController) top = top.presentedViewController;
  LBSettingsViewController *settings = [LBSettingsViewController new];
  UINavigationController *n = [[LBNavigationController alloc] initWithRootViewController:settings];
  n.presentationController.delegate = settings;
  n.sheetPresentationController.detents = @[ UISheetPresentationControllerDetent.largeDetent ];
  n.sheetPresentationController.prefersGrabberVisible = YES;
  [top presentViewController:n animated:YES completion:nil];
}

@implementation LBSettingsViewController {
  UITextField *_gatewayField;
  UITextField *_key, *_base, *_gh, *_repo, *_site, *_hosts, *_memosBase, *_memosToken, *_aiBase, *_aiModel, *_aiKey;
  UILabel *_folderLabel;
  UILabel *_result;
  UIView *_resultCard;

  UILabel *_unifiedStatus, *_githubStatus, *_workspaceStatus, *_memosStatus, *_chatStatus, *_aiStatus, *_compatStatus;
  UIView *_authSignedOutBox, *_authSignedInBox, *_reauthBox, *_migrationBox;
  UILabel *_ownerIdentityTitle, *_ownerIdentityMeta, *_migrationLabel;
  UILabel *_capPublishChip, *_capMemosChip, *_capChatChip;
  UIButton *_signInButton, *_reauthButton;

  UISwitch *_legacySwitch;
  UIView *_advancedCard, *_gatewaySection, *_legacyGithubCard, *_legacyMemosCard, *_legacyChatCard;

  UISegmentedControl *_appearanceControl;
  UIButton *_test;
  NSUInteger _saveGeneration;
  BOOL _testing, _signingIn, _unsavedEdits;
}

static UIVisualEffectView *card(UIView *content) {
  UIVisualEffectView *g = [LBTheme glassWithTint:[LBTheme.surface colorWithAlphaComponent:0.3] interactive:NO];
  g.cornerConfiguration = [UICornerConfiguration configurationWithUniformRadius:[UICornerRadius fixedRadius:24]];
  content.translatesAutoresizingMaskIntoConstraints = NO;
  [g.contentView addSubview:content];
  [NSLayoutConstraint activateConstraints:@[
    [content.topAnchor constraintEqualToAnchor:g.contentView.topAnchor constant:16],
    [content.bottomAnchor constraintEqualToAnchor:g.contentView.bottomAnchor constant:-16],
    [content.leadingAnchor constraintEqualToAnchor:g.contentView.leadingAnchor constant:18],
    [content.trailingAnchor constraintEqualToAnchor:g.contentView.trailingAnchor constant:-18],
  ]];
  return g;
}

static UILabel *label(NSString *t, UIFont *f, UIColor *c) {
  UILabel *l = [UILabel new];
  l.text = t; l.font = f; l.textColor = c; l.numberOfLines = 0;
  return l;
}

static UILabel *heading(NSString *t) { return label(t, [LBTheme rounded:12 weight:UIFontWeightSemibold], LBTheme.muted); }
static UILabel *help(NSString *t) { return label(t, [LBTheme wenkai:12 weight:UIFontWeightRegular], LBTheme.muted); }

static UIStackView *vstack(NSArray *views) {
  UIStackView *s = [[UIStackView alloc] initWithArrangedSubviews:views];
  s.axis = UILayoutConstraintAxisVertical;
  s.spacing = 6;
  for (UIView *v in views) if ([v isKindOfClass:UITextField.class]) [s setCustomSpacing:4 afterView:v];
  return s;
}

static UILabel *statusChip(void) {
  UILabel *l = [UILabel new];
  l.font = [LBTheme rounded:11 weight:UIFontWeightSemibold];
  l.textAlignment = NSTextAlignmentCenter;
  l.layer.cornerRadius = 10;
  l.layer.cornerCurve = kCACornerCurveContinuous;
  l.clipsToBounds = YES;
  [l.heightAnchor constraintEqualToConstant:20].active = YES;
  [l setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
  [l setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
  return l;
}

static void setChipColor(UILabel *chip, NSString *text, UIColor *color) {
  chip.text = [NSString stringWithFormat:@"  %@  ", text];
  chip.textColor = color;
  chip.backgroundColor = [color colorWithAlphaComponent:0.14];
}

static void setChip(UILabel *chip, NSString *text, BOOL on) {
  setChipColor(chip, text, on ? UIColor.systemGreenColor : LBTheme.muted);
}

static UIView *sectionHeader(NSString *symbol, UIColor *tint, NSString *title, UILabel *_Nullable chip) {
  UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol
      withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold]]];
  icon.tintColor = UIColor.whiteColor;
  icon.contentMode = UIViewContentModeCenter;
  icon.backgroundColor = tint;
  icon.layer.cornerRadius = 8;
  icon.layer.cornerCurve = kCACornerCurveContinuous;
  icon.translatesAutoresizingMaskIntoConstraints = NO;
  [NSLayoutConstraint activateConstraints:@[[icon.widthAnchor constraintEqualToConstant:30], [icon.heightAnchor constraintEqualToConstant:30]]];
  UILabel *name = label(title, [LBTheme rounded:16 weight:UIFontWeightBold], LBTheme.ink);
  name.numberOfLines = 1;
  NSMutableArray *views = [@[icon, name, [UIView new]] mutableCopy];
  if (chip) [views addObject:chip];
  UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:views];
  row.spacing = 10;
  row.alignment = UIStackViewAlignmentCenter;
  UIStackView *wrap = [[UIStackView alloc] initWithArrangedSubviews:@[row]];
  wrap.layoutMargins = UIEdgeInsetsMake(0, 0, 6, 0);
  wrap.layoutMarginsRelativeArrangement = YES;
  return wrap;
}

static UIView *featureLine(NSString *symbol, UIColor *color, NSString *title, NSString *subtitle) {
  UIImageView *iv = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol
      withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]];
  iv.tintColor = color;
  iv.contentMode = UIViewContentModeScaleAspectFit;
  [iv.widthAnchor constraintEqualToConstant:20].active = YES;
  [iv.heightAnchor constraintEqualToConstant:20].active = YES;
  UILabel *t = label(title, [LBTheme rounded:13 weight:UIFontWeightSemibold], LBTheme.ink);
  UILabel *sub = label(subtitle, [LBTheme wenkai:12 weight:UIFontWeightRegular], LBTheme.muted);
  UIStackView *txt = [[UIStackView alloc] initWithArrangedSubviews:@[t, sub]];
  txt.axis = UILayoutConstraintAxisVertical;
  txt.spacing = 1;
  UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[iv, txt]];
  row.alignment = UIStackViewAlignmentTop;
  row.spacing = 10;
  return row;
}

- (void)dealloc {
  [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (UITextField *)field:(NSString *)placeholder secure:(BOOL)secure url:(BOOL)url {
  UITextField *f = [UITextField new];
  f.placeholder = placeholder;
  f.font = [LBTheme mono:url ? 13 : 14 weight:UIFontWeightRegular];
  f.textColor = LBTheme.ink;
  f.tintColor = LBTheme.accent;
  f.secureTextEntry = secure;
  f.autocapitalizationType = UITextAutocapitalizationTypeNone;
  f.autocorrectionType = UITextAutocorrectionTypeNo;
  f.spellCheckingType = UITextSpellCheckingTypeNo;
  f.returnKeyType = UIReturnKeyDone;
  f.backgroundColor = UIColor.tertiarySystemFillColor;
  f.layer.cornerRadius = 11;
  f.layer.cornerCurve = kCACornerCurveContinuous;
  f.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 1)];
  f.leftViewMode = UITextFieldViewModeAlways;
  if (url) f.keyboardType = UIKeyboardTypeURL;
  if (secure) {
    f.textContentType = UITextContentTypePassword;
    UIButtonConfiguration *eye = [UIButtonConfiguration plainButtonConfiguration];
    eye.image = [UIImage systemImageNamed:@"eye" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightMedium]];
    eye.baseForegroundColor = LBTheme.muted;
    eye.contentInsets = NSDirectionalEdgeInsetsMake(0, 10, 0, 12);
    __weak UITextField *weakField = f;
    UIButton *toggle = [LBHitButton buttonWithConfiguration:eye primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
      UITextField *field = weakField; if (!field) return;
      field.secureTextEntry = !field.secureTextEntry;
      UIButtonConfiguration *c = ((UIButton *)a.sender).configuration;
      c.image = [UIImage systemImageNamed:field.secureTextEntry ? @"eye" : @"eye.slash"
          withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightMedium]];
      UIButton *button = (UIButton *)a.sender;
      button.configuration = c;
      button.accessibilityLabel = field.secureTextEntry ? @"显示密钥" : @"隐藏密钥";
    }]];
    toggle.accessibilityLabel = @"显示密钥";
    toggle.frame = CGRectMake(0, 0, 44, 44);
    f.rightView = toggle;
    f.rightViewMode = UITextFieldViewModeAlways;
  } else {
    f.clearButtonMode = UITextFieldViewModeWhileEditing;
  }
  f.delegate = self;
  [f addTarget:self action:@selector(settingsEdited:) forControlEvents:UIControlEventEditingChanged];
  [f.heightAnchor constraintEqualToConstant:44].active = YES;
  return f;
}

- (UIButton *)linkButton:(NSString *)title symbol:(NSString *)symbol color:(UIColor *)color action:(SEL)action {
  UIButtonConfiguration *c = [UIButtonConfiguration grayButtonConfiguration];
  c.title = title;
  c.image = [UIImage systemImageNamed:symbol withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]];
  c.imagePadding = 6;
  c.baseForegroundColor = color;
  c.cornerStyle = UIButtonConfigurationCornerStyleMedium;
  c.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *in) {
    NSMutableDictionary *out = [in mutableCopy]; out[NSFontAttributeName] = [LBTheme rounded:13 weight:UIFontWeightSemibold]; return out;
  };
  UIButton *b = [LBHitButton buttonWithConfiguration:c primaryAction:nil];
  [b.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
  [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
  return b;
}

- (void)refreshStatus {
  LBAuthSession *auth = LBAuthSession.shared;
  BOOL legacy = auth.legacyFallbackEnabled;
  BOOL signedIn = auth.signedIn;
  BOOL reauth = auth.reauthenticationRequired;

  if (legacy) {
    setChipColor(_unifiedStatus, @"回滚兼容", UIColor.systemIndigoColor);
  } else if (signedIn && reauth) {
    setChipColor(_unifiedStatus, @"需重新验证", UIColor.systemOrangeColor);
  } else if (signedIn) {
    setChipColor(_unifiedStatus, @"已登录", UIColor.systemGreenColor);
  } else {
    setChip(_unifiedStatus, @"未登录", NO);
  }

  _authSignedOutBox.hidden = signedIn;
  _authSignedInBox.hidden = !signedIn;
  _reauthBox.hidden = !(signedIn && reauth);

  if (signedIn) {
    NSString *subj = auth.subject ?: @"—";
    NSString *site = auth.siteID ?: @"longblog";
    NSString *repo = auth.repository ?: @"minlonghuo-lab/longBlog";
    NSNumber *repoId = auth.repositoryID ?: @0;
    NSNumber *memosUid = auth.memosUserID ?: @1;
    _ownerIdentityTitle.text = [NSString stringWithFormat:@"站长已绑定 · GitHub #%@", subj];
    _ownerIdentityMeta.text = [NSString stringWithFormat:@"站点 %@ · 仓库 %@ (#%@)\n说说实例 %@ (UID #%@)",
                               site, repo, repoId, auth.memosInstanceID ?: @"https://shuoshuo.ssaw.top", memosUid];

    NSDictionary *flags = auth.featureFlags;
    BOOL pubOn = [auth.capabilities containsObject:@"github.publish"] && ![flags[@"github_publish_enabled"] isEqual:@NO];
    BOOL memosOn = [auth.capabilities containsObject:@"memos.owner"] && ![flags[@"memos_proxy_enabled"] isEqual:@NO];
    BOOL chatOn = [auth.capabilities containsObject:@"chat.owner"] && ![flags[@"chat_ticket_enabled"] isEqual:@NO];
    setChipColor(_capPublishChip, pubOn ? @"文章与配置 ✓" : @"文章写入暂停", pubOn ? UIColor.systemGreenColor : UIColor.systemOrangeColor);
    setChipColor(_capMemosChip, memosOn ? @"说说代理 ✓" : @"说说暂停", memosOn ? UIColor.systemGreenColor : UIColor.systemOrangeColor);
    setChipColor(_capChatChip, chatOn ? @"上海留言 ✓" : @"留言暂停", chatOn ? UIColor.systemGreenColor : UIColor.systemOrangeColor);

    NSDictionary *mig = auth.migrationSummary;
    NSMutableArray *migLines = [NSMutableArray array];
    for (NSString *k in @[ @"github", @"memos", @"chat" ]) {
      if ([mig[k] isKindOfClass:NSString.class] && [mig[k] length]) {
        [migLines addObject:[@"• " stringByAppendingString:mig[k]]];
      }
    }
    _migrationBox.hidden = migLines.count == 0;
    _migrationLabel.text = [migLines componentsJoinedByString:@"\n"];
  } else {
    _migrationBox.hidden = YES;
  }

  BOOL hasSavedLegacy = ([LBKeychain get:@"owner-key"].length > 0 ||
                         [LBKeychain get:@"github-token"].length > 0 ||
                         [LBKeychain get:@"memos-token"].length > 0);
  BOOL customGateway = ![auth.gatewayOrigin isEqualToString:LBDefaultOwnerGatewayOrigin];

  _legacySwitch.on = legacy;
  setChipColor(_compatStatus, legacy ? @"旧版凭据生效" : @"统一网关生效", legacy ? UIColor.systemOrangeColor : UIColor.systemGreenColor);
  _gatewaySection.hidden = !customGateway;
  _advancedCard.hidden = !(hasSavedLegacy || legacy || customGateway);
  _legacyGithubCard.hidden = !(legacy && hasSavedLegacy);
  _legacyMemosCard.hidden = !(legacy && hasSavedLegacy);
  _legacyChatCard.hidden = !(legacy && hasSavedLegacy);

  setChip(_githubStatus, LBGitHub.shared.token.length ? @"已填令牌" : @"未填写", LBGitHub.shared.token.length > 0);
  setChip(_workspaceStatus, LBMdStore.shared.isCustomFolder ? @"自定义目录" : @"内置目录", YES);
  setChip(_memosStatus, [LBKeychain get:@"memos-token"].length ? @"已填令牌" : @"未填写", [LBKeychain get:@"memos-token"].length > 0);
  setChip(_chatStatus, LBAPI.shared.ownerKey.length ? @"已填密钥" : @"未填写", LBAPI.shared.ownerKey.length > 0);
  setChip(_aiStatus, LBAI.shared.configured ? @"已配置" : @"未配置", LBAI.shared.configured);

  if (!_testing) {
    UIButtonConfiguration *tc = _test.configuration;
    tc.title = legacy ? @"保存并测试旧版连接" : @"保存设置并验证全站";
    _test.configuration = tc;
  }
}

- (void)authSessionDidChange:(NSNotification *)note {
  (void)note;
  if (!_unsavedEdits) {
    _gatewayField.text = LBAuthSession.shared.gatewayOrigin;
  }
  [self refreshStatus];
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.title = @"账号与连接设置";
  LBAuroraView *bg = [[LBAuroraView alloc] initWithFrame:self.view.bounds];
  bg.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  [self.view addSubview:bg];
  self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                                         target:self action:@selector(close)];
  self.navigationItem.rightBarButtonItem.style = UIBarButtonItemStyleProminent;

  UIScrollView *scroll = [UIScrollView new];
  scroll.translatesAutoresizingMaskIntoConstraints = NO;
  scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
  scroll.alwaysBounceVertical = YES;
  [self.view addSubview:scroll];
  scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentAlways;
  [self setContentScrollView:scroll forEdge:NSDirectionalRectEdgeTop];
  scroll.topEdgeEffect.style = UIScrollEdgeEffectStyle.softStyle;
  scroll.topEdgeEffect.hidden = NO;
  scroll.bottomEdgeEffect.hidden = YES;

  _unifiedStatus = statusChip();
  _githubStatus = statusChip();
  _workspaceStatus = statusChip();
  _memosStatus = statusChip();
  _chatStatus = statusChip();
  _aiStatus = statusChip();
  _compatStatus = statusChip();

  // 1. Unified Owner Login Hero Card
  UIStackView *featureRows = vstack(@[
    featureLine(@"doc.richtext.fill", LBTheme.accent, @"文章与站点公开配置", @"网关代持 GitHub App 最小仓库权限，事务式提交且保留 .env 服务端私有项"),
    featureLine(@"text.bubble.fill", UIColor.systemTealColor, @"说说时间线与私密附件", @"通过 Cloudflare Service Binding 内部直连 Memos，支持 Range 媒体流与离线待发箱"),
    featureLine(@"apple.terminal", UIColor.systemIndigoColor, @"终端访客留言秒级收发", @"自动轮换 5 分钟 ES256 短期票据，手机直连上海 CloudBase 低延迟网关"),
  ]);
  featureRows.spacing = 10;

  UIButtonConfiguration *signCfg = [UIButtonConfiguration prominentGlassButtonConfiguration];
  signCfg.title = @"使用 GitHub 统一登录";
  signCfg.image = [UIImage systemImageNamed:@"person.crop.circle.badge.checkmark"];
  signCfg.imagePadding = 8;
  signCfg.baseBackgroundColor = LBTheme.accent;
  signCfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
  signCfg.contentInsets = NSDirectionalEdgeInsetsMake(14, 20, 14, 20);
  __weak typeof(self) weakSelf = self;
  _signInButton = [UIButton buttonWithConfiguration:signCfg primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
    [weakSelf startUnifiedSignIn];
  }]];

  _authSignedOutBox = vstack(@[
    label(@"通过系统安全浏览器完成一次 GitHub 站长验证，本机钥匙串仅保存可随时单台撤销的设备会话，不再保存任何上游长期密钥。",
          [LBTheme wenkai:13 weight:UIFontWeightRegular], LBTheme.ink),
    featureRows,
    _signInButton,
  ]);
  ((UIStackView *)_authSignedOutBox).spacing = 14;

  // Signed-in summary box
  UIView *identityWell = [UIView new];
  identityWell.backgroundColor = LBTheme.accentSoft;
  identityWell.layer.cornerRadius = 16;
  identityWell.layer.cornerCurve = kCACornerCurveContinuous;
  _ownerIdentityTitle = label(@"", [LBTheme rounded:14 weight:UIFontWeightBold], LBTheme.ink);
  _ownerIdentityMeta = label(@"", [LBTheme mono:11 weight:UIFontWeightRegular], LBTheme.muted);
  _capPublishChip = statusChip();
  _capMemosChip = statusChip();
  _capChatChip = statusChip();
  UIStackView *capRow = [[UIStackView alloc] initWithArrangedSubviews:@[ _capPublishChip, _capMemosChip, _capChatChip, [UIView new] ]];
  capRow.spacing = 6;
  capRow.alignment = UIStackViewAlignmentCenter;
  UIStackView *wellStack = vstack(@[ _ownerIdentityTitle, _ownerIdentityMeta, capRow ]);
  wellStack.spacing = 6;
  wellStack.translatesAutoresizingMaskIntoConstraints = NO;
  [identityWell addSubview:wellStack];
  [NSLayoutConstraint activateConstraints:@[
    [wellStack.topAnchor constraintEqualToAnchor:identityWell.topAnchor constant:12],
    [wellStack.bottomAnchor constraintEqualToAnchor:identityWell.bottomAnchor constant:-12],
    [wellStack.leadingAnchor constraintEqualToAnchor:identityWell.leadingAnchor constant:14],
    [wellStack.trailingAnchor constraintEqualToAnchor:identityWell.trailingAnchor constant:-14],
  ]];

  // Re-auth warning box
  UIView *reauthWell = [UIView new];
  reauthWell.backgroundColor = [UIColor.systemOrangeColor colorWithAlphaComponent:0.12];
  reauthWell.layer.cornerRadius = 14;
  reauthWell.layer.cornerCurve = kCACornerCurveContinuous;
  UILabel *reauthText = label(@"当前设备会话已过期或已被远程撤销。本地文章、草稿与待发说说均已安全保留，重新验证即可恢复同步。",
                              [LBTheme wenkai:12 weight:UIFontWeightRegular], LBTheme.ink);
  UIButtonConfiguration *reauthCfg = [UIButtonConfiguration prominentGlassButtonConfiguration];
  reauthCfg.title = @"重新验证 GitHub 身份";
  reauthCfg.image = [UIImage systemImageNamed:@"arrow.clockwise.circle.fill"];
  reauthCfg.imagePadding = 6;
  reauthCfg.baseBackgroundColor = UIColor.systemOrangeColor;
  reauthCfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
  _reauthButton = [UIButton buttonWithConfiguration:reauthCfg primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
    [weakSelf startUnifiedSignIn];
  }]];
  UIStackView *reauthInner = vstack(@[ reauthText, _reauthButton ]);
  reauthInner.spacing = 8;
  reauthInner.translatesAutoresizingMaskIntoConstraints = NO;
  [reauthWell addSubview:reauthInner];
  [NSLayoutConstraint activateConstraints:@[
    [reauthInner.topAnchor constraintEqualToAnchor:reauthWell.topAnchor constant:12],
    [reauthInner.bottomAnchor constraintEqualToAnchor:reauthWell.bottomAnchor constant:-12],
    [reauthInner.leadingAnchor constraintEqualToAnchor:reauthWell.leadingAnchor constant:14],
    [reauthInner.trailingAnchor constraintEqualToAnchor:reauthWell.trailingAnchor constant:-14],
  ]];
  _reauthBox = reauthWell;

  _migrationLabel = label(@"", [LBTheme wenkai:12 weight:UIFontWeightRegular], LBTheme.muted);
  _migrationBox = vstack(@[ heading(@"同机升级数据核对"), _migrationLabel ]);

  UIButton *devicesBtn = [self linkButton:@"已登录设备" symbol:@"iphone.gen3" color:LBTheme.accent action:@selector(openDevicesPressed)];
  UIButton *signOutBtn = [self linkButton:@"退出本机" symbol:@"rectangle.portrait.and.arrow.right" color:UIColor.systemRedColor action:@selector(signOutPressed)];
  UIStackView *accountActions = [[UIStackView alloc] initWithArrangedSubviews:@[ devicesBtn, signOutBtn ]];
  accountActions.spacing = 8;
  accountActions.distribution = UIStackViewDistributionFillEqually;

  _authSignedInBox = vstack(@[ identityWell, _reauthBox, _migrationBox, accountActions ]);
  ((UIStackView *)_authSignedInBox).spacing = 10;

  UIView *unifiedCard = card(vstack(@[
    sectionHeader(@"person.crop.circle.badge.checkmark", LBTheme.accent, @"站长账号 · 统一登录", _unifiedStatus),
    _authSignedOutBox,
    _authSignedInBox,
  ]));

  // 2. Appearance Card
  _appearanceControl = [[UISegmentedControl alloc] initWithItems:@[ @"浅色", @"深色", @"跟随系统" ]];
  _appearanceControl.selectedSegmentIndex = [self segmentIndexForAppearanceMode:[LBTheme appearanceMode]];
  _appearanceControl.accessibilityLabel = @"外观模式切换";
  [_appearanceControl addTarget:self action:@selector(appearanceSegmentChanged:) forControlEvents:UIControlEventValueChanged];
  UIView *appearanceCard = card(vstack(@[
    sectionHeader(@"circle.lefthalf.filled", LBTheme.accent, @"外观与主题", nil),
    _appearanceControl,
    help(@"支持浅色、深色或跟随系统自动切换，暖纸与赤陶玻璃质感在全应用与阅读器即时生效。"),
  ]));

  // 3. Workspace Card
  _folderLabel = label([NSString stringWithFormat:@"当前目录：%@%@", LBMdStore.shared.folderDisplayName, LBMdStore.shared.isCustomFolder ? @" (自定义挂载)" : @" (内置沙盒)"],
                       [LBTheme rounded:13 weight:UIFontWeightMedium], LBTheme.ink);
  UIButton *chooseBtn = [self linkButton:@"选择目录" symbol:@"folder.badge.plus" color:LBTheme.accent action:@selector(chooseFolderPressed)];
  UIButton *resetBtn = [self linkButton:@"恢复默认" symbol:@"arrow.uturn.backward" color:LBTheme.muted action:@selector(resetFolderPressed)];
  resetBtn.accessibilityLabel = @"恢复为默认沙盒目录 (Documents/Posts)";
  UIStackView *folderButtons = [[UIStackView alloc] initWithArrangedSubviews:@[ chooseBtn, resetBtn ]];
  folderButtons.spacing = 8;
  folderButtons.distribution = UIStackViewDistributionFillEqually;
  UIView *workspaceCard = card(vstack(@[
    sectionHeader(@"folder.fill", UIColor.systemOrangeColor, @"文章工作区 · Markdown 本地目录", _workspaceStatus),
    _folderLabel,
    folderButtons,
    help(@"登录站长账号并绑定目录后，自动同步文章与附件。本地未提交草稿受摘要保护永不静默覆盖；发布与下架经网关原子提交并触发站点构建。"),
  ]));

  // 4. Independent AI Assistant Card
  _aiBase = [self field:@"https://api.openai.com/v1" secure:NO url:YES];
  _aiBase.text = LBAI.shared.baseURL;
  _aiModel = [self field:@"gpt-4o-mini / deepseek-chat …" secure:NO url:YES];
  _aiModel.text = LBAI.shared.model;
  _aiKey = [self field:@"sk-…（独立存于本机钥匙串）" secure:YES url:NO];
  _aiKey.text = LBAI.shared.apiKey;
  UIView *aiCard = card(vstack(@[
    sectionHeader(@"sparkles", UIColor.systemPurpleColor, @"AI 写作助手", _aiStatus),
    heading(@"接口地址"), _aiBase,
    heading(@"模型"), _aiModel,
    heading(@"API 密钥"), _aiKey,
    help(@"与站长统一登录相互独立，兼容任意 OpenAI Chat Completions HTTPS 服务，密钥仅存本机钥匙串。"),
  ]));

  // 5. Public Site & TLS Monitor Card
  _site = [self field:@"https://huowenlong.com" secure:NO url:YES];
  _site.text = LBStore.siteURL;
  _hosts = [self field:@"huowenlong.com, …" secure:NO url:YES];
  _hosts.text = [LBStore.certHosts componentsJoinedByString:@", "];
  UIView *siteCard = card(vstack(@[
    sectionHeader(@"globe", UIColor.systemGreenColor, @"站点与证书监控", nil),
    heading(@"公开站点地址"), _site,
    help(@"仪表盘从这里读取公开说说镜像与 EdgeOne 线上构建状态。"),
    heading(@"HTTPS 证书监控域名"), _hosts,
    help(@"英文逗号分隔域名，仪表盘直连校验证书剩余有效期。"),
  ]));

  // 6. Gateway & Rollback Compatibility Card
  _gatewayField = [self field:LBDefaultOwnerGatewayOrigin secure:NO url:YES];
  _gatewayField.text = LBAuthSession.shared.gatewayOrigin;
  _legacySwitch = [UISwitch new];
  _legacySwitch.onTintColor = UIColor.systemOrangeColor;
  _legacySwitch.accessibilityLabel = @"启用旧版独立凭据兼容模式";
  [_legacySwitch addTarget:self action:@selector(legacySwitchChanged:) forControlEvents:UIControlEventValueChanged];
  UILabel *legacyTitle = label(@"启用旧版独立凭据（回滚兼容）", [LBTheme rounded:14 weight:UIFontWeightSemibold], LBTheme.ink);
  UIStackView *legacyToggleRow = [[UIStackView alloc] initWithArrangedSubviews:@[ legacyTitle, [UIView new], _legacySwitch ]];
  legacyToggleRow.alignment = UIStackViewAlignmentCenter;

  _gatewaySection = vstack(@[
    heading(@"受信任管理网关 HTTPS 根地址"),
    _gatewayField,
    help(@"默认内置连接受信任管理网关。切换网关域名会自动清空当前会话并隔离本地私有缓存，绝不把旧凭据发往新域名。"),
  ]);

  _advancedCard = card(vstack(@[
    sectionHeader(@"network.badge.shield.half.filled", UIColor.systemIndigoColor, @"回滚兼容 · 本机旧版连接", _compatStatus),
    _gatewaySection,
    legacyToggleRow,
    help(@"仅在网关维护或紧急回滚时开启；开启后暂停统一网关请求，改用本机已保存的旧版独立凭据直连各服务。"),
  ]));

  // Legacy fallback cards (hidden unless legacyFallbackEnabled == YES)
  _gh = [self field:@"github_pat_… 或 ghp_…" secure:YES url:NO];
  _gh.text = [LBKeychain get:@"github-token"];
  _repo = [self field:@"owner/name" secure:NO url:YES];
  _repo.text = LBStore.repo;
  _legacyGithubCard = card(vstack(@[
    sectionHeader(@"chevron.left.forwardslash.chevron.right", UIColor.systemIndigoColor, @"旧版 · GitHub 仓库令牌", _githubStatus),
    heading(@"GitHub 细粒度令牌"), _gh,
    heading(@"仓库"), _repo,
    help(@"仅在回滚兼容模式下使用。统一登录稳定运行后可清空退役。"),
  ]));

  _memosBase = [self field:LBMemosClient.shared.baseURL secure:NO url:YES];
  _memosBase.text = LBMemosClient.shared.baseURL;
  _memosToken = [self field:@"旧版 Memos 访问令牌（留空清除）" secure:YES url:NO];
  _memosToken.text = [LBKeychain get:@"memos-token"];
  _legacyMemosCard = card(vstack(@[
    sectionHeader(@"text.bubble.fill", UIColor.systemTealColor, @"旧版 · 说说独立令牌", _memosStatus),
    heading(@"Memos 根地址"), _memosBase,
    heading(@"Memos 访问令牌"), _memosToken,
  ]));

  _key = [self field:@"粘贴旧版 64 位站长密钥" secure:YES url:NO];
  _key.text = LBAPI.shared.ownerKey;
  _base = [self field:LBDefaultAPIBase secure:NO url:YES];
  _base.text = LBAPI.shared.baseURL;
  _legacyChatCard = card(vstack(@[
    sectionHeader(@"bubble.left.and.bubble.right.fill", UIColor.systemBlueColor, @"旧版 · 终端留言密钥", _chatStatus),
    heading(@"站长密钥"), _key,
    heading(@"留言接口地址"), _base,
  ]));

  // Floating test/save button + top result card
  UIButtonConfiguration *bc = [UIButtonConfiguration prominentGlassButtonConfiguration];
  bc.title = @"保存设置并验证全站";
  bc.image = [UIImage systemImageNamed:@"bolt.horizontal.circle"];
  bc.imagePadding = 8;
  bc.baseBackgroundColor = LBTheme.accent;
  bc.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
  bc.contentInsets = NSDirectionalEdgeInsetsMake(15, 20, 15, 20);
  _test = [UIButton buttonWithConfiguration:bc primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
    [weakSelf saveAndTest];
  }]];
  _test.translatesAutoresizingMaskIntoConstraints = NO;

  _result = label(@"", [LBTheme rounded:13 weight:UIFontWeightMedium], LBTheme.muted);
  _resultCard = card(vstack(@[ sectionHeader(@"checkmark.seal.fill", LBTheme.accent, @"验证与同步状态", nil), _result ]));
  _resultCard.hidden = YES;

  UIView *notesCard = card(vstack(@[
    sectionHeader(@"bell.badge.fill", UIColor.systemRedColor, @"轮询、离线与撤销说明", nil),
    label(@"• 前台每 12 秒检查新留言，打开会话每 5 秒刷新；后台由 iOS 系统唤醒刷新并支持锁屏下拉直接回复。\n"
          @"• 单台设备远程撤销后，网关与说说权限立即失效；已签发的上海终端短期票据最长在 5 分 30 秒内自然失效。\n"
          @"• 退出登录或切换账号只会锁定私密缓存，不会删除本地 Markdown 文章目录、草稿与待发箱。",
          [LBTheme wenkai:13 weight:UIFontWeightRegular], LBTheme.ink),
  ]));

  NSArray *cards = @[
    _resultCard,
    unifiedCard,
    appearanceCard,
    workspaceCard,
    aiCard,
    siteCard,
    _advancedCard,
    _legacyGithubCard,
    _legacyMemosCard,
    _legacyChatCard,
    notesCard,
  ];
  UIStackView *st = [[UIStackView alloc] initWithArrangedSubviews:cards];
  st.axis = UILayoutConstraintAxisVertical;
  st.spacing = 14;
  st.translatesAutoresizingMaskIntoConstraints = NO;
  [scroll addSubview:st];
  [self.view addSubview:_test];

  UILayoutGuide *cg = scroll.contentLayoutGuide, *fg = scroll.frameLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
    [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
    [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    [st.topAnchor constraintEqualToAnchor:cg.topAnchor constant:12],
    [st.bottomAnchor constraintEqualToAnchor:cg.bottomAnchor constant:-96],
    [st.leadingAnchor constraintEqualToAnchor:fg.leadingAnchor constant:16],
    [st.trailingAnchor constraintEqualToAnchor:fg.trailingAnchor constant:-16],
    [_test.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor constant:-10],
    [_test.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor constant:24],
    [_test.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-24],
  ]];

  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(authSessionDidChange:) name:LBAuthSessionDidChangeNotification object:nil];
  [self refreshStatus];
}

#pragma mark - Unified Auth Actions

static NSString *trim(NSString *s) {
  return [s ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static BOOL https(NSString *s) {
  NSURL *u = [NSURL URLWithString:s];
  return [u.scheme isEqualToString:@"https"] && u.host.length;
}

- (void)setSigningIn:(BOOL)signingIn {
  _signingIn = signingIn;
  _signInButton.enabled = !signingIn;
  _reauthButton.enabled = !signingIn;
  UIButtonConfiguration *c1 = _signInButton.configuration;
  c1.showsActivityIndicator = signingIn;
  _signInButton.configuration = c1;
  UIButtonConfiguration *c2 = _reauthButton.configuration;
  c2.showsActivityIndicator = signingIn;
  _reauthButton.configuration = c2;
}

- (void)startUnifiedSignIn {
  if (_signingIn) return;
  [self.view endEditing:YES];

  NSString *editedGateway = [LBAuthSession normalizeHTTPSOrigin:trim(_gatewayField.text)];
  if (!editedGateway) {
    [self show:@"管理网关地址必须是有效的 HTTPS 根地址（例如 https://owner-api.ssaw.top）" ok:NO];
    return;
  }
  if (![editedGateway isEqualToString:LBAuthSession.shared.gatewayOrigin]) {
    NSError *gwErr = nil;
    if (![LBAuthSession.shared updateGatewayOrigin:editedGateway error:&gwErr]) {
      [self show:gwErr.localizedDescription ?: @"网关地址无效" ok:NO];
      return;
    }
    _gatewayField.text = editedGateway;
  }

  [self setSigningIn:YES];
  __weak typeof(self) weakSelf = self;
  [LBAuthSession.shared signInFromViewController:self completion:^(NSError *error) {
    typeof(self) self = weakSelf;
    if (!self) return;
    [self setSigningIn:NO];
    if (error) {
      if (error.code == LBAuthErrorCancelled) {
        [self show:@"已取消 GitHub 授权" ok:YES];
      } else {
        [self show:[@"✕ 登录未完成：" stringByAppendingString:error.localizedDescription] ok:NO];
        [[UINotificationFeedbackGenerator feedbackGeneratorForView:self.view] notificationOccurred:UINotificationFeedbackTypeError];
      }
      return;
    }
    [[UINotificationFeedbackGenerator feedbackGeneratorForView:self.view] notificationOccurred:UINotificationFeedbackTypeSuccess];
    [self refreshStatus];
    [self runUnifiedHealthCheckWithPrefix:@"✓ GitHub 站长统一登录成功"];
  }];
}

- (void)openDevicesPressed {
  LBDevicesViewController *vc = [LBDevicesViewController new];
  UINavigationController *nav = [[LBNavigationController alloc] initWithRootViewController:vc];
  nav.sheetPresentationController.detents = @[
    UISheetPresentationControllerDetent.mediumDetent,
    UISheetPresentationControllerDetent.largeDetent
  ];
  nav.sheetPresentationController.prefersGrabberVisible = YES;
  [self presentViewController:nav animated:YES completion:nil];
}

- (void)signOutPressed {
  UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"退出当前设备的站长登录？"
      message:@"本机钥匙串会话与短期票据将被移除，私密缓存立即锁定；本地 Markdown 文章目录、未发草稿与待发箱均完整保留。"
      preferredStyle:UIAlertControllerStyleActionSheet];
  __weak typeof(self) weakSelf = self;
  [sheet addAction:[UIAlertAction actionWithTitle:@"退出当前设备" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
    typeof(self) self = weakSelf;
    if (!self) return;
    NSString *currentSid = LBAuthSession.shared.sessionID;
    if (currentSid.length && !LBAuthSession.shared.reauthenticationRequired) {
      [LBAuthSession.shared revokeDevice:currentSid completion:^(BOOL signedOutCurrent, NSError *error) {
        if (!signedOutCurrent && ![currentSid isEqual:LBAuthSession.shared.sessionID]) return;
        if (!signedOutCurrent) [LBAuthSession.shared signOutLocally];
        [self refreshStatus];
        [self show:error ? @"已退出本机。未能确认服务器撤销，可用其他设备检查登录列表。" : @"已退出当前设备，本地文章与草稿已保留" ok:YES];
      }];
    } else {
      [LBAuthSession.shared signOutLocally];
      [self refreshStatus];
      [self show:@"已退出当前设备，本地文章与草稿已保留" ok:YES];
    }
  }]];
  [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
  sheet.popoverPresentationController.sourceView = _authSignedInBox;
  [self presentViewController:sheet animated:YES completion:nil];
}

- (void)legacySwitchChanged:(UISwitch *)sender {
  [[UISelectionFeedbackGenerator new] selectionChanged];
  LBAuthSession.shared.legacyFallbackEnabled = sender.on;
  [self refreshStatus];
  [self show:sender.on ? @"已切换为旧版独立凭据回滚模式" : @"已切回站长统一网关模式" ok:YES];
}

#pragma mark - Appearance & Navigation Guards

- (NSInteger)segmentIndexForAppearanceMode:(LBAppearanceMode)mode {
  if (mode == LBAppearanceDark) return 1;
  if (mode == LBAppearanceSystem) return 2;
  return 0;
}

- (void)appearanceSegmentChanged:(UISegmentedControl *)seg {
  LBAppearanceMode mode = (seg.selectedSegmentIndex == 1) ? LBAppearanceDark
      : ((seg.selectedSegmentIndex == 2) ? LBAppearanceSystem : LBAppearanceLight);
  [[UISelectionFeedbackGenerator new] selectionChanged];
  [LBTheme setAppearanceMode:mode];
}

- (void)viewDidDisappear:(BOOL)animated {
  [super viewDidDisappear:animated];
  if (self.isBeingDismissed || self.navigationController.isBeingDismissed) {
    _saveGeneration++;
    [self setTesting:NO];
  }
}

- (BOOL)textFieldShouldReturn:(UITextField *)f { [f resignFirstResponder]; return YES; }

- (void)close {
  if (_unsavedEdits && !_testing) { [self confirmDiscardSettings]; return; }
  _saveGeneration++;
  [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)presentationControllerDidAttemptToDismiss:(UIPresentationController *)presentationController {
  [self confirmDiscardSettings];
}

- (void)confirmDiscardSettings {
  [self.view endEditing:YES];
  UIAlertController *confirm = [UIAlertController alertControllerWithTitle:@"放弃未保存的设置修改？"
      message:@"尚未点按底部保存按钮，当前输入修改不会生效。" preferredStyle:UIAlertControllerStyleAlert];
  [confirm addAction:[UIAlertAction actionWithTitle:@"继续编辑" style:UIAlertActionStyleCancel handler:nil]];
  __weak typeof(self) weakSelf = self;
  [confirm addAction:[UIAlertAction actionWithTitle:@"放弃修改" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
    typeof(self) self = weakSelf;
    if (!self) return;
    self->_unsavedEdits = NO;
    self.modalInPresentation = NO;
    self.navigationController.modalInPresentation = NO;
    self->_saveGeneration++;
    [self dismissViewControllerAnimated:YES completion:nil];
  }]];
  [self presentViewController:confirm animated:YES completion:nil];
}

- (void)settingsEdited:(UITextField *)field {
  (void)field;
  _saveGeneration++;
  _unsavedEdits = YES;
  self.modalInPresentation = YES;
  self.navigationController.modalInPresentation = YES;
  [self setTesting:NO];
  [self show:@"设置已修改，点按底部按钮保存并生效" ok:YES];
}

- (void)setTesting:(BOOL)testing {
  _testing = testing;
  _test.enabled = !testing;
  UIButtonConfiguration *c = _test.configuration;
  c.showsActivityIndicator = testing;
  _test.configuration = c;
}

#pragma mark - Validation & Save

static NSString *memosRoot(NSString *value) {
  NSString *s = trim(value);
  if ([s rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound ||
      [s rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return nil;
  NSURLComponents *c = [NSURLComponents componentsWithString:s];
  if (![c.scheme.lowercaseString isEqualToString:@"https"] || !c.host.length || c.user != nil || c.password != nil ||
      c.query != nil || c.fragment != nil || (c.path.length && ![c.path isEqualToString:@"/"])) return nil;
  if (c.port && (c.port.integerValue < 1 || c.port.integerValue > 65535)) return nil;
  c.scheme = @"https"; c.host = c.host.lowercaseString; c.path = @"";
  if ([c.port isEqual:@443]) c.port = nil;
  return c.URL.absoluteString;
}

static NSString *memosFailure(NSError *error) {
  if (![error.domain isEqualToString:@"LBMemosError"]) return error.localizedDescription ?: @"连接失败，请检查网络后重试";
  switch (error.code) {
    case 401: return @"登录状态失效或设备已被撤销，请重新验证";
    case 403: return @"当前账号无站长访问权限";
    case 1003: return @"正在写入，请稍后重试";
    case 1006: return @"身份数据格式无效";
    case 4091: return @"连接状态已改变，请重新测试";
    default: return @"身份验证失败，请检查网络设置";
  }
}

- (BOOL)saveCommonPreferencesAndAIWithError:(NSString **)outMessage {
  NSString *site = trim(_site.text);
  if (!https(site)) {
    if (outMessage) *outMessage = @"公开站点地址必须是 HTTPS 链接";
    return NO;
  }
  NSString *aiBase = trim(_aiBase.text), *aiModel = trim(_aiModel.text), *aiKey = trim(_aiKey.text);
  if (aiBase.length && ![LBAI endpointForBase:aiBase]) {
    if (outMessage) *outMessage = @"AI 接口地址必须是 HTTPS 链接，例如 https://api.openai.com/v1";
    return NO;
  }
  if ([aiKey rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound) {
    if (outMessage) *outMessage = @"AI 密钥不能包含空格";
    return NO;
  }
  for (NSString *part in [_hosts.text componentsSeparatedByString:@","]) {
    NSString *host = trim(part);
    if (!host.length) continue;
    if (host.length > 253 || [host rangeOfString:@"^[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?$" options:NSRegularExpressionSearch].location == NSNotFound) {
      if (outMessage) *outMessage = @"证书监控请只填域名，不带 https://、端口或路径";
      return NO;
    }
  }

  BOOL siteMonitorChanged = ![site isEqualToString:LBStore.siteURL] ||
      ![trim(_hosts.text) isEqualToString:[LBStore.certHosts componentsJoinedByString:@", "]];

  LBAI.shared.baseURL = aiBase;
  LBAI.shared.model = aiModel;
  LBAI.shared.apiKey = aiKey;
  if (![LBAI.shared.apiKey ?: @"" isEqualToString:aiKey]) {
    if (outMessage) *outMessage = @"钥匙串保存 AI 密钥失败，请检查应用签名权限";
    return NO;
  }
  LBStore.siteURL = site;
  LBStore.certHosts = _hosts.text;
  if (siteMonitorChanged) [LBSiteData.shared resetConnection];
  return YES;
}

- (void)saveAndTest {
  if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self saveAndTest]; }); return; }
  if (_testing) return;
  [self.view endEditing:YES];

  NSString *editedGateway = [LBAuthSession normalizeHTTPSOrigin:trim(_gatewayField.text)];
  if (!editedGateway) {
    [self show:@"管理网关地址必须是有效的 HTTPS 根地址，不带路径、参数或账号密码" ok:NO];
    return;
  }

  NSString *commonErr = nil;
  if (![self saveCommonPreferencesAndAIWithError:&commonErr]) {
    [self show:commonErr ok:NO];
    return;
  }

  // Confirm before switching to a different gateway origin if currently signed in
  if (![editedGateway isEqualToString:LBAuthSession.shared.gatewayOrigin]) {
    if (LBAuthSession.shared.signedIn) {
      UIAlertController *confirm = [UIAlertController alertControllerWithTitle:@"切换管理网关地址？"
          message:[NSString stringWithFormat:@"将从 %@ 切换到 %@。\n为防止凭据跨域名泄露，本机当前登录会话将被清除并隔离缓存，随后需重新登录。", LBAuthSession.shared.gatewayOrigin, editedGateway]
          preferredStyle:UIAlertControllerStyleAlert];
      [confirm addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
      [confirm addAction:[UIAlertAction actionWithTitle:@"确认切换并清除会话" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        NSError *gwErr = nil;
        if ([LBAuthSession.shared updateGatewayOrigin:editedGateway error:&gwErr]) {
          self->_gatewayField.text = editedGateway;
          self->_unsavedEdits = NO;
          self.modalInPresentation = NO;
          self.navigationController.modalInPresentation = NO;
          [self refreshStatus];
          [self show:@"已切换管理网关并隔离旧缓存，请点按上方「使用 GitHub 统一登录」" ok:YES];
        } else {
          [self show:gwErr.localizedDescription ?: @"切换网关失败" ok:NO];
        }
      }]];
      [self presentViewController:confirm animated:YES completion:nil];
      return;
    } else {
      NSError *gwErr = nil;
      if (![LBAuthSession.shared updateGatewayOrigin:editedGateway error:&gwErr]) {
        [self show:gwErr.localizedDescription ?: @"切换网关失败" ok:NO];
        return;
      }
      _gatewayField.text = editedGateway;
    }
  }

  if (!LBAuthSession.shared.legacyFallbackEnabled) {
    _unsavedEdits = NO;
    self.modalInPresentation = NO;
    self.navigationController.modalInPresentation = NO;
    if (!LBAuthSession.shared.signedIn || LBAuthSession.shared.reauthenticationRequired) {
      [LBSiteData.shared refreshAll:nil];
      [self show:@"基础与 AI 设置已保存。请点按上方「使用 GitHub 统一登录」连接站长服务。" ok:YES];
      return;
    }
    [self runUnifiedHealthCheckWithPrefix:nil];
    return;
  }

  [self saveAndTestLegacy];
}

- (void)runUnifiedHealthCheckWithPrefix:(NSString *)prefix {
  NSUInteger revision = ++_saveGeneration;
  [self setTesting:YES];
  [self show:prefix ? [prefix stringByAppendingString:@"\n正在验证并同步全站三端能力…"] : @"正在通过管理网关验证并同步全站…" ok:YES];

  NSMutableArray *lines = [NSMutableArray array];
  if (prefix.length) [lines addObject:prefix];
  [lines addObject:[NSString stringWithFormat:@"✓ 文章工作区：%@%@", LBMdStore.shared.folderDisplayName, LBMdStore.shared.isCustomFolder ? @" (自定义)" : @" (内置)"]];

  dispatch_group_t g = dispatch_group_create();

  dispatch_group_enter(g);
  [LBAuthSession.shared refreshProfileWithCompletion:^(NSDictionary *profile, NSError *error) {
    if (error) {
      [lines addObject:[@"✕ 站长网关：" stringByAppendingString:error.localizedDescription]];
    } else if (profile) {
      [lines addObject:[NSString stringWithFormat:@"✓ 站长身份：GitHub #%@ · %@", profile[@"subject"] ?: @"—", profile[@"repository"] ?: @""]];
    }
    dispatch_group_leave(g);
  }];

  if ([LBAuthSession.shared hasCapability:@"chat.owner"]) {
    dispatch_group_enter(g);
    [LBSync.shared refresh:^(BOOL fresh) {
      (void)fresh;
      dispatch_async(dispatch_get_main_queue(), ^{
        NSError *e = LBSync.shared.lastError;
        [lines addObject:e ? [@"✕ 上海终端留言：" stringByAppendingString:e.localizedDescription]
                           : [NSString stringWithFormat:@"✓ 上海终端留言：短期票据有效 · %lu 个活跃会话", (unsigned long)LBSync.shared.sessions.count]];
        dispatch_group_leave(g);
      });
    }];
  }

  if ([LBAuthSession.shared hasCapability:@"github.publish"]) {
    dispatch_group_enter(g);
    [LBMdStore.shared syncFromGitHub:^(NSError *e) {
      dispatch_async(dispatch_get_main_queue(), ^{
        [lines addObject:e ? [@"✕ 文章仓库同步：" stringByAppendingString:e.localizedDescription]
                           : @"✓ 文章仓库：快照与附件已同步（本地草稿受保护）"];
        dispatch_group_leave(g);
      });
    }];
  }

  LBMemosClient *memos = LBMemosClient.shared;
  NSUInteger memosGen = memos.generation;
  if ([LBAuthSession.shared hasCapability:@"memos.owner"]) {
    dispatch_group_enter(g);
    [memos validate:^(NSDictionary *user, NSError *error) {
      dispatch_async(dispatch_get_main_queue(), ^{
        if (revision == self->_saveGeneration && memosGen == memos.generation) {
          [lines addObject:error ? [@"✕ 说说代理：" stringByAppendingString:memosFailure(error)]
                                 : (user ? @"✓ 说说代理：内部绑定连通正常" : @"✕ 说说代理：身份校验未通过")];
        }
        dispatch_group_leave(g);
      });
    }];
  }

  NSString *aiModel = trim(_aiModel.text);
  if (LBAI.shared.configured) {
    dispatch_group_enter(g);
    [LBAI.shared streamSystem:@"Reply with OK." prompt:@"ping" maxTokens:1 onDelta:^(NSString *text) { (void)text; } done:^(NSString *full, NSError *error) {
      (void)full;
      [lines addObject:error ? [@"✕ AI 助手：" stringByAppendingString:error.localizedDescription]
                             : [@"✓ AI 助手：可用 · " stringByAppendingString:aiModel]];
      dispatch_group_leave(g);
    }];
  }

  dispatch_group_notify(g, dispatch_get_main_queue(), ^{
    if (revision != self->_saveGeneration) return;
    [self setTesting:NO];
    BOOL ok = YES;
    for (NSString *l in lines) if ([l hasPrefix:@"✕"]) ok = NO;
    [self show:[lines componentsJoinedByString:@"\n"] ok:ok];
    [[UINotificationFeedbackGenerator feedbackGeneratorForView:self.view] notificationOccurred:ok ? UINotificationFeedbackTypeSuccess : UINotificationFeedbackTypeError];
    [LBSiteData.shared refreshAll:nil];
  });
}

- (void)saveAndTestLegacy {
  NSUInteger revision = ++_saveGeneration;
  NSString *memosBase = memosRoot(_memosBase.text), *memosToken = trim(_memosToken.text);
  if (!memosBase) return [self show:@"Memos 地址必须是 HTTPS 根地址，不带路径、查询参数或账号密码" ok:NO];
  if ([memosToken rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound ||
      [memosToken rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound)
    return [self show:@"Memos 令牌不能包含空格或控制字符；留空可断开连接" ok:NO];
  NSString *key = trim(_key.text), *gh = trim(_gh.text), *repo = trim(_repo.text);
  NSRegularExpression *hex = [NSRegularExpression regularExpressionWithPattern:@"^[a-f0-9]{64}$" options:0 error:nil];
  if (key.length && ![hex firstMatchInString:key options:0 range:NSMakeRange(0, key.length)]) return [self show:@"站长密钥应为 64 位小写十六进制" ok:NO];
  if (!https(trim(_base.text))) return [self show:@"留言接口地址必须是 HTTPS 链接" ok:NO];
  if ([repo rangeOfString:@"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$" options:NSRegularExpressionSearch].location == NSNotFound)
    return [self show:@"仓库格式应为 owner/name" ok:NO];
  if ([gh rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound) return [self show:@"GitHub 令牌不能包含空格" ok:NO];

  BOOL siteChanged = ![gh isEqualToString:[LBKeychain get:@"github-token"] ?: @""] || ![repo isEqualToString:LBStore.repo];
  BOOL chatChanged = ![key isEqualToString:LBAPI.shared.ownerKey ?: @""] || ![trim(_base.text) isEqualToString:LBAPI.shared.baseURL];
  LBMemosClient *memos = LBMemosClient.shared;
  BOOL memosChanged = ![memosBase isEqualToString:memosRoot(memos.baseURL)] ||
      ![memosToken isEqualToString:trim([LBKeychain get:@"memos-token"])];
  if (memosChanged && ![memos configureBaseURL:memosBase token:memosToken]) {
    [self show:@"Memos 钥匙串保存失败，请检查应用签名和钥匙串权限" ok:NO];
    return;
  }
  NSUInteger memosGeneration = memos.generation;
  _memosBase.text = memosBase;
  _memosToken.text = memosToken;
  LBAPI.shared.ownerKey = key;
  LBAPI.shared.baseURL = trim(_base.text);
  if (chatChanged) [LBSync.shared resetBaseline];
  LBGitHub.shared.token = gh;
  if (![LBAPI.shared.ownerKey ?: @"" isEqualToString:key] || ![[LBKeychain get:@"github-token"] ?: @"" isEqualToString:gh]) {
    [self show:@"钥匙串保存失败，请检查应用签名和钥匙串权限；旧凭据未被覆盖时会保留" ok:NO];
    return;
  }
  LBStore.repo = repo;
  _unsavedEdits = NO;
  self.modalInPresentation = NO;
  self.navigationController.modalInPresentation = NO;
  if (siteChanged) [LBSiteData.shared resetConnection];

  [self setTesting:YES];
  [self show:@"正在测试旧版独立凭据连接…" ok:YES];
  NSMutableArray *lines = [NSMutableArray array];
  [lines addObject:[NSString stringWithFormat:@"✓ 文章工作区：%@%@", LBMdStore.shared.folderDisplayName, LBMdStore.shared.isCustomFolder ? @" (自定义)" : @" (内置)"]];
  dispatch_group_t g = dispatch_group_create();
  if (key.length) {
    dispatch_group_enter(g);
    [LBSync.shared refresh:^(BOOL fresh) {
      (void)fresh;
      dispatch_async(dispatch_get_main_queue(), ^{
        NSError *e = LBSync.shared.lastError;
        [lines addObject:e ? [@"✕ 留言：" stringByAppendingString:e.localizedDescription]
                           : [NSString stringWithFormat:@"✓ 留言：%lu 个进行中的会话", (unsigned long)LBSync.shared.sessions.count]];
        dispatch_group_leave(g);
      });
    }];
  } else [lines addObject:@"– 留言：未填写旧版站长密钥"];
  if (gh.length) {
    dispatch_group_enter(g);
    [LBMdStore.shared syncFromGitHub:^(NSError *e) {
      dispatch_async(dispatch_get_main_queue(), ^{
        [lines addObject:e ? [@"✕ 文章下载：" stringByAppendingString:e.localizedDescription] : @"✓ GitHub：文章与附件已同步到当前目录"];
        dispatch_group_leave(g);
      });
    }];
  } else [lines addObject:@"– GitHub：未填写旧版令牌"];
  NSString *aiModel = trim(_aiModel.text), *aiKey = trim(_aiKey.text), *aiBase = trim(_aiBase.text);
  if (LBAI.shared.configured) {
    dispatch_group_enter(g);
    [LBAI.shared streamSystem:@"Reply with OK." prompt:@"ping" maxTokens:1 onDelta:^(NSString *text) { (void)text; } done:^(NSString *full, NSError *error) {
      (void)full;
      [lines addObject:error ? [@"✕ AI：" stringByAppendingString:error.localizedDescription] : [@"✓ AI：模型可用 · " stringByAppendingString:aiModel]];
      dispatch_group_leave(g);
    }];
  } else if (aiKey.length || aiBase.length || aiModel.length) {
    [lines addObject:@"✕ AI：接口地址、模型和密钥需全部填写"];
  }
  if (memosToken.length) {
    dispatch_group_enter(g);
    [memos validate:^(NSDictionary *user, NSError *error) {
      dispatch_async(dispatch_get_main_queue(), ^{
        if (revision == self->_saveGeneration && memosGeneration == memos.generation) {
          [lines addObject:error ? [@"✕ Memos：" stringByAppendingString:memosFailure(error)] :
              (user ? @"✓ Memos：身份已验证" : @"✕ Memos：身份验证失败")];
        }
        dispatch_group_leave(g);
      });
    }];
  } else [lines addObject:@"– Memos：未填写旧版令牌"];

  dispatch_group_notify(g, dispatch_get_main_queue(), ^{
    if (revision != self->_saveGeneration) return;
    [self setTesting:NO];
    BOOL ok = YES;
    for (NSString *l in lines) if ([l hasPrefix:@"✕"]) ok = NO;
    [self show:[lines componentsJoinedByString:@"\n"] ok:ok];
    [[UINotificationFeedbackGenerator feedbackGeneratorForView:self.view] notificationOccurred:ok ? UINotificationFeedbackTypeSuccess : UINotificationFeedbackTypeError];
    [LBSiteData.shared refreshAll:nil];
  });
}

- (void)show:(NSString *)t ok:(BOOL)ok {
  _result.text = t;
  _result.textColor = ok ? LBTheme.ink : UIColor.systemRedColor;
  [self refreshStatus];
  if (_resultCard.hidden == (t.length > 0)) {
    [UIView animateWithDuration:0.25 animations:^{ self->_resultCard.hidden = t.length == 0; self->_resultCard.alpha = t.length ? 1 : 0; }];
  }
}

- (void)chooseFolderPressed {
  UIDocumentPickerViewController *doc = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder] asCopy:NO];
  doc.delegate = self;
  doc.allowsMultipleSelection = NO;
  [self presentViewController:doc animated:YES completion:nil];
}

- (void)resetFolderPressed {
  [LBMdStore.shared resetFolderToDefault];
  _folderLabel.text = [NSString stringWithFormat:@"当前目录：%@ (内置沙盒)", LBMdStore.shared.folderDisplayName];
  [self show:@"已恢复为默认沙盒目录" ok:YES];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
  (void)controller;
  if (!urls.count) return;
  NSURL *url = urls.firstObject;
  NSError *err = nil;
  BOOL ok = [LBMdStore.shared setFolderURL:url error:&err];
  if (ok) {
    if (![LBMdStore.shared migrateToArticleFoldersWithError:&err]) {
      [self show:err.localizedDescription ?: @"目录整理未完成，旧文件已保留" ok:NO];
      return;
    }
    _folderLabel.text = [NSString stringWithFormat:@"当前目录：%@ (自定义挂载)", LBMdStore.shared.folderDisplayName];
    if (LBGitHub.shared.configured) {
      [self show:@"已绑定目录，正在下载文章与附件…" ok:YES];
      [LBMdStore.shared syncFromGitHub:^(NSError *error) {
        [self show:error ? error.localizedDescription : @"文章与附件已下载，保留本地草稿与修改" ok:error == nil];
      }];
    } else {
      [self show:@"目录已绑定；登录站长账号后将自动下载文章与附件" ok:YES];
    }
  } else {
    [self show:err.localizedDescription ?: @"绑定目录失败" ok:NO];
  }
}
@end
