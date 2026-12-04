#import "LBCardZoom.h"

NS_ASSUME_NONNULL_BEGIN

typedef id<UIViewControllerAnimatedTransitioning> _Nullable (^LBNavigationAnimatorProvider)(BOOL opening);

@protocol LBNavigationSwipeAdjusting <NSObject>
- (void)moveWithSwipeOffset:(CGPoint)offset progress:(CGFloat)progress;
- (void)settleSwipeCommitting:(BOOL)commit progress:(CGFloat)progress velocity:(CGFloat)velocity;
@end

@interface LBNavigationController : UINavigationController
// Called after public content-scroll registration and navigation completion.
- (void)reconcileChrome;
- (void)registerCardZoomForDetail:(UIViewController *)detail
                        fromList:(UIViewController *)list
                          source:(LBCardZoomSource)source;
- (void)registerNavigationMotionForDetail:(UIViewController *)detail
                                 fromList:(UIViewController *)list
                       allowsReverseSwipe:(BOOL)reverse
                         animatorProvider:(LBNavigationAnimatorProvider)provider;
- (BOOL)handlesLeftSwipeForController:(UIViewController *)controller;
- (void)reconcileCardZoomForController:(UIViewController *)shown;
- (nullable id<UIViewControllerAnimatedTransitioning>)cardZoomForOperation:(UINavigationControllerOperation)operation
                                                                     from:(UIViewController *)from
                                                                       to:(UIViewController *)to;
- (nullable UIPercentDrivenInteractiveTransition *)cardZoomInteractionForAnimator:(id<UIViewControllerAnimatedTransitioning>)animator;
@end

NS_ASSUME_NONNULL_END


// Registers a pushed screen before pushViewController. Keep built-in row
// actions available in lists whose cells also respond to horizontal swipes.
void LBEnableLeftSwipeForPush(UIViewController *destination, UIViewController *source, BOOL preservesRowActions);

// Installs a horizontal back gesture without taking over vertical scrolling or text editing.
void LBInstallLeftSwipeBack(UIViewController *owner, BOOL (^canReturn)(void), dispatch_block_t returnAction);
