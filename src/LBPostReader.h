#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
/// Matches the secondary article action across list and reader navigation items.
FOUNDATION_EXPORT NSString *const LBArticleNavigationActionsIdentifier;

/// Local, isolated-world article renderer. Does not receive API/GitHub credentials.
@interface LBPostReaderViewController : UIViewController
+ (void)prewarmReader;
+ (void)prewarmArticles:(NSArray<NSDictionary *> *)articles;
+ (void)prewarmBodyOnly:(NSArray<NSDictionary *> *)articles;
+ (void)prewarmPost:(NSDictionary *)post;
+ (void)invalidatePrewarmedCache;
- (instancetype)initWithPost:(NSDictionary *)post;
@property (nonatomic, readonly) BOOL memoPreview;
@end

@interface LBReaderImageController : UIViewController
- (instancetype)initWithURL:(NSURL *)url;
- (instancetype)initWithLocalFile:(NSURL *)file;
- (instancetype)initWithMemoResource:(NSDictionary *)resource generation:(NSUInteger)generation;
@property (nonatomic) BOOL embeddedInGallery;
@property (nonatomic) NSUInteger pageIndex;
@end

@interface LBImageGalleryController : UIPageViewController
/// Only changes when UIPageViewController commits a page turn.
@property (nonatomic, readonly) NSUInteger currentIndex;
- (instancetype)initWithMemoResources:(NSArray<NSDictionary *> *)resources initialIndex:(NSUInteger)index generation:(NSUInteger)generation;
- (instancetype)initWithLocalFiles:(NSArray<NSURL *> *)files initialIndex:(NSUInteger)index;
@end

/// One weak index per rendered attachment group. Rebuilding a card/row never retargets an old gallery.
typedef NSMapTable<NSNumber *, UIImageView *> LBMemoThumbnailGroup;
FOUNDATION_EXPORT void LBRegisterMemoThumbnail(LBMemoThumbnailGroup *group, NSUInteger index, UIImageView *thumbnail);
FOUNDATION_EXPORT void LBPresentMemoLightbox(UIViewController *from, UIViewController *viewer, UIView * _Nullable tappedThumbnail);
NS_ASSUME_NONNULL_END
