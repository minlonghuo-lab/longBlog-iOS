#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LBTransferProgressView : UIView
/// A zero total displays an indeterminate track without claiming a percentage.
- (void)setCompleted:(NSUInteger)completed total:(NSUInteger)total;
@end

NS_ASSUME_NONNULL_END
