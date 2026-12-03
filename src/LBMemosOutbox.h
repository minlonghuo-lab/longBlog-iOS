#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const LBNetworkConnectionRestored;

extern NSString *const LBMemoOutboxDidChangeNotification;
extern NSString *const LBMemoOutboxProgressNotification;

typedef NS_ENUM(NSInteger, LBMemoOutboxState) {
  LBMemoOutboxStateQueued = 0,
  LBMemoOutboxStateUploading = 1,
  LBMemoOutboxStatePublishing = 2,
  LBMemoOutboxStateWaitingNetwork = 3,
  LBMemoOutboxStateFailed = 4,
  LBMemoOutboxStateUnknownOutcome = 5,
};

/// Sleek circular ring progress indicator with centered rounded-diamond motif
/// designed for top-right placement on memo cards during background publishing.
@interface LBRingProgressView : UIView
@property (nonatomic) double progress; // 0.0 .. 1.0
@property (nonatomic) LBMemoOutboxState state;
- (void)setProgress:(double)progress animated:(BOOL)animated;
@end

@interface LBMemoOutboxAttachment : NSObject
@property (nonatomic, copy) NSString *filename;
@property (nonatomic, copy) NSString *type;
@property (nonatomic, copy, nullable) NSString *relativePath; // inside MemoOutbox/
@property (nonatomic, strong, nullable) NSNumber *resourceID;
@property (nonatomic) BOOL uploaded;
- (nullable NSURL *)fileURL;
- (BOOL)isImage;
@end

@interface LBMemoOutboxJob : NSObject
@property (nonatomic, copy) NSString *jobID;
@property (nonatomic, copy) NSString *accountKey;
@property (nonatomic, copy) NSString *content;
@property (nonatomic, copy) NSString *visibility;
@property (nonatomic, copy, nullable) NSDictionary *originalMemo;
@property (nonatomic, strong) NSMutableArray<LBMemoOutboxAttachment *> *attachments;
@property (nonatomic) NSTimeInterval createdAt;
@property (nonatomic) LBMemoOutboxState state;
@property (nonatomic) double progress;
@property (nonatomic, copy, nullable) NSString *lastError;
@property (nonatomic, readonly) NSString *statusText;
- (NSArray<NSURL *> *)localImageURLs;
@end

/// Persistent background publisher with file-level resumable uploads across
/// network drops and app force-quits (大退).
@interface LBMemoOutboxManager : NSObject
+ (instancetype)shared;
- (NSArray<LBMemoOutboxJob *> *)jobsForCurrentAccount;
- (nullable LBMemoOutboxJob *)jobWithID:(NSString *)jobID;
/// Enqueues a memo for silent background publishing. Copies pending local files
/// atomically into persistent storage so the editor can close immediately.
- (nullable LBMemoOutboxJob *)enqueueContent:(NSString *)content
                                  visibility:(NSString *)visibility
                                originalMemo:(nullable NSDictionary *)originalMemo
                                 attachments:(NSArray<NSDictionary *> *)attachments
                                       error:(NSError *_Nullable *_Nullable)error;
- (void)resumePendingIfNeeded;
- (void)retryJob:(NSString *)jobID forceUnknown:(BOOL)forceUnknown;
- (void)cancelAndRemoveJob:(NSString *)jobID;
@end

NS_ASSUME_NONNULL_END
