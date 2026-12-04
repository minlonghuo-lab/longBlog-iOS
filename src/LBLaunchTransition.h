#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LBLaunchTransition : UIView
- (instancetype)initWithFrame:(CGRect)frame dashboardTitle:(nullable UILabel *)title;
- (void)play;
- (void)finish;
@end

NS_ASSUME_NONNULL_END
