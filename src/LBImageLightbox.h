#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LBLightboxAnchor : NSObject
@property (nonatomic, weak, readonly) UIView *view;
@property (nonatomic, strong, nullable) UIImage *previewImage;
/// A point in the source view's coordinates. Defaults to the source center.
@property (nonatomic) CGPoint activationPoint;
+ (instancetype)anchorWithView:(UIView *)view rect:(CGRect)rect;
@end

void LBRecordLightboxTap(UITapGestureRecognizer *gesture);
NSValue * _Nullable LBConsumeLightboxTap(UIView * _Nullable thumbnail);

typedef LBLightboxAnchor * _Nullable (^LBLightboxAnchorProvider)(void);

/// Resolves the image tapped in the bundled renderer's isolated world.
void LBResolveWebLightboxAnchor(WKWebView *web, WKContentWorld *world,
    void (^completion)(LBLightboxAnchor *_Nullable anchor));

/// Keeps the presenting page in place beneath a separate, interactive scrim.
void LBInstallImageLightbox(UIViewController *presented, LBLightboxAnchorProvider _Nullable anchor,
    UIScrollView * _Nullable (^viewport)(void), NSArray<UIView *> * _Nonnull (^controls)(void), UIColor *backdrop);

NS_ASSUME_NONNULL_END

/// Supplies the currently visible image at action time, including the selected page of a gallery.
UIMenu *LBImageActions(UIViewController *host, UIBarButtonItem * _Nullable barItem, UIView * _Nullable sourceView,
    void (^load)(void (^ready)(UIImage * _Nullable image, NSURL * _Nullable original)));
