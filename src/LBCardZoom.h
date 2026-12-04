#import <UIKit/UIKit.h>

@class LBCardCell;

NS_ASSUME_NONNULL_BEGIN

typedef LBCardCell * _Nullable (^LBCardZoomSource)(void);

void LBInstallCardZoom(UIViewController *detail, UIViewController *list, LBCardZoomSource source);

@interface LBCardZoom : NSObject <UIViewControllerAnimatedTransitioning>
- (instancetype)initWithSource:(LBCardZoomSource)source opening:(BOOL)opening;
- (void)moveWithSwipeOffset:(CGPoint)offset;
- (void)settleSwipeCommitting:(BOOL)commit progress:(CGFloat)progress velocity:(CGPoint)velocity;
@end

NS_ASSUME_NONNULL_END
