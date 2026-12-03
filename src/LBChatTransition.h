#import "LB.h"

NS_ASSUME_NONNULL_BEGIN

typedef UILabel * _Nullable (^LBChatTitleSource)(void);

@interface LBChatViewController (SessionTitleMotion)
@property (nonatomic, readonly) BOOL usesSessionTitleMotion;
- (void)installSessionTitleMotionFromList:(UIViewController *)list titleSource:(LBChatTitleSource)source;
@end

NS_ASSUME_NONNULL_END
