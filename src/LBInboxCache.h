#import "LB.h"

NS_ASSUME_NONNULL_BEGIN

typedef void (^LBInboxMessageResult)(NSArray<LBMessage *> * _Nullable messages, NSInteger cursor, NSError * _Nullable error);

/// Local conversation snapshots and one-at-a-time recent-conversation prefetch.
/// All methods and callbacks are main-queue confined. Disk work uses a serial utility queue.
@interface LBInboxCache : NSObject
+ (instancetype)shared;
- (void)cachedActiveSessions:(void (^)(NSArray<LBSession *> * _Nullable sessions))done;
- (void)recordActiveSessions:(NSArray<LBSession *> *)sessions;
- (void)warmSessions:(NSArray<LBSession *> *)sessions;
- (void)cachedMessagesForSession:(NSString *)sessionID archived:(BOOL)archived done:(LBInboxMessageResult)done;
- (void)refreshMessagesForSession:(NSString *)sessionID archived:(BOOL)archived after:(NSInteger)cursor done:(LBInboxMessageResult)done;
- (void)recordConfirmedReply:(LBMessage *)message forSession:(NSString *)sessionID;
- (void)forgetSession:(NSString *)sessionID archived:(BOOL)archived;
@end

NS_ASSUME_NONNULL_END
