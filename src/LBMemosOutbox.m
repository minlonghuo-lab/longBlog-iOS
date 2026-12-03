#import "LBMemosOutbox.h"
#import "LBMemos.h"
#import <CommonCrypto/CommonDigest.h>
#import <Network/Network.h>
NSNotificationName const LBNetworkConnectionRestored = @"LBNetworkConnectionRestored";
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

NSString *const LBMemoOutboxDidChangeNotification = @"LBMemoOutboxDidChangeNotification";
NSString *const LBMemoOutboxProgressNotification = @"LBMemoOutboxProgressNotification";

static NSString *LBOutboxSHA256(NSString *input) {
  NSData *data = [input dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
  uint8_t digest[CC_SHA256_DIGEST_LENGTH];
  CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
  NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
  for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
  return hex;
}

static NSURL *LBOutboxRootDir(void) {
  NSURL *appSupport = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
  NSURL *dir = [[appSupport URLByAppendingPathComponent:@"LongBlogInbox" isDirectory:YES]
      URLByAppendingPathComponent:@"MemoOutbox" isDirectory:YES];
  [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES
                                          attributes:@{ NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication }
                                               error:nil];
  [dir setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
  return dir;
}

static NSURL *LBOutboxQueueFile(void) {
  return [LBOutboxRootDir() URLByAppendingPathComponent:@"queue.json"];
}

static NSString *LBOutboxCurrentAccountKey(void) {
  LBMemosClient *client = LBMemosClient.shared;
  NSString *base = client.baseURL.lowercaseString ?: @"";
  NSNumber *uid = [client.user[@"id"] isKindOfClass:NSNumber.class] ? client.user[@"id"] : nil;
  if (!base.length || !uid) return nil;
  return LBOutboxSHA256([NSString stringWithFormat:@"%@\n%@", base, uid.stringValue]);
}

static BOOL LBOutboxIsTransientNetworkError(NSError *error) {
  if (!error) return NO;
  if ([error.domain isEqualToString:NSURLErrorDomain]) {
    switch (error.code) {
      case NSURLErrorNotConnectedToInternet:
      case NSURLErrorNetworkConnectionLost:
      case NSURLErrorTimedOut:
      case NSURLErrorCannotFindHost:
      case NSURLErrorCannotConnectToHost:
      case NSURLErrorDNSLookupFailed:
      case NSURLErrorDataNotAllowed:
      case NSURLErrorInternationalRoamingOff:
      case NSURLErrorCallIsActive:
        return YES;
      default:
        return NO;
    }
  }
  return NO;
}

static BOOL LBOutboxIsUnknownCreateOutcome(NSError *error) {
  if (!error) return YES;
  if ([error.domain isEqualToString:NSURLErrorDomain]) return YES;
  if ([error.userInfo[@"outcomeUnknown"] boolValue]) return YES;
  return error.code == 1010 || error.code == 1008 || error.code == 1006 || (error.code >= 500 && error.code < 600);
}

#pragma mark - Circular Ring Progress View
@implementation LBRingProgressView {
  CAShapeLayer *_trackLayer;
  CAShapeLayer *_arcLayer;
  CALayer *_diamondLayer;
  UIImageView *_statusIcon;
  BOOL _spinning;
}

- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:CGRectMake(0, 0, 26, 26)])) {
    self.backgroundColor = UIColor.clearColor;
    self.userInteractionEnabled = NO;
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = @"正在后台发布说说";

    _trackLayer = [CAShapeLayer layer];
    _trackLayer.fillColor = UIColor.clearColor.CGColor;
    _trackLayer.lineWidth = 2.4;
    _trackLayer.lineCap = kCALineCapRound;
    [self.layer addSublayer:_trackLayer];

    _arcLayer = [CAShapeLayer layer];
    _arcLayer.fillColor = UIColor.clearColor.CGColor;
    _arcLayer.lineWidth = 2.6;
    _arcLayer.lineCap = kCALineCapRound;
    _arcLayer.strokeStart = 0.0;
    _arcLayer.strokeEnd = 0.14;
    [self.layer addSublayer:_arcLayer];

    _diamondLayer = [CALayer layer];
    _diamondLayer.cornerRadius = 1.9;
    _diamondLayer.cornerCurve = kCACornerCurveContinuous;
    _diamondLayer.transform = CATransform3DMakeRotation((CGFloat)M_PI_4, 0, 0, 1);
    [self.layer addSublayer:_diamondLayer];

    _statusIcon = [UIImageView new];
    _statusIcon.contentMode = UIViewContentModeScaleAspectFit;
    _statusIcon.hidden = YES;
    [self addSubview:_statusIcon];

    [self registerForTraitChanges:@[ UITraitUserInterfaceStyle.class ] withAction:@selector(applyPalette)];
    [self applyPalette];
  }
  return self;
}

- (CGSize)intrinsicContentSize { return CGSizeMake(26, 26); }

- (void)layoutSubviews {
  [super layoutSubviews];
  CGRect b = self.bounds;
  CGPoint center = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b));
  CGFloat radius = MAX(4.0, MIN(b.size.width, b.size.height) * 0.5 - 2.0);
  UIBezierPath *circle = [UIBezierPath bezierPathWithArcCenter:center
                                                        radius:radius
                                                    startAngle:(CGFloat)(-M_PI_2)
                                                      endAngle:(CGFloat)(M_PI * 1.5)
                                                     clockwise:YES];
  _trackLayer.frame = b;
  _trackLayer.path = circle.CGPath;
  _arcLayer.frame = b;
  _arcLayer.path = circle.CGPath;

  CGFloat diamondSide = 7.4;
  _diamondLayer.bounds = CGRectMake(0, 0, diamondSide, diamondSide);
  _diamondLayer.position = center;
  _statusIcon.frame = CGRectInset(b, 4, 4);
}

- (void)applyPalette {
  BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
  UIColor *track = [LBTheme.muted colorWithAlphaComponent:dark ? 0.28 : 0.22];
  UIColor *active = LBTheme.accent;
  UIColor *diamond = [LBTheme.muted colorWithAlphaComponent:dark ? 0.65 : 0.55];

  if (_state == LBMemoOutboxStateFailed) {
    active = UIColor.systemRedColor;
  } else if (_state == LBMemoOutboxStateWaitingNetwork || _state == LBMemoOutboxStateUnknownOutcome) {
    active = UIColor.systemOrangeColor;
  }
  _trackLayer.strokeColor = track.CGColor;
  _arcLayer.strokeColor = active.CGColor;
  _diamondLayer.backgroundColor = diamond.CGColor;
  _statusIcon.tintColor = active;
}

- (void)setState:(LBMemoOutboxState)state {
  _state = state;
  [self applyPalette];
  BOOL isError = (state == LBMemoOutboxStateFailed || state == LBMemoOutboxStateUnknownOutcome);
  BOOL isWaiting = (state == LBMemoOutboxStateWaitingNetwork);

  _diamondLayer.hidden = isError || isWaiting;
  _statusIcon.hidden = !(isError || isWaiting);
  if (isError) {
    _statusIcon.image = [UIImage systemImageNamed:@"exclamationmark"];
    [self setSpinning:NO];
  } else if (isWaiting) {
    _statusIcon.image = [UIImage systemImageNamed:@"wifi.slash"];
    [self setSpinning:NO];
  } else {
    BOOL shouldSpin = (state == LBMemoOutboxStateQueued || state == LBMemoOutboxStatePublishing || _progress < 0.04);
    [self setSpinning:shouldSpin];
  }
}

- (void)setSpinning:(BOOL)spinning {
  if (_spinning == spinning) return;
  _spinning = spinning;
  if (spinning && !UIAccessibilityIsReduceMotionEnabled()) {
    CABasicAnimation *rot = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    rot.fromValue = @0;
    rot.toValue = @(M_PI * 2.0);
    rot.duration = 1.4;
    rot.repeatCount = HUGE_VALF;
    rot.removedOnCompletion = NO;
    [_arcLayer addAnimation:rot forKey:@"lb.ring.spin"];
  } else {
    [_arcLayer removeAnimationForKey:@"lb.ring.spin"];
  }
}

- (void)setProgress:(double)progress {
  [self setProgress:progress animated:YES];
}

- (void)setProgress:(double)progress animated:(BOOL)animated {
  double clamped = MIN(1.0, MAX(0.0, progress));
  _progress = clamped;
  CGFloat visualEnd = (CGFloat)(clamped < 0.04 ? 0.24 : MAX(0.10, clamped));
  BOOL shouldSpin = (_state == LBMemoOutboxStateQueued || _state == LBMemoOutboxStatePublishing || clamped < 0.04);
  [self setSpinning:shouldSpin];

  if (animated && !UIAccessibilityIsReduceMotionEnabled()) {
    CABasicAnimation *anim = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
    anim.fromValue = @(_arcLayer.presentationLayer ? ((CAShapeLayer *)_arcLayer.presentationLayer).strokeEnd : _arcLayer.strokeEnd);
    anim.toValue = @(visualEnd);
    anim.duration = 0.22;
    anim.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    _arcLayer.strokeEnd = visualEnd;
    [_arcLayer addAnimation:anim forKey:@"lb.ring.progress"];
  } else {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _arcLayer.strokeEnd = visualEnd;
    [CATransaction commit];
  }
  self.accessibilityValue = [NSString stringWithFormat:@"%.0f%%", clamped * 100.0];
}
@end

#pragma mark - Outbox Model
@implementation LBMemoOutboxAttachment
- (NSURL *)fileURL {
  if (!_relativePath.length) return nil;
  return [LBOutboxRootDir() URLByAppendingPathComponent:_relativePath];
}
- (BOOL)isImage {
  NSString *mime = _type.lowercaseString ?: @"";
  if ([mime hasPrefix:@"image/"]) return YES;
  UTType *ut = [UTType typeWithFilenameExtension:_filename.pathExtension.lowercaseString ?: @""];
  return [ut conformsToType:UTTypeImage];
}
- (NSDictionary *)toJSON {
  NSMutableDictionary *d = [NSMutableDictionary dictionary];
  d[@"filename"] = _filename ?: @"附件";
  d[@"type"] = _type ?: @"application/octet-stream";
  if (_relativePath.length) d[@"relativePath"] = _relativePath;
  if (_resourceID) d[@"resourceID"] = _resourceID;
  d[@"uploaded"] = @(_uploaded);
  return d;
}
+ (instancetype)fromJSON:(NSDictionary *)d {
  if (![d isKindOfClass:NSDictionary.class]) return nil;
  LBMemoOutboxAttachment *a = [LBMemoOutboxAttachment new];
  a.filename = [d[@"filename"] isKindOfClass:NSString.class] ? d[@"filename"] : @"附件";
  a.type = [d[@"type"] isKindOfClass:NSString.class] ? d[@"type"] : @"application/octet-stream";
  a.relativePath = [d[@"relativePath"] isKindOfClass:NSString.class] ? d[@"relativePath"] : nil;
  a.resourceID = [d[@"resourceID"] isKindOfClass:NSNumber.class] ? d[@"resourceID"] : nil;
  a.uploaded = [d[@"uploaded"] boolValue] || (a.resourceID != nil);
  return a;
}
@end

@implementation LBMemoOutboxJob
- (NSString *)statusText {
  NSUInteger totalAtts = _attachments.count;
  NSUInteger doneAtts = 0;
  for (LBMemoOutboxAttachment *a in _attachments) if (a.uploaded) doneAtts++;
  switch (_state) {
    case LBMemoOutboxStateQueued:
      return @"等待后台发布…";
    case LBMemoOutboxStateUploading:
      if (totalAtts > 0) {
        return [NSString stringWithFormat:@"后台上传中 (%lu/%lu) · %.0f%%", (unsigned long)MIN(doneAtts + 1, totalAtts), (unsigned long)totalAtts, _progress * 100.0];
      }
      return [NSString stringWithFormat:@"后台发布中 · %.0f%%", _progress * 100.0];
    case LBMemoOutboxStatePublishing:
      return @"正在完成发布…";
    case LBMemoOutboxStateWaitingNetwork:
      return totalAtts > 0 && doneAtts > 0
          ? [NSString stringWithFormat:@"网络中断，已传 %lu/%lu，联网后自动续传", (unsigned long)doneAtts, (unsigned long)totalAtts]
          : @"等待网络恢复后自动续传";
    case LBMemoOutboxStateUnknownOutcome:
      return @"结果待确认，点按查看或重试";
    case LBMemoOutboxStateFailed:
      return _lastError.length ? [NSString stringWithFormat:@"发布未完成（点按重试）：%@", _lastError] : @"发布未完成，点按重试";
  }
}
- (NSArray<NSURL *> *)localImageURLs {
  NSMutableArray<NSURL *> *urls = [NSMutableArray array];
  for (LBMemoOutboxAttachment *a in _attachments) {
    if (!a.isImage) continue;
    NSURL *url = a.fileURL;
    if (url && [NSFileManager.defaultManager fileExistsAtPath:url.path]) [urls addObject:url];
  }
  return urls;
}
- (NSDictionary *)toJSON {
  NSMutableArray *atts = [NSMutableArray arrayWithCapacity:_attachments.count];
  for (LBMemoOutboxAttachment *a in _attachments) [atts addObject:[a toJSON]];
  NSMutableDictionary *d = [NSMutableDictionary dictionary];
  d[@"jobID"] = _jobID ?: NSUUID.UUID.UUIDString;
  d[@"accountKey"] = _accountKey ?: @"";
  d[@"content"] = _content ?: @"";
  d[@"visibility"] = _visibility ?: @"PRIVATE";
  if (_originalMemo) d[@"originalMemo"] = _originalMemo;
  d[@"attachments"] = atts;
  d[@"createdAt"] = @(_createdAt);
  d[@"state"] = @(_state);
  d[@"progress"] = @(_progress);
  if (_lastError.length) d[@"lastError"] = _lastError;
  return d;
}
+ (instancetype)fromJSON:(NSDictionary *)d {
  if (![d isKindOfClass:NSDictionary.class]) return nil;
  NSString *jid = [d[@"jobID"] isKindOfClass:NSString.class] ? d[@"jobID"] : nil;
  NSString *acc = [d[@"accountKey"] isKindOfClass:NSString.class] ? d[@"accountKey"] : nil;
  if (!jid.length || !acc.length) return nil;
  LBMemoOutboxJob *job = [LBMemoOutboxJob new];
  job.jobID = jid;
  job.accountKey = acc;
  job.content = [d[@"content"] isKindOfClass:NSString.class] ? d[@"content"] : @"";
  job.visibility = [d[@"visibility"] isKindOfClass:NSString.class] ? d[@"visibility"] : @"PRIVATE";
  job.originalMemo = [d[@"originalMemo"] isKindOfClass:NSDictionary.class] ? d[@"originalMemo"] : nil;
  job.createdAt = [d[@"createdAt"] doubleValue] ?: NSDate.date.timeIntervalSince1970;
  job.state = [d[@"state"] integerValue];
  // If app was force-quit while actively uploading, reset to Queued so it auto-resumes!
  if (job.state == LBMemoOutboxStateUploading) job.state = LBMemoOutboxStateQueued;
  else if (job.state == LBMemoOutboxStatePublishing && !job.originalMemo) job.state = LBMemoOutboxStateUnknownOutcome;
  else if (job.state == LBMemoOutboxStatePublishing) job.state = LBMemoOutboxStateQueued;
  job.progress = [d[@"progress"] doubleValue];
  job.lastError = [d[@"lastError"] isKindOfClass:NSString.class] ? d[@"lastError"] : nil;
  job.attachments = [NSMutableArray array];
  NSArray *rawAtts = [d[@"attachments"] isKindOfClass:NSArray.class] ? d[@"attachments"] : @[];
  for (NSDictionary *ad in rawAtts) {
    LBMemoOutboxAttachment *att = [LBMemoOutboxAttachment fromJSON:ad];
    if (att) [job.attachments addObject:att];
  }
  return job;
}
@end

#pragma mark - Outbox Manager
@implementation LBMemoOutboxManager {
  NSMutableArray<LBMemoOutboxJob *> *_jobs;
  NSString *_activeJobID;
  NSURLSessionTask *_activeUploadTask;
  UIBackgroundTaskIdentifier _bgTask;
  nw_path_monitor_t _pathMonitor;
  BOOL _networkAvailable;
}

+ (instancetype)shared {
  static LBMemoOutboxManager *instance;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ instance = [LBMemoOutboxManager new]; });
  return instance;
}

- (instancetype)init {
  if ((self = [super init])) {
    _jobs = [NSMutableArray array];
    _bgTask = UIBackgroundTaskInvalid;
    _networkAvailable = YES;
    [self loadQueue];
    [self startPathMonitor];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(appDidBecomeActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(memosChanged:) name:LBMemosDidChange object:nil];
  }
  return self;
}

- (void)dealloc {
  if (_pathMonitor) nw_path_monitor_cancel(_pathMonitor);
  [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)startPathMonitor {
  _pathMonitor = nw_path_monitor_create();
  __weak typeof(self) weakSelf = self;
  nw_path_monitor_set_update_handler(_pathMonitor, ^(nw_path_t path) {
    BOOL online = (nw_path_get_status(path) == nw_path_status_satisfied);
    dispatch_async(dispatch_get_main_queue(), ^{
      typeof(self) owner = weakSelf;
      if (!owner) return;
      BOOL restored = (!owner->_networkAvailable && online);
      owner->_networkAvailable = online;
      if (restored) [NSNotificationCenter.defaultCenter postNotificationName:LBNetworkConnectionRestored object:nil];
      if (online && (restored || [owner hasWaitingOrQueuedJobs])) {
        [owner resumePendingIfNeeded];
      }
    });
  });
  nw_path_monitor_set_queue(_pathMonitor, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
  nw_path_monitor_start(_pathMonitor);
}

- (BOOL)hasWaitingOrQueuedJobs {
  for (LBMemoOutboxJob *j in _jobs) {
    if (j.state == LBMemoOutboxStateQueued || j.state == LBMemoOutboxStateWaitingNetwork) return YES;
  }
  return NO;
}

- (void)appDidBecomeActive:(NSNotification *)note {
  (void)note;
  [self resumePendingIfNeeded];
}

- (void)memosChanged:(NSNotification *)note {
  (void)note;
  NSString *currentKey = LBOutboxCurrentAccountKey();
  if (_activeJobID.length) {
    LBMemoOutboxJob *active = [self jobWithID:_activeJobID];
    if (!currentKey.length || !active || ![active.accountKey isEqualToString:currentKey]) {
      [_activeUploadTask cancel];
      _activeUploadTask = nil;
      if (active) {
        if (active.state == LBMemoOutboxStatePublishing && !active.originalMemo) {
          active.state = LBMemoOutboxStateUnknownOutcome;
          active.lastError = @"账号或会话切换期间发布结果待确认，请刷新核对，未自动重发";
        } else if (active.state == LBMemoOutboxStateUploading || active.state == LBMemoOutboxStatePublishing) {
          active.state = LBMemoOutboxStateQueued;
        }
      }
      _activeJobID = nil;
      [self persistQueue];
      [self notifyChange];
      [self endBackgroundProtection];
    }
  }
  [self resumePendingIfNeeded];
}

- (void)loadQueue {
  NSData *data = [NSData dataWithContentsOfURL:LBOutboxQueueFile()];
  if (!data.length) return;
  id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
  if (![parsed isKindOfClass:NSArray.class]) return;
  [_jobs removeAllObjects];
  for (NSDictionary *entry in (NSArray *)parsed) {
    LBMemoOutboxJob *job = [LBMemoOutboxJob fromJSON:entry];
    if (job) [_jobs addObject:job];
  }
}

- (void)persistQueue {
  NSMutableArray *arr = [NSMutableArray arrayWithCapacity:_jobs.count];
  for (LBMemoOutboxJob *job in _jobs) [arr addObject:[job toJSON]];
  NSData *data = [NSJSONSerialization dataWithJSONObject:arr options:0 error:nil];
  if (!data) return;
  [data writeToURL:LBOutboxQueueFile() options:(NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication) error:nil];
}

- (void)notifyChange {
  [NSNotificationCenter.defaultCenter postNotificationName:LBMemoOutboxDidChangeNotification object:self];
}

- (void)notifyProgressForJob:(LBMemoOutboxJob *)job {
  [NSNotificationCenter.defaultCenter postNotificationName:LBMemoOutboxProgressNotification object:self userInfo:@{
    @"jobID": job.jobID,
    @"progress": @(job.progress),
    @"state": @(job.state),
    @"statusText": job.statusText ?: @""
  }];
}

- (NSArray<LBMemoOutboxJob *> *)jobsForCurrentAccount {
  NSString *key = LBOutboxCurrentAccountKey();
  if (!key.length) return @[];
  NSMutableArray<LBMemoOutboxJob *> *result = [NSMutableArray array];
  for (LBMemoOutboxJob *job in _jobs) {
    if ([job.accountKey isEqualToString:key]) [result addObject:job];
  }
  return result;
}

- (LBMemoOutboxJob *)jobWithID:(NSString *)jobID {
  for (LBMemoOutboxJob *job in _jobs) {
    if ([job.jobID isEqualToString:jobID]) return job;
  }
  return nil;
}

- (LBMemoOutboxJob *)enqueueContent:(NSString *)content
                         visibility:(NSString *)visibility
                       originalMemo:(NSDictionary *)originalMemo
                        attachments:(NSArray<NSDictionary *> *)attachments
                              error:(NSError **)error {
  NSString *accountKey = LBOutboxCurrentAccountKey();
  if (!accountKey.length) {
    if (error) *error = [NSError errorWithDomain:@"LBMemoOutbox" code:401 userInfo:@{ NSLocalizedDescriptionKey: @"请先连接并验证 Memos 账号" }];
    return nil;
  }
  LBMemoOutboxJob *job = [LBMemoOutboxJob new];
  job.jobID = NSUUID.UUID.UUIDString;
  job.accountKey = accountKey;
  job.content = content ?: @"";
  job.visibility = visibility.length ? visibility : @"PRIVATE";
  job.originalMemo = originalMemo;
  job.createdAt = NSDate.date.timeIntervalSince1970;
  job.state = LBMemoOutboxStateQueued;
  job.progress = 0.02;
  job.attachments = [NSMutableArray array];

  NSURL *filesDir = [[LBOutboxRootDir() URLByAppendingPathComponent:@"files" isDirectory:YES]
      URLByAppendingPathComponent:job.jobID isDirectory:YES];
  BOOL createdDir = NO;

  for (NSDictionary *spec in attachments ?: @[]) {
    LBMemoOutboxAttachment *att = [LBMemoOutboxAttachment new];
    att.filename = [spec[@"filename"] isKindOfClass:NSString.class] ? spec[@"filename"] : @"附件";
    att.type = [spec[@"type"] isKindOfClass:NSString.class] ? spec[@"type"] : @"application/octet-stream";
    NSNumber *rid = [spec[@"resourceID"] isKindOfClass:NSNumber.class] ? spec[@"resourceID"] : nil;
    NSURL *srcFile = [spec[@"file"] isKindOfClass:NSURL.class] ? spec[@"file"] : nil;

    if (rid) {
      att.resourceID = rid;
      att.uploaded = YES;
    } else if (srcFile.isFileURL && [NSFileManager.defaultManager fileExistsAtPath:srcFile.path]) {
      if (!createdDir) {
        [NSFileManager.defaultManager createDirectoryAtURL:filesDir withIntermediateDirectories:YES
                                                attributes:@{ NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication }
                                                     error:nil];
        createdDir = YES;
      }
      NSString *ext = att.filename.pathExtension.length ? att.filename.pathExtension : srcFile.pathExtension;
      NSString *safeName = ext.length ? [NSString stringWithFormat:@"%@.%@", NSUUID.UUID.UUIDString, ext] : NSUUID.UUID.UUIDString;
      NSURL *dst = [filesDir URLByAppendingPathComponent:safeName];
      NSError *copyErr = nil;
      if (![NSFileManager.defaultManager copyItemAtURL:srcFile toURL:dst error:&copyErr]) {
        [self cleanupFilesForJobID:job.jobID];
        if (error) *error = copyErr ?: [NSError errorWithDomain:@"LBMemoOutbox" code:500 userInfo:@{ NSLocalizedDescriptionKey: @"无法持久保存待上传附件" }];
        return nil;
      }
      att.relativePath = [NSString stringWithFormat:@"files/%@/%@", job.jobID, safeName];
      att.uploaded = NO;
    }
    [job.attachments addObject:att];
  }

  [_jobs insertObject:job atIndex:0];
  [self persistQueue];
  [self notifyChange];
  [self pumpNext];
  return job;
}

- (void)cleanupFilesForJobID:(NSString *)jobID {
  if (!jobID.length) return;
  NSURL *dir = [[LBOutboxRootDir() URLByAppendingPathComponent:@"files" isDirectory:YES]
      URLByAppendingPathComponent:jobID isDirectory:YES];
  [NSFileManager.defaultManager removeItemAtURL:dir error:nil];
}

- (void)beginBackgroundProtection {
  if (_bgTask != UIBackgroundTaskInvalid) return;
  UIApplication *app = UIApplication.sharedApplication;
  __weak typeof(self) weakSelf = self;
  _bgTask = [app beginBackgroundTaskWithName:@"LBMemoOutboxUpload" expirationHandler:^{
    dispatch_async(dispatch_get_main_queue(), ^{
      typeof(self) owner = weakSelf;
      if (!owner) return;
      [owner persistQueue];
      [owner endBackgroundProtection];
    });
  }];
}

- (void)endBackgroundProtection {
  if (_bgTask != UIBackgroundTaskInvalid) {
    UIBackgroundTaskIdentifier tid = _bgTask;
    _bgTask = UIBackgroundTaskInvalid;
    [UIApplication.sharedApplication endBackgroundTask:tid];
  }
}

- (void)resumePendingIfNeeded {
  if (!NSThread.isMainThread) {
    dispatch_async(dispatch_get_main_queue(), ^{ [self resumePendingIfNeeded]; });
    return;
  }
  NSString *key = LBOutboxCurrentAccountKey();
  if (!key.length || !LBMemosClient.shared.configured || LBMemosClient.shared.authenticationRequired) return;
  if (!LBMemosClient.shared.user) {
    [LBMemosClient.shared validate:^(NSDictionary *user, NSError *error) {
      if (user && !error) [self resumePendingIfNeeded];
    }];
    return;
  }
  BOOL changed = NO;
  for (LBMemoOutboxJob *job in _jobs) {
    if ([job.accountKey isEqualToString:key] && job.state == LBMemoOutboxStateWaitingNetwork && _networkAvailable) {
      job.state = LBMemoOutboxStateQueued;
      job.lastError = nil;
      changed = YES;
    }
  }
  if (changed) { [self persistQueue]; [self notifyChange]; }
  [self pumpNext];
}

- (void)retryJob:(NSString *)jobID forceUnknown:(BOOL)forceUnknown {
  LBMemoOutboxJob *job = [self jobWithID:jobID];
  if (!job) return;
  if (job.state == LBMemoOutboxStateUnknownOutcome && !forceUnknown) return;
  job.state = LBMemoOutboxStateQueued;
  job.lastError = nil;
  [self persistQueue];
  [self notifyChange];
  [self pumpNext];
}

- (void)cancelAndRemoveJob:(NSString *)jobID {
  LBMemoOutboxJob *job = [self jobWithID:jobID];
  if (!job) return;
  if ([_activeJobID isEqualToString:jobID]) {
    [_activeUploadTask cancel];
    _activeUploadTask = nil;
    _activeJobID = nil;
  }
  [_jobs removeObject:job];
  [self cleanupFilesForJobID:jobID];
  [self persistQueue];
  [self notifyChange];
  [self pumpNext];
}

- (void)pumpNext {
  if (_activeJobID) return;
  NSString *key = LBOutboxCurrentAccountKey();
  if (!key.length) { [self endBackgroundProtection]; return; }

  LBMemoOutboxJob *next = nil;
  // Process oldest queued job first (FIFO)
  for (LBMemoOutboxJob *job in _jobs.reverseObjectEnumerator) {
    if ([job.accountKey isEqualToString:key] && job.state == LBMemoOutboxStateQueued) {
      next = job;
      break;
    }
  }
  if (!next) { [self endBackgroundProtection]; return; }

  _activeJobID = next.jobID;
  [self beginBackgroundProtection];
  [self processJob:next generation:LBMemosClient.shared.generation];
}

- (double)baseProgressForJob:(LBMemoOutboxJob *)job currentFraction:(double)fraction {
  NSUInteger total = job.attachments.count;
  if (total == 0) return 0.18 + 0.72 * MIN(1.0, MAX(0.0, fraction));
  NSUInteger done = 0;
  for (LBMemoOutboxAttachment *a in job.attachments) if (a.uploaded) done++;
  double slice = 0.88 / (double)total;
  return MIN(0.88, ((double)done + MIN(1.0, MAX(0.0, fraction))) * slice);
}

- (void)processJob:(LBMemoOutboxJob *)job generation:(NSUInteger)generation {
  if (![_activeJobID isEqualToString:job.jobID] || generation != LBMemosClient.shared.generation) {
    _activeJobID = nil;
    [self pumpNext];
    return;
  }

  // Find first un-uploaded attachment (file-level resume!)
  LBMemoOutboxAttachment *pendingAtt = nil;
  for (LBMemoOutboxAttachment *a in job.attachments) {
    if (!a.uploaded || !a.resourceID) { pendingAtt = a; break; }
  }

  if (pendingAtt) {
    NSURL *fileURL = pendingAtt.fileURL;
    if (!fileURL || ![NSFileManager.defaultManager fileExistsAtPath:fileURL.path]) {
      job.state = LBMemoOutboxStateFailed;
      job.lastError = [NSString stringWithFormat:@"本地附件 %@ 已丢失", pendingAtt.filename];
      _activeJobID = nil;
      [self persistQueue];
      [self notifyChange];
      [self pumpNext];
      return;
    }
    job.state = LBMemoOutboxStateUploading;
    job.progress = [self baseProgressForJob:job currentFraction:0.0];
    [self persistQueue];
    [self notifyProgressForJob:job];

    __weak typeof(self) weakSelf = self;
    _activeUploadTask = [LBMemosClient.shared uploadFile:fileURL filename:pendingAtt.filename type:pendingAtt.type progress:^(double fraction) {
      dispatch_async(dispatch_get_main_queue(), ^{
        typeof(self) owner = weakSelf;
        if (!owner || ![owner->_activeJobID isEqualToString:job.jobID]) return;
        job.progress = [owner baseProgressForJob:job currentFraction:fraction];
        [owner notifyProgressForJob:job];
      });
    } done:^(NSDictionary *resource, NSError *error) {
      dispatch_async(dispatch_get_main_queue(), ^{
        typeof(self) owner = weakSelf;
        if (!owner || ![owner->_activeJobID isEqualToString:job.jobID]) return;
        owner->_activeUploadTask = nil;
        if (generation != LBMemosClient.shared.generation) {
          job.state = LBMemoOutboxStateQueued;
          owner->_activeJobID = nil;
          [owner persistQueue];
          [owner notifyChange];
          return;
        }
        NSNumber *rid = [resource[@"id"] isKindOfClass:NSNumber.class] ? resource[@"id"] : nil;
        if (error || !rid) {
          if (LBOutboxIsTransientNetworkError(error)) {
            job.state = LBMemoOutboxStateWaitingNetwork;
            job.lastError = nil;
          } else {
            job.state = LBMemoOutboxStateFailed;
            job.lastError = error.localizedDescription ?: @"附件上传失败";
          }
          owner->_activeJobID = nil;
          [owner persistQueue];
          [owner notifyChange];
          [owner pumpNext];
          return;
        }
        // Checkpoint this attachment immediately to disk so force-quit never re-uploads it!
        pendingAtt.resourceID = rid;
        pendingAtt.uploaded = YES;
        job.progress = [owner baseProgressForJob:job currentFraction:0.0];
        [owner persistQueue];
        [owner notifyProgressForJob:job];
        [owner processJob:job generation:generation];
      });
    }];
    return;
  }

  // All attachments uploaded -> publish the memo record
  job.state = LBMemoOutboxStatePublishing;
  job.progress = MAX(job.progress, 0.90);
  [self persistQueue];
  [self notifyProgressForJob:job];

  NSMutableArray<NSNumber *> *rids = [NSMutableArray array];
  for (LBMemoOutboxAttachment *a in job.attachments) {
    if (a.resourceID && ![rids containsObject:a.resourceID]) [rids addObject:a.resourceID];
  }

  __weak typeof(self) weakSelf = self;
  [LBMemosClient.shared saveOriginal:job.originalMemo content:job.content visibility:job.visibility resourceIDs:rids done:^(NSDictionary *memo, NSError *error) {
    dispatch_async(dispatch_get_main_queue(), ^{
      typeof(self) owner = weakSelf;
      if (!owner || ![owner->_activeJobID isEqualToString:job.jobID]) return;
      owner->_activeJobID = nil;
      if (generation != LBMemosClient.shared.generation) {
        if (!job.originalMemo) {
          job.state = LBMemoOutboxStateUnknownOutcome;
          job.lastError = @"连接或账号变化期间创建结果未知，请先刷新核对，未自动重发";
        } else {
          job.state = LBMemoOutboxStateQueued;
        }
        [owner persistQueue];
        [owner notifyChange];
        return;
      }
      if (error || !memo) {
        if (!job.originalMemo && LBOutboxIsUnknownCreateOutcome(error)) {
          // If network wasn't even connected before transmit (e.g. offline), safe to auto-wait;
          // otherwise guard against duplicate creation.
          if (error.code == NSURLErrorNotConnectedToInternet || error.code == NSURLErrorDataNotAllowed || error.code == NSURLErrorCannotFindHost) {
            job.state = LBMemoOutboxStateWaitingNetwork;
            job.lastError = nil;
          } else {
            job.state = LBMemoOutboxStateUnknownOutcome;
            job.lastError = error.localizedDescription ?: @"创建结果待确认";
          }
        } else if (LBOutboxIsTransientNetworkError(error)) {
          job.state = LBMemoOutboxStateWaitingNetwork;
          job.lastError = nil;
        } else {
          job.state = LBMemoOutboxStateFailed;
          job.lastError = error.localizedDescription ?: @"发布失败";
        }
        [owner persistQueue];
        [owner notifyChange];
        [owner pumpNext];
        return;
      }

      // Success! Clean up outbox job & local temp copies
      job.progress = 1.0;
      [owner notifyProgressForJob:job];
      [owner->_jobs removeObject:job];
      [owner cleanupFilesForJobID:job.jobID];
      [owner persistQueue];
      [owner notifyChange];
      [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeSuccess];
      [owner pumpNext];
    });
  }];
}
@end
