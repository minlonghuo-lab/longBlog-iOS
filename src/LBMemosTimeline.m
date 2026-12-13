#import "LBResourcePolicy.h"
#import "LBImageLightbox.h"
#import "LBMotion.h"
#import "LBTransferProgressView.h"
#import "LBCardZoom.h"
#import "LBLayout.h"
#import "LBAuth.h"
#import "LBMemos.h"
#import "LBMemosOutbox.h"
#import "LBMemosCache.h"
#import "LBMemosDiskCache.h"
#import "LBMemoContentView.h"
#import <ImageIO/ImageIO.h>
#import "LBNavigationController.h"
#import "LBPostReader.h"
#import <Symbols/NSSymbolEffect.h>
#import <objc/runtime.h>
#import <math.h>

@interface LBMemosTimelineController () <UITableViewDataSource, UITableViewDelegate, UITableViewDataSourcePrefetching, UISearchResultsUpdating, UISearchControllerDelegate>
@end
@implementation LBMemosTimelineController {
  UITableView *_table;
  NSArray<NSDictionary *> *_rows, *_display;
  NSDictionary<NSString *, NSString *> *_snapshotVersions;
  NSDictionary *_snapshotHead; // Server order precedes the local pinned-first sort.
  __weak UIAlertController *_tagPicker;
  NSArray<NSString *> *_renderedIDs;
  NSArray *_renderedSignatures;
  NSString *_query, *_tag, *_state, *_nextQuery;
  NSUInteger _offset, _request, _context;
  BOOL _more, _loading, _visible, _searchDismissing, _needsRender, _needsReconcile;
  NSError *_error;
  NSNumber *_otherStateCount;
  NSTimer *_syncTimer;
  NSDate *_lastSync;
  NSArray<NSDictionary *> *_lastRenderedRows, *_filteredRows;
  NSString *_filteredQuery, *_filteredTag;
  UILabel *_cacheProgressLabel;
  LBTransferProgressView *_cacheProgressBar;
  UIView *_cacheProgressHeader;
  BOOL _cacheProgressNeedsLayout;
  BOOL _hasLocalSeed;
  UIView *_navHeaderView;
  UILabel *_navTitleLabel;
  UIStackView *_navSubtitleStack;
  UIImageView *_navSyncIcon;
  UILabel *_navSubtitleLabel;
  LBTransferProgressView *_navProgress;
  NSString *_navigationStatus;
  LBMemoOutboxJob *_navOutboxJob;
  UIBarButtonItem *_composeItem;
  UIBarButtonItem *_filterItem;
  UISearchController *_searchController;
  BOOL _lastMenuConfigured;
  BOOL _swipeActive; // swipe actions open/closing: reloadData would tear the row
  BOOL _checkingCloud;
  NSCache<NSString *, UIImage *> *_thumbnails;
  NSMutableDictionary<NSString *, NSHashTable<UIImageView *> *> *_thumbnailWaiters;
  NSOperationQueue *_thumbnailQueue;
  NSArray<LBMemoOutboxJob *> *_outboxJobs;
  NSArray<NSString *> *_lastOutboxSignature;
  NSMutableDictionary<id, NSNumber *> *_rowHeights;
  NSString *_lastMenuTag;
  BOOL _openingDetail;
  BOOL _navActionsPending;
}
- (instancetype)initWithArchived:(BOOL)archived {
  if ((self = [super init])) { _state = archived ? @"ARCHIVED" : @"NORMAL"; _rows = @[]; _display = @[]; _query = @""; _tag = @""; _rowHeights = [NSMutableDictionary dictionary]; }
  return self;
}
- (void)viewDidLoad {
  [super viewDidLoad];
  _thumbnails = [NSCache new]; _thumbnails.countLimit = 128; _thumbnails.totalCostLimit = 24 * 1024 * 1024;
  _thumbnailWaiters = [NSMutableDictionary dictionary];
  _thumbnailQueue = [NSOperationQueue new]; _thumbnailQueue.maxConcurrentOperationCount = 2;
  _thumbnailQueue.qualityOfService = NSQualityOfServiceUserInitiated;
  self.title = [_state isEqual:@"NORMAL"] ? @"说说" : @"说说归档";
  _table = LBGlassTable(self, self);
  _table.showsVerticalScrollIndicator = NO;
  _table.prefetchDataSource = self;
  UIRefreshControl *rc = [UIRefreshControl new]; [rc addTarget:self action:@selector(refresh) forControlEvents:UIControlEventValueChanged]; _table.refreshControl = rc;

  // Header Title View with Animated SF Symbol Micro-icon (Matching Articles Tab)
  _navHeaderView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 220, 42)];
  _navHeaderView.translatesAutoresizingMaskIntoConstraints = NO;
  _navTitleLabel = [UILabel new];
  _navTitleLabel.text = [_state isEqual:@"NORMAL"] ? @"说说" : @"说说归档";
  _navTitleLabel.font = [LBTheme rounded:18 weight:UIFontWeightBold];
  _navTitleLabel.textColor = LBTheme.ink;

  _navSyncIcon = [UIImageView new];
  _navSyncIcon.contentMode = UIViewContentModeScaleAspectFit;
  _navSyncIcon.tintColor = LBTheme.muted;
  _navSyncIcon.image = [UIImage systemImageNamed:@"text.bubble"];
  [_navSyncIcon.widthAnchor constraintEqualToConstant:12].active = YES;
  [_navSyncIcon.heightAnchor constraintEqualToConstant:12].active = YES;

  _navSubtitleLabel = [UILabel new];
  _navSubtitleLabel.font = [LBTheme rounded:12 weight:UIFontWeightMedium];
  _navSubtitleLabel.textColor = LBTheme.muted;

  _navSubtitleStack = [[UIStackView alloc] initWithArrangedSubviews:@[ _navSyncIcon, _navSubtitleLabel ]];
  _navSubtitleStack.axis = UILayoutConstraintAxisHorizontal;
  _navSubtitleStack.spacing = 4;
  _navSubtitleStack.alignment = UIStackViewAlignmentCenter;

  _navProgress = [LBTransferProgressView new];
  _navProgress.hidden = YES;
  UIStackView *navStack = [[UIStackView alloc] initWithArrangedSubviews:@[ _navTitleLabel, _navSubtitleStack, _navProgress ]];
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

  UISearchController *search = [[UISearchController alloc] initWithSearchResultsController:nil];
  search.searchResultsUpdater = self; search.delegate = self; search.obscuresBackgroundDuringPresentation = NO; search.hidesNavigationBarDuringPresentation = NO;
  search.searchBar.placeholder = @"搜索说说…";
  _searchController = search;
  self.navigationItem.hidesSearchBarWhenScrolling = NO;
  self.navigationItem.preferredSearchBarPlacement = UINavigationItemSearchBarPlacementStacked;
  self.navigationItem.searchBarPlacementAllowsToolbarIntegration = NO;
  _lastMenuConfigured = LBMemosClient.shared.configured;
  _lastMenuTag = [_tag copy];
  UIBarButtonItem *compose = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"square.and.pencil"] style:UIBarButtonItemStyleProminent target:self action:@selector(compose)];
  compose.accessibilityLabel = @"新建说说";
  _composeItem = compose;
  _filterItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"line.3.horizontal.decrease"] menu:[self filters]];
  _filterItem.accessibilityLabel = @"筛选与连接菜单";
  _filterItem.identifier = LBMemoNavigationActionsIdentifier;
  [self updateNavigationActionsAnimated:NO];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(changed:) name:LBMemosDidChange object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(authChanged:) name:LBAuthSessionDidChangeNotification object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(resumeInitialMemoPull:)
      name:LBNetworkConnectionRestored object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(cacheChanged:) name:LBMemosCacheDidChange object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(outboxChanged:) name:LBMemoOutboxDidChangeNotification object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(outboxProgress:) name:LBMemoOutboxProgressNotification object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(becameActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(resignedActive:) name:UIApplicationWillResignActiveNotification object:nil];
}
- (void)viewDidLayoutSubviews {
  [super viewDidLayoutSubviews];
  [self layoutCacheProgress];
}
- (void)updateCacheProgress {
  BOOL configured = [self timelineConfigured];
  NSDictionary *progress = [LBMemosClient.shared cacheProgress];
  NSUInteger total = [progress[@"initialTotal"] unsignedIntegerValue];
  if (configured && total) {
    if (!_cacheProgressLabel) {
      _cacheProgressHeader = [UIView new];
      _cacheProgressLabel = [UILabel new];
      _cacheProgressLabel.numberOfLines = 0;
      _cacheProgressLabel.font = [LBTheme textStyle:UIFontTextStyleCaption1];
      _cacheProgressLabel.adjustsFontForContentSizeCategory = YES;
      [_cacheProgressLabel registerForTraitChanges:@[ UITraitPreferredContentSizeCategory.class ]
          withTarget:self action:@selector(cacheProgressTypeSizeChanged)];
      _cacheProgressLabel.textColor = LBTheme.muted;
      [_cacheProgressHeader addSubview:_cacheProgressLabel];
      _cacheProgressBar = [LBTransferProgressView new];
      [_cacheProgressHeader addSubview:_cacheProgressBar];
    }
    NSUInteger complete = [progress[@"initialCompleted"] unsignedIntegerValue];
    _cacheProgressBar.hidden = NO;
    [_cacheProgressBar setCompleted:complete total:total];
    NSString *text = [NSString stringWithFormat:@"首次同步说说 · %lu%%", (unsigned long)(complete * 100 / total)];
    if ([progress[@"error"] boolValue] || _error) text = [text stringByAppendingString:@" · 已暂停，下拉重试"];
    if (![_cacheProgressLabel.text isEqualToString:text]) {
      _cacheProgressLabel.text = text;
      _cacheProgressNeedsLayout = YES;
    }
  } else {
    _cacheProgressLabel.text = nil;
    _cacheProgressBar.hidden = YES;
  }
  [self layoutCacheProgress];
}
- (void)cacheProgressTypeSizeChanged {
  _cacheProgressNeedsLayout = YES;
  [self.view setNeedsLayout];
}
- (void)layoutCacheProgress {
  CGFloat width = CGRectGetWidth(_table.bounds);
  if (!_cacheProgressLabel.text.length || width <= 32) {
    if (_table.tableHeaderView == _cacheProgressHeader) _table.tableHeaderView = nil;
    return;
  }
  if (!_cacheProgressNeedsLayout && _table.tableHeaderView == _cacheProgressHeader &&
      CGRectGetWidth(_cacheProgressHeader.bounds) == width) return;
  _cacheProgressNeedsLayout = NO;
  CGFloat labelWidth = width - 40;
  CGFloat height = ceil([_cacheProgressLabel sizeThatFits:CGSizeMake(labelWidth, CGFLOAT_MAX)].height);
  CGFloat barSpace = _cacheProgressBar.hidden ? 0 : 10;
  CGRect headerFrame = CGRectMake(0, 0, width, height + 18 + barSpace);
  _cacheProgressLabel.frame = CGRectMake(20, 5, labelWidth, height);
  _cacheProgressBar.frame = CGRectMake(20, height + 11, labelWidth, 3);
  if (_table.tableHeaderView != _cacheProgressHeader || !CGSizeEqualToSize(_cacheProgressHeader.frame.size, headerFrame.size)) {
    _cacheProgressHeader.frame = headerFrame;
    _table.tableHeaderView = _cacheProgressHeader;
  }
}
- (void)authChanged:(NSNotification *)note {
  if (!LBMemosClient.shared.configured) {
    _rows = @[]; _display = @[]; _outboxJobs = @[]; _filteredRows = nil; _hasLocalSeed = NO; _error = nil;
    if ([_state isEqual:@"NORMAL"] && self.navigationController.viewControllers.count > 1) {
      [self.navigationController popToRootViewControllerAnimated:NO];
    }
  }
  [self changed:note];
  if (_visible && LBMemosClient.shared.configured && !_loading) [self refresh];
}
- (UIMenu *)filters {
  __weak typeof(self) weakSelf = self;
  UIAction *connection = [UIAction actionWithTitle:@"账号与连接设置…" image:[UIImage systemImageNamed:@"person.crop.circle"] identifier:nil handler:^(UIAction *a) { LBMemosPresentConnection(weakSelf); }];
  if (!LBMemosClient.shared.configured) {
    return [UIMenu menuWithChildren:@[ connection ]];
  }
  UIAction *tags = [UIAction actionWithTitle:@"按标签筛选…" image:[UIImage systemImageNamed:@"number"] identifier:nil handler:^(UIAction *a) { [weakSelf pickTag]; }];
  if (_tag.length) {
    tags.state = UIMenuElementStateOn;
    tags.subtitle = [@"#" stringByAppendingString:_tag];
  }
  UIAction *clear = [UIAction actionWithTitle:@"清除标签筛选" image:[UIImage systemImageNamed:@"xmark.circle"] identifier:nil handler:^(UIAction *a) { [weakSelf applyTagFilter:@""]; }];
  UIAction *archives = [UIAction actionWithTitle:@"归档说说" image:[UIImage systemImageNamed:@"archivebox"] identifier:nil handler:^(UIAction *a) { [weakSelf openArchives]; }];
  NSArray<UIMenuElement *> *filterChildren = _tag.length ? @[ tags, clear ] : @[ tags ];
  UIMenu *filterGroup = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:filterChildren];
  UIMenu *manageGroup = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline
      children:[_state isEqual:@"NORMAL"] ? @[ archives, connection ] : @[ connection ]];
  return [UIMenu menuWithChildren:@[ filterGroup, manageGroup ]];
}
- (void)openArchives {
  LBMemosTimelineController *archive = [[LBMemosTimelineController alloc] initWithArchived:YES];
  LBEnableLeftSwipeForPush(archive, self, YES);
  [self.navigationController pushViewController:archive animated:YES];
}
- (void)viewDidAppear:(BOOL)animated {
  [super viewDidAppear:animated]; _visible = YES; _openingDetail = NO;
  [LBMemoContentView prewarmMemoEngine];
  [self updateNavigationActionsAnimated:YES];
  // Avoid redundant full array diff + menu reconstruction when popping back
  // from memo detail untouched; keeps zoom-back locked at 120Hz.
  if (!_hasLocalSeed || _needsRender || !_rows.count || _context != LBMemosClient.shared.generation) {
    [self loadCachedRows];
  }
  [self startSyncTimer];
  if (!_rows.count && !_loading) [self refresh];
  else {
    // Let zoom-back transitions settle before pinging the server so pop frames stay locked at 120Hz.
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      typeof(self) owner = weakSelf;
      if (owner && owner->_visible) [owner checkCloudChangesAndSyncIfNeeded];
    });
  }
}
- (void)viewWillDisappear:(BOOL)animated { [super viewWillDisappear:animated]; LBClearListMotion(_table); _visible = NO; [_syncTimer invalidate]; _syncTimer = nil; }
- (void)startSyncTimer {
  if (!_visible || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
  [_syncTimer invalidate]; __weak typeof(self) weakSelf = self;
  // Local-first: light change detection on timer, never recurring full syncs
  _syncTimer = [NSTimer scheduledTimerWithTimeInterval:60 repeats:YES block:^(NSTimer *timer) {
    (void)timer; typeof(self) self = weakSelf;
    if (!self || !self->_visible || self->_loading || self->_table.dragging || self->_table.decelerating || self->_searchDismissing || LBMemosClient.shared.busy || LBMemosClient.shared.authenticationRequired) return;
    [self checkCloudChangesAndSyncIfNeeded];
  }]; _syncTimer.tolerance = 10;
}
- (void)checkCloudChangesAndSyncIfNeeded {
  LBMemosClient *client = LBMemosClient.shared;
  if (_loading || _checkingCloud || !client.configured || client.authenticationRequired || client.busy) return;
  // A cold credential-bound disk cache is read-only, NOT /user/me proof.
  // The lightweight endpoint requires a live user; refresh validates first.
  NSDictionary *progress = client.cacheProgress;
  if (!client.user) { [self refresh]; return; }
  if (_needsReconcile) { [self refresh]; return; }
  if ([progress[@"initialPending"] boolValue] && ![progress[@"running"] boolValue]) {
    [self refresh]; return;
  }
  _checkingCloud = YES;
  NSUInteger request = _request, generation = client.generation;
  __weak typeof(self) weakSelf = self;
  [client checkLatestMemoState:_state done:^(NSDictionary *latest, NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      typeof(self) self = weakSelf;
      if (!self || generation != client.generation) return;
      self->_checkingCloud = NO;
      if (request != self->_request || error || !self->_visible || self->_loading) return;
      if ([self snapshotDiffersFromLatest:latest]) [self refresh];
    });
  }];
}
- (BOOL)snapshotDiffersFromLatest:(NSDictionary *)latest {
  if (latest[@"NORMAL"]) return ![_snapshotVersions isEqualToDictionary:latest];
  if (!latest) return _rows.count > 0;
  return ![_snapshotHead[@"id"] isEqual:latest[@"id"]] ||
         ![_snapshotHead[@"updatedTs"] isEqual:latest[@"updatedTs"]] ||
         ![_snapshotHead[@"pinned"] isEqual:latest[@"pinned"]];
}
- (void)installSnapshot:(NSArray<NSDictionary *> *)rows {
  _snapshotVersions = nil;
  _hasLocalSeed = YES;
  _snapshotHead = rows.firstObject;
  _rows = [self ordered:rows];
}
- (void)becameActive:(NSNotification *)note { (void)note; if (_visible) { [self startSyncTimer]; if (!_loading && !LBMemosClient.shared.authenticationRequired) [self checkCloudChangesAndSyncIfNeeded]; } }
- (void)resignedActive:(NSNotification *)note { (void)note; [_syncTimer invalidate]; _syncTimer = nil; }
- (void)loadCachedRows {
  if (!LBMemosClient.shared.configured) {
    _rows = @[];
    _hasLocalSeed = NO;
    [self render];
    return;
  }
  // Cache access may resolve a previous exact-credential binding for offline
  // reading; it never sets the client's verified user or enables writes.
  NSArray *cached = [LBMemosClient.shared cachedState:_state];
  if (cached && !_hasLocalSeed) {
    [self installSnapshot:cached]; _context = LBMemosClient.shared.generation; _error = nil;
    NSString *other = [_state isEqual:@"NORMAL"] ? @"ARCHIVED" : @"NORMAL";
    NSArray *cachedOther = [LBMemosClient.shared cachedState:other];
    if (cachedOther) _otherStateCount = @(cachedOther.count);
  }
  [self render];
}
- (void)resumeInitialMemoPull:(NSNotification *)notification {
  NSDictionary *progress = LBMemosClient.shared.cacheProgress;
  if (_visible && !_loading && [progress[@"initialPending"] boolValue] && ![progress[@"running"] boolValue])
    [self refresh];
}
- (void)cacheChanged:(NSNotification *)note {
  if (!_visible) return;
  if (_hasLocalSeed) [self updateCacheProgress];
  else [self loadCachedRows];
}
- (void)dealloc { [_syncTimer invalidate]; [_thumbnailQueue cancelAllOperations]; [NSObject cancelPreviousPerformRequestsWithTarget:self]; [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)refresh {
  if (_loading && _context == LBMemosClient.shared.generation) return;
  _otherStateCount = nil;
  _context = LBMemosClient.shared.generation; _request++; _loading = NO; _offset = 0; _more = NO;
  [self fetch:NO];
}
- (void)fetch:(BOOL)append {
  if (_loading) return;
  [self loadCachedRows];
  LBMemosClient *client = LBMemosClient.shared;
  if (!client.configured) { _rows = @[]; _error = nil; [_table.refreshControl endRefreshing]; [self render]; return; }
  _loading = YES; _error = nil; NSUInteger request = ++_request, context = _context;
  (void)append;
  [self render];
  void (^load)(void) = ^{
    // Read the backend's complete authenticated personal snapshot, not page 1.
    [client allState:self->_state text:@"" tag:@"" done:^(NSArray<NSDictionary *> *rows, NSString *revision, NSError *error) {
      if (request != self->_request || context != client.generation) return;
      self->_loading = error != nil ? NO : YES;
      if (error) [self->_table.refreshControl endRefreshing];
      self->_error = error;
      if (!error) { [self installSnapshot:rows]; self->_needsReconcile = NO; self->_offset = rows.count; self->_more = NO; }
      [self render];
      if (error) return;
      NSString *other = [self->_state isEqual:@"NORMAL"] ? @"ARCHIVED" : @"NORMAL";
      [client allState:other text:@"" tag:@"" done:^(NSArray<NSDictionary *> *others, NSString *otherRevision, NSError *otherError) {
        if (request != self->_request || context != client.generation) return;
        self->_loading = NO; [self->_table.refreshControl endRefreshing];
        self->_otherStateCount = otherError ? nil : @(others.count);
        if (!otherError) {
          if (revision && otherRevision) {
            self->_snapshotVersions = @{ self->_state: revision, other: otherRevision };
          }
          self->_lastSync = NSDate.date;
          [client reconcileCacheNormal:[self->_state isEqual:@"NORMAL"] ? rows : others archived:[self->_state isEqual:@"ARCHIVED"] ? rows : others];
        }
        [self render];
      }];
    }];
  };
  if (client.authenticationRequired) {
    _loading = NO; [_table.refreshControl endRefreshing];
    _error = [NSError errorWithDomain:@"LBMemos" code:401 userInfo:@{ NSLocalizedDescriptionKey:@"令牌已失效，请打开连接设置重新验证" }];
    [self render]; return;
  }
  if (client.user) load();
  else [client validate:^(NSDictionary *user, NSError *error) {
    if (request != self->_request || context != client.generation) return;
    if (error) { self->_loading = NO; self->_error = error; [self->_table.refreshControl endRefreshing]; [self render]; }
    else { [self loadCachedRows]; load(); }
  }];
}
- (void)changed:(NSNotification *)note {
  if (_context != LBMemosClient.shared.generation) {
    _rows = @[]; _display = @[]; _outboxJobs = @[]; _lastOutboxSignature = nil; _context = LBMemosClient.shared.generation; _request++; _loading = NO;
    _error = nil; _more = NO; _offset = 0; _otherStateCount = nil;
    _hasLocalSeed = NO; _lastSync = nil; _lastRenderedRows = nil;
    _checkingCloud = NO; _snapshotVersions = nil; _snapshotHead = nil; _needsReconcile = NO;
    [_table.refreshControl endRefreshing];
    [_tagPicker dismissViewControllerAnimated:NO completion:nil];
    _tag = @""; _query = @""; _nextQuery = @"";
    _searchController.searchBar.text = @"";
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(applySearch) object:nil];
    _filterItem.menu = [self filters]; _lastMenuTag = @"";
    [_rowHeights removeAllObjects];
    [_thumbnails removeAllObjects]; [_thumbnailWaiters removeAllObjects]; [_thumbnailQueue cancelAllOperations];
    _filteredRows = nil; _filteredQuery = nil; _filteredTag = nil;
    _cacheProgressLabel.text = nil;
    // Privacy reset is immediate, even during a gesture/search dismissal.
    LBClearListMotion(_table);
    _renderedIDs = nil; _renderedSignatures = nil;
    [_table reloadData]; _table.tableFooterView = nil; _table.backgroundView = nil;
    self.navigationItem.subtitle = nil;
    _navSubtitleLabel.text = @"连接已变更，请验证后刷新";
    [self render]; return;
  }
  NSDictionary *memo = note.userInfo[@"memo"]; NSNumber *deleted = note.userInfo[@"deletedID"];
  if (memo || deleted) {
    NSMutableArray *rows = [_rows mutableCopy]; NSNumber *identifier = memo[@"id"] ?: deleted;
    NSIndexSet *drop = [rows indexesOfObjectsPassingTest:^BOOL(NSDictionary *row, NSUInteger index, BOOL *stop) { return [row[@"id"] isEqual:identifier]; }];
    [rows removeObjectsAtIndexes:drop];
    // All records remain in the snapshot; filtering is applied only at render.
    if (memo && [memo[@"rowStatus"] isEqual:_state]) [rows addObject:memo];
    _snapshotVersions = nil;
    _rows = [self ordered:rows]; _otherStateCount = nil; _needsReconcile = YES; _request++; _loading = NO; _more = NO; // old offset is invalid after a write.
  }
  [self render];
  if (_visible && !_loading) [self refresh];
}
- (void)updateNavigationActionsAnimated:(BOOL)animated {
  UINavigationController *navigation = self.navigationController;
  id<UIViewControllerTransitionCoordinator> transition = navigation.transitionCoordinator;
  BOOL participating = [transition viewControllerForKey:UITransitionContextFromViewControllerKey] == self ||
      [transition viewControllerForKey:UITransitionContextToViewControllerKey] == self;
  // Install the first set for the incoming navigation item. Once installed,
  // keep it stable while UIKit carries the Glass controls through a transition.
  if (participating && self.navigationItem.rightBarButtonItems.count) {
    if (_navActionsPending) return;
    __weak typeof(self) weakSelf = self;
    _navActionsPending = [transition animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
      dispatch_async(dispatch_get_main_queue(), ^{
        typeof(self) owner = weakSelf;
        if (!owner) return;
        owner->_navActionsPending = NO;
        [owner updateNavigationActionsAnimated:animated];
      });
    }];
    if (_navActionsPending) return;
  }
  BOOL configured = [self timelineConfigured];
  if (![_lastMenuTag isEqualToString:_tag] || _lastMenuConfigured != configured) {
    _lastMenuTag = [_tag copy];
    _lastMenuConfigured = configured;
    _filterItem.menu = [self filters];
  }
  UISearchController *targetSearch = configured ? _searchController : nil;
  if (self.navigationItem.searchController != targetSearch) {
    if (!configured && _searchController.isActive) _searchController.active = NO;
    self.navigationItem.searchController = targetSearch;
  }
  NSArray<UIBarButtonItem *> *items = configured ? @[ _composeItem, _filterItem ] : @[ _filterItem ];
  if (![self.navigationItem.rightBarButtonItems isEqualToArray:items]) {
    BOOL shouldAnimate = LBShouldAnimate(animated) && _visible && self.viewIfLoaded.window && navigation.topViewController == self;
    [self.navigationItem setRightBarButtonItems:items animated:shouldAnimate];
  }
}

- (NSArray<LBMemoOutboxJob *> *)currentOutboxJobs {
  return LBMemosClient.shared.configured ? [LBMemoOutboxManager.shared jobsForCurrentAccount] : @[];
}

- (void)updateOutboxNavigationFeedbackWithJobs:(NSArray<LBMemoOutboxJob *> *)jobs {
  LBMemoOutboxJob *selected = nil;
  for (LBMemoOutboxJob *job in jobs.reverseObjectEnumerator) {
    if (job.state == LBMemoOutboxStateUploading || job.state == LBMemoOutboxStatePublishing) {
      selected = job;
      break;
    }
    if (!selected && (job.state == LBMemoOutboxStateQueued || job.state == LBMemoOutboxStateWaitingNetwork)) selected = job;
  }
  _navOutboxJob = selected;
  [self updateNavigationFeedback];
}

- (void)updateNavigationFeedback {
  BOOL configured = [self timelineConfigured];
  BOOL deleting = LBNavigationDeletionActive(self);
  BOOL busy = configured && (_loading || deleting);
  LBMemoOutboxJob *job = (configured && !deleting) ? _navOutboxJob : nil;
  _navProgress.hidden = job == nil;
  if (job) {
    double fraction = isfinite(job.progress) ? MIN(1.0, MAX(0.0, job.progress)) : 0;
    NSUInteger percentage = (NSUInteger)floor(fraction * 100);
    NSString *status = job.state == LBMemoOutboxStateUploading ? @"正在上传说说"
        : job.state == LBMemoOutboxStatePublishing ? @"正在发布说说"
        : job.state == LBMemoOutboxStateWaitingNetwork ? @"等待网络恢复" : @"等待发布说说";
    BOOL waiting = job.state == LBMemoOutboxStateWaitingNetwork || job.state == LBMemoOutboxStateQueued;
    NSString *text = waiting && !percentage ? status : [NSString stringWithFormat:@"%@ · %lu%%", status, (unsigned long)percentage];
    _navSyncIcon.tintColor = waiting ? LBTheme.muted : LBTheme.accent;
    [_navProgress setCompleted:percentage total:100];
    LBUpdateNavigationFeedback(_navSyncIcon, _navSubtitleLabel, text, waiting ? @"clock" : @"arrow.up", status, NO, NO);
    return;
  }
  NSString *symbol = busy ? @"arrow.triangle.2.circlepath"
      : (_error && configured ? @"exclamationmark.circle"
      : (!configured ? @"key.horizontal"
      : (_rows.count ? @"checkmark.circle" : @"text.bubble")));
  _navSyncIcon.tintColor = busy ? LBTheme.accent
      : (_error && configured ? UIColor.systemRedColor
      : (!configured ? LBTheme.muted
      : (_rows.count ? [UIColor colorWithRed:0.1 green:0.75 blue:0.4 alpha:1.0] : LBTheme.muted)));
  LBUpdateNavigationFeedback(_navSyncIcon, _navSubtitleLabel, deleting ? @"正在删除中" : (_navigationStatus ?: @""), symbol,
      deleting ? @"deleting" : symbol, busy, !busy && !_error && configured && _rows.count);
}

- (BOOL)timelineConfigured { return LBMemosClient.shared.configured; }

- (void)render {
  if (_swipeActive && !_needsRender) {
    // Safety net in case UIKit never reports the end of the swipe.
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      typeof(self) self = weakSelf;
      if (!self || !self->_swipeActive || !self->_needsRender || self->_table.isEditing) return;
      for (UITableViewCell *cell in self->_table.visibleCells) if (cell.isEditing || cell.showingDeleteConfirmation) return;
      self->_swipeActive = NO; [self render];
    });
  }
  _needsRender = YES;
  if (!_visible || _searchDismissing || _swipeActive || _table.dragging || _table.decelerating) return;
  _needsRender = NO;
  BOOL configured = [self timelineConfigured];
  if (!configured && _rows.count) _rows = @[];
  [self updateNavigationActionsAnimated:YES];
  NSArray<NSDictionary *> *nextDisplay = _display;
  BOOL searchChanged = ![_filteredQuery isEqualToString:_query] || ![_filteredTag isEqualToString:_tag];
  // Resource progress does not change the immutable rows/query/tag inputs.
  // Refilter only when one changes; retain all records for counts and writes.
  if (_filteredRows != _rows || ![_filteredQuery isEqualToString:_query] || ![_filteredTag isEqualToString:_tag]) {
    NSMutableArray *visible = [NSMutableArray array];
    for (NSDictionary *memo in _rows) {
      BOOL match = !_query.length || [memo[@"content"] rangeOfString:_query options:NSCaseInsensitiveSearch].location != NSNotFound;
      if (_tag.length) match = match && [memo[@"tagList"] containsObject:_tag];
      if (match) [visible addObject:memo];
    }
    nextDisplay = [visible copy];
    _filteredRows = _rows; _filteredQuery = [_query copy]; _filteredTag = [_tag copy];
  }
  NSUInteger normal = [_state isEqual:@"NORMAL"] ? _rows.count : _otherStateCount.unsignedIntegerValue;
  NSUInteger archived = [_state isEqual:@"ARCHIVED"] ? _rows.count : _otherStateCount.unsignedIntegerValue;
  NSString *counts = _otherStateCount ? [NSString stringWithFormat:@"共 %lu 条", (unsigned long)(normal+archived)] : [NSString stringWithFormat:@"共 %lu 条", (unsigned long)_rows.count];
  if (_query.length || _tag.length) counts = [NSString stringWithFormat:@"%lu 条匹配", (unsigned long)nextDisplay.count];
  NSString *status = !configured ? (LBAuthSession.shared.reauthenticationRequired ? @"登录已过期" : @"未登录") : _loading ? @"正在同步说说…" : _error ? @"同步失败" : counts;
  if (nextDisplay.count && _loading) status = [counts stringByAppendingString:@" · 同步中"];
  _navigationStatus = status;
  NSArray<LBMemoOutboxJob *> *jobs = [self currentOutboxJobs];
  [self updateOutboxNavigationFeedbackWithJobs:jobs];
  BOOL showOutbox = configured && [_state isEqualToString:@"NORMAL"] && !_query.length && !_tag.length;
  NSArray<LBMemoOutboxJob *> *nextJobs = showOutbox ? jobs : @[];
  NSMutableArray<NSString *> *outboxSig = [NSMutableArray arrayWithCapacity:nextJobs.count];
  for (LBMemoOutboxJob *j in nextJobs) {
    [outboxSig addObject:[NSString stringWithFormat:@"%@:%ld:%@", j.jobID, (long)j.state, j.lastError ?: @""]];
  }
  if (!nextDisplay.count && !nextJobs.count) {
    __weak typeof(self) weakSelf = self;
    BOOL reauth = LBAuthSession.shared.reauthenticationRequired;
    if (!configured) {
      _table.backgroundView = LBNotice(@"person.crop.circle.badge.checkmark", reauth ? @"登录已过期" : @"登录站长账号管理说说",
        reauth ? @"当前设备的站长会话已过期或已被撤销，重新验证 GitHub 身份后即可恢复管理说说。" : @"使用 GitHub 统一登录后，即可管理本人公开、登录可见及私密说说与归档。",
        @"使用 GitHub 统一登录", ^{ LBStartUnifiedSignIn(weakSelf); });
    } else if ((_tag.length || _query.length) && _rows.count) {
      NSString *hint = _tag.length ? [NSString stringWithFormat:@"当前标签为 #%@，可清除标签或更换关键词。", _tag] : @"试试其他关键词，或取消搜索。";
      _table.backgroundView = LBNotice(@"magnifyingglass", @"没有匹配的说说", hint,
        _tag.length ? @"清除标签筛选" : nil, ^{ [weakSelf applyTagFilter:@""]; });
    } else if (_error) {
      _table.backgroundView = LBNotice(@"text.bubble", @"读取失败", _error.localizedDescription, @"重试", ^{ [weakSelf refresh]; });
    } else if (_loading) {
      _table.backgroundView = LBNotice(@"text.bubble", @"正在读取…", @"", nil, nil);
    } else {
      BOOL archived = [_state isEqual:@"ARCHIVED"];
      _table.backgroundView = LBNotice(@"text.bubble", archived ? @"暂无归档说说" : @"还没有说说",
        archived ? @"归档的说说会显示在这里。" : @"轻点右上角新建说说，默认仅自己可见。", nil, nil);
    }
  } else _table.backgroundView = nil;
  [self updateCacheProgress];
  if (_more || (_error && _rows.count)) {
    UIButtonConfiguration *c = [UIButtonConfiguration glassButtonConfiguration]; c.title = _loading ? @"加载中…" : _error ? @"重试 / 刷新" : @"加载更多"; c.showsActivityIndicator = _loading;
    __weak typeof(self) weakSelf = self;
    UIButton *b = [UIButton buttonWithConfiguration:c primaryAction:[UIAction actionWithHandler:^(UIAction *a) { typeof(self) self = weakSelf; if (!self) return; if (self->_error) [self refresh]; else [self fetch:YES]; }]];
    b.enabled = !_loading; b.frame = CGRectMake(16, 8, MAX(1, _table.bounds.size.width-32), 44); b.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    UIView *footer = [[UIView alloc] initWithFrame:CGRectMake(0, 0, _table.bounds.size.width, 60)]; [footer addSubview:b]; _table.tableFooterView = footer;
  } else _table.tableFooterView = nil;
  if (![_lastRenderedRows isEqual:nextDisplay] || ![_lastOutboxSignature isEqual:outboxSig]) {
    _lastRenderedRows = [nextDisplay copy];
    _lastOutboxSignature = [outboxSig copy];
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    NSMutableArray *signatures = [outboxSig mutableCopy];
    for (LBMemoOutboxJob *job in nextJobs) [identifiers addObject:[@"job:" stringByAppendingString:job.jobID]];
    for (NSDictionary *memo in nextDisplay) {
      [identifiers addObject:[NSString stringWithFormat:@"memo:%@", memo[@"id"]]];
      [signatures addObject:memo];
    }
    BOOL applied = configured && LBApplyListMotion(_table, _renderedIDs, identifiers, _renderedSignatures, signatures,
        searchChanged ? LBListKeepOffset : LBListKeepVisibleRow, _renderedIDs.count > 0 || searchChanged, ^{
      self->_display = nextDisplay;
      self->_outboxJobs = nextJobs;
    });
    _renderedIDs = [identifiers copy];
    _renderedSignatures = [signatures copy];
    if (!applied) {
      _display = nextDisplay;
      _outboxJobs = nextJobs;
      LBClearListMotion(_table);
      [UIView performWithoutAnimation:^{ [self->_table reloadData]; }];
    }
  } else {
    _outboxJobs = nextJobs;
  }
}
- (void)outboxChanged:(NSNotification *)note {
  (void)note;
  if (_visible && (_table.dragging || _table.decelerating || _searchDismissing || _swipeActive)) {
    [self updateOutboxNavigationFeedbackWithJobs:[self currentOutboxJobs]];
  }
  [self render];
}
- (void)outboxProgress:(NSNotification *)note {
  if (!_visible) return;
  if ([_navOutboxJob.jobID isEqualToString:note.userInfo[@"jobID"]]) [self updateNavigationFeedback];
  else [self updateOutboxNavigationFeedbackWithJobs:[self currentOutboxJobs]];
}
- (NSArray<NSDictionary *> *)ordered:(NSArray<NSDictionary *> *)rows {
  return [rows sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
    BOOL pa = [a[@"pinned"] boolValue], pb = [b[@"pinned"] boolValue];
    if (pa != pb) return pa ? NSOrderedAscending : NSOrderedDescending;
    NSComparisonResult time = [b[@"displayTs"] compare:a[@"displayTs"]];
    return time == NSOrderedSame ? [b[@"id"] compare:a[@"id"]] : time;
  }];
}
- (void)deleteMemo:(NSDictionary *)memo permanently:(BOOL)permanent {
  if (LBNavigationDeletionActive(self)) return;
  LBMemosClient *client = LBMemosClient.shared;
  NSUInteger generation = client.generation;
  __weak typeof(self) weakSelf = self;
  dispatch_block_t finish = LBBeginNavigationDeletion(self, ^{ [weakSelf render]; });
  void (^report)(NSError *) = ^(NSError *error) {
    finish();
    if (error && client.generation == generation) LBMemosShowError(weakSelf, error);
  };
  if ([memo[@"rowStatus"] isEqual:@"ARCHIVED"]) { [client deleteArchived:memo done:report]; return; }
  [client updateMemo:memo fields:@{@"rowStatus":@"ARCHIVED"} done:^(NSDictionary *row, NSError *error) {
    if (error || client.generation != generation || !permanent) { report(error); return; }
    [client deleteArchived:row done:report];
  }];
}
- (void)confirmDeletionOfMemo:(NSDictionary *)memo {
  NSUInteger generation = _context;
  UIAlertController *confirm = [UIAlertController alertControllerWithTitle:@"永久删除说说？" message:@"正文无法恢复。不会自动删除可能被其他说说引用的附件文件。" preferredStyle:UIAlertControllerStyleAlert];
  [confirm addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
  [confirm addAction:[UIAlertAction actionWithTitle:@"永久删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *act) {
    if (generation != LBMemosClient.shared.generation) return;
    [self deleteMemo:memo permanently:YES];
  }]];
  [self presentViewController:confirm animated:YES completion:nil];
}
- (NSDictionary *)swipeMemoAtPath:(NSIndexPath *)path {
  NSInteger index = path.row - (NSInteger)_outboxJobs.count;
  if (_context != LBMemosClient.shared.generation || index < 0 || index >= (NSInteger)_display.count) return nil;
  return _display[index];
}
- (UIContextualAction *)stateActionForMemo:(NSDictionary *)memo title:(NSString *)title icon:(NSString *)icon fields:(NSDictionary *)fields {
  NSUInteger generation = _context;
  __weak typeof(self) weakSelf = self;
  UIContextualAction *action = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal title:title handler:^(UIContextualAction *a, UIView *view, void (^finish)(BOOL)) {
    if (!weakSelf || generation != LBMemosClient.shared.generation) { finish(NO); return; }
    finish(YES);
    [LBMemosClient.shared updateMemo:memo fields:fields done:^(NSDictionary *row, NSError *error) {
      if (error && weakSelf && generation == LBMemosClient.shared.generation) LBMemosShowError(weakSelf, error);
    }];
  }];
  action.image = [UIImage systemImageNamed:icon];
  return action;
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView leadingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)path {
  NSDictionary *memo = [self swipeMemoAtPath:path];
  if (!memo || [memo[@"rowStatus"] isEqual:@"ARCHIVED"]) return nil;
  BOOL pinned = [memo[@"pinned"] boolValue];
  UIContextualAction *pin = [self stateActionForMemo:memo title:pinned ? @"取消置顶" : @"置顶"
      icon:pinned ? @"pin.slash" : @"pin" fields:@{@"pinned":@(!pinned)}];
  pin.backgroundColor = UIColor.systemBlueColor;
  UISwipeActionsConfiguration *actions = [UISwipeActionsConfiguration configurationWithActions:@[pin]];
  actions.performsFirstActionWithFullSwipe = YES;
  return actions;
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)path {
  NSDictionary *memo = [self swipeMemoAtPath:path];
  if (!memo) return nil;
  BOOL archived = [memo[@"rowStatus"] isEqual:@"ARCHIVED"];
  NSUInteger generation = _context;
  __weak typeof(self) weakSelf = self;
  UIContextualAction *del = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:archived ? @"永久删除" : @"删除" handler:^(UIContextualAction *a, UIView *view, void (^finish)(BOOL)) {
    finish(NO);
    if (generation == LBMemosClient.shared.generation) [weakSelf confirmDeletionOfMemo:memo];
  }];
  del.image = [UIImage systemImageNamed:@"trash"];
  UIContextualAction *archive = [self stateActionForMemo:memo title:archived ? @"恢复" : @"归档"
      icon:archived ? @"arrow.uturn.backward" : @"archivebox" fields:@{@"rowStatus":archived ? @"NORMAL" : @"ARCHIVED"}];
  archive.backgroundColor = UIColor.systemOrangeColor;
  UIContextualAction *edit = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal title:@"编辑" handler:^(UIContextualAction *a, UIView *view, void (^finish)(BOOL)) {
    if (generation != LBMemosClient.shared.generation) { finish(NO); return; }
    finish(YES);
    [weakSelf editMemo:memo];
  }];
  edit.image = [UIImage systemImageNamed:@"square.and.pencil"];
  edit.backgroundColor = LBTheme.accent;
  UISwipeActionsConfiguration *actions = [UISwipeActionsConfiguration configurationWithActions:@[edit, archive, del]];
  actions.performsFirstActionWithFullSwipe = NO;
  return actions;
}
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)path point:(CGPoint)point {
  if (path.row < (NSInteger)_outboxJobs.count) return nil;
  NSInteger memoIndex = path.row - (NSInteger)_outboxJobs.count;
  if (memoIndex < 0 || memoIndex >= (NSInteger)_display.count) return nil;
  NSDictionary *memo = _display[memoIndex];
  NSUInteger generation = _context;
  BOOL archived = [memo[@"rowStatus"] isEqual:@"ARCHIVED"];
  BOOL pinned = [memo[@"pinned"] boolValue];
  __weak typeof(self) weakSelf = self;
  return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
    typeof(self) self = weakSelf;
    if (!self || generation != LBMemosClient.shared.generation) return nil;
    UIAction *open = [UIAction actionWithTitle:@"查看详情" image:[UIImage systemImageNamed:@"text.bubble"] identifier:nil handler:^(UIAction *a) {
      if (generation != LBMemosClient.shared.generation) return;
      [self openMemoDetail:memo];
    }];
    UIAction *edit = [UIAction actionWithTitle:@"编辑说说" image:[UIImage systemImageNamed:@"square.and.pencil"] identifier:nil handler:^(UIAction *a) {
      if (generation != LBMemosClient.shared.generation) return;
      [self editMemo:memo];
    }];
    UIAction *copy = [UIAction actionWithTitle:@"拷贝正文" image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil handler:^(UIAction *a) {
      if (generation != LBMemosClient.shared.generation) return;
      UIPasteboard.generalPasteboard.string = [memo[@"content"] isKindOfClass:NSString.class] ? memo[@"content"] : @"";
      [[UISelectionFeedbackGenerator new] selectionChanged];
    }];
    NSMutableArray *stateItems = [NSMutableArray array];
    if (!archived) {
      [stateItems addObject:[UIAction actionWithTitle:pinned ? @"取消置顶" : @"置顶" image:[UIImage systemImageNamed:pinned ? @"pin.slash" : @"pin"] identifier:nil handler:^(UIAction *a) {
        if (generation != LBMemosClient.shared.generation) return;
        [LBMemosClient.shared updateMemo:memo fields:@{@"pinned":@(!pinned)} done:^(NSDictionary *row, NSError *error) {
          if (error) LBMemosShowError(self, error);
        }];
      }]];
    }
    [stateItems addObject:[UIAction actionWithTitle:archived ? @"恢复到说说列表" : @"归档说说" image:[UIImage systemImageNamed:archived ? @"arrow.uturn.backward" : @"archivebox"] identifier:nil handler:^(UIAction *a) {
      if (generation != LBMemosClient.shared.generation) return;
      [LBMemosClient.shared updateMemo:memo fields:@{@"rowStatus":archived ? @"NORMAL" : @"ARCHIVED"} done:^(NSDictionary *row, NSError *error) {
        if (error) LBMemosShowError(self, error);
      }];
    }]];
    UIAction *del = [UIAction actionWithTitle:@"永久删除…" image:[UIImage systemImageNamed:@"trash"] identifier:nil handler:^(UIAction *a) {
      if (generation != LBMemosClient.shared.generation) return;
      [self confirmDeletionOfMemo:memo];
    }];
    del.attributes = UIMenuElementAttributesDestructive;
    UIMenu *openGroup = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[ open, edit, copy ]];
    UIMenu *stateGroup = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:stateItems];
    UIMenu *dangerGroup = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[ del ]];
    return [UIMenu menuWithChildren:@[ openGroup, stateGroup, dangerGroup ]];
  }];
}
// Same gate as the detail page: a verified user of the current connection.
- (void)editMemo:(NSDictionary *)memo {
  LBMemosClient *client = LBMemosClient.shared;
  if (!memo || self.presentedViewController) return;
  if (!client.configured || client.authenticationRequired) { LBMemosPresentConnection(self); return; }
  if (_context != client.generation) return; // row belongs to a previous connection
  if (!client.user) {
    NSUInteger generation = client.generation;
    __weak typeof(self) weakSelf = self;
    [client validate:^(NSDictionary *user, NSError *error) {
      typeof(self) self = weakSelf;
      if (!self || generation != LBMemosClient.shared.generation) return;
      if (error) LBMemosShowError(self, error);
      else if (user && self->_visible) [self editMemo:memo];
    }];
    return;
  }
  LBMemosEditor *editor = [[LBMemosEditor alloc] initWithMemo:memo saved:nil];
  LBNavigationController *nav = [[LBNavigationController alloc] initWithRootViewController:editor];
  nav.modalPresentationStyle = UIModalPresentationPageSheet; nav.sheetPresentationController.detents = @[ UISheetPresentationControllerDetent.largeDetent ];
  LBPresentStagedSheet(self, nav, nil);
}
- (void)tableView:(UITableView *)tableView willBeginEditingRowAtIndexPath:(NSIndexPath *)indexPath {
  _swipeActive = YES;
  LBStyleSwipeActions(tableView);
}
- (void)tableView:(UITableView *)tableView didEndEditingRowAtIndexPath:(NSIndexPath *)indexPath {
  _swipeActive = NO;
  if (!_needsRender) return;
  __weak typeof(self) weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    typeof(self) self = weakSelf;
    if (self && !self->_swipeActive && self->_needsRender) [self render];
  });
}
- (void)thumbnailTapped:(UITapGestureRecognizer *)tap {
  LBRecordLightboxTap(tap);
  NSArray<NSURL *> *localFiles = objc_getAssociatedObject(tap.view, "outboxLocalFiles");
  if (localFiles.count) {
    NSUInteger idx = [objc_getAssociatedObject(tap.view, "imageIndex") unsignedIntegerValue];
    if (self.presentedViewController) return;
    [[UIImpactFeedbackGenerator feedbackGeneratorWithStyle:UIImpactFeedbackStyleLight forView:self.view] impactOccurred];
    LBImageGalleryController *gallery = [[LBImageGalleryController alloc] initWithLocalFiles:localFiles initialIndex:idx];
    LBPresentMemoLightbox(self, gallery, tap.view);
    return;
  }
  NSArray<NSDictionary *> *allImages = objc_getAssociatedObject(tap.view, "allImages");
  NSUInteger imageIndex = [objc_getAssociatedObject(tap.view, "imageIndex") unsignedIntegerValue];
  NSUInteger generation = LBMemosClient.shared.generation;
  if (allImages.count > 1) {
    if (self.presentedViewController || !_visible || generation != LBMemosClient.shared.generation) return;
    [[UIImpactFeedbackGenerator feedbackGeneratorWithStyle:UIImpactFeedbackStyleLight forView:self.view] impactOccurred];
    LBImageGalleryController *gallery = [[LBImageGalleryController alloc] initWithMemoResources:allImages initialIndex:imageIndex generation:generation];
    LBPresentMemoLightbox(self, gallery, tap.view);
    return;
  }
  NSDictionary *resource = objc_getAssociatedObject(tap.view, "resource");
  if (!resource) return;
  NSURL *file = [LBMemosClient.shared cachedResource:resource];
  if (file.isFileURL) {
    [self openImagePreview:file sourceView:tap.view];
    return;
  }
  __weak typeof(self) weakOwner = self;
  __weak UIView *weakSource = tap.view;
  [LBMemosClient.shared downloadResource:resource done:^(NSURL *downloaded, NSError *error) {
    if (downloaded) {
      dispatch_async(dispatch_get_main_queue(), ^{
        typeof(self) owner = weakOwner;
        if (owner && owner->_visible && generation == LBMemosClient.shared.generation) {
          UIView *source = weakSource;
          if (![objc_getAssociatedObject(source, "resource") isEqual:resource]) source = nil;
          [owner openImagePreview:downloaded sourceView:source];
        }
      });
    }
  }];
}
- (void)openImagePreview:(NSURL *)file {
  [self openImagePreview:file sourceView:nil];
}
- (void)openImagePreview:(NSURL *)file sourceView:(UIView *)sourceView {
  if (self.presentedViewController || !file.isFileURL) return;
  [[UIImpactFeedbackGenerator feedbackGeneratorWithStyle:UIImpactFeedbackStyleLight forView:self.view] impactOccurred];
  LBReaderImageController *img = [[LBReaderImageController alloc] initWithLocalFile:file];
  LBPresentMemoLightbox(self, img, sourceView);
}

- (UIView *)buildThumbnailItem:(NSDictionary *)resource allImages:(NSArray<NSDictionary *> *)allImages group:(LBMemoThumbnailGroup *)group index:(NSUInteger)index width:(CGFloat)w height:(CGFloat)h {
  UIImageView *iv = [UIImageView new];
  iv.contentMode = UIViewContentModeScaleAspectFill;
  iv.clipsToBounds = YES;
  iv.layer.cornerRadius = 10;
  iv.layer.cornerCurve = kCACornerCurveContinuous;
  iv.layer.borderWidth = 0.5;
  iv.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
  iv.backgroundColor = LBTheme.accentSoft;
  iv.translatesAutoresizingMaskIntoConstraints = NO;
  iv.userInteractionEnabled = YES;
  iv.isAccessibilityElement = YES;
  iv.accessibilityTraits = UIAccessibilityTraitImage | UIAccessibilityTraitButton;
  iv.accessibilityLabel = allImages.count > 1
      ? [NSString stringWithFormat:@"说说配图 %lu/%lu，轻点预览并左右滑动切换", (unsigned long)(index + 1), (unsigned long)allImages.count]
      : @"说说配图，轻点预览大图";
  UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(thumbnailTapped:)];
  [iv addGestureRecognizer:tap];
  LBRegisterMemoThumbnail(group, index, iv);
  objc_setAssociatedObject(iv, "resource", resource, OBJC_ASSOCIATION_COPY_NONATOMIC);
  objc_setAssociatedObject(iv, "allImages", allImages, OBJC_ASSOCIATION_COPY_NONATOMIC);
  objc_setAssociatedObject(iv, "imageIndex", @(index), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  [NSLayoutConstraint activateConstraints:@[
    [iv.widthAnchor constraintEqualToConstant:w],
    [iv.heightAnchor constraintEqualToConstant:h]
  ]];
  [self loadThumbnail:resource localFile:nil intoView:iv];
  return iv;
}

// A nil view is a cache-only prefetch. Local outbox photos, prefetches
// and visible rows share one bounded decode queue and one waiter per key.
- (void)loadThumbnail:(NSDictionary *)resource localFile:(NSURL *)local intoView:(UIImageView *)iv {
  NSUInteger generation = LBMemosClient.shared.generation;
  NSString *fingerprint = local ? local.path : [LBMemosDiskCache fingerprint:resource];
  if (!fingerprint.length) return;
  NSString *key = [NSString stringWithFormat:@"%lu:%@:%@", (unsigned long)generation,
                   local ? @"outbox" : @"remote", fingerprint];
  UIImage *cached = [_thumbnails objectForKey:key];
  if (cached) { iv.image = cached; return; }
  NSHashTable *waiters = _thumbnailWaiters[key];
  if (waiters) { if (iv) [waiters addObject:iv]; return; }
  if (!iv) {
    // Reserve capacity for visible rows and avoid disk lookup on cache hits.
    if (!LBAllowsExtraWork()) return;
    if (_thumbnailQueue.operationCount >= 4) return;
    local = [LBMemosClient.shared cachedResource:resource];
    if (!local.isFileURL) return;
  }
  waiters = [NSHashTable weakObjectsHashTable];
  if (iv) [waiters addObject:iv];
  _thumbnailWaiters[key] = waiters;
  __weak typeof(self) weakSelf = self;
  void (^decode)(NSURL *, NSError *) = ^(NSURL *file, NSError *error) {
    typeof(self) owner = weakSelf;
    if (!owner || generation != LBMemosClient.shared.generation || owner->_thumbnailWaiters[key] != waiters) return;
    if (!file.isFileURL || (!waiters.allObjects.count && !local)) {
      [owner->_thumbnailWaiters removeObjectForKey:key]; return;
    }
    [owner->_thumbnailQueue addOperationWithBlock:^{
      @autoreleasepool {
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)file,
            (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCache:@NO});
        UIImage *img = nil; NSUInteger cost = 0;
        if (src) {
          NSDictionary *opts = @{
            (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (id)kCGImageSourceThumbnailMaxPixelSize: @(360),
            (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (id)kCGImageSourceShouldCacheImmediately: @YES
          };
          CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
          if (thumb) {
            cost = CGImageGetBytesPerRow(thumb) * CGImageGetHeight(thumb);
            img = [UIImage imageWithCGImage:thumb]; CGImageRelease(thumb);
          }
          CFRelease(src);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
          typeof(self) self = weakSelf;
          if (!self || generation != LBMemosClient.shared.generation || self->_thumbnailWaiters[key] != waiters) return;
          if (img) {
            [self->_thumbnails setObject:img forKey:key cost:cost];
            for (UIImageView *view in self->_thumbnailWaiters[key]) view.image = img;
          }
          [self->_thumbnailWaiters removeObjectForKey:key];
        });
      }
    }];
  };
  if (local) decode(local, nil);
  else [LBMemosClient.shared downloadResource:resource done:decode];
}

- (void)didReceiveMemoryWarning {
  [super didReceiveMemoryWarning];
  [_thumbnails removeAllObjects];
  [_rowHeights removeAllObjects];
}

- (void)populateThumbnails:(NSDictionary *)memo inCell:(LBCardCell *)cell {
  NSArray *resources = memo[@"resourceList"];
  if (![resources isKindOfClass:NSArray.class] || !resources.count) return;
  NSMutableArray<NSDictionary *> *images = [NSMutableArray array];
  for (NSDictionary *r in resources) {
    NSString *type = [r[@"type"] lowercaseString] ?: @"";
    if ([type hasPrefix:@"image/"]) [images addObject:r];
  }
  if (!images.count) return;
  LBMemoThumbnailGroup *group = [NSMapTable strongToWeakObjectsMapTable];

  if (images.count == 1) {
    UIView *item = [self buildThumbnailItem:images.firstObject allImages:images group:group index:0 width:180 height:120];
    [cell.mediaStack addArrangedSubview:item];
  } else if (images.count <= 3) {
    UIStackView *row = [UIStackView new];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 6;
    row.alignment = UIStackViewAlignmentCenter;
    for (NSUInteger i = 0; i < images.count; i++) {
      [row addArrangedSubview:[self buildThumbnailItem:images[i] allImages:images group:group index:i width:76 height:76]];
    }
    [row addArrangedSubview:[UIView new]];
    [cell.mediaStack addArrangedSubview:row];
  } else if (images.count == 4) {
    UIStackView *col = [UIStackView new];
    col.axis = UILayoutConstraintAxisVertical;
    col.spacing = 6;
    col.alignment = UIStackViewAlignmentLeading;
    for (int r = 0; r < 2; r++) {
      UIStackView *row = [UIStackView new];
      row.axis = UILayoutConstraintAxisHorizontal;
      row.spacing = 6;
      for (int c = 0; c < 2; c++) {
        NSUInteger idx = (NSUInteger)(r * 2 + c);
        [row addArrangedSubview:[self buildThumbnailItem:images[idx] allImages:images group:group index:idx width:76 height:76]];
      }
      [row addArrangedSubview:[UIView new]];
      [col addArrangedSubview:row];
    }
    [cell.mediaStack addArrangedSubview:col];
  } else if (images.count == 8) {
    // Even count 8 -> symmetric 4x2 grid (zero orphan row)
    UIStackView *col = [UIStackView new];
    col.axis = UILayoutConstraintAxisVertical;
    col.spacing = 6;
    col.alignment = UIStackViewAlignmentLeading;
    for (NSUInteger r = 0; r < 2; r++) {
      UIStackView *row = [UIStackView new];
      row.axis = UILayoutConstraintAxisHorizontal;
      row.spacing = 6;
      for (NSUInteger c = 0; c < 4; c++) {
        NSUInteger idx = r * 4 + c;
        [row addArrangedSubview:[self buildThumbnailItem:images[idx] allImages:images group:group index:idx width:62 height:62]];
      }
      [row addArrangedSubview:[UIView new]];
      [col addArrangedSubview:row];
    }
    [cell.mediaStack addArrangedSubview:col];
  } else {
    UIStackView *col = [UIStackView new];
    col.axis = UILayoutConstraintAxisVertical;
    col.spacing = 6;
    col.alignment = UIStackViewAlignmentLeading;
    NSUInteger total = MIN(9, images.count);
    for (NSUInteger i = 0; i < total; i += 3) {
      UIStackView *row = [UIStackView new];
      row.axis = UILayoutConstraintAxisHorizontal;
      row.spacing = 6;
      for (NSUInteger j = i; j < MIN(i + 3, total); j++) {
        UIView *item = [self buildThumbnailItem:images[j] allImages:images group:group index:j width:68 height:68];
        if (j == 8 && images.count > 9) {
          UILabel *more = [UILabel new];
          more.text = [NSString stringWithFormat:@"+%lu", (unsigned long)(images.count - 9)];
          more.font = [LBTheme rounded:16 weight:UIFontWeightBold];
          more.textColor = UIColor.whiteColor;
          more.textAlignment = NSTextAlignmentCenter;
          more.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];
          more.translatesAutoresizingMaskIntoConstraints = NO;
          [item addSubview:more];
          [NSLayoutConstraint activateConstraints:@[
            [more.leadingAnchor constraintEqualToAnchor:item.leadingAnchor],
            [more.trailingAnchor constraintEqualToAnchor:item.trailingAnchor],
            [more.topAnchor constraintEqualToAnchor:item.topAnchor],
            [more.bottomAnchor constraintEqualToAnchor:item.bottomAnchor]
          ]];
        }
        [row addArrangedSubview:item];
      }
      [row addArrangedSubview:[UIView new]];
      [col addArrangedSubview:row];
    }
    [cell.mediaStack addArrangedSubview:col];
  }
}

- (void)populateLocalThumbnails:(NSArray<NSURL *> *)files inCell:(LBCardCell *)cell {
  if (!files.count) return;
  UIStackView *col = [UIStackView new];
  col.axis = UILayoutConstraintAxisVertical;
  col.spacing = 6;
  col.alignment = UIStackViewAlignmentLeading;
  LBMemoThumbnailGroup *group = [NSMapTable strongToWeakObjectsMapTable];
  NSUInteger total = MIN(4, files.count);
  NSUInteger cols = (total == 1) ? 1 : (total == 2 || total == 4 ? 2 : 3);
  CGFloat side = (total == 1) ? 120 : 72;
  for (NSUInteger i = 0; i < total; i += cols) {
    UIStackView *row = [UIStackView new];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.spacing = 6;
    for (NSUInteger j = i; j < MIN(i + cols, total); j++) {
      NSURL *fileURL = files[j];
      UIImageView *iv = [UIImageView new];
      iv.contentMode = UIViewContentModeScaleAspectFill;
      iv.clipsToBounds = YES;
      iv.layer.cornerRadius = 10;
      iv.layer.cornerCurve = kCACornerCurveContinuous;
      iv.backgroundColor = LBTheme.accentSoft;
      iv.translatesAutoresizingMaskIntoConstraints = NO;
      iv.userInteractionEnabled = YES;
      UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(thumbnailTapped:)];
      [iv addGestureRecognizer:tap];
      LBRegisterMemoThumbnail(group, j, iv);
      objc_setAssociatedObject(iv, "outboxLocalFiles", files, OBJC_ASSOCIATION_COPY_NONATOMIC);
      objc_setAssociatedObject(iv, "imageIndex", @(j), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      [NSLayoutConstraint activateConstraints:@[
        [iv.widthAnchor constraintEqualToConstant:(total == 1 ? 160 : side)],
        [iv.heightAnchor constraintEqualToConstant:side]
      ]];
      [self loadThumbnail:nil localFile:fileURL intoView:iv];
      [row addArrangedSubview:iv];
    }
    [row addArrangedSubview:[UIView new]];
    [col addArrangedSubview:row];
  }
  [cell.mediaStack addArrangedSubview:col];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return _outboxJobs.count + _display.count; }
- (CGFloat)tableView:(UITableView *)tableView estimatedHeightForRowAtIndexPath:(NSIndexPath *)path {
  (void)tableView;
  NSInteger memoIndex = path.row - (NSInteger)_outboxJobs.count;
  if (memoIndex >= 0 && memoIndex < (NSInteger)_display.count) {
    id key = _display[memoIndex][@"id"];
    NSNumber *cached = key ? _rowHeights[key] : nil;
    if (cached && cached.doubleValue > 44.0) return cached.doubleValue;
  }
  return 132.0;
}
- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)path {
  (void)tableView;
  NSInteger memoIndex = path.row - (NSInteger)_outboxJobs.count;
  if (memoIndex >= 0 && memoIndex < (NSInteger)_display.count) {
    id key = _display[memoIndex][@"id"];
    if (key && cell.frame.size.height > 44.0) _rowHeights[key] = @(cell.frame.size.height);
  }
}
- (void)tableView:(UITableView *)tableView prefetchRowsAtIndexPaths:(NSArray<NSIndexPath *> *)indexPaths {
  (void)tableView;
  for (NSIndexPath *path in indexPaths) {
    NSInteger memoIndex = path.row - (NSInteger)_outboxJobs.count;
    if (memoIndex < 0 || memoIndex >= (NSInteger)_display.count) continue;
    NSArray *resources = _display[memoIndex][@"resourceList"];
    if (![resources isKindOfClass:NSArray.class] || !resources.count) continue;
    NSUInteger prefetched = 0;
    for (NSDictionary *r in resources) {
      if (![[r[@"type"] lowercaseString] hasPrefix:@"image/"]) continue;
      [self loadThumbnail:r localFile:nil intoView:nil];
      if (++prefetched >= 9) break;
    }
  }
}
- (BOOL)canNavigateToDetail {
  UINavigationController *nav = self.navigationController;
  if (!nav || nav.topViewController != self || nav.transitionCoordinator != nil) return NO;
  if (self.presentedViewController != nil || _openingDetail || _swipeActive) return NO;
  return YES;
}
- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)path {
  (void)tableView;
  if (![self canNavigateToDetail]) return NO;
  NSInteger memoIndex = path.row - (NSInteger)_outboxJobs.count;
  if (memoIndex >= 0 && memoIndex < (NSInteger)_display.count) {
    // Decode cached detail images on finger-down (~100ms before finger-up) so
    // Frame 1 of the zoom transition already shows crisp decoded photos.
    [LBMemoContentView prewarmMemoImages:_display[memoIndex] generation:_context];
  }
  return YES;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
  LBCardCell *cell = [tableView dequeueReusableCellWithIdentifier:@"card" forIndexPath:path];
  LBResetListMotionCell(tableView, cell);
  // Same-ID edits reconfigure the mounted cell without prepareForReuse.
  [cell resetCardContent];
  if (path.row < (NSInteger)_outboxJobs.count) {
    LBMemoOutboxJob *job = _outboxJobs[path.row];
    cell.titleLabel.text = (job.state == LBMemoOutboxStateQueued || job.state == LBMemoOutboxStateUploading ||
        job.state == LBMemoOutboxStatePublishing) ? @"待发布说说" : job.statusText;
    cell.titleLabel.font = [LBTheme rounded:13 weight:UIFontWeightSemibold];
    cell.titleLabel.textColor = (job.state == LBMemoOutboxStateFailed) ? UIColor.systemRedColor
        : ((job.state == LBMemoOutboxStateWaitingNetwork || job.state == LBMemoOutboxStateUnknownOutcome) ? UIColor.systemOrangeColor : LBTheme.accent);
    cell.metaLabel.text = nil;
    NSString *plain = LBMemoPlain(job.content);
    cell.bodyLabel.text = plain.length ? plain : @"（附件说说）";
    cell.bodyLabel.numberOfLines = 5;
    [self populateLocalThumbnails:[job localImageURLs] inCell:cell];
    [cell.extraStack addArrangedSubview:LBChip(LBMemoVisibility(job.visibility), LBTheme.muted)];
    if (job.attachments.count) {
      [cell.extraStack addArrangedSubview:LBChip([NSString stringWithFormat:@"%lu 个附件", (unsigned long)job.attachments.count], LBTheme.accent)];
    }
    [cell.extraStack addArrangedSubview:[UIView new]];
    [cell finishConfiguration];
    return cell;
  }
  NSInteger memoIndex = path.row - (NSInteger)_outboxJobs.count;
  if (memoIndex < 0 || memoIndex >= (NSInteger)_display.count) { [cell finishConfiguration]; return cell; }
  NSDictionary *memo = _display[memoIndex];
  cell.titleLabel.text = LBRelativeTime([memo[@"displayTs"] longLongValue] * 1000);
  cell.titleLabel.font = [LBTheme rounded:13 weight:UIFontWeightSemibold]; cell.titleLabel.textColor = LBTheme.accent;
  cell.metaLabel.text = nil; cell.bodyLabel.text = LBMemoPlain(memo[@"content"]); cell.bodyLabel.numberOfLines = 7;
  [self populateThumbnails:memo inCell:cell];
  if ([memo[@"pinned"] boolValue]) [cell.extraStack addArrangedSubview:LBChip(@"置顶", LBTheme.accent)];
  NSString *vis = memo[@"visibility"];
  if ([vis isEqual:@"PRIVATE"]) [cell.extraStack addArrangedSubview:LBChip(@"仅自己", LBTheme.muted)];
  else if ([vis isEqual:@"PROTECTED"]) [cell.extraStack addArrangedSubview:LBChip(@"登录可见", UIColor.systemIndigoColor)];
  else [cell.extraStack addArrangedSubview:LBChip(@"公开", UIColor.systemTealColor)];
  NSArray *resources = memo[@"resourceList"];
  if (resources.count) {
    NSUInteger imgs = 0, audios = 0, videos = 0, others = 0;
    for (NSDictionary *r in resources) {
      NSString *type = [r[@"type"] lowercaseString] ?: @"";
      if ([type hasPrefix:@"image/"]) imgs++;
      else if ([type hasPrefix:@"audio/"]) audios++;
      else if ([type hasPrefix:@"video/"]) videos++;
      else others++;
    }
    if (imgs) [cell.extraStack addArrangedSubview:LBChip(@"图片", LBTheme.muted)];
    if (videos) [cell.extraStack addArrangedSubview:LBChip(@"视频", UIColor.systemPurpleColor)];
    if (audios) [cell.extraStack addArrangedSubview:LBChip(@"音频", UIColor.systemOrangeColor)];
    if (others) [cell.extraStack addArrangedSubview:LBChip(@"附件", LBTheme.muted)];
  }
  [cell.extraStack addArrangedSubview:[UIView new]];
  [cell finishConfiguration]; return cell;
}
- (void)openMemoDetail:(NSDictionary *)memo {
  if (![self canNavigateToDetail]) return;
  _openingDetail = YES;
  NSNumber *memoID = memo[@"id"];
  LBMemosDetailController *detail = [[LBMemosDetailController alloc] initWithMemo:memo];
  if (!UIAccessibilityIsReduceMotionEnabled() && memoID) {
    __weak typeof(self) weakSelf = self;
    LBInstallCardZoom(detail, self, ^LBCardCell *{
      typeof(self) owner = weakSelf;
      if (!owner) return nil;
      NSInteger idx = [owner->_display indexOfObjectPassingTest:^BOOL(NSDictionary *row, NSUInteger i, BOOL *stop) {
        (void)i; (void)stop;
        return [row[@"id"] isEqual:memoID];
      }];
      if (idx == NSNotFound) return nil;
      NSIndexPath *ip = [NSIndexPath indexPathForRow:idx + (NSInteger)owner->_outboxJobs.count inSection:0];
      LBCardCell *cell = (LBCardCell *)[owner->_table cellForRowAtIndexPath:ip];
      if (![cell isKindOfClass:LBCardCell.class]) return nil;
      return cell;
    });
  }
  if ([_state isEqualToString:@"ARCHIVED"]) LBEnableLeftSwipeForPush(detail, self, NO);
  [self.navigationController pushViewController:detail animated:YES];
  __weak typeof(self) weakOwner = self;
  id<UIViewControllerTransitionCoordinator> coord = self.navigationController.transitionCoordinator;
  if (coord) {
    [coord animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
      typeof(self) strongOwner = weakOwner;
      if (strongOwner) strongOwner->_openingDetail = NO;
    }];
  } else {
    dispatch_async(dispatch_get_main_queue(), ^{
      typeof(self) strongOwner = weakOwner;
      if (strongOwner) strongOwner->_openingDetail = NO;
    });
  }
}
- (void)handleOutboxTap:(LBMemoOutboxJob *)job sourceView:(UIView *)source {
  if (self.presentedViewController) return;
  if (job.state == LBMemoOutboxStateUnknownOutcome) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"上次提交结果待确认"
                                                                   message:@"网络中断发生在提交瞬间，服务器可能已保存此说说。请先刷新检查时间线，再决定是否重新发布，避免重复。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"先刷新时间线" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) { [self refresh]; }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"确认重新发布" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
      [LBMemoOutboxManager.shared retryJob:job.jobID forceUnknown:YES];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"移除此待确认任务" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
      [LBMemoOutboxManager.shared cancelAndRemoveJob:job.jobID];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
    return;
  }
  UIAlertController *sheet = [UIAlertController alertControllerWithTitle:job.statusText
                                                                 message:@"后台发布支持断网重连与退出重启断点续传，已上传附件不会重复上传。"
                                                          preferredStyle:UIAlertControllerStyleActionSheet];
  if (job.state == LBMemoOutboxStateFailed || job.state == LBMemoOutboxStateWaitingNetwork) {
    [sheet addAction:[UIAlertAction actionWithTitle:@"立即重试发布" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
      [LBMemoOutboxManager.shared retryJob:job.jobID forceUnknown:NO];
    }]];
  }
  [sheet addAction:[UIAlertAction actionWithTitle:@"取消并删除任务" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
    [LBMemoOutboxManager.shared cancelAndRemoveJob:job.jobID];
  }]];
  [sheet addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
  UIPopoverPresentationController *anchor = sheet.popoverPresentationController;
  UIView *origin = source.window ? source : self.view;
  anchor.sourceView = origin;
  anchor.sourceRect = source == origin ? source.bounds : CGRectMake(CGRectGetMidX(origin.bounds), CGRectGetMidY(origin.bounds), 1, 1);
  [self presentViewController:sheet animated:YES completion:nil];
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
  [tableView deselectRowAtIndexPath:path animated:NO];
  if (path.row < (NSInteger)_outboxJobs.count) {
    [self handleOutboxTap:_outboxJobs[path.row] sourceView:[tableView cellForRowAtIndexPath:path]];
    return;
  }
  if (![self canNavigateToDetail]) return;
  NSInteger memoIndex = path.row - (NSInteger)_outboxJobs.count;
  if (memoIndex < 0 || memoIndex >= (NSInteger)_display.count) return;
  [self openMemoDetail:_display[memoIndex]];
}
- (void)compose {
  if (!LBMemosClient.shared.configured || LBMemosClient.shared.authenticationRequired) { LBMemosPresentConnection(self); return; }
  if (!LBMemosClient.shared.user) {
    [LBMemosClient.shared validate:^(NSDictionary *user, NSError *error) {
      if (error) LBMemosShowError(self, error); else [self compose];
    }]; return;
  }
  LBMemosEditor *editor = [[LBMemosEditor alloc] initWithMemo:nil saved:nil];
  LBNavigationController *nav = [[LBNavigationController alloc] initWithRootViewController:editor];
  nav.modalPresentationStyle = UIModalPresentationPageSheet; nav.sheetPresentationController.detents = @[ UISheetPresentationControllerDetent.largeDetent ];
  LBPresentStagedSheet(self, nav, nil);
}
- (void)applyTagFilter:(NSString *)input {
  NSCharacterSet *spaces = NSCharacterSet.whitespaceAndNewlineCharacterSet;
  NSString *tag = [input stringByTrimmingCharactersInSet:spaces] ?: @"";
  if ([tag hasPrefix:@"#"]) tag = [[tag substringFromIndex:1] stringByTrimmingCharactersInSet:spaces];
  if ([_tag isEqualToString:tag]) return;
  _tag = [tag copy];
  [self render];
}
- (NSArray<NSString *> *)suggestedTags {
  NSMutableOrderedSet *tags = [NSMutableOrderedSet orderedSet];
  for (NSDictionary *memo in _rows) {
    NSArray *list = memo[@"tagList"];
    if (![list isKindOfClass:NSArray.class]) continue;
    for (NSString *tag in list) {
      if (![tag isKindOfClass:NSString.class] || !tag.length) continue;
      [tags addObject:tag];
      if (tags.count == 8) return tags.array;
    }
  }
  return tags.array;
}
- (void)pickTag {
  if (self.presentedViewController) return;
  UIAlertController *a = [UIAlertController alertControllerWithTitle:@"筛选标签" message:@"输入完整标签，或从当前列表中选择。" preferredStyle:UIAlertControllerStyleAlert];
  _tagPicker = a;
  [a addTextFieldWithConfigurationHandler:^(UITextField *field) { field.placeholder = @"标签 / 子标签"; field.text = self->_tag; }];
  [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
  NSUInteger generation = LBMemosClient.shared.generation;
  __weak typeof(self) weakSelf = self;
  __weak UITextField *field = a.textFields.firstObject;
  [a addAction:[UIAlertAction actionWithTitle:@"筛选" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
    if (generation == LBMemosClient.shared.generation) [weakSelf applyTagFilter:field.text];
  }]];
  for (NSString *tag in [self suggestedTags]) {
    [a addAction:[UIAlertAction actionWithTitle:[@"#" stringByAppendingString:tag] style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
      if (generation == LBMemosClient.shared.generation) [weakSelf applyTagFilter:tag];
    }]];
  }
  [self presentViewController:a animated:YES completion:nil];
}
- (void)updateSearchResultsForSearchController:(UISearchController *)search {
  if (!search.active || _searchDismissing) return;
  _nextQuery = [search.searchBar.text copy] ?: @"";
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(applySearch) object:nil];
  [self performSelector:@selector(applySearch) withObject:nil afterDelay:0.35];
}
- (void)applySearch { if (_searchDismissing) return; _query = _nextQuery ?: @""; [self render]; }
- (void)willDismissSearchController:(UISearchController *)search {
  _searchDismissing = YES; [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(applySearch) object:nil];
}
- (void)didDismissSearchController:(UISearchController *)search { _searchDismissing = NO; _query = @""; _nextQuery = @""; [self render]; }
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate { if (!decelerate && _needsRender) [self render]; }
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView { if (_needsRender) [self render]; }
@end
