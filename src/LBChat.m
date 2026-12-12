#import "LBPolling.h"
#import "LBMotion.h"
#import "LBLayout.h"
#import "LBChatTransition.h"
#import "LBAuth.h"
#import "LBInboxCache.h"
#import "LBNavigationController.h"

#pragma mark - Bubble cell

@interface LBChatBubbleView : UIView
@end

@implementation LBChatBubbleView
+ (Class)layerClass { return CAGradientLayer.class; }
@end

@interface LBBubbleCell : UITableViewCell
- (void)apply:(LBMessage *)m showTime:(BOOL)showTime;
- (void)apply:(LBMessage *)m showTime:(BOOL)showTime isFollowup:(BOOL)isFollowup;
@end

@implementation LBBubbleCell {
  UIView *_bubble;
  UIVisualEffectView *_glass;
  CAGradientLayer *_fill;
  UILabel *_text, *_meta;
  NSLayoutConstraint *_lead, *_trail, *_metaH, *_bubbleTop, *_bubbleBottom;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)rid {
  if ((self = [super initWithStyle:style reuseIdentifier:rid])) {
    self.backgroundColor = UIColor.clearColor;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    _meta = [UILabel new];
    _meta.font = [LBTheme rounded:11 weight:UIFontWeightMedium];
    _meta.textColor = LBTheme.muted;
    _meta.textAlignment = NSTextAlignmentCenter;
    _bubble = [LBChatBubbleView new];
    _bubble.clipsToBounds = YES;
    // Visitor bubbles: glass. Owner bubbles: terracotta gradient (like the blog accent).
    _glass = [LBTheme glassWithTint:[LBTheme.surface colorWithAlphaComponent:0.4] interactive:NO];
    _glass.translatesAutoresizingMaskIntoConstraints = YES;
    _glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [_bubble addSubview:_glass];
    // The gradient and the bubble share one layer, so resizing a reused row
    // cannot leave a gradient or clipping path drawn at its previous width.
    _fill = (CAGradientLayer *)_bubble.layer;
    _fill.startPoint = CGPointMake(0, 0);
    _fill.endPoint = CGPointMake(1, 1);
    _text = [UILabel new];
    _text.numberOfLines = 0;
    _text.lineBreakMode = NSLineBreakByWordWrapping;
    _text.font = [LBTheme wenkai:16 weight:UIFontWeightRegular];
    for (UIView *v in @[ _meta, _bubble ]) { v.translatesAutoresizingMaskIntoConstraints = NO; [self.contentView addSubview:v]; }
    _text.translatesAutoresizingMaskIntoConstraints = NO;
    [_bubble addSubview:_text];
    _lead = [_bubble.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:14];
    _trail = [_bubble.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-14];
    _metaH = [_meta.heightAnchor constraintEqualToConstant:0];
    _bubbleTop = [_bubble.topAnchor constraintEqualToAnchor:_meta.bottomAnchor constant:3];
    _bubbleBottom = [_bubble.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-3];
    [NSLayoutConstraint activateConstraints:@[
      [_meta.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:2],
      [_meta.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
      [_meta.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor], _metaH,
      _bubbleTop, _bubbleBottom,
      [_bubble.widthAnchor constraintLessThanOrEqualToAnchor:self.contentView.widthAnchor multiplier:0.76],
      [_text.topAnchor constraintEqualToAnchor:_bubble.topAnchor constant:10],
      [_text.bottomAnchor constraintEqualToAnchor:_bubble.bottomAnchor constant:-10],
      [_text.leadingAnchor constraintEqualToAnchor:_bubble.leadingAnchor constant:14],
      [_text.trailingAnchor constraintEqualToAnchor:_bubble.trailingAnchor constant:-14],
    ]];
    UIContextMenuInteraction *menu = [[UIContextMenuInteraction alloc] initWithDelegate:(id)self];
    [_bubble addInteraction:menu];
  }
  return self;
}
- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)i configurationForMenuAtLocation:(CGPoint)p {
  NSString *t = _text.text;
  return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray *s) {
    return [UIMenu menuWithChildren:@[ [UIAction actionWithTitle:@"拷贝" image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil
                                                          handler:^(UIAction *a) {
                                                            UIPasteboard.generalPasteboard.string = t;
                                                            [[UISelectionFeedbackGenerator new] selectionChanged];
                                                          }] ]];
  }];
}
- (void)updateBubbleShapeForVisitor:(BOOL)visitor {
  UICornerRadius *round = [UICornerRadius fixedRadius:18];
  UICornerRadius *tail = [UICornerRadius fixedRadius:5];
  _bubble.cornerConfiguration = [UICornerConfiguration configurationWithUniformTopRadius:round
      bottomLeftRadius:visitor ? tail : round bottomRightRadius:visitor ? round : tail];
}
- (void)apply:(LBMessage *)m showTime:(BOOL)showTime {
  [self apply:m showTime:showTime isFollowup:NO];
}
- (void)apply:(LBMessage *)m showTime:(BOOL)showTime isFollowup:(BOOL)isFollowup {
  BOOL visitor = [m fromVisitor];
  _text.text = m.text;
  _text.textColor = visitor ? LBTheme.ink : UIColor.whiteColor;
  _glass.hidden = !visitor;
  UIColor *a = LBTheme.accent;
  UIColor *resolved = [a resolvedColorWithTraitCollection:self.traitCollection];
  CGFloat h = 0, s = 0, b = 0, al = 1;
  [resolved getHue:&h saturation:&s brightness:&b alpha:&al];
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _fill.colors = visitor ? nil : @[ (id)[UIColor colorWithHue:h saturation:s * 0.9 brightness:MIN(1, b * 1.18) alpha:1].CGColor, (id)resolved.CGColor ];
  [CATransaction commit];
  _bubble.alpha = m.pending ? 0.6 : 1;
  NSLayoutConstraint *alignment = visitor ? _lead : _trail;
  if (!alignment.active) {
    (visitor ? _trail : _lead).active = NO;
    alignment.active = YES;
  }
  NSString *meta = showTime ? LBRelativeTime(m.createdAt) : @"";
  if (m.failed) meta = @"发送失败 · 轻点气泡重试";
  else if (m.pending) meta = @"发送中…";
  _meta.text = meta;
  _meta.textColor = m.failed ? UIColor.systemRedColor : LBTheme.muted;
  _metaH.constant = meta.length ? 18 : 0;
  _bubbleTop.constant = isFollowup ? 1.0 : 3.0;
  _bubbleBottom.constant = isFollowup ? -1.0 : -3.0;
  self.isAccessibilityElement = YES;
  self.accessibilityTraits = m.failed ? UIAccessibilityTraitButton : UIAccessibilityTraitStaticText;
  self.accessibilityLabel = [NSString stringWithFormat:@"%@：%@%@", visitor ? @"访客" : @"我", m.text ?: @"",
      meta.length ? [NSString stringWithFormat:@"（%@）", meta] : @""];
  [self updateBubbleShapeForVisitor:visitor];
}
@end

#pragma mark - Chat
@interface LBChatViewController () <UITableViewDataSource, UITableViewDelegate, UITextViewDelegate, UIGestureRecognizerDelegate>
@property (nonatomic, readwrite) BOOL usesSessionTitleMotion;
@property (nonatomic, strong) UILabel *sessionMotionTitle;
@end

@interface LBChatTitleTransition : NSObject <UIViewControllerAnimatedTransitioning, LBNavigationSwipeAdjusting>
- (instancetype)initWithChat:(LBChatViewController *)chat source:(LBChatTitleSource)source opening:(BOOL)opening;
@end

static CGRect LBChatTitleRect(UILabel *label, UIView *host, BOOL displayed) {
  if (!label.window || label.window != host.window || CGRectIsEmpty(label.bounds)) return CGRectNull;
  CGRect text = [label textRectForBounds:label.bounds limitedToNumberOfLines:1];
  CALayer *visibleTitle = displayed ? label.layer.presentationLayer : nil;
  CALayer *visibleHost = displayed ? host.layer.presentationLayer : nil;
  if (visibleTitle && visibleHost) return [visibleTitle convertRect:text toLayer:visibleHost];
  return [label convertRect:text toView:host];
}

static void LBPositionChatTitle(UILabel *label, CGRect frame) {
  label.transform = CGAffineTransformMake(frame.size.width / label.bounds.size.width, 0, 0,
      frame.size.height / label.bounds.size.height, CGRectGetMidX(frame) - label.center.x,
      CGRectGetMidY(frame) - label.center.y);
}

static UIView *LBChatTitleRow(UILabel *label) {
  for (UIView *view = label; view; view = view.superview) {
    if ([view isKindOfClass:UITableViewCell.class]) return view;
  }
  return nil;
}

@implementation LBChatTitleTransition {
  __weak LBChatViewController *_chat;
  LBChatTitleSource _source;
  BOOL _opening, _reduceMotion;
  UIViewPropertyAnimator *_motion, *_swipeSettle;
  __weak UIView *_swipePage;
  CGAffineTransform _restingTransform;
  CGFloat _swipeOffset;
}

- (instancetype)initWithChat:(LBChatViewController *)chat source:(LBChatTitleSource)source opening:(BOOL)opening {
  if ((self = [super init])) {
    _chat = chat;
    _source = [source copy];
    _opening = opening;
    _reduceMotion = UIAccessibilityIsReduceMotionEnabled();
  }
  return self;
}

- (NSTimeInterval)transitionDuration:(id<UIViewControllerContextTransitioning>)context {
  NSTimeInterval duration = LBMotionValuesForKind(LBMotionNavigation).duration;
  return _reduceMotion ? .15 : duration * (_opening ? .83 : .78);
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
  UIView *chatPage = _opening ? to : from;
  CGRect frame = [context finalFrameForViewController:destination];
  if (!CGRectIsEmpty(frame)) to.frame = frame;
  if (_opening || from.superview != container) [container addSubview:to];
  else [container insertSubview:to belowSubview:from];
  [container layoutIfNeeded];
  [to layoutIfNeeded];

  UINavigationController *navigation = _chat.navigationController ?: destination.navigationController;
  [navigation.navigationBar layoutIfNeeded];
  UIView *host = navigation.view ?: container;
  UILabel *rowTitle = _source(), *chatTitle = _chat.sessionMotionTitle;
  CGRect rowRect = LBChatTitleRect(rowTitle, host, _opening);
  CGRect chatRect = LBChatTitleRect(chatTitle, host, !_opening);
  BOOL shareTitle = !_reduceMotion && !CGRectIsEmpty(rowRect) && (_opening || !CGRectIsEmpty(chatRect)) &&
      [rowTitle.text isEqualToString:chatTitle.text];
  CGFloat rowAlpha = rowTitle.alpha, titleAlpha = chatTitle.alpha, pageAlpha = chatPage.alpha;
  CGAffineTransform pageTransform = chatPage.transform;
  CGRect start = _opening ? rowRect : chatRect;
  CGRect end = _opening ? chatRect : rowRect;
  UILabel *movingTitle = nil;
  if (shareTitle) {
    movingTitle = [[UILabel alloc] initWithFrame:(CGRect){CGPointZero, start.size}];
    UILabel *startTitle = _opening ? rowTitle : chatTitle;
    movingTitle.text = startTitle.text;
    movingTitle.font = startTitle.font;
    movingTitle.textColor = startTitle.textColor;
    movingTitle.textAlignment = NSTextAlignmentCenter;
    movingTitle.accessibilityElementsHidden = YES;
    movingTitle.center = CGPointMake(CGRectGetMidX(start), CGRectGetMidY(start));
    rowTitle.alpha = 0;
    chatTitle.alpha = 0;
    [host addSubview:movingTitle];
  }

  BOOL interactive = context.isInteractive;
  LBMotionValues values = LBMotionValuesForKind(LBMotionNavigation);
  CGFloat direction = (container.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft) ? -1 : 1;
  CGFloat offset = !_reduceMotion && !interactive ? values.offset * direction : 0;
  if (_opening) {
    chatPage.alpha = 0;
    chatPage.transform = CGAffineTransformTranslate(pageTransform, offset, 0);
  }
  UICubicTimingParameters *timing = LBMotionNavigationCurve();
  _motion = [[UIViewPropertyAnimator alloc] initWithDuration:[self transitionDuration:context] timingParameters:timing];
  _motion.scrubsLinearly = YES;
  BOOL opening = _opening;
  if (offset != 0) [_motion addAnimations:^{
    chatPage.transform = opening ? pageTransform : CGAffineTransformTranslate(pageTransform, offset, 0);
  }];
  [_motion addAnimations:^{
    chatPage.alpha = opening ? pageAlpha : 0;
  } delayFactor:opening && shareTitle ? .32 : 0];
  if (movingTitle && !CGRectIsEmpty(end)) {
    [_motion addAnimations:^{ LBPositionChatTitle(movingTitle, end); }];
  } else if (movingTitle) {
    // UIKit mounts custom navigation titles on the first layout pass after push.
    [self animateOpeningTitle:movingTitle toward:chatTitle inView:host attempts:4];
  }
  if (interactive && !_reduceMotion) {
    _swipePage = chatPage;
    _restingTransform = pageTransform;
  }

  __weak typeof(self) weakSelf = self;
  LBChatTitleSource source = _source;
  [_motion addCompletion:^(UIViewAnimatingPosition position) {
    BOOL cancelled = context.transitionWasCancelled;
    [weakSelf finish];
    [UIView performWithoutAnimation:^{
      [movingTitle removeFromSuperview];
      if (shareTitle) {
        rowTitle.alpha = rowAlpha;
        chatTitle.alpha = titleAlpha;
      }
      if (cancelled) [to removeFromSuperview];
      if (!opening && !cancelled) [from removeFromSuperview];
      chatPage.alpha = pageAlpha;
      chatPage.transform = pageTransform;
    }];
    [context completeTransition:!cancelled];
#if DEBUG
    if (!cancelled && opening) LBRememberNavigationReplay(destination, [context viewControllerForKey:UITransitionContextFromViewControllerKey]);
#endif
    if (!cancelled && UIAccessibilityIsVoiceOverRunning()) {
      dispatch_async(dispatch_get_main_queue(), ^{
        if (navigation.topViewController != destination || !destination.viewIfLoaded.window) return;
        UIView *focus = opening ? chatTitle : LBChatTitleRow(source());
        if (focus.window) UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, focus);
      });
    }
  }];
  return _motion;
}

- (void)animateOpeningTitle:(UILabel *)movingTitle toward:(UILabel *)chatTitle inView:(UIView *)host
                   attempts:(NSUInteger)attempts {
  __weak typeof(self) weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 16 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    typeof(self) self = weakSelf;
    if (!self || !self->_motion || !movingTitle.superview) return;
    CGRect target = LBChatTitleRect(chatTitle, host, NO);
    if (!CGRectIsEmpty(target)) {
      [self->_motion addAnimations:^{ LBPositionChatTitle(movingTitle, target); }];
    } else if (attempts > 1) {
      [self animateOpeningTitle:movingTitle toward:chatTitle inView:host attempts:attempts - 1];
    } else {
      [self->_motion addAnimations:^{ movingTitle.alpha = 0; }];
    }
  });
}

- (void)moveWithSwipeOffset:(CGPoint)offset progress:(CGFloat)progress {
  _swipeOffset = offset.x;
  _swipePage.transform = CGAffineTransformTranslate(_restingTransform, offset.x, 0);
}

- (void)settleSwipeCommitting:(BOOL)commit progress:(CGFloat)progress velocity:(CGFloat)velocity {
  UIView *page = _swipePage;
  if (!page) return;
  CGFloat direction = _swipeOffset < 0 ? -1 : 1;
  CGFloat target = commit ? direction * CGRectGetWidth(page.bounds) : 0;
  CGFloat distance = target - _swipeOffset;
  CGFloat relativeVelocity = fabs(distance) > 1 ? MAX(-3, MIN(3, velocity / distance)) : 0;
  LBMotionValues values = LBMotionValuesForKind(LBMotionNavigation);
  UISpringTimingParameters *timing = [[UISpringTimingParameters alloc] initWithDampingRatio:values.damping
      initialVelocity:CGVectorMake(relativeVelocity, 0)];
  NSTimeInterval duration = MAX(.10, values.duration * .78 * (commit ? 1 - progress : progress));
  CGAffineTransform settling = CGAffineTransformTranslate(_restingTransform, target, 0);
  _swipeSettle = [[UIViewPropertyAnimator alloc] initWithDuration:duration timingParameters:timing];
  [_swipeSettle addAnimations:^{ page.transform = settling; }];
  [_swipeSettle startAnimation];
}

- (void)finish {
  if (_swipeSettle.state == UIViewAnimatingStateActive) [_swipeSettle stopAnimation:YES];
  _swipeSettle = nil;
  _motion = nil;
}
@end

@implementation LBChatViewController {
  LBSession *_session;
  NSUInteger _connectionRevision;
  NSMutableArray<LBMessage *> *_messages;
  NSInteger _cursor;
  BOOL _loading, _sending, _visible, _pendingTableUpdate, _didReadCache;
  NSInteger _pendingReadSequence;
  NSArray<LBMessage *> *_displayMessages;
  NSArray *_displayMessageSignatures;
  UITableView *_table;
  UISwipeGestureRecognizer *_returnSwipe;
  UIVisualEffectView *_composer;
  UITextView *_input;
  UILabel *_placeholder, *_counter;
  NSDictionary *_contact;
  NSError *_contactError;
  BOOL _contactLoading, _contactRequested;
  UIButton *_send;
  NSLayoutConstraint *_inputH;
  NSTimer *_poll;
  LBPollState _pollState;
  BOOL _appeared, _resumePending, _removed;
  BOOL _followBottom, _needsBottomScroll;
  CGSize _lastTableSize;
  CGFloat _lastTopInset;
}
- (instancetype)initWithSession:(LBSession *)s {
  if ((self = [super init])) {
    _session = s;
    _messages = [NSMutableArray array];
    _displayMessages = @[];
    _followBottom = YES;
    _needsBottomScroll = YES;
    _connectionRevision = LBAPI.shared.connectionRevision;
    if (s.expiresAt <= (long long)(NSDate.date.timeIntervalSince1970 * 1000)) {
      s.archived = YES;
    }
  }
  return self;
}
- (NSString *)sessionId { return _session.sessionId; }

- (void)installSessionTitleMotionFromList:(UIViewController *)list titleSource:(LBChatTitleSource)source {
  if (![list.navigationController isKindOfClass:LBNavigationController.class]) return;
  self.usesSessionTitleMotion = YES;
  LBNavigationController *navigation = (LBNavigationController *)list.navigationController;
  __weak typeof(self) weakSelf = self;
  [navigation registerNavigationMotionForDetail:self fromList:list allowsReverseSwipe:YES
      animatorProvider:^id<UIViewControllerAnimatedTransitioning>(BOOL opening) {
    LBChatViewController *chat = weakSelf;
    return chat ? [[LBChatTitleTransition alloc] initWithChat:chat source:source opening:opening] : nil;
  }];
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
  self.title = [@"#" stringByAppendingString:_session.shortId];
  self.navigationItem.subtitle = _session.archived ? @"过期归档 · 只读，不可继续回复" : [NSString stringWithFormat:@"访客会话 · %@", LBRemaining(_session.expiresAt)];
  if (self.usesSessionTitleMotion) {
    UILabel *title = [UILabel new];
    title.text = self.title;
    title.font = [LBTheme wenkai:17 weight:UIFontWeightSemibold];
    title.textColor = LBTheme.ink;
    title.accessibilityTraits |= UIAccessibilityTraitHeader;
    UIStackView *titleView = [[UIStackView alloc] initWithArrangedSubviews:@[ title ]];
    self.sessionMotionTitle = title;
    self.navigationItem.titleView = titleView;
  }
  _table = [UITableView new];
  _table.translatesAutoresizingMaskIntoConstraints = NO;
  _table.backgroundColor = UIColor.clearColor;
  _table.separatorStyle = UITableViewCellSeparatorStyleNone;
  _table.dataSource = self;
  _table.delegate = self;
  _table.rowHeight = UITableViewAutomaticDimension;
  _table.estimatedRowHeight = 60;
  _table.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
  _table.contentInset = UIEdgeInsetsMake(4, 0, 12, 0);
  [_table registerClass:LBBubbleCell.class forCellReuseIdentifier:@"b"];
  if (!_session.archived) [self buildComposer];
  // Resize the actual viewport above the composer. Safe-area insets belong to
  // UIKit; never subtract tab/keyboard heights from them a second time.
  LBInstallContentScrollView(self, _table, _composer.topAnchor);
  _returnSwipe = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(swipedBack:)];
  _returnSwipe.direction = UISwipeGestureRecognizerDirectionLeft;
  _returnSwipe.delegate = self;
  [_table addGestureRecognizer:_returnSwipe];
  [self updateReturnGesture:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateReturnGesture:)
      name:UIAccessibilityReduceMotionStatusDidChangeNotification object:nil];
  UIBarButtonItem *email = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"envelope"]
      style:UIBarButtonItemStylePlain target:self action:@selector(showContact)];
  email.accessibilityLabel = @"查看访客邮箱";
  self.navigationItem.rightBarButtonItem = email;
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(ownerAuthenticationChanged:)
      name:LBAuthSessionDidChangeNotification object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(chatDidActivate:)
      name:UIApplicationDidBecomeActiveNotification object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(chatWillResign:)
      name:UIApplicationWillResignActiveNotification object:nil];
  [self load:YES];
}
- (void)updateReturnGesture:(NSNotification *)notification {
  UINavigationController *navigation = self.navigationController;
  BOOL stackBack = [navigation isKindOfClass:LBNavigationController.class] &&
      [(LBNavigationController *)navigation handlesLeftSwipeForController:self];
  _returnSwipe.enabled = !stackBack && (!self.usesSessionTitleMotion || UIAccessibilityIsReduceMotionEnabled());
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
  UINavigationController *navigation = self.navigationController;
  return gestureRecognizer != _returnSwipe ||
      (navigation.topViewController == self && navigation.viewControllers.count > 1 &&
       !navigation.transitionCoordinator && !self.presentedViewController && !navigation.presentedViewController);
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
  if (gestureRecognizer != _returnSwipe) return YES;
  for (UIView *view = touch.view; view && view != _table; view = view.superview) {
    if ([view isKindOfClass:UIControl.class]) return NO;
  }
  return YES;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
  return gestureRecognizer == _returnSwipe && other == _table.panGestureRecognizer;
}
- (void)swipedBack:(UISwipeGestureRecognizer *)recognizer {
  if (recognizer.state == UIGestureRecognizerStateRecognized) {
    if (self.usesSessionTitleMotion) [self.navigationController popViewControllerAnimated:YES];
    else [self.navigationController popViewControllerAnimated:LBShouldAnimate(YES)];
  }
}
- (void)showContact {
  if (_contactLoading || _connectionRevision != LBAPI.shared.connectionRevision) return;
  if (_contactRequested && !_contactError) { [self presentContact]; return; }
  _contactLoading = YES;
  NSUInteger revision = _connectionRevision;
  __weak typeof(self) weakSelf = self;
  [LBAPI.shared fetchSessionContact:_session.sessionId done:^(NSDictionary *contact, NSError *error) {
    typeof(self) self = weakSelf;
    if (!self || revision != LBAPI.shared.connectionRevision) return;
    self->_contactLoading = NO;
    self->_contactRequested = YES;
    self->_contact = contact;
    self->_contactError = error;
    [self presentContact];
  }];
}
- (void)presentContact {
  if (!_visible || self.presentedViewController || _connectionRevision != LBAPI.shared.connectionRevision) return;
  NSString *email = [_contact[@"email"] isKindOfClass:NSString.class] ? _contact[@"email"] : nil;
  NSString *message = _contactError ? @"暂时无法读取邮箱，请稍后重试。" : (email.length ? email : @"访客未填写邮箱。");
  if (email.length) {
    BOOL enabled = [_contact[@"status"] isEqual:@"enabled"];
    message = [message stringByAppendingFormat:@"\n%@", enabled ? @"回复邮件通知已启用" : @"回复邮件通知已关闭"];
  }
  UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"访客邮箱" message:message preferredStyle:UIAlertControllerStyleAlert];
  if (email.length) [alert addAction:[UIAlertAction actionWithTitle:@"复制邮箱" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
    if (self->_connectionRevision == LBAPI.shared.connectionRevision) UIPasteboard.generalPasteboard.string = email;
  }]];
  [alert addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
  [self presentViewController:alert animated:YES completion:nil];
}
- (void)clearContact {
  _contact = nil;
  _contactError = nil;
  _contactRequested = NO;
  _contactLoading = NO;
}
- (void)buildComposer {
  _composer = [LBTheme glassWithTint:[LBTheme.surface colorWithAlphaComponent:0.25] interactive:NO];
  _composer.cornerConfiguration = [UICornerConfiguration capsuleConfigurationWithMaximumRadius:26];
  [self.view addSubview:_composer];
  UIView *c = _composer.contentView;
  _input = [UITextView new];
  _input.backgroundColor = UIColor.clearColor;
  _input.font = [LBTheme wenkai:16 weight:UIFontWeightRegular];
  _input.textColor = LBTheme.ink;
  _input.delegate = self;
  _input.textContainerInset = UIEdgeInsetsMake(10, 4, 10, 4);
  _placeholder = [UILabel new];
  _placeholder.text = @"回复访客…";
  _placeholder.font = _input.font;
  _placeholder.textColor = LBTheme.muted;
  _counter = [UILabel new];
  _counter.font = [LBTheme mono:11 weight:UIFontWeightMedium];
  _counter.textColor = LBTheme.muted;
  UIButtonConfiguration *bc = [UIButtonConfiguration prominentGlassButtonConfiguration];
  bc.image = [UIImage systemImageNamed:@"arrow.up" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightBold]];
  bc.baseBackgroundColor = LBTheme.accent;
  bc.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
  _send = [LBHitButton buttonWithConfiguration:bc primaryAction:[UIAction actionWithHandler:^(UIAction *a) { [self sendTapped]; }]];
  _send.accessibilityLabel = @"发送回复";
  _send.enabled = NO;

  UIButtonConfiguration *qc = [UIButtonConfiguration glassButtonConfiguration];
  qc.image = [UIImage systemImageNamed:@"sparkles" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightSemibold]];
  qc.baseForegroundColor = LBTheme.accent;
  qc.baseBackgroundColor = [LBTheme.accent colorWithAlphaComponent:0.12];
  qc.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
  UIButton *quick = [LBHitButton buttonWithConfiguration:qc primaryAction:nil];
  quick.showsMenuAsPrimaryAction = YES;
  quick.accessibilityLabel = @"常用短语";
  NSArray *phrases = @[
    @"收到，感谢你的留言！🙌",
    @"已确认该问题，稍后修复上线 🛠️",
    @"欢迎常来交流！☕",
    @"收到，祝你生活愉快 ✨",
    @"好的，没问题～"
  ];
  NSMutableArray *actions = [NSMutableArray array];
  __weak typeof(self) weakOwner = self;
  for (NSString *p in phrases) {
    [actions addObject:[UIAction actionWithTitle:p image:nil identifier:nil handler:^(UIAction *a) {
      typeof(self) owner = weakOwner;
      if (!owner) return;
      owner->_input.text = owner->_input.text.length ? [owner->_input.text stringByAppendingFormat:@" %@", p] : p;
      [owner textViewDidChange:owner->_input];
      [[UIImpactFeedbackGenerator feedbackGeneratorWithStyle:UIImpactFeedbackStyleLight forView:owner->_input] impactOccurred];
    }]];
  }
  quick.menu = [UIMenu menuWithTitle:@"常用快捷回复" children:actions];

  for (UIView *v in @[ quick, _input, _placeholder, _counter, _send ]) { v.translatesAutoresizingMaskIntoConstraints = NO; [c addSubview:v]; }
  _inputH = [_input.heightAnchor constraintEqualToConstant:40];
  [NSLayoutConstraint activateConstraints:@[
    [_composer.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor constant:12],
    [_composer.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-12],
    [_composer.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor constant:-8],
    [quick.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:7],
    [quick.bottomAnchor constraintEqualToAnchor:c.bottomAnchor constant:-7],
    [quick.widthAnchor constraintEqualToConstant:38],
    [quick.heightAnchor constraintEqualToConstant:38],
    [_input.leadingAnchor constraintEqualToAnchor:quick.trailingAnchor constant:6],
    [_input.topAnchor constraintEqualToAnchor:c.topAnchor constant:6],
    [_input.bottomAnchor constraintEqualToAnchor:c.bottomAnchor constant:-6], _inputH,
    [_placeholder.leadingAnchor constraintEqualToAnchor:_input.leadingAnchor constant:9],
    [_placeholder.centerYAnchor constraintEqualToAnchor:_input.topAnchor constant:20],
    [_send.leadingAnchor constraintEqualToAnchor:_input.trailingAnchor constant:6],
    [_send.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-7],
    [_send.bottomAnchor constraintEqualToAnchor:c.bottomAnchor constant:-7],
    [_send.widthAnchor constraintEqualToConstant:38],
    [_send.heightAnchor constraintEqualToConstant:38],
    [_counter.centerXAnchor constraintEqualToAnchor:_send.centerXAnchor],
    [_counter.bottomAnchor constraintEqualToAnchor:_send.topAnchor constant:-4],
  ]];
}
- (void)viewDidLayoutSubviews {
  [super viewDidLayoutSubviews];
  BOOL resized = !CGSizeEqualToSize(_lastTableSize, _table.bounds.size)
      || fabs(_lastTopInset - _table.adjustedContentInset.top) > 0.5;
  _lastTableSize = _table.bounds.size;
  _lastTopInset = _table.adjustedContentInset.top;
  if (_visible && !self.transitionCoordinator && (_needsBottomScroll || (resized && _followBottom))) [self scrollToBottom:NO];
}
- (void)scrollToBottom:(BOOL)animated {
  if (!_visible) { _needsBottomScroll = YES; return; }
  if (!_displayMessages.count) return;
  if (!self.viewIfLoaded.window || _table.bounds.size.height <= 0) {
    _needsBottomScroll = YES;
    return;
  }
  _needsBottomScroll = NO;
  [_table layoutIfNeeded];
  [_table scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:_displayMessages.count - 1 inSection:0]
                atScrollPosition:UITableViewScrollPositionBottom animated:LBShouldAnimate(animated)];
}
- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
  if (scrollView != _table || (!_table.dragging && !_table.decelerating)) return;
  CGFloat bottom = MAX(-_table.adjustedContentInset.top,
      _table.contentSize.height - _table.bounds.size.height + _table.adjustedContentInset.bottom);
  _followBottom = bottom - _table.contentOffset.y <= 44;
}
- (void)scheduleNextPoll {
  [_poll invalidate];
  _poll = nil;
  if (!_visible || _loading || _removed || _session.archived ||
      UIApplication.sharedApplication.applicationState != UIApplicationStateActive ||
      !LBAPI.shared.configured || _connectionRevision != LBAPI.shared.connectionRevision) return;
  NSTimeInterval delay = LBPollDelay(_pollState, 5, NSProcessInfo.processInfo.lowPowerModeEnabled);
  // Do not stretch the last poll past the point when the composer must lock.
  NSTimeInterval remaining = _session.expiresAt / 1000.0 - NSDate.date.timeIntervalSince1970;
  delay = MAX(.05, MIN(delay, remaining));
  __weak typeof(self) weakSelf = self;
  _poll = [NSTimer scheduledTimerWithTimeInterval:delay repeats:NO block:^(NSTimer *timer) {
    [weakSelf load:NO];
  }];
  _poll.tolerance = MAX(0, MIN(delay * .1, remaining - delay));
}
- (void)viewDidAppear:(BOOL)animated {
  [super viewDidAppear:animated];
  _appeared = YES;
  [self chatDidActivate:nil];
}
- (void)chatDidActivate:(NSNotification *)notification {
  if (!_appeared || _visible || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
  if (_connectionRevision != LBAPI.shared.connectionRevision || !LBAPI.shared.configured) { [self load:NO]; return; }
  _visible = YES;
  if (_pendingTableUpdate) [self reloadScrolling:NO];
  if (_followBottom) [self scrollToBottom:NO];
  if (_removed) return;
  if (_pendingReadSequence > 0 && !_session.archived) {
    [LBSync.shared markRead:_session.sessionId upTo:_pendingReadSequence];
  }
  _pendingReadSequence = 0;
  if (!_session.archived) LBSync.shared.activeSession = _session.sessionId;
  if (_resumePending || !_didReadCache) {
    _resumePending = NO;
    _pollState = (LBPollState){0};
    if (!_session.archived || !_didReadCache) [self load:!_didReadCache];
  } else {
    [self scheduleNextPoll];
  }
}
- (void)viewWillDisappear:(BOOL)animated {
  [super viewWillDisappear:animated];
  _appeared = NO;
  [self chatWillResign:nil];
}
- (void)chatWillResign:(NSNotification *)notification {
  if (!_visible) return;
  LBClearListMotion(_table);
  _visible = NO;
  _resumePending = YES;
  if ([LBSync.shared.activeSession isEqualToString:_session.sessionId]) LBSync.shared.activeSession = nil;
  [_poll invalidate];
  _poll = nil;
}

- (void)dealloc {
  [NSNotificationCenter.defaultCenter removeObserver:self];
  [_poll invalidate];
}

- (void)ownerAuthenticationChanged:(NSNotification *)notification {
  if (_connectionRevision != LBAPI.shared.connectionRevision || !LBAPI.shared.configured) [self load:NO];
}

- (void)applyMessages:(NSArray<LBMessage *> *)list cursor:(NSInteger)cursor animated:(BOOL)animated {
  _cursor = cursor;
  if (!list.count) return;
  NSMutableDictionary *known = [NSMutableDictionary dictionaryWithCapacity:_messages.count];
  for (LBMessage *old in _messages) if (old.mid) known[old.mid] = old;
  NSInteger maxVisitor = 0;
  for (LBMessage *message in list) {
    if (message.fromVisitor) maxVisitor = MAX(maxVisitor, message.sequence);
    LBMessage *old = known[message.mid];
    if (!old) { [_messages addObject:message]; known[message.mid] = message; }
    else { old.sequence = message.sequence; old.createdAt = message.createdAt; old.pending = NO; old.failed = NO; }
  }
  // Normal deltas append in order. An acknowledged local echo or a
  // pending reply can still require reordering, so check the merged list.
  BOOL needsSort = NO;
  NSInteger previous = 0;
  for (LBMessage *message in _messages) {
    NSInteger current = message.sequence ?: NSIntegerMax;
    if (current < previous) { needsSort = YES; break; }
    previous = current;
  }
  if (needsSort) [_messages sortUsingComparator:^NSComparisonResult(LBMessage *a, LBMessage *b) {
    NSInteger x = a.sequence ?: NSIntegerMax, y = b.sequence ?: NSIntegerMax;
    return x < y ? NSOrderedAscending : x > y ? NSOrderedDescending : NSOrderedSame;
  }];
  if (_session.archived) {
    NSInteger expected = 1;
    for (LBMessage *message in _messages) {
      if (message.sequence != expected) { self.navigationItem.prompt = @"部分旧消息在升级前已清理，仅展示仍可恢复的历史"; break; }
      expected = message.sequence + 1;
    }
  } else if (maxVisitor > 0) {
    if (_visible) [LBSync.shared markRead:_session.sessionId upTo:maxVisitor];
    else _pendingReadSequence = MAX(_pendingReadSequence, maxVisitor);
  }
  if (!_visible && !_displayMessages.count) {
    _displayMessages = _messages.copy;
    [UIView performWithoutAnimation:^{ [self->_table reloadData]; }];
  }
  [self reloadScrolling:animated];
}

- (void)load:(BOOL)first {
  if (_connectionRevision != LBAPI.shared.connectionRevision || !LBAPI.shared.configured) {
    [self clearContact];
    _pendingReadSequence = 0;
    LBClearListMotion(_table);
    _displayMessageSignatures = nil;
    [_messages removeAllObjects]; _displayMessages = @[];
    [UIView performWithoutAnimation:^{ [self->_table reloadData]; }];
    [_poll invalidate];
    self.navigationItem.subtitle = @"连接已变更，请返回会话列表";
    _input.editable = NO; _send.enabled = NO;
    return;
  }
  if (_loading || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
  [_poll invalidate];
  _poll = nil;
  if (!_session.archived && _session.expiresAt <= (long long)(NSDate.date.timeIntervalSince1970 * 1000)) {
    _session.archived = YES;
    _didReadCache = NO; _cursor = 0; _pendingReadSequence = 0;
    [_messages removeAllObjects]; [self reloadScrolling:NO];
    self.navigationItem.subtitle = @"过期归档 · 只读，不可继续回复";
    _input.editable = NO; _send.enabled = NO; _placeholder.text = @"归档会话只读";
    [_poll invalidate];
    if ([LBSync.shared.activeSession isEqualToString:_session.sessionId]) LBSync.shared.activeSession = nil;
  }
  _loading = YES;
  LBInboxCache *cache = LBInboxCache.shared;
  __weak typeof(self) weakSelf = self;
  dispatch_block_t refresh = ^{
    typeof(self) owner = weakSelf;
    if (!owner) return;
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
      owner->_loading = NO;
      owner->_didReadCache = NO;
      return;
    }
    [cache refreshMessagesForSession:owner->_session.sessionId archived:owner->_session.archived after:owner->_cursor
        done:^(NSArray<LBMessage *> *list, NSInteger cursor, NSError *error) {
      typeof(self) owner = weakSelf;
      if (!owner) return;
      owner->_loading = NO;
      if (owner->_connectionRevision != LBAPI.shared.connectionRevision || !LBAPI.shared.configured) { [owner load:NO]; return; }
      LBRecordPoll(&owner->_pollState, error != nil, !list.count);
      owner->_removed = error.code == 404 || error.code == 410;
      [owner scheduleNextPoll];
      if (error) {
        BOOL removed = owner->_removed;
        owner.navigationItem.prompt = removed && owner->_session.archived ? @"归档不存在或已被删除" : error.localizedDescription;
        if (removed) {
          [owner->_messages removeAllObjects]; [owner reloadScrolling:NO];
          owner.navigationItem.subtitle = @"会话已过期，只读";
          [owner->_poll invalidate]; owner->_input.editable = NO; owner->_send.enabled = NO;
        }
        if (!owner->_messages.count) owner->_table.backgroundView = LBNotice(@"exclamationmark.bubble", @"读取失败", owner.navigationItem.prompt, @"重试", ^{ [weakSelf load:YES]; });
        return;
      }
      if (list.count || !owner->_session.archived) owner.navigationItem.prompt = nil;
      owner->_table.backgroundView = nil;
      [owner applyMessages:list cursor:cursor animated:!first];
    }];
  };
  if (_didReadCache) { refresh(); return; }
  _didReadCache = YES;
  [cache cachedMessagesForSession:_session.sessionId archived:_session.archived done:^(NSArray<LBMessage *> *list, NSInteger cursor, NSError *error) {
    typeof(self) owner = weakSelf;
    if (!owner) return;
    if (owner->_connectionRevision != LBAPI.shared.connectionRevision || !LBAPI.shared.configured) {
      owner->_loading = NO; [owner load:NO]; return;
    }
    [owner applyMessages:list cursor:cursor animated:NO];
    refresh();
  }];
}
- (void)reloadScrolling:(BOOL)animated {
  _pendingTableUpdate = YES;
  if (!_visible || _table.dragging || _table.decelerating) return;
  _pendingTableUpdate = NO;
  NSArray<LBMessage *> *next = [_messages copy];
  NSMutableArray *signatures = [NSMutableArray arrayWithCapacity:next.count];
  LBMessage *previous = nil;
  for (LBMessage *message in next) {
    [signatures addObject:@[@(message.createdAt), @(message.pending), @(message.failed), message.text ?: @"",
        @(previous.createdAt), previous.sender ?: @""]];
    previous = message;
  }
  BOOL applied = next.count && LBApplyListMotion(_table, [_displayMessages valueForKey:@"mid"], [next valueForKey:@"mid"],
      _displayMessageSignatures, signatures, _followBottom ? LBListFollowBottom : LBListKeepVisibleRow,
      animated && _displayMessageSignatures != nil, ^{ self->_displayMessages = next; });
  _displayMessageSignatures = [signatures copy];
  if (!applied) {
    LBClearListMotion(_table);
    _displayMessages = next;
    [UIView performWithoutAnimation:^{ [self->_table reloadData]; }];
    if (_followBottom) [self scrollToBottom:animated];
  }
}

#pragma mark Table
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
  if (!decelerate && _pendingTableUpdate) [self reloadScrolling:NO];
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView { if (_pendingTableUpdate) [self reloadScrolling:NO]; }
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s { return _displayMessages.count; }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)ip {
  LBBubbleCell *c = [t dequeueReusableCellWithIdentifier:@"b" forIndexPath:ip];
  LBResetListMotionCell(t, c);
  LBMessage *m = _displayMessages[ip.row];
  BOOL isVisitor = [m fromVisitor];
  BOOL isFollowup = NO;
  if (ip.row > 0) {
    LBMessage *prev = _displayMessages[ip.row - 1];
    if ([prev fromVisitor] == isVisitor && (m.createdAt - prev.createdAt < 2 * 60 * 1000)) {
      isFollowup = YES;
    }
  }
  // Show a timestamp at the start and after a five-minute gap.
  BOOL show = ip.row == 0 || m.createdAt - _displayMessages[ip.row - 1].createdAt > 5 * 60 * 1000;
  [c apply:m showTime:show isFollowup:isFollowup];
  return c;
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)ip {
  LBMessage *m = _displayMessages[ip.row];
  if (m.failed && !_sending) [self deliver:m];
}

#pragma mark Compose
- (void)textViewDidChange:(UITextView *)tv {
  NSString *t = [tv.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  _placeholder.hidden = tv.text.length > 0;
  _send.enabled = !_session.archived && _connectionRevision == LBAPI.shared.connectionRevision && _session.expiresAt > (long long)(NSDate.date.timeIntervalSince1970 * 1000) && t.length > 0 && tv.text.length <= 500 && !_sending;
  NSInteger left = 500 - (NSInteger)tv.text.length;
  _counter.text = left < 60 ? [NSString stringWithFormat:@"%ld", (long)left] : @"";
  _counter.textColor = left < 0 ? UIColor.systemRedColor : LBTheme.muted;
  CGFloat h = MIN(140, MAX(40, [tv sizeThatFits:CGSizeMake(tv.bounds.size.width, CGFLOAT_MAX)].height));
  if (h != _inputH.constant) {
    _inputH.constant = h;
    tv.scrollEnabled = h >= 140;
    if (UIAccessibilityIsReduceMotionEnabled()) { [self.view layoutIfNeeded]; }
    else [UIView animateWithDuration:0.25 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0 options:0
                          animations:^{ [self.view layoutIfNeeded]; } completion:nil];
  }
}
- (void)sendTapped {
  NSString *t = [_input.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (_session.archived || _connectionRevision != LBAPI.shared.connectionRevision || _session.expiresAt <= (long long)(NSDate.date.timeIntervalSince1970 * 1000)) { [self load:NO]; return; }
  if (!t.length || t.length > 500 || _sending) return;
  LBMessage *m = [LBMessage new];
  m.mid = [LBAPI randomHex:16];
  m.sender = @"author";
  m.text = t;
  m.createdAt = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
  [_messages addObject:m];
  _input.text = @"";
  [self textViewDidChange:_input];
  [[UIImpactFeedbackGenerator feedbackGeneratorWithStyle:UIImpactFeedbackStyleSoft forView:_send] impactOccurred];
  [self deliver:m];
}
/// Retries reuse the same message ID, so the server deduplicates them.
- (void)deliver:(LBMessage *)m {
  if (_session.archived || _connectionRevision != LBAPI.shared.connectionRevision || _session.expiresAt <= (long long)(NSDate.date.timeIntervalSince1970 * 1000)) { [self load:NO]; return; }
  _followBottom = YES;
  _sending = YES;
  m.pending = YES;
  m.failed = NO;
  [self reloadScrolling:YES];
  [LBAPI.shared reply:_session.sessionId messageId:m.mid text:m.text done:^(LBMessage *saved, NSError *e) {
    self->_sending = NO;
    m.pending = NO;
    if (e) {
      m.failed = YES;
      self.navigationItem.prompt = e.localizedDescription;
      [[UINotificationFeedbackGenerator feedbackGeneratorForView:self.view] notificationOccurred:UINotificationFeedbackTypeError];
    } else {
      self.navigationItem.prompt = nil;
      m.sequence = saved.sequence;
      m.createdAt = saved.createdAt;
      self->_pollState = (LBPollState){0};
      [self load:NO];
      [LBSync.shared refresh:nil];
    }
    [self textViewDidChange:self->_input];
    [self reloadScrolling:NO];
  }];
}
@end
