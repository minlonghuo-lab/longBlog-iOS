#import "LBPolling.h"
#import "LBPerformance.h"
#import "LB.h"
#import "LBInboxCache.h"
#import <BackgroundTasks/BackgroundTasks.h>

NSString *const LBRefreshTaskID = @"longBlog.refresh";
NSString *const LBSyncDidChange = @"LBSyncDidChange";
NSString *const LBOpenSessionRequest = @"LBOpenSessionRequest";
static NSString *const kRead = @"LBReadUserSequence";       // sid -> last visitor sequence the owner has seen
static NSString *const kNotified = @"LBNotifiedUserSequence"; // sid -> last visitor sequence a banner was posted for
static NSString *const kBaseline = @"LBBaselineDone";

@implementation LBSync {
  NSTimer *_timer;
  BOOL _inFlight, _foregroundPolling;
  LBPollState _pollState;
  NSUInteger _generation;
  NSMutableArray *_waiters;
}
+ (instancetype)shared {
  static LBSync *s; static dispatch_once_t once;
  dispatch_once(&once, ^{ s = [LBSync new]; });
  return s;
}
- (instancetype)init {
  if ((self = [super init])) { _sessions = @[]; _waiters = [NSMutableArray array]; }
  return self;
}
- (NSMutableDictionary *)map:(NSString *)key {
  return [[NSUserDefaults.standardUserDefaults dictionaryForKey:key] ?: @{} mutableCopy];
}
- (void)save:(NSDictionary *)m key:(NSString *)key { [NSUserDefaults.standardUserDefaults setObject:m forKey:key]; }

static BOOL LBUnread(LBSession *s, NSDictionary *read, long long now) {
  return !s.archived && s.expiresAt > now && s.lastUserSequence > [read[s.sessionId] integerValue];
}
- (BOOL)isUnread:(LBSession *)s {
  return LBUnread(s, [NSUserDefaults.standardUserDefaults dictionaryForKey:kRead],
                  (long long)(NSDate.date.timeIntervalSince1970 * 1000));
}
- (NSSet<NSString *> *)unreadSessionIDs {
  LBMeasureBegin("Unread snapshot");
  NSDictionary *read = [NSUserDefaults.standardUserDefaults dictionaryForKey:kRead];
  long long now = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
  NSMutableSet *ids = [NSMutableSet set];
  for (LBSession *s in _sessions) if (LBUnread(s, read, now)) [ids addObject:s.sessionId];
  LBMeasureEnd("Unread snapshot");
  return ids;
}
- (NSInteger)unreadCount { return self.unreadSessionIDs.count; }
- (void)markRead:(NSString *)sid upTo:(NSInteger)seq {
  NSMutableDictionary *r = [self map:kRead], *n = [self map:kNotified];
  if (seq > [r[sid] integerValue]) r[sid] = @(seq);
  if (seq > [n[sid] integerValue]) n[sid] = @(seq);
  [self save:r key:kRead];
  [self save:n key:kNotified];
  [UNUserNotificationCenter.currentNotificationCenter removeDeliveredNotificationsWithIdentifiers:@[ sid ]];
  [self updateBadge];
  [NSNotificationCenter.defaultCenter postNotificationName:LBSyncDidChange object:self];
}
- (void)resetBaseline {
  [self stopForegroundPolling];
  _generation++;
  _inFlight = NO;
  [NSUserDefaults.standardUserDefaults removeObjectForKey:kBaseline];
  _sessions = @[];
  _lastError = nil;
  _lastSync = nil;
  self.activeSession = nil;
  [self updateBadge];
  [self finish:NO];
}
- (void)updateBadge {
  [UNUserNotificationCenter.currentNotificationCenter setBadgeCount:[self unreadCount] withCompletionHandler:nil];
}

- (BOOL)isSyncing { return _inFlight; }

// Existing conversations can sit unchanged for days. Treat those polls as
// quiet too, but resume the normal cadence on any new message or expiry.
- (BOOL)sessionsUnchanged:(NSArray<LBSession *> *)list {
  if (list.count != _sessions.count) return NO;
  for (NSUInteger i = 0; i < list.count; ++i) {
    LBSession *a = _sessions[i], *b = list[i];
    if (![a.sessionId isEqual:b.sessionId] || a.sequence != b.sequence ||
        a.lastUserSequence != b.lastUserSequence || a.expiresAt != b.expiresAt) return NO;
  }
  return YES;
}

- (void)refresh:(void (^)(BOOL))done {
  if (done) [_waiters addObject:[done copy]];
  if (_inFlight) return;
  if (![LBAPI.shared configured]) { [self finish:NO]; return; }
  [_timer invalidate];
  _timer = nil;
  _inFlight = YES;
  [NSNotificationCenter.defaultCenter postNotificationName:LBSyncDidChange object:self];
  NSUInteger generation = _generation;
  LBInboxCache *cache = LBInboxCache.shared;
  if (!_lastSync && !_sessions.count) {
    [cache cachedActiveSessions:^(NSArray<LBSession *> *local) {
      if (!local.count || generation != self->_generation || self->_lastSync || !LBAPI.shared.configured) return;
      self->_sessions = local;
      [self updateBadge];
      [NSNotificationCenter.defaultCenter postNotificationName:LBSyncDidChange object:self];
    }];
  }
  [LBAPI.shared fetchSessions:^(NSArray<LBSession *> *list, NSError *e) {
    if (generation != self->_generation) return;
    self->_inFlight = NO;
    self->_lastError = e;
    if (self->_foregroundPolling) {
      LBRecordPoll(&self->_pollState, e != nil, !e && (!list.count || (!self.inboxVisible && [self sessionsUnchanged:list])));
      [self scheduleNextPoll];
    }
    if (e) { [self finish:NO]; return; }
    self->_lastSync = [NSDate date];
    self->_sessions = list;
    [cache recordActiveSessions:list];
    if (self->_foregroundPolling && UIApplication.sharedApplication.applicationState == UIApplicationStateActive &&
        !NSProcessInfo.processInfo.lowPowerModeEnabled) [cache warmSessions:list];
    BOOL fresh = [self notifyNewMessages:list];
    // Forget local state for sessions that expired server-side.
    NSSet *alive = [NSSet setWithArray:[list valueForKey:@"sessionId"]];
    for (NSString *key in @[ kRead, kNotified ]) {
      NSMutableDictionary *m = [self map:key];
      NSUInteger previous = m.count;
      for (NSString *sid in m.allKeys) if (![alive containsObject:sid]) [m removeObjectForKey:sid];
      if (previous != m.count) [self save:m key:key];
    }
    [self updateBadge];
    [self finish:fresh];
  }];
}
- (void)finish:(BOOL)fresh {
  NSArray *w = [_waiters copy];
  [_waiters removeAllObjects];
  [NSNotificationCenter.defaultCenter postNotificationName:LBSyncDidChange object:self];
  for (void (^b)(BOOL) in w) b(fresh);
}

/// Posts one local banner per conversation that has unseen visitor messages.
/// The very first successful sync only records a baseline, so connecting the app
/// does not flood the lock screen with old conversations.
- (BOOL)notifyNewMessages:(NSArray<LBSession *> *)list {
  NSUserDefaults *u = NSUserDefaults.standardUserDefaults;
  NSMutableDictionary *n = [self map:kNotified];
  BOOL baseline = ![u boolForKey:kBaseline], fresh = NO;
  for (LBSession *s in list) {
    NSInteger seen = [n[s.sessionId] integerValue];
    if (s.lastUserSequence <= seen) continue;
    n[s.sessionId] = @(s.lastUserSequence);
    fresh = YES;
    if (baseline || [s.sessionId isEqualToString:self.activeSession]) continue;
    UNMutableNotificationContent *c = [UNMutableNotificationContent new];
    c.title = [NSString stringWithFormat:@"终端新留言 · #%@", s.shortId];
    c.body = [s.last fromVisitor] ? s.last.text : @"访客发来了新消息";
    c.sound = UNNotificationSound.defaultSound;
    c.threadIdentifier = s.sessionId;
    c.userInfo = @{ @"sessionId" : s.sessionId };
    c.categoryIdentifier = @"LB_MESSAGE";
    // Same identifier per conversation: a newer banner replaces the older one.
    UNNotificationRequest *r = [UNNotificationRequest requestWithIdentifier:s.sessionId content:c trigger:nil];
    [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:r withCompletionHandler:nil];
  }
  if (fresh) [self save:n key:kNotified];
  if (baseline) [u setBool:YES forKey:kBaseline];
  return fresh;
}

#pragma mark Scheduling
- (void)scheduleNextPoll {
  [_timer invalidate];
  if (!_foregroundPolling || !LBAPI.shared.configured) return;
  NSTimeInterval delay = LBPollDelay(_pollState, 12, NSProcessInfo.processInfo.lowPowerModeEnabled);
  __weak typeof(self) weakSelf = self;
  _timer = [NSTimer scheduledTimerWithTimeInterval:delay repeats:NO block:^(NSTimer *timer) {
    typeof(self) owner = weakSelf;
    if (!owner || timer != owner->_timer || !owner->_foregroundPolling) return;
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) [owner refresh:nil];
  }];
  _timer.tolerance = delay * .15;
}
- (void)startForegroundPolling {
  _foregroundPolling = YES;
  _pollState = (LBPollState){0};
  [self refresh:nil];
}
- (void)stopForegroundPolling {
  _foregroundPolling = NO;
  [_timer invalidate];
  _timer = nil;
}
- (void)scheduleBackgroundRefresh {
  BGAppRefreshTaskRequest *r = [[BGAppRefreshTaskRequest alloc] initWithIdentifier:LBRefreshTaskID];
  // iOS decides the real cadence; this is only the earliest permitted time.
  r.earliestBeginDate = [NSDate dateWithTimeIntervalSinceNow:15 * 60];
  [BGTaskScheduler.sharedScheduler submitTaskRequest:r error:nil];
}
@end
