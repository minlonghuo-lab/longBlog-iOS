#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString *const LBDraftCloudDidChange;
extern NSString *const LBDraftCloudImportedDrafts;
extern const unsigned long long LBDraftCloudPackageLimit;

NSString *LBDraftCloudFilesDigest(NSDictionary<NSString *, NSData *> *files);

@interface LBDraftCloud : NSObject
@property (class, nonatomic, readonly) LBDraftCloud *shared;
@property (nonatomic) BOOL enabled;
@property (nonatomic, readonly) BOOL syncing;
@property (nonatomic, readonly) NSUInteger inspectedDrafts;
@property (nonatomic, readonly) NSUInteger totalDrafts;
@property (nonatomic, readonly, nullable) NSString *folderName;
@property (nonatomic, readonly) NSString *statusTitle;
@property (nonatomic, readonly) NSString *statusDetail;
@property (nonatomic, readonly, nullable) NSDate *lastSync;

// The store and its editor use the same local mutation queue. Cloud and hashing work
// run on a separate utility queue. All public methods and UI notifications are on main.
- (void)startWithLocalQueue:(dispatch_queue_t)queue allowed:(BOOL (^)(void))allowed;
- (BOOL)selectFolder:(NSURL *)url error:(NSError * _Nullable * _Nullable)error;
- (void)requestSync;
- (void)requestSyncWithCompletion:(nullable void (^)(BOOL success))completion;
- (void)setForeground:(BOOL)foreground;
- (void)protectDraft:(nullable NSString *)noteID forEditor:(id)editor;
@end

NS_ASSUME_NONNULL_END
