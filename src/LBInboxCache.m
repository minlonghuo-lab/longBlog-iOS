#import "LBInboxCache.h"
#import "LBAuth.h"
#import <CommonCrypto/CommonDigest.h>
#import <TargetConditionals.h>
#if TARGET_OS_OSX
#import "LBPlatform.h"
#endif

static NSUInteger const LBInboxThreadLimit = 12;
static NSUInteger const LBInboxListLimit = 100;
static NSUInteger const LBInboxDiskLimit = 8 * 1024 * 1024;
static NSUInteger const LBInboxWarmLimit = 5;

static NSString *LBInboxScope(void) {
  LBAuthSession *auth = LBAuthSession.shared;
  NSString *terminalBase = LBAPI.shared.baseURL;
  if (![auth hasCapability:@"chat.owner"] || !auth.gatewayOrigin.length || !auth.siteID.length ||
      !auth.subject.length || !terminalBase.length) return nil;
  NSString *identity = [@[auth.gatewayOrigin, auth.siteID, auth.subject, terminalBase] componentsJoinedByString:@"\n"];
  NSData *bytes = [identity dataUsingEncoding:NSUTF8StringEncoding];
  unsigned char hash[CC_SHA256_DIGEST_LENGTH];
  CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, hash);
  NSMutableString *scope = [NSMutableString stringWithCapacity:sizeof(hash) * 2];
  for (NSUInteger i = 0; i < sizeof(hash); i++) [scope appendFormat:@"%02x", hash[i]];
  return scope;
}

static NSURL *LBInboxSnapshotURL(void) {
  NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
  NSString *app = NSBundle.mainBundle.bundleIdentifier ?: @"longBlog";
  return [[caches URLByAppendingPathComponent:app isDirectory:YES] URLByAppendingPathComponent:@"OwnerInbox-v1.plist"];
}

static BOOL LBInboxValidID(NSString *sessionID) {
  if (![sessionID isKindOfClass:NSString.class] || sessionID.length != 32) return NO;
  static NSCharacterSet *invalid;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ invalid = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet; });
  return [sessionID rangeOfCharacterFromSet:invalid].location == NSNotFound;
}

static NSString *LBInboxThreadKey(NSString *sessionID, BOOL archived) {
  return [@((int)archived).stringValue stringByAppendingString:sessionID];
}

static NSDictionary *LBInboxMessageJSON(LBMessage *message) {
  return @{@"id":message.mid, @"sender":message.sender, @"text":message.text, @"createdAt":@(message.createdAt), @"sequence":@(message.sequence)};
}

static NSDictionary *LBInboxSessionJSON(LBSession *session) {
  return @{@"sessionId":session.sessionId, @"createdAt":@(session.createdAt), @"expiresAt":@(session.expiresAt),
    @"sequence":@(session.sequence), @"lastUserSequence":@(session.lastUserSequence), @"last":session.last ? LBInboxMessageJSON(session.last) : @{} };
}

static NSError *LBInboxScopeChanged(void) {
  return [NSError errorWithDomain:@"LBInboxCache" code:409 userInfo:@{NSLocalizedDescriptionKey:@"登录状态已变化，请重新打开会话。"}];
}

static NSArray<LBMessage *> *LBInboxValidateMessages(id value, BOOL archived) {
  if (![value isKindOfClass:NSArray.class] || [value count] > 200) return nil;
  NSMutableArray *messages = [NSMutableArray arrayWithCapacity:[value count]];
  NSMutableSet *ids = [NSMutableSet set];
  NSInteger last = 0;
  for (id row in value) {
    LBMessage *message = [LBMessage fromJSON:row];
    if (!message || (archived ? message.sequence <= last : message.sequence != last + 1) || [ids containsObject:message.mid]) return nil;
    [ids addObject:message.mid];
    [messages addObject:message];
    last = message.sequence;
  }
  return messages.copy;
}

static NSArray *LBInboxReadList(NSArray *rows) {
  if (![rows isKindOfClass:NSArray.class] || rows.count > LBInboxListLimit) return nil;
  NSMutableArray *sessions = [NSMutableArray array];
  long long now = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
  for (id row in rows) {
    LBSession *session = [LBSession fromJSON:row];
    if (session && !session.archived && session.expiresAt > now) [sessions addObject:session];
  }
  return sessions.copy;
}

@implementation LBInboxCache {
  dispatch_queue_t _disk;
  NSString *_scope;
  NSUInteger _identityEra, _revision, _saveRevision;
  BOOL _ready;
  NSMutableArray<dispatch_block_t> *_readWaiters;
  NSArray *_sessionRows;
  NSMutableDictionary<NSString *, NSDictionary *> *_threads;
  NSMutableDictionary<NSString *, NSArray<LBMessage *> *> *_decoded;
  NSMutableDictionary<NSString *, NSMutableArray<LBInboxMessageResult> *> *_requests;
  NSMutableArray<LBSession *> *_warmQueue;
  NSMutableDictionary<NSString *, NSDate *> *_warmRetry;
  BOOL _warming;
}
+ (instancetype)shared {
  static LBInboxCache *cache;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ cache = [LBInboxCache new]; });
  return cache;
}
- (instancetype)init {
  if ((self = [super init])) {
    _disk = dispatch_queue_create("com.longblog.owner-inbox-cache",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    _requests = [NSMutableDictionary dictionary];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(authChanged:)
        name:LBAuthSessionDidChangeNotification object:nil];
  }
  return self;
}
- (void)authChanged:(NSNotification *)notification {
  [self establishScope];
}
- (void)establishScope {
  NSString *scope = LBInboxScope();
  NSUInteger era = LBAuthSession.shared.identityEra;
  if ((_scope == scope || [_scope isEqualToString:scope]) && _identityEra == era) return;
  _scope = scope;
  _identityEra = era;
  NSUInteger revision = ++_revision;
  ++_saveRevision;
  _ready = NO;
  NSArray *readers = _readWaiters.copy;
  _readWaiters = [NSMutableArray array];
  NSArray *requests = _requests.allValues;
  [_requests removeAllObjects];
  _threads = [NSMutableDictionary dictionary];
  _decoded = [NSMutableDictionary dictionary];
  _sessionRows = nil;
  _warmQueue = [NSMutableArray array];
  _warmRetry = [NSMutableDictionary dictionary];
  _warming = NO;
  for (dispatch_block_t read in readers) read();
  for (NSArray *waiters in requests) for (LBInboxMessageResult done in waiters) done(nil, 0, LBInboxScopeChanged());
  if (!scope) return;
  dispatch_async(_disk, ^{
    NSURL *url = LBInboxSnapshotURL();
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:url.path error:nil];
    NSDictionary *snapshot = nil;
    if ([attrs[NSFileType] isEqual:NSFileTypeRegular] && [attrs fileSize] > 0 && [attrs fileSize] <= LBInboxDiskLimit) {
      NSData *data = [NSData dataWithContentsOfURL:url options:0 error:nil];
      id value = data.length <= LBInboxDiskLimit && data.length ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:nil error:nil] : nil;
      if ([value isKindOfClass:NSDictionary.class] && [scope isEqual:value[@"scope"]]) snapshot = value;
    }
    NSArray *sessions = [snapshot[@"sessions"] isKindOfClass:NSArray.class] ? snapshot[@"sessions"] : nil;
    NSDictionary *raw = [snapshot[@"threads"] isKindOfClass:NSDictionary.class] && [snapshot[@"threads"] count] <= LBInboxThreadLimit ? snapshot[@"threads"] : nil;
    NSMutableDictionary *threads = [NSMutableDictionary dictionary];
    NSMutableDictionary *decoded = [NSMutableDictionary dictionary];
    for (id key in raw) {
      if (![key isKindOfClass:NSString.class] || [key length] != 33 || !LBInboxValidID([key substringFromIndex:1])) continue;
      BOOL archived = [key hasPrefix:@"1"];
      if (!archived && ![key hasPrefix:@"0"]) continue;
      id entry = raw[key];
      NSArray *messages = [entry isKindOfClass:NSDictionary.class] ? LBInboxValidateMessages(entry[@"messages"], archived) : nil;
      if (messages) { threads[key] = entry; decoded[key] = messages; }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      [self establishScope];
      if (revision != self->_revision) return;
      self->_sessionRows = sessions;
      self->_threads = threads;
      self->_decoded = decoded;
      self->_ready = YES;
      NSArray *ready = self->_readWaiters.copy;
      [self->_readWaiters removeAllObjects];
      for (dispatch_block_t work in ready) work();
    });
  });
}
- (void)whenReady:(void (^)(BOOL available))work {
  [self establishScope];
  if (!_scope || _ready) { work(_scope != nil); return; }
  NSUInteger revision = _revision;
  [_readWaiters addObject:^{ work(self->_revision == revision && self->_ready); }];
}
- (void)scheduleSave {
  NSUInteger revision = _revision, sequence = ++_saveRevision;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    [self establishScope];
    if (!self->_scope || revision != self->_revision || sequence != self->_saveRevision) return;
    NSDictionary *snapshot = @{@"scope":self->_scope, @"sessions":self->_sessionRows ?: @[], @"threads":self->_threads.copy};
    dispatch_async(self->_disk, ^{
      NSData *data = [NSPropertyListSerialization dataWithPropertyList:snapshot format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
      if (data.length == 0 || data.length > LBInboxDiskLimit) return;
      NSURL *url = LBInboxSnapshotURL();
      if (!url) return;
      NSURL *folder = url.URLByDeletingLastPathComponent;
      NSFileManager *files = NSFileManager.defaultManager;
      if (![files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil] ||
          ![[files attributesOfItemAtPath:folder.path error:nil][NSFileType] isEqual:NSFileTypeDirectory]) return;
#if TARGET_OS_OSX
      if ([data writeToURL:url options:NSDataWritingAtomic error:nil]) LBProtectLocalURL(url, nil);
#else
      [data writeToURL:url options:NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication error:nil];
#endif
    });
  });
}
- (void)cachedActiveSessions:(void (^)(NSArray<LBSession *> *))done {
  [self whenReady:^(BOOL available) { done(available ? LBInboxReadList(self->_sessionRows) : nil); }];
}
- (void)recordActiveSessions:(NSArray<LBSession *> *)sessions {
  [self whenReady:^(BOOL available) {
    if (!available) return;
    NSMutableArray *rows = [NSMutableArray array];
    for (LBSession *session in sessions) {
      if (!session.archived && rows.count < LBInboxListLimit) [rows addObject:LBInboxSessionJSON(session)];
    }
    if ([self->_sessionRows isEqualToArray:rows]) return;
    self->_sessionRows = rows.copy;
    [self scheduleSave];
  }];
}
- (void)cachedMessagesForSession:(NSString *)sessionID archived:(BOOL)archived done:(LBInboxMessageResult)done {
  if (!LBInboxValidID(sessionID)) { done(nil, 0, nil); return; }
  [self whenReady:^(BOOL available) {
    NSArray<LBMessage *> *cached = available ? self->_decoded[LBInboxThreadKey(sessionID, archived)] : nil;
    done(cached, cached.lastObject.sequence, nil);
  }];
}
- (void)refreshMessagesForSession:(NSString *)sessionID archived:(BOOL)archived after:(NSInteger)cursor done:(LBInboxMessageResult)done {
  if (!LBInboxValidID(sessionID)) {
    done(nil, cursor, [NSError errorWithDomain:@"LBInboxCache" code:400 userInfo:@{NSLocalizedDescriptionKey:@"会话编号无效。"}]);
    return;
  }
  [self whenReady:^(BOOL available) {
    if (!available) { done(nil, cursor, LBInboxScopeChanged()); return; }
    NSString *key = LBInboxThreadKey(sessionID, archived);
    LBInboxMessageResult waiter = ^(NSArray<LBMessage *> *history, NSInteger latest, NSError *error) {
      if (error) { done(nil, cursor, error); return; }
      // Validated histories are ascending, including archives with gaps.
      // An idle poll only needs to check the last item.
      NSUInteger start = history.count;
      while (start && history[start - 1].sequence > cursor) start--;
      if (start == history.count) { done(@[], latest, nil); return; }
      done([history subarrayWithRange:NSMakeRange(start, history.count - start)], latest, nil);
    };
    NSMutableArray *waiters = self->_requests[key];
    if (waiters) { [waiters addObject:[waiter copy]]; return; }
    NSMutableArray *flight = [NSMutableArray arrayWithObject:[waiter copy]];
    self->_requests[key] = flight;
    NSUInteger revision = self->_revision;
    NSArray<LBMessage *> *cached = self->_decoded[key];
    NSInteger from = cached.lastObject.sequence;
    LBInboxMessageResult received = ^(NSArray<LBMessage *> *delta, NSInteger latest, NSError *error) {
      [self establishScope];
      if (self->_revision != revision || self->_requests[key] != flight) return;
      NSArray *callbacks = flight.copy;
      [self->_requests removeObjectForKey:key];
      NSArray<LBMessage *> *history = delta.count ? [(cached ?: @[]) arrayByAddingObjectsFromArray:delta] : (cached ?: @[]);
      NSArray<LBMessage *> *updated = self->_decoded[key];
      if (!error && updated.lastObject.sequence > latest) {
        history = updated;
        latest = updated.lastObject.sequence;
      } else if (!error && callbacks.count && (!cached || delta.count)) {
        [self storeHistory:history forKey:key];
      } else if ((error.code == 404 || error.code == 410) && self->_threads[key]) {
        [self->_threads removeObjectForKey:key];
        [self->_decoded removeObjectForKey:key];
        [self scheduleSave];
      }
      for (LBInboxMessageResult reply in callbacks) reply(error ? nil : history, latest, error);
    };
    if (archived) [LBAPI.shared fetchArchivedMessages:sessionID after:from done:received];
    else [LBAPI.shared fetchMessages:sessionID after:from done:received];
  }];
}
- (void)storeHistory:(NSArray<LBMessage *> *)history forKey:(NSString *)key {
  NSMutableArray *rows = [NSMutableArray arrayWithCapacity:history.count];
  for (LBMessage *message in history) [rows addObject:LBInboxMessageJSON(message)];
  self->_threads[key] = @{@"messages":rows.copy, @"updated":NSDate.date};
  self->_decoded[key] = history;
  if (self->_threads.count > LBInboxThreadLimit) {
    NSArray *oldestFirst = [self->_threads keysSortedByValueUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
      NSDate *first = [a[@"updated"] isKindOfClass:NSDate.class] ? a[@"updated"] : NSDate.distantPast;
      NSDate *second = [b[@"updated"] isKindOfClass:NSDate.class] ? b[@"updated"] : NSDate.distantPast;
      return [first compare:second];
    }];
    NSArray *evicted = [oldestFirst subarrayWithRange:NSMakeRange(0, oldestFirst.count - LBInboxThreadLimit)];
    [self->_threads removeObjectsForKeys:evicted];
    [self->_decoded removeObjectsForKeys:evicted];
  }
  [self scheduleSave];
}
- (void)recordConfirmedReply:(LBMessage *)message forSession:(NSString *)sessionID {
  if (!LBInboxValidID(sessionID)) return;
  [self whenReady:^(BOOL available) {
    if (!available) return;
    NSString *key = LBInboxThreadKey(sessionID, NO);
    NSArray<LBMessage *> *history = self->_decoded[key];
    if (message.sequence == history.lastObject.sequence + 1) [self storeHistory:[history ?: @[] arrayByAddingObject:message] forKey:key];
  }];
}
- (void)forgetSession:(NSString *)sessionID archived:(BOOL)archived {
  if (!LBInboxValidID(sessionID)) return;
  [self whenReady:^(BOOL available) {
    if (!available) return;
    NSString *key = LBInboxThreadKey(sessionID, archived);
    NSIndexSet *matches = [self->_warmQueue indexesOfObjectsPassingTest:^BOOL(LBSession *session, NSUInteger index, BOOL *stop) {
      return session.archived == archived && [session.sessionId isEqual:sessionID];
    }];
    [self->_warmQueue removeObjectsAtIndexes:matches];
    NSArray *callbacks = self->_requests[key].copy;
    [self->_requests removeObjectForKey:key];
    if (self->_threads[key]) {
      [self->_threads removeObjectForKey:key];
      [self->_decoded removeObjectForKey:key];
      [self scheduleSave];
    }
    NSError *deleted = [NSError errorWithDomain:@"LBInboxCache" code:410 userInfo:@{NSLocalizedDescriptionKey:@"该会话已删除。"}];
    for (LBInboxMessageResult reply in callbacks) reply(nil, 0, deleted);
  }];
}
- (void)warmSessions:(NSArray<LBSession *> *)sessions {
  [self whenReady:^(BOOL available) {
    if (!available || !sessions.count) return;
    NSArray *latest = [sessions sortedArrayUsingComparator:^NSComparisonResult(LBSession *a, LBSession *b) {
      long long x = a.last ? a.last.createdAt : a.createdAt, y = b.last ? b.last.createdAt : b.createdAt;
      return x > y ? NSOrderedAscending : (x < y ? NSOrderedDescending : NSOrderedSame);
    }];
    self->_warmQueue = [[latest subarrayWithRange:NSMakeRange(0, MIN(LBInboxWarmLimit, latest.count))] mutableCopy];
    NSUInteger revision = self->_revision;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      if (self->_revision == revision) [self warmNext];
    });
  }];
}
- (void)warmNext {
  [self establishScope];
  if (_warming || !_scope || !_ready) return;
  while (_warmQueue.count) {
    LBSession *session = _warmQueue.firstObject;
    [_warmQueue removeObjectAtIndex:0];
    long long now = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    if ((session.archived ? session.archiveExpiresAt : session.expiresAt) > 0 &&
        (session.archived ? session.archiveExpiresAt : session.expiresAt) <= now) continue;
    NSString *key = LBInboxThreadKey(session.sessionId, session.archived);
    if ([_warmRetry[key] timeIntervalSinceNow] > 0) continue;
    NSArray<LBMessage *> *cached = _decoded[key];
    if (cached.lastObject.sequence >= session.sequence) continue;
    _warming = YES;
    if (_warmRetry.count >= 32) [_warmRetry removeAllObjects];
    _warmRetry[key] = [NSDate dateWithTimeIntervalSinceNow:60];
    NSUInteger revision = _revision;
    [self refreshMessagesForSession:session.sessionId archived:session.archived after:cached.lastObject.sequence
        done:^(NSArray<LBMessage *> *messages, NSInteger cursor, NSError *error) {
      if (revision != self->_revision) return;
      self->_warming = NO;
      [self warmNext];
    }];
    return;
  }
}
@end
