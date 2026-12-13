#import "LBMotion.h"
#import "LBLayout.h"
#import "LBAuth.h"
#import "LBArchive.h"
#import "LBNavigationController.h"
#import "LBChatTransition.h"

#pragma mark - Card cell
@interface LBSessionCell : UITableViewCell
@property (nonatomic, readonly) UILabel *sessionTitleLabel;
- (void)apply:(LBSession *)s unread:(BOOL)unread;
@end

@implementation LBSessionCell {
  UIVisualEffectView *_glass;
  LBAvatarView *_avatar;
  UILabel *_title, *_time, *_preview, *_chip;
  UIView *_dot;
  UIImageView *_replied;
  BOOL _hasTint, _unreadTint;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)rid {
  if ((self = [super initWithStyle:style reuseIdentifier:rid])) {
    self.backgroundColor = UIColor.clearColor;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    _glass = [LBTheme glassWithTint:[LBTheme.surface colorWithAlphaComponent:0.35] interactive:YES];
    _glass.cornerConfiguration = [UICornerConfiguration configurationWithUniformRadius:[UICornerRadius fixedRadius:26]];
    [self.contentView addSubview:_glass];
    UIView *c = _glass.contentView;

    _avatar = [LBAvatarView new];
    _title = [UILabel new];
    _title.font = [LBTheme mono:15 weight:UIFontWeightSemibold];
    _title.textColor = LBTheme.ink;
    _time = [UILabel new];
    _time.font = [LBTheme rounded:12 weight:UIFontWeightMedium];
    _time.textColor = LBTheme.muted;
    [_time setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    _preview = [UILabel new];
    _preview.font = [LBTheme wenkai:15 weight:UIFontWeightRegular];
    _preview.textColor = LBTheme.ink;
    _preview.numberOfLines = 2;
    _chip = [UILabel new];
    _chip.font = [LBTheme rounded:11 weight:UIFontWeightSemibold];
    _chip.textColor = LBTheme.accent;
    _dot = [UIView new];
    _dot.backgroundColor = LBTheme.accent;
    _dot.layer.cornerRadius = 5;
    _replied = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrowshape.turn.up.left.fill"]];
    _replied.tintColor = LBTheme.muted;
    _replied.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold];
    for (UIView *v in @[ _avatar, _title, _time, _preview, _chip, _dot, _replied ]) {
      v.translatesAutoresizingMaskIntoConstraints = NO;
      [c addSubview:v];
    }
    [NSLayoutConstraint activateConstraints:@[
      [_glass.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:6],
      [_glass.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-6],
      [_glass.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
      [_glass.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
      [_avatar.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:16],
      [_avatar.topAnchor constraintEqualToAnchor:c.topAnchor constant:16],
      [_avatar.widthAnchor constraintEqualToConstant:44],
      [_avatar.heightAnchor constraintEqualToConstant:44],
      [_title.leadingAnchor constraintEqualToAnchor:_avatar.trailingAnchor constant:12],
      [_title.topAnchor constraintEqualToAnchor:c.topAnchor constant:16],
      [_time.leadingAnchor constraintGreaterThanOrEqualToAnchor:_title.trailingAnchor constant:8],
      [_time.centerYAnchor constraintEqualToAnchor:_title.centerYAnchor],
      [_dot.leadingAnchor constraintEqualToAnchor:_time.trailingAnchor constant:8],
      [_dot.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-16],
      [_dot.centerYAnchor constraintEqualToAnchor:_title.centerYAnchor],
      [_dot.widthAnchor constraintEqualToConstant:10],
      [_dot.heightAnchor constraintEqualToConstant:10],
      [_replied.leadingAnchor constraintEqualToAnchor:_title.leadingAnchor],
      [_replied.firstBaselineAnchor constraintEqualToAnchor:_preview.firstBaselineAnchor],
      [_preview.leadingAnchor constraintEqualToAnchor:_title.leadingAnchor constant:0],
      [_preview.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-16],
      [_preview.topAnchor constraintEqualToAnchor:_title.bottomAnchor constant:5],
      [_chip.leadingAnchor constraintEqualToAnchor:_title.leadingAnchor],
      [_chip.topAnchor constraintEqualToAnchor:_preview.bottomAnchor constant:8],
      [_chip.bottomAnchor constraintEqualToAnchor:c.bottomAnchor constant:-14],
    ]];
  }
  return self;
}
- (UILabel *)sessionTitleLabel { return _title; }

- (void)apply:(LBSession *)s unread:(BOOL)unread {
  [_avatar setSession:s.sessionId];
  _title.text = [@"#" stringByAppendingString:s.shortId];
  _time.text = LBRelativeTime(s.last.createdAt);
  BOOL mine = ![s.last fromVisitor];
  _replied.hidden = !mine;
  NSString *text = [s.last.text stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
  _preview.text = mine ? [@"     " stringByAppendingString:text] : text;
  _preview.textColor = mine ? LBTheme.muted : LBTheme.ink;
  _preview.font = unread ? [LBTheme wenkai:15 weight:UIFontWeightSemibold] : [LBTheme wenkai:15 weight:UIFontWeightRegular];
  _chip.text = [NSString stringWithFormat:@"%ld 条消息 · %@", (long)s.sequence, LBRemaining(s.expiresAt)];
  _dot.alpha = unread ? 1 : 0;
  if (unread && LBShouldAnimate(YES)) {
    if (![_dot.layer animationForKey:@"dotBreathe"]) {
      CABasicAnimation *breathe = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
      breathe.fromValue = @(0.85);
      breathe.toValue = @(1.25);
      breathe.duration = 1.6;
      breathe.autoreverses = YES;
      breathe.repeatCount = HUGE_VALF;
      breathe.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
      [_dot.layer addAnimation:breathe forKey:@"dotBreathe"];
    }
  } else {
    [_dot.layer removeAnimationForKey:@"dotBreathe"];
    _dot.transform = CGAffineTransformIdentity;
  }
  if (!_hasTint || _unreadTint != unread) {
    _hasTint = YES; _unreadTint = unread;
    UIGlassEffect *g = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
    g.interactive = YES;
    g.tintColor = unread ? LBTheme.accentSoft : [LBTheme.surface colorWithAlphaComponent:0.35];
    _glass.effect = g;
  }
  self.isAccessibilityElement = YES;
  self.accessibilityTraits = UIAccessibilityTraitButton;
  self.accessibilityLabel = [NSString stringWithFormat:@"%@会话 #%@，%@，%@",
      unread ? @"未读，" : @"", s.shortId ?: @"", text ?: @"暂无内容", _chip.text ?: @""];
}
- (void)setHighlighted:(BOOL)h animated:(BOOL)a {
  // UIKit may repeat the same state while tracking; feedback belongs to edges.
  if (self.highlighted == h) return;
  [super setHighlighted:h animated:LBShouldAnimate(a)];
  if (!LBShouldAnimate(a)) { _glass.transform = CGAffineTransformIdentity; return; }
  if (h) {
    UIImpactFeedbackGenerator *f = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [f impactOccurredWithIntensity:0.65];
  }
  [UIView animateWithDuration:h ? 0.12 : 0.35 delay:0 usingSpringWithDamping:0.65 initialSpringVelocity:0
                      options:UIViewAnimationOptionAllowUserInteraction animations:^{
    self->_glass.transform = h ? CGAffineTransformMakeScale(0.975, 0.975) : CGAffineTransformIdentity;
  } completion:nil];
}
@end

#pragma mark - Inbox
@interface LBInboxViewController () <UITableViewDataSource, UITableViewDelegate>
@end

@implementation LBInboxViewController {
  UITableView *_table;
  NSTimer *_relativeTimer;
  UIView *_empty;
  UILabel *_emptyTitle, *_emptyBody;
  UIButton *_emptyButton, *_retryButton;
  NSTimer *_slowReadTimer;
  NSString *_pendingOpen;
  NSUInteger _openRevision;
  NSArray<LBSession *> *_displaySessions;
  NSArray<NSString *> *_displaySignatures;
  NSString *_rowsSignature;
  BOOL _visible, _needsReload, _returnToInitialPage, _swipeActive;
  UIView *_navHeaderView;
  UILabel *_navTitleLabel;
  UIStackView *_navSubtitleStack;
  UIImageView *_navSyncIcon;
  UILabel *_navSubtitleLabel;
  UIBarButtonItem *_gearItem, *_archiveItem;
}
- (void)viewDidLoad {
  [super viewDidLoad];
  _displaySessions = @[];
  self.title = @"终端留言";

  // Header Title View (Consistent typography with Posts, Memos and Dashboard)
  _navHeaderView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 220, 42)];
  _navHeaderView.translatesAutoresizingMaskIntoConstraints = NO;
  _navTitleLabel = [UILabel new];
  _navTitleLabel.text = @"终端留言";
  _navTitleLabel.font = [LBTheme rounded:18 weight:UIFontWeightBold];
  _navTitleLabel.textColor = LBTheme.ink;

  _navSyncIcon = [UIImageView new];
  _navSyncIcon.contentMode = UIViewContentModeScaleAspectFit;
  _navSyncIcon.tintColor = LBTheme.muted;
  _navSyncIcon.image = [UIImage systemImageNamed:@"bubble.left.and.text.bubble.right"];
  [_navSyncIcon.widthAnchor constraintEqualToConstant:12].active = YES;
  [_navSyncIcon.heightAnchor constraintEqualToConstant:12].active = YES;

  _navSubtitleLabel = [UILabel new];
  _navSubtitleLabel.font = [LBTheme rounded:12 weight:UIFontWeightMedium];
  _navSubtitleLabel.textColor = LBTheme.muted;

  _navSubtitleStack = [[UIStackView alloc] initWithArrangedSubviews:@[ _navSyncIcon, _navSubtitleLabel ]];
  _navSubtitleStack.axis = UILayoutConstraintAxisHorizontal;
  _navSubtitleStack.spacing = 4;
  _navSubtitleStack.alignment = UIStackViewAlignmentCenter;
  _navSubtitleStack.userInteractionEnabled = YES;
  [_navSubtitleStack addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(pull:)]];
  _navSubtitleStack.isAccessibilityElement = YES;
  _navSubtitleStack.accessibilityCustomActions = @[[[UIAccessibilityCustomAction alloc]
      initWithName:@"立即同步留言" target:self selector:@selector(accessibilitySyncInbox:)]];

  UIStackView *navStack = [[UIStackView alloc] initWithArrangedSubviews:@[ _navTitleLabel, _navSubtitleStack ]];
  navStack.axis = UILayoutConstraintAxisVertical;
  navStack.spacing = 2;
  navStack.alignment = UIStackViewAlignmentLeading;
  navStack.translatesAutoresizingMaskIntoConstraints = NO;
  [_navHeaderView addSubview:navStack];
  [NSLayoutConstraint activateConstraints:@[
    [_navHeaderView.heightAnchor constraintGreaterThanOrEqualToConstant:40],
    [navStack.topAnchor constraintEqualToAnchor:_navHeaderView.topAnchor constant:2],
    [navStack.bottomAnchor constraintEqualToAnchor:_navHeaderView.bottomAnchor constant:-2],
    [navStack.leadingAnchor constraintEqualToAnchor:_navHeaderView.leadingAnchor],
    [navStack.trailingAnchor constraintEqualToAnchor:_navHeaderView.trailingAnchor]
  ]];
  self.navigationItem.titleView = _navHeaderView;

  _table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
  _table.backgroundColor = UIColor.clearColor;
  _table.separatorStyle = UITableViewCellSeparatorStyleNone;
  _table.dataSource = self;
  _table.delegate = self;
  _table.rowHeight = UITableViewAutomaticDimension;
  _table.estimatedRowHeight = 120;
  _table.contentInset = UIEdgeInsetsMake(8, 0, 12, 0);
  [_table registerClass:LBSessionCell.class forCellReuseIdentifier:@"s"];
  UIRefreshControl *rc = [UIRefreshControl new];
  [rc addTarget:self action:@selector(pull:) forControlEvents:UIControlEventValueChanged];
  _table.refreshControl = rc;
  LBInstallContentScrollView(self, _table, nil);

  _gearItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"gearshape"]
                                               style:UIBarButtonItemStylePlain target:self action:@selector(openSettings)];
  _gearItem.accessibilityLabel = @"连接与设置";
  _archiveItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"archivebox"] style:UIBarButtonItemStylePlain target:self action:@selector(openArchive)];
  _archiveItem.accessibilityLabel = @"过期留言归档";
  self.navigationItem.rightBarButtonItems = [LBAPI.shared configured] ? @[ _gearItem, _archiveItem ] : @[ _gearItem ];

  [self buildEmptyState];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reload) name:UIAccessibilityReduceMotionStatusDidChangeNotification object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(reload) name:LBSyncDidChange object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(authDidChange) name:LBAuthSessionDidChangeNotification object:nil];
  [self renderInboxAnimated:NO];
}
- (void)authDidChange {
  if (![LBAPI.shared configured]) {
    LBClearListMotion(_table);
    _displaySignatures = nil;
    _displaySessions = @[];
    _rowsSignature = @"__unauthenticated__";
    [_table reloadData];
    if (self.navigationController.viewControllers.count > 1) {
      [self.navigationController popToRootViewControllerAnimated:NO];
    }
  }
  [self reload];
  if ([LBAPI.shared configured]) [LBSync.shared refresh:nil];
}
- (void)viewWillAppear:(BOOL)animated {
  [super viewWillAppear:animated];
  // Seed the first frame before UIKit starts the tab transition. Subsequent
  // appearances keep the current cells stable through an interactive return.
  if (!_displaySessions.count && !_table.window) [self renderInboxAnimated:NO];
  UIViewController *from = [self.transitionCoordinator viewControllerForKey:UITransitionContextFromViewControllerKey];
  if ([from isKindOfClass:LBArchiveViewController.class]) _returnToInitialPage = YES;
  if ([from isKindOfClass:LBChatViewController.class]) {
    _returnToInitialPage = !((LBChatViewController *)from).usesSessionTitleMotion;
  }
}
- (void)viewDidAppear:(BOOL)animated {
  [super viewDidAppear:animated];
  _visible = YES;
  [LBAuthSession.shared prefetchChatTicketIfNeeded];
  [_relativeTimer invalidate];
  __weak typeof(self) weakSelf = self;
  _relativeTimer = [NSTimer scheduledTimerWithTimeInterval:30 repeats:YES block:^(NSTimer *t) { [weakSelf reload]; }];
  [self reload];
  _relativeTimer.tolerance = 4;
  LBSync *sync = LBSync.shared;
  sync.inboxVisible = YES;
  // A quiet poll may have been deferred while another tab was visible.
  BOOL stale = sync.lastSync && -sync.lastSync.timeIntervalSinceNow >= 12;
  if ([LBAPI.shared configured] && !sync.lastError && !sync.isSyncing && (!sync.lastSync || stale)) [sync refresh:nil];
  if (_returnToInitialPage) {
    _returnToInitialPage = NO;
    // Only after a completed pop. Never move the root underneath an interactive back gesture.
    [UIView performWithoutAnimation:^{
      [self.view layoutIfNeeded];
      [self->_table setContentOffset:CGPointMake(0, -self->_table.adjustedContentInset.top) animated:NO];
    }];
  }
  if (_pendingOpen) { NSString *s = _pendingOpen; _pendingOpen = nil; [self openSession:s animated:YES]; }
}

- (void)viewWillDisappear:(BOOL)animated {
  [super viewWillDisappear:animated];
  LBClearListMotion(_table);
  _visible = NO;
  LBSync.shared.inboxVisible = NO;
  [_slowReadTimer invalidate]; _slowReadTimer = nil;
  _returnToInitialPage = NO; // A cancelled interactive pop must not leave a future reset queued.
  [_relativeTimer invalidate];
  _relativeTimer = nil;
}
- (void)dealloc {
  [_slowReadTimer invalidate];
  [_relativeTimer invalidate];
  [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)buildEmptyState {
  _empty = [UIView new];
  _empty.hidden = YES;
  _empty.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:_empty];
  UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"apple.terminal"]];
  icon.tintColor = LBTheme.accent;
  icon.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:46 weight:UIImageSymbolWeightLight];
  _emptyTitle = [UILabel new];
  _emptyTitle.font = [LBTheme rounded:22 weight:UIFontWeightBold];
  _emptyTitle.textColor = LBTheme.ink;
  _emptyBody = [UILabel new];
  _emptyBody.font = [LBTheme wenkai:15 weight:UIFontWeightRegular];
  _emptyBody.textColor = LBTheme.muted;
  _emptyBody.numberOfLines = 0;
  _emptyBody.textAlignment = NSTextAlignmentCenter;
  UIButtonConfiguration *bc = [UIButtonConfiguration prominentGlassButtonConfiguration];
  bc.title = @"使用 GitHub 统一登录";
  bc.image = [UIImage systemImageNamed:@"person.crop.circle.badge.checkmark"];
  bc.imagePadding = 8;
  bc.baseBackgroundColor = LBTheme.accent;
  bc.contentInsets = NSDirectionalEdgeInsetsMake(12, 22, 12, 22);
  __weak typeof(self) weakSelf = self;
  _emptyButton = [UIButton buttonWithConfiguration:bc primaryAction:[UIAction actionWithHandler:^(UIAction *a) { LBStartUnifiedSignIn(weakSelf); }]];
  _emptyButton.hidden = YES;
  UIButtonConfiguration *retry = [UIButtonConfiguration glassButtonConfiguration];
  retry.title = @"重新读取"; retry.image = [UIImage systemImageNamed:@"arrow.clockwise"]; retry.imagePadding = 8;
  _retryButton = [UIButton buttonWithConfiguration:retry primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
    [weakSelf pull:nil];
  }]];
  _retryButton.hidden = YES;
  UIStackView *st = [[UIStackView alloc] initWithArrangedSubviews:@[ icon, _emptyTitle, _emptyBody, _emptyButton, _retryButton ]];
  st.axis = UILayoutConstraintAxisVertical;
  st.alignment = UIStackViewAlignmentCenter;
  st.spacing = 12;
  [st setCustomSpacing:22 afterView:_emptyBody];
  st.translatesAutoresizingMaskIntoConstraints = NO;
  [_empty addSubview:st];
  [NSLayoutConstraint activateConstraints:@[
    [_empty.centerXAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.centerXAnchor],
    [_empty.centerYAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.centerYAnchor constant:-30],
    [_empty.widthAnchor constraintLessThanOrEqualToConstant:300],
    [_empty.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor constant:20],
    [_empty.trailingAnchor constraintLessThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-20],
    [st.topAnchor constraintEqualToAnchor:_empty.topAnchor], [st.bottomAnchor constraintEqualToAnchor:_empty.bottomAnchor],
    [st.leadingAnchor constraintEqualToAnchor:_empty.leadingAnchor], [st.trailingAnchor constraintEqualToAnchor:_empty.trailingAnchor],
  ]];
}
- (BOOL)accessibilitySyncInbox:(UIAccessibilityCustomAction *)action {
  if (![LBAPI.shared configured]) return NO;
  [self pull:nil];
  return YES;
}

- (void)pull:(id)sender {
  if (![LBAPI.shared configured]) { [self->_table.refreshControl endRefreshing]; return; }
  [LBSync.shared refresh:^(BOOL fresh) { [self->_table.refreshControl endRefreshing]; }];
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
  if (!decelerate && _needsReload) [self reload];
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView { if (_needsReload) [self reload]; }
- (void)reload {
  _needsReload = YES;
  // _visible becomes true only in didAppear, after a completed navigation transition.
  if (!_visible || _table.dragging || _table.decelerating) return;
  _needsReload = NO;
  [self renderInboxAnimated:YES];
}

- (void)renderInboxAnimated:(BOOL)animated {
  [self renderInboxAnimated:animated sync:LBSync.shared configured:LBAPI.shared.configured];
}

- (void)renderInboxAnimated:(BOOL)animated sync:(LBSync *)s configured:(BOOL)configured {
  LBAuthSession *auth = LBAuthSession.shared;
  BOOL needsSignIn = !auth.signedIn || auth.reauthenticationRequired;
  NSArray<UIBarButtonItem *> *barItems = configured ? @[ _gearItem, _archiveItem ] : @[ _gearItem ];
  if (![self.navigationItem.rightBarButtonItems isEqualToArray:barItems]) {
    self.navigationItem.rightBarButtonItems = barItems;
  }
  NSSet *unreadIDs = configured ? [s unreadSessionIDs] : nil;
  NSInteger unread = unreadIDs.count;
  NSString *subtitle = !configured
      ? (auth.reauthenticationRequired ? @"登录已过期" : needsSignIn ? @"未登录" : @"留言服务不可用")
      : unread ? [NSString stringWithFormat:@"%ld 个会话有新消息", (long)unread]
      : [NSString stringWithFormat:@"%lu 个进行中的会话", (unsigned long)s.sessions.count];
  NSString *symbol = !configured ? @"bubble.left.and.text.bubble.right" : (s.isSyncing ? @"arrow.triangle.2.circlepath" :
      (s.lastError ? @"exclamationmark.circle" : (s.lastSync ? @"checkmark.circle" : @"clock")));
  NSString *status = !configured ? nil : (s.isSyncing ? @"正在同步" :
      (s.lastError ? @"同步失败" : (s.lastSync ? @"已同步" : @"等待同步")));
  self.navigationItem.subtitle = nil;
  NSString *statusText = status ? [NSString stringWithFormat:@"%@ · %@", subtitle, status] : subtitle;
  _navSyncIcon.tintColor = !configured ? LBTheme.muted :
      (s.isSyncing ? LBTheme.accent : (s.lastError ? UIColor.systemRedColor : (unread ? UIColor.systemOrangeColor : UIColor.systemGreenColor)));
  LBUpdateNavigationFeedback(_navSyncIcon, _navSubtitleLabel, statusText, symbol, status ?: symbol,
      configured && s.isSyncing, configured && s.lastSync && !s.isSyncing && !s.lastError);
  _navSubtitleStack.accessibilityLabel = _navSubtitleLabel.text;
  _navSubtitleStack.accessibilityTraits = configured ? UIAccessibilityTraitButton : UIAccessibilityTraitStaticText;
  _navSubtitleStack.accessibilityHint = configured ? @"轻点立即同步留言" : nil;
  _empty.hidden = configured && s.sessions.count > 0;
  _emptyButton.hidden = configured || !needsSignIn;
  _retryButton.hidden = !configured || s.sessions.count || s.isSyncing || !s.lastError;
  BOOL waiting = _visible && configured && !s.sessions.count && s.isSyncing && (!s.lastSync || s.lastError);
  if (!waiting) {
    [_slowReadTimer invalidate]; _slowReadTimer = nil;
  } else if (!_slowReadTimer) {
    __weak typeof(self) weakSelf = self;
    _slowReadTimer = [NSTimer scheduledTimerWithTimeInterval:2 repeats:NO block:^(NSTimer *timer) {
      typeof(self) owner = weakSelf;
      if (!owner || owner->_slowReadTimer != timer) return;
      [timer invalidate];
      [owner reload];
    }];
  }
  if (!configured && needsSignIn) {
    _emptyTitle.text = auth.reauthenticationRequired ? @"登录已过期" : @"还没登录站长账号";
    _emptyBody.text = auth.reauthenticationRequired
        ? @"当前设备的站长会话已过期或已被撤销，重新验证 GitHub 身份后即可恢复接收留言。"
        : @"使用 GitHub 统一登录后，自动领取短期票据直连上海 CloudBase 接收访客留言并推送到锁屏。";
  } else if (!configured) {
    _emptyTitle.text = @"留言服务暂不可用";
    _emptyBody.text = @"可在连接与设置中检查当前账号的终端留言权限。";
  } else if (waiting) {
    _emptyTitle.text = @"正在读取留言…";
    _emptyBody.text = _slowReadTimer.valid ? nil : @"响应较慢，你可以先浏览其他页面。";
  } else if (s.lastError && !s.sessions.count) {
    _emptyTitle.text = @"暂时连不上";
    _emptyBody.text = s.lastError.localizedDescription;
  } else if (!s.lastSync && !s.sessions.count) {
    _emptyTitle.text = @"正在读取留言…";
    _emptyBody.text = nil;
  } else {
    _emptyTitle.text = @"终端很安静";
    _emptyBody.text = @"访客在 huowenlong.com 输入 chat 留言后，会第一时间出现在这里 ✨";
  }
  if (_swipeActive) return;
  NSMutableArray *parts = [NSMutableArray array];
  if (configured) {
    for (LBSession *session in s.sessions) [parts addObject:[NSString stringWithFormat:@"%@:%ld:%d", session.sessionId, (long)session.sequence, [unreadIDs containsObject:session.sessionId]]];
  }
  NSString *signature = configured ? [parts componentsJoinedByString:@"|"] : @"__unauthenticated__";
  if (![_rowsSignature isEqualToString:signature]) {
    _rowsSignature = signature;
    NSArray<LBSession *> *next = configured ? [s.sessions copy] : @[];
    NSArray *oldIDs = [_displaySessions valueForKey:@"sessionId"];
    NSArray *newIDs = [next valueForKey:@"sessionId"];
    BOOL applied = configured && LBApplyListMotion(_table, oldIDs, newIDs, _displaySignatures, parts,
        LBListKeepVisibleRow, animated && _displaySessions.count > 0, ^{ self->_displaySessions = next; });
    _displaySignatures = configured ? [parts copy] : nil;
    if (!applied) {
      LBClearListMotion(_table);
      _displaySessions = next;
      [UIView performWithoutAnimation:^{ [self->_table reloadData]; }];
    }
  }
}

- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)section { return _displaySessions.count; }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)ip {
  LBSessionCell *c = [t dequeueReusableCellWithIdentifier:@"s" forIndexPath:ip];
  LBResetListMotionCell(t, c);
  LBSession *s = _displaySessions[ip.row];
  [c apply:s unread:[LBSync.shared isUnread:s]];
  return c;
}
- (UILabel *)visibleSessionTitleForID:(NSString *)sessionID {
  CGRect viewport = UIEdgeInsetsInsetRect(_table.bounds, _table.adjustedContentInset);
  for (NSIndexPath *path in _table.indexPathsForVisibleRows) {
    if (path.row >= (NSInteger)_displaySessions.count ||
        ![_displaySessions[path.row].sessionId isEqualToString:sessionID]) continue;
    LBSessionCell *cell = (LBSessionCell *)[_table cellForRowAtIndexPath:path];
    UILabel *title = cell.sessionTitleLabel;
    CGRect frame = [title convertRect:title.bounds toView:_table];
    if (title.window && !CGRectIsEmpty(frame) && CGRectContainsRect(viewport, frame)) return title;
  }
  return nil;
}

- (void)openVisibleConversation:(LBSession *)session {
  UINavigationController *navigation = self.navigationController;
  if (navigation.topViewController != self) return;
  ++_openRevision; // A manual selection supersedes an outstanding notification refresh.
  LBChatViewController *chat = [[LBChatViewController alloc] initWithSession:session];
  NSString *sessionID = [session.sessionId copy];
  __weak typeof(self) weakSelf = self;
  [chat installSessionTitleMotionFromList:self titleSource:^UILabel *{
    return [weakSelf visibleSessionTitleForID:sessionID];
  }];
  [navigation pushViewController:chat animated:YES];
}

- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)ip {
  if (ip.row < (NSInteger)_displaySessions.count) [self openVisibleConversation:_displaySessions[ip.row]];
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)t trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)ip {
  LBSession *s = _displaySessions[ip.row];
  if (![LBSync.shared isUnread:s]) return nil;
  UIContextualAction *a = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal title:@"标为已读"
      handler:^(UIContextualAction *x, UIView *v, void (^done)(BOOL)) { [LBSync.shared markRead:s.sessionId upTo:s.lastUserSequence]; done(YES); }];
  a.image = [UIImage systemImageNamed:@"checkmark.message.fill"];
  a.backgroundColor = LBTheme.accent;
  return [UISwipeActionsConfiguration configurationWithActions:@[ a ]];
}
- (void)tableView:(UITableView *)tableView willBeginEditingRowAtIndexPath:(NSIndexPath *)indexPath {
  _swipeActive = YES;
  LBStyleSwipeActions(tableView);
}
- (void)tableView:(UITableView *)tableView didEndEditingRowAtIndexPath:(NSIndexPath *)indexPath {
  _swipeActive = NO;
  __weak typeof(self) weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    typeof(self) self = weakSelf;
    if (self && !self->_swipeActive) [self reload];
  });
}
- (UIContextMenuConfiguration *)tableView:(UITableView *)t contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)ip point:(CGPoint)point {
  if (ip.row >= (NSInteger)_displaySessions.count) return nil;
  LBSession *s = _displaySessions[ip.row];
  __weak typeof(self) weakSelf = self;
  return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
    typeof(self) self = weakSelf;
    if (!self) return nil;
    NSMutableArray *actions = [NSMutableArray array];
    if ([LBSync.shared isUnread:s]) {
      [actions addObject:[UIAction actionWithTitle:@"标为已读" image:[UIImage systemImageNamed:@"checkmark.circle"] identifier:nil handler:^(UIAction *a) {
        [LBSync.shared markRead:s.sessionId upTo:s.lastUserSequence];
        [self reload];
      }]];
    }
    [actions addObject:[UIAction actionWithTitle:@"进入会话" image:[UIImage systemImageNamed:@"bubble.left.and.text.bubble.right"] identifier:nil handler:^(UIAction *a) {
      [self openVisibleConversation:s];
    }]];
    return [UIMenu menuWithChildren:actions];
  }];
}

- (void)openSession:(NSString *)sid animated:(BOOL)animated {
  NSUInteger request = ++_openRevision;
  UINavigationController *nav = self.navigationController;
  // Only a newly selected inbox can drain the queue in viewDidAppear.
  // While a chat covers it, UIKit removes the inbox view from the window.
  if (!nav || (nav.topViewController == self && !self.viewIfLoaded.window)) {
    _pendingOpen = [sid copy];
    return;
  }
  _pendingOpen = nil;
  if (nav.presentedViewController) [nav dismissViewControllerAnimated:NO completion:nil];
  if ([nav.topViewController isKindOfClass:LBChatViewController.class]
      && [((LBChatViewController *)nav.topViewController).sessionId isEqualToString:sid]) return;
  LBSession *found = nil;
  for (LBSession *s in LBSync.shared.sessions) if ([s.sessionId isEqualToString:sid]) found = s;
  if (!found) { // opened from a cold launch: sync first
    NSUInteger era = LBAPI.shared.connectionRevision;
    __weak typeof(self) weakSelf = self;
    [LBSync.shared refresh:^(BOOL fresh) {
      typeof(self) owner = weakSelf;
      if (!owner || request != owner->_openRevision || era != LBAPI.shared.connectionRevision ||
          !LBAPI.shared.configured || nav.viewControllers.firstObject != owner || !nav.viewIfLoaded.window) return;
      for (LBSession *s in LBSync.shared.sessions) if ([s.sessionId isEqualToString:sid]) {
        [owner showNotificationSession:s animated:animated];
        break;
      }
    }];
    return;
  }
  [self showNotificationSession:found animated:animated];
}
- (void)showNotificationSession:(LBSession *)session animated:(BOOL)animated {
  UINavigationController *nav = self.navigationController;
  LBChatViewController *chat = [[LBChatViewController alloc] initWithSession:session];
  [nav setViewControllers:@[self, chat] animated:animated && nav.viewIfLoaded.window != nil];
}
- (void)openArchive {
  ++_openRevision;
  LBArchiveViewController *archive = [LBArchiveViewController new];
  LBEnableLeftSwipeForPush(archive, self, YES);
  [self.navigationController pushViewController:archive animated:LBShouldAnimate(YES)];
}
- (void)openSettings { LBPresentSettings(self); }
@end
