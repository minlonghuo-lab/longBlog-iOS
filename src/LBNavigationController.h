#import "LBCardZoom.h"

NS_ASSUME_NONNULL_BEGIN

@interface LBNavigationController : UINavigationController
// Called after public content-scroll registration and navigation completion.
- (void)reconcileChrome;
- (void)registerCardZoomForDetail:(UIViewController *)detail
                        fromList:(UIViewController *)list
                          source:(LBCardZoomSource)source;
- (void)reconcileCardZoomForController:(UIViewController *)shown;
- (nullable LBCardZoom *)cardZoomForOperation:(UINavigationControllerOperation)operation
                                        from:(UIViewController *)from
                                          to:(UIViewController *)to;
- (nullable UIPercentDrivenInteractiveTransition *)cardZoomInteractionForAnimator:(id<UIViewControllerAnimatedTransitioning>)animator;
@end

NS_ASSUME_NONNULL_END
