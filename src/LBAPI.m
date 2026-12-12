#import "LB.h"
#import "LBInboxCache.h"
#import "LBAuth.h"
#import <Security/Security.h>

NSString *const LBDefaultAPIBase = @"https://shuoshuo.huowenlong.com/terminal-chat";

static BOOL LBID(id value) {
  if (![value isKindOfClass:NSString.class] || [value length] != 32) return NO;
  static NSCharacterSet *invalid;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ invalid = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet; });
  return [value rangeOfCharacterFromSet:invalid].location == NSNotFound;
}
static BOOL LBInteger(id value, long long minimum, long long maximum) {
  if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return NO;
  double d = [value doubleValue];
  return isfinite(d) && floor(d) == d && d >= minimum && d <= maximum;
}

#if !LB_SWIFT_CORE
@implementation LBMessage
+ (instancetype)fromJSON:(NSDictionary *)d {
  if (![d isKindOfClass:NSDictionary.class]) return nil;
  NSString *mid = d[@"id"], *sender = d[@"sender"], *text = d[@"text"];
  if (!LBID(mid) || (![sender isEqual:@"user"] && ![sender isEqual:@"author"]) || ![text isKindOfClass:NSString.class]
      || text.length == 0 || text.length > 500 || !LBInteger(d[@"createdAt"], 1, 9007199254740991LL)
      || !LBInteger(d[@"sequence"], 1, 200)) return nil;
  LBMessage *m = [LBMessage new];
  m.mid = mid; m.sender = sender; m.text = text;
  m.createdAt = [d[@"createdAt"] longLongValue];
  m.sequence = [d[@"sequence"] integerValue];
  return m;
}
- (BOOL)fromVisitor { return [self.sender isEqualToString:@"user"]; }
@end

@implementation LBSession
+ (instancetype)fromJSON:(NSDictionary *)d {
  if (![d isKindOfClass:NSDictionary.class] || !LBID(d[@"sessionId"])
      || !LBInteger(d[@"createdAt"], 1, 9007199254740991LL) || !LBInteger(d[@"expiresAt"], 1, 9007199254740991LL)
      || !LBInteger(d[@"sequence"], 1, 200) || !LBInteger(d[@"lastUserSequence"], 0, 200)) return nil;
  LBSession *s = [LBSession new];
  s.sessionId = d[@"sessionId"];
  s.createdAt = [d[@"createdAt"] longLongValue];
  s.expiresAt = [d[@"expiresAt"] longLongValue];
  s.sequence = [d[@"sequence"] integerValue];
  s.lastUserSequence = [d[@"lastUserSequence"] integerValue];
  s.last = [LBMessage fromJSON:d[@"last"]];
  s.archived = [d[@"archived"] isKindOfClass:NSNumber.class] && [d[@"archived"] boolValue];
  if (s.archived) {
    id deadline = d[@"archiveExpiresAt"];
    if (deadline == NSNull.null) s.archiveExpiresAt = 0; // nil server expiry means permanent until owner deletion.
    else {
      if (!LBInteger(deadline, s.expiresAt + 1, 9007199254740991LL)) return nil;
      s.archiveExpiresAt = [deadline longLongValue];
    }
    s.archivedAt = LBInteger(d[@"archivedAt"], 1, 9007199254740991LL) ? [d[@"archivedAt"] longLongValue] : s.expiresAt;
  }
  if (s.expiresAt <= s.createdAt || s.expiresAt > s.createdAt + 72LL * 3600000 || s.lastUserSequence > s.sequence
      || !s.last || s.last.sequence != s.sequence) return nil;
  return s;
}
- (NSString *)shortId { return [self.sessionId substringToIndex:MIN(8, self.sessionId.length)]; }
@end

#endif

@interface LBAPI () <NSURLSessionTaskDelegate>
@end
@implementation LBAPI {
  NSURLSession *_session;
}
+ (instancetype)shared {
  static LBAPI *a; static dispatch_once_t once;
  dispatch_once(&once, ^{ a = [LBAPI new]; });
  return a;
}
- (instancetype)init {
  if ((self = [super init])) {
    NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    c.timeoutIntervalForRequest = 15;
    c.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    c.HTTPAdditionalHeaders = @{ @"Accept" : @"application/json" };
    _session = [NSURLSession sessionWithConfiguration:c delegate:self delegateQueue:nil];
  }
  return self;
}
- (NSString *)baseURL { return LBAuthSession.shared.terminalAPIBase ?: LBDefaultAPIBase; }
- (NSUInteger)connectionRevision { return LBAuthSession.shared.identityEra; }
- (BOOL)configured { return [LBAuthSession.shared hasCapability:@"chat.owner"]; }

#pragma mark HTTP
static NSError *LBErr(NSInteger code, NSString *msg) {
  return [NSError errorWithDomain:@"LBAPI" code:code userInfo:@{ NSLocalizedDescriptionKey : msg }];
}

// Both transports invoke this on a worker. Each subscriber gets independent
// mutable models. Only pagination, cache side effects and UI delivery run on main.
static NSDictionary *LBModelPage(NSString *path, NSDictionary *json, NSError **error) {
  BOOL archived = [path isEqualToString:@"/owner/archives"];
  BOOL sessions = archived || [path isEqualToString:@"/owner/sessions"];
  if (!sessions && ![path isEqualToString:@"/owner/archive-messages"] &&
      ![path isEqualToString:@"/owner/messages"]) return json;

  NSString *key = sessions ? @"sessions" : @"messages";
  NSArray *rows = json[key];
  NSUInteger limit = sessions && !archived ? 100 : 50;
  if (![rows isKindOfClass:NSArray.class] || rows.count > limit) {
    *error = LBErr(500, !sessions ? @"消息响应格式异常" : archived ? @"归档列表格式异常" : @"会话列表格式异常");
    return nil;
  }
  NSMutableArray *models = [NSMutableArray arrayWithCapacity:rows.count];
  if (sessions) {
    NSMutableSet *ids = [NSMutableSet setWithCapacity:rows.count];
    for (id row in rows) {
      LBSession *session = [LBSession fromJSON:row];
      if (!session || session.archived != archived || [ids containsObject:session.sessionId]) {
        *error = LBErr(500, archived ? @"归档列表无法验证" : @"会话列表无法验证");
        return nil;
      }
      [models addObject:session];
      [ids addObject:session.sessionId];
    }
  } else {
    for (id row in rows) {
      LBMessage *message = [LBMessage fromJSON:row];
      if (!message) {
        *error = LBErr(500, @"消息顺序无法验证，请刷新重试");
        return nil;
      }
      [models addObject:message];
    }
  }
  NSMutableDictionary *page = [json mutableCopy];
  page[key] = models.copy;
  return page;
}

- (void)call:(NSString *)method path:(NSString *)path query:(NSDictionary *)query body:(NSDictionary *)body
        done:(void (^)(NSDictionary *json, NSError *e))done {
  [self callInternal:method path:path query:query body:body allowTicketRetry:[method isEqualToString:@"GET"] done:done];
}
- (void)callInternal:(NSString *)method path:(NSString *)path query:(NSDictionary *)query body:(NSDictionary *)body
    allowTicketRetry:(BOOL)allowTicketRetry
                done:(void (^)(NSDictionary *json, NSError *e))done {
  if (!NSThread.isMainThread) {
    dispatch_async(dispatch_get_main_queue(), ^{
      [self callInternal:method path:path query:query body:body allowTicketRetry:allowTicketRetry done:done];
    });
    return;
  }
  NSUInteger revision = self.connectionRevision;
  void (^finish)(NSDictionary *, NSError *) = ^(NSDictionary *j, NSError *e) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (revision != self.connectionRevision) return done(nil, LBErr(409, @"连接已变更，请重新刷新"));
      done(j, e);
    });
  };

  void (^sendWithBearer)(NSString *) = ^(NSString *bearer) {
    if (revision != self.connectionRevision) return finish(nil, LBErr(409, @"连接已变更，请重新刷新"));
    NSURLComponents *c = [NSURLComponents componentsWithString:[self.baseURL stringByAppendingString:path]];
    if (!c.URL || ![c.scheme isEqualToString:@"https"] || !c.host.length || c.user.length || c.password.length) {
      return finish(nil, LBErr(400, @"接口地址必须是 HTTPS"));
    }
    if (query.count) {
      NSMutableArray *items = [NSMutableArray array];
      // Stable query ordering lets equivalent pages share one request.
      for (NSString *key in [query.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [items addObject:[NSURLQueryItem queryItemWithName:key value:[query[key] description]]];
      }
      c.queryItems = items;
    }
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:c.URL];
    r.HTTPMethod = method;
    [r setValue:[@"Bearer " stringByAppendingString:bearer] forHTTPHeaderField:@"Authorization"];
    if (body) {
      r.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
      [r setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    }
    void (^received)(NSDictionary *, NSError *) = ^(NSDictionary *json, NSError *failure) {
      if (failure.code == 401) {
        dispatch_async(dispatch_get_main_queue(), ^{
          if (revision != self.connectionRevision) {
            finish(nil, LBErr(409, @"连接已变更，请重新刷新"));
            return;
          }
          [LBAuthSession.shared invalidateCachedChatTicketIfCurrent:bearer];
          if (allowTicketRetry) {
            [self callInternal:method path:path query:query body:body allowTicketRetry:NO done:done];
          } else {
            finish(nil, LBErr(401, @"终端票据已失效，请重新操作"));
          }
        });
        return;
      }
      if (failure) return finish(nil, failure);
      NSError *validation = nil;
      NSDictionary *page = LBModelPage(path, json, &validation);
      finish(page, validation);
    };
#if LB_SWIFT_CORE
    [LBTerminalTransport sendRequest:r session:self->_session revision:revision completion:received];
#else
    [[self->_session dataTaskWithRequest:r completionHandler:^(NSData *data, NSURLResponse *resp, NSError *error) {
      if (error) return received(nil, LBErr(-1, @"网络不可用，稍后自动重试"));
      NSInteger status = [(NSHTTPURLResponse *)resp statusCode];
      if (status == 401) return received(nil, LBErr(401, @"终端票据已失效，请重新操作"));
      if (data.length > 2 * 1024 * 1024) return received(nil, LBErr(413, @"服务器返回数据过大"));
      id j = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
      if (![j isKindOfClass:NSDictionary.class]) return received(nil, LBErr(status, [NSString stringWithFormat:@"服务器返回异常（%ld）", (long)status]));
      if (status < 200 || status >= 300) {
        NSString *msg = [j[@"error"] isKindOfClass:NSString.class] ? j[@"error"] : @"请求失败";
        return received(nil, LBErr(status, msg));
      }
      received(j, nil);
    }] resume];
#endif
  };


  if (!self.configured) return finish(nil, LBErr(401, @"请先使用 GitHub 登录站长账号"));
  [LBAuthSession.shared getValidChatTicket:^(NSString *ticket, NSError *ticketErr) {
    if (ticketErr || !ticket.length) {
      finish(nil, LBErr(ticketErr.code ?: 401, ticketErr.localizedDescription ?: @"尚未登录站长账号"));
      return;
    }
    sendWithBearer(ticket);
  }];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))done {
  done(nil); // Never redirect a credential-bearing request to another origin.
}
- (void)fetchSessions:(void (^)(NSArray<LBSession *> *, NSError *))done {
  [self call:@"GET" path:@"/owner/sessions" query:nil body:nil done:^(NSDictionary *j, NSError *e) {
    if (e) return done(nil, e);
    done(j[@"sessions"], nil);
  }];
}
- (void)fetchArchivedSessions:(NSString *)cursor done:(void (^)(NSArray<LBSession *> *, NSString *, NSError *))done {
  [self call:@"GET" path:@"/owner/archives" query:cursor.length ? @{ @"cursor" : cursor } : nil body:nil done:^(NSDictionary *j, NSError *e) {
    if (e) return done(nil, nil, e);
    NSArray<LBSession *> *out = j[@"sessions"];
    id next = j[@"nextCursor"];
    if (next == NSNull.null) next = nil;
    if (next && (![next isKindOfClass:NSString.class] || [next length] == 0 || [next length] > 2048 || [next isEqual:cursor]
                 || !out.count)) return done(nil, nil, LBErr(500, @"归档游标异常"));
    if (!cursor.length) [LBInboxCache.shared warmSessions:out];
    done(out, next, nil);
  }];
}
- (void)deleteArchivedSession:(NSString *)sid done:(void (^)(NSError *))done {
  if (!LBID(sid)) return done(LBErr(400, @"归档会话无效"));
  [self call:@"POST" path:@"/owner/archive-delete" query:nil body:@{ @"sessionId" : sid } done:^(NSDictionary *json, NSError *error) {
    if (error) return done(error);
    if (![json[@"success"] isEqual:@YES] || ![json[@"sessionId"] isEqual:sid]) return done(LBErr(500, @"删除结果无法确认，请刷新归档列表核对"));
    [LBInboxCache.shared forgetSession:sid archived:YES];
    [LBInboxCache.shared forgetSession:sid archived:NO];
    done(nil);
  }];
}
- (void)fetchSessionContact:(NSString *)sid done:(void (^)(NSDictionary *, NSError *))done {
  if (!LBID(sid)) return done(nil, LBErr(400, @"会话无效"));
  [self call:@"GET" path:@"/owner/session-contact" query:@{ @"sessionId" : sid } body:nil done:^(NSDictionary *json, NSError *error) {
    if (error) return done(nil, error);
    id email = json[@"email"], status = json[@"status"];
    if (![status isKindOfClass:NSString.class] || ![@[ @"none", @"enabled", @"disabled", @"unavailable" ] containsObject:status])
      return done(nil, LBErr(500, @"访客邮箱状态无法验证"));
    if (email != NSNull.null && (![email isKindOfClass:NSString.class] || [email length] > 254 || [email length] < 3
        || [email rangeOfString:@"@"].location == NSNotFound || [email rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound))
      return done(nil, LBErr(500, @"访客邮箱格式异常"));
    NSMutableDictionary *contact = [@{ @"status" : status, @"email" : email ?: NSNull.null } mutableCopy];
    if ([json[@"delivery"] isKindOfClass:NSString.class] && [json[@"delivery"] length] <= 64) contact[@"delivery"] = json[@"delivery"];
    done(contact, nil);
  }];
}
- (void)fetchMessages:(NSString *)sid after:(NSInteger)cursor done:(void (^)(NSArray<LBMessage *> *, NSInteger, NSError *))done {
  [self pageMessages:sid archived:NO from:cursor into:[NSMutableArray array] done:done];
}
- (void)fetchArchivedMessages:(NSString *)sid after:(NSInteger)cursor done:(void (^)(NSArray<LBMessage *> *, NSInteger, NSError *))done {
  [self pageMessages:sid archived:YES from:cursor into:[NSMutableArray array] done:done];
}
- (void)pageMessages:(NSString *)sid archived:(BOOL)archived from:(NSInteger)from into:(NSMutableArray *)all
                done:(void (^)(NSArray<LBMessage *> *, NSInteger, NSError *))done {
  if (!LBID(sid) || from < 0 || from > 200) return done(nil, from, LBErr(400, @"会话或消息游标无效"));
  [self call:@"GET" path:archived ? @"/owner/archive-messages" : @"/owner/messages" query:@{ @"sessionId" : sid, @"cursor" : @(from) } body:nil
        done:^(NSDictionary *j, NSError *e) {
    if (e) return done(nil, from, e);
    if (!LBInteger(j[@"cursor"], from, 200) || ![j[@"hasMore"] isKindOfClass:NSNumber.class])
      return done(nil, from, LBErr(500, @"消息响应格式异常"));
    NSInteger expected = from;
    NSArray<LBMessage *> *page = j[@"messages"];
    NSMutableSet *ids = [NSMutableSet setWithArray:[all valueForKey:@"mid"]];
    for (LBMessage *m in page) {
      BOOL ordered = m && (archived ? m.sequence > expected : m.sequence == expected + 1);
      if (!ordered || [ids containsObject:m.mid]) return done(nil, from, LBErr(500, @"消息顺序无法验证，请刷新重试"));
      expected = m.sequence;
      [ids addObject:m.mid];
    }
    NSInteger next = [j[@"cursor"] integerValue];
    BOOL more = [j[@"hasMore"] boolValue];
    if (next != expected || (more && (!page.count || next >= 200)) || all.count + page.count > 200)
      return done(nil, from, LBErr(500, @"消息分页无法验证"));
    [all addObjectsFromArray:page];
    if (more) [self pageMessages:sid archived:archived from:next into:all done:done];
    else done(all, next, nil);
  }];
}
- (void)reply:(NSString *)sid messageId:(NSString *)mid text:(NSString *)text done:(void (^)(LBMessage *, NSError *))done {
  if (!LBID(sid) || !LBID(mid) || ![text isKindOfClass:NSString.class] || !text.length || text.length > 500) return done(nil, LBErr(400, @"回复参数无效"));
  [self call:@"POST" path:@"/owner/reply" query:nil body:@{ @"sessionId" : sid, @"messageId" : mid, @"message" : text }
        done:^(NSDictionary *j, NSError *e) {
    if (e) return done(nil, e);
    LBMessage *m = [LBMessage fromJSON:j[@"message"]];
    BOOL valid = m && [m.mid isEqualToString:mid] && [m.sender isEqualToString:@"author"] && [m.text isEqualToString:text];
    if (valid) [LBInboxCache.shared recordConfirmedReply:m forSession:sid];
    done(valid ? m : nil, valid ? nil : LBErr(500, @"回复结果无法确认，请下拉刷新"));
  }];
}
+ (NSString *)randomHex:(NSUInteger)bytes {
  NSMutableData *d = [NSMutableData dataWithLength:bytes];
  if (SecRandomCopyBytes(kSecRandomDefault, bytes, d.mutableBytes) != errSecSuccess) return @"";
  NSMutableString *s = [NSMutableString stringWithCapacity:bytes * 2];
  const unsigned char *p = d.bytes;
  for (NSUInteger i = 0; i < bytes; i++) [s appendFormat:@"%02x", p[i]];
  return s;
}
@end
