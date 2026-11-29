#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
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
- (instancetype)initWithMemoResources:(NSArray<NSDictionary *> *)resources initialIndex:(NSUInteger)index generation:(NSUInteger)generation;
- (instancetype)initWithLocalFiles:(NSArray<NSURL *> *)files initialIndex:(NSUInteger)index;
@end
NS_ASSUME_NONNULL_END
