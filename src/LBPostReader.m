#import "LB.h"
#import "LBPostReader.h"
#import "LBArticleContents.h"
#import "LBReaderBodyPath.h"
#import "LBMdStore.h"
#import "LBDiagramPreview.h"
#import "LBImageLightbox.h"
#import "LBMemos.h"
#import "LBMemosCache.h"
#import "LBPostEditor.h"
#import "LBMarkdown.h"
#import "LBNavigationController.h"
#import <objc/runtime.h>
#import <WebKit/WebKit.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <QuickLook/QuickLook.h>
#import <AVKit/AVKit.h>

static NSString *LBReaderString(id value) { return [value isKindOfClass:NSString.class] ? value : @""; }
// Full absolute dates in the reader, independent of list-relative LBDateText.
static NSString *LBReaderDateText(id value, id original) {
  static NSISO8601DateFormatter *isoFrac, *isoBasic;
  static NSArray<NSDateFormatter *> *parsers;
  static NSDateFormatter *outputFmt;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    isoFrac = [NSISO8601DateFormatter new];
    isoFrac.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    isoBasic = [NSISO8601DateFormatter new];
    isoBasic.formatOptions = NSISO8601DateFormatWithInternetDateTime;
    NSMutableArray *p = [NSMutableArray array];
    for (NSString *fmt in @[@"yyyy-MM-dd HH:mm:ss.SSSZ", @"yyyy-MM-dd HH:mm:ssZ", @"yyyy-MM-dd"]) {
      NSDateFormatter *df = [NSDateFormatter new];
      df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
      df.dateFormat = fmt;
      df.lenient = NO;
      [p addObject:df];
    }
    parsers = [p copy];
    outputFmt = [NSDateFormatter new];
    outputFmt.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
    outputFmt.dateFormat = @"yyyy年MM月dd日 HH:mm:ss";
  });
  double milliseconds = [value isKindOfClass:NSNumber.class] ? [value doubleValue] : 0;
  NSDate *date = isfinite(milliseconds) && milliseconds > 0 && milliseconds < 253402300800000.0 ? [NSDate dateWithTimeIntervalSince1970:milliseconds / 1000.0] : nil;
  @synchronized(outputFmt) {
    if (!date) {
      NSString *text = LBReaderString(original).length ? LBReaderString(original) : LBReaderString(value);
      if (text.length) {
        date = [isoFrac dateFromString:text] ?: [isoBasic dateFromString:text];
        if (!date) for (NSDateFormatter *parser in parsers) {
          date = [parser dateFromString:text];
          if (date) break;
        }
      }
    }
    return date ? [outputFmt stringFromDate:date] : @"";
  }
}
static BOOL LBReaderHTTPS(NSURL *url) {
  return [url.scheme.lowercaseString isEqualToString:@"https"] && url.host.length && !url.user.length && !url.password.length && url.absoluteString.length <= 4096;
}
static BOOL LBReaderSameOrigin(NSURL *a, NSURL *b) {
  return LBReaderHTTPS(a) && LBReaderHTTPS(b) && [a.host.lowercaseString isEqualToString:b.host.lowercaseString] &&
    (a.port.integerValue ?: 443) == (b.port.integerValue ?: 443);
}

#pragma mark - Read-only article asset capability (never exposed to memos)
@interface LBReaderResources : NSObject <WKURLSchemeHandler>
@property (nonatomic, readonly) NSURL *rootURL;
@property (nonatomic, readonly) NSString *host;
- (instancetype)initWithRoot:(NSURL *)root;
- (NSURL *)fileForURL:(NSURL *)url;
@end
@implementation LBReaderResources
- (instancetype)initWithRoot:(NSURL *)root {
  if ((self = [super init])) {
    _rootURL = root.URLByResolvingSymlinksInPath.URLByStandardizingPath;
    _host = NSUUID.UUID.UUIDString.lowercaseString;
  }
  return self;
}
- (NSURL *)fileForURL:(NSURL *)url {
  if (![url.scheme.lowercaseString isEqualToString:@"lbreader-resource"] ||
      ![url.host.lowercaseString isEqualToString:_host] || url.user.length || url.password.length || url.port || url.query.length || url.fragment.length) return nil;
  // Decode exactly once; reject separators, traversal and non-canonical paths.
  NSString *encoded = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].percentEncodedPath;
  NSArray<NSString *> *parts = [encoded componentsSeparatedByString:@"/"];
  if (parts.count != 4 || ![parts[1] isEqualToString:@"assets"]) return nil;
  NSString *note = parts[2].stringByRemovingPercentEncoding, *name = parts[3].stringByRemovingPercentEncoding;
  NSCharacterSet *ids = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"];
  if (!note.length || note.length > 200 || [note rangeOfCharacterFromSet:ids.invertedSet].location != NSNotFound || !name.length || name.length > 255 ||
      [name isEqualToString:@"."] || [name isEqualToString:@".."] || [name containsString:@"/"] || [name containsString:@"\\"] ||
      [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return nil;
  // A capability belongs to the selected root at creation time. Never rebind an
  // open reader to a newly selected folder. The store maps canonical /assets/ID/
  // references to flat OR per-article layout without creating directories.
  NSURL *activeRoot = LBMdStore.shared.articlesFolderURL.URLByResolvingSymlinksInPath.URLByStandardizingPath;
  if (![activeRoot.path isEqualToString:_rootURL.path]) return nil;
  NSURL *file = [LBMdStore.shared resourceURLForLocalPath:encoded];
  if (!file.isFileURL) return nil;
  // The store rejects symlink components; retain containment/regular-file guards
  // here as defence in depth before exposing bytes to WebKit or native preview.
  NSURL *resolved = file.URLByResolvingSymlinksInPath.URLByStandardizingPath;
  if (![resolved.path isEqualToString:file.URLByStandardizingPath.path] || ![resolved.path hasPrefix:[_rootURL.path stringByAppendingString:@"/"]]) return nil;
  NSNumber *regular = nil, *size = nil;
  if (![resolved getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil] || !regular.boolValue ||
      ![resolved getResourceValue:&size forKey:NSURLFileSizeKey error:nil] || size.unsignedLongLongValue > 256ULL * 1024 * 1024) return nil;
  return resolved;
}
- (void)webView:(WKWebView *)webView startURLSchemeTask:(id<WKURLSchemeTask>)task {
  NSURL *file = [self fileForURL:task.request.URL];
  UTType *type = file ? [UTType typeWithFilenameExtension:file.pathExtension] : nil;
  NSString *mime = type.preferredMIMEType;
  NSSet *allowedMedia = [NSSet setWithArray:@[
    @"image/png", @"image/jpeg", @"image/gif", @"image/webp", @"image/heic", @"image/heif", @"image/avif", @"image/bmp", @"image/tiff",
    @"application/pdf",
    @"audio/mpeg", @"audio/mp4", @"audio/wav", @"audio/x-m4a", @"audio/aac", @"audio/ogg", @"audio/webm",
    @"video/mp4", @"video/quicktime", @"video/webm", @"video/x-m4v"
  ]];
  NSDictionary *attrs = file ? [NSFileManager.defaultManager attributesOfItemAtPath:file.path error:nil] : nil;
  if (!file || ![task.request.HTTPMethod isEqualToString:@"GET"] || ![allowedMedia containsObject:mime ?: @""] || [attrs fileSize] > 256ULL * 1024 * 1024) {
    [task didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNoPermissionsToReadFile userInfo:nil]]; return;
  }
  NSData *data = [NSData dataWithContentsOfURL:file options:NSDataReadingMappedIfSafe error:nil];
  if (!data || data.length > 256ULL * 1024 * 1024) { [task didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCannotOpenFile userInfo:nil]]; return; }
  NSURLResponse *response = [[NSURLResponse alloc] initWithURL:task.request.URL MIMEType:mime expectedContentLength:data.length textEncodingName:nil];
  [task didReceiveResponse:response]; [task didReceiveData:data]; [task didFinish];
}
- (void)webView:(WKWebView *)webView stopURLSchemeTask:(id<WKURLSchemeTask>)task { /* synchronous, no retained task or transport */ }
@end

#pragma mark - Bounded native image preview
// The page controller may request the current and adjacent originals together.
// Keep only one 2560-pixel ImageIO decode in flight. UI updates stay on main.
static dispatch_queue_t LBReaderImageQueue(void) {
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    queue = dispatch_queue_create_with_target("longBlog.reader.image", DISPATCH_QUEUE_SERIAL,
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
  });
  return queue;
}

@interface LBReaderImageController () <UIScrollViewDelegate, NSURLSessionDataDelegate>
@property (nonatomic, strong, nullable) UIImage *previewImage;
@property (nonatomic, strong, nullable) NSNumber *previewMemoGeneration;
- (UIScrollView *)lightboxViewport;
- (void)provideImage:(void (^)(UIImage *, NSURL *))ready;
@end
@implementation LBReaderImageController {
  NSURL *_url;
  NSURL *_localFile;
  NSDictionary *_memoResource;
  NSUInteger _memoGeneration;
  UIScrollView *_scroll;
  UIImageView *_image;
  UILabel *_status;
  UIButton *_retry;
  UIActivityIndicatorView *_spinner;
  NSURLSession *_session;
  NSMutableData *_bytes;
  BOOL _accepted;
  NSUInteger _imageGeneration;
  NSObject *_decodeTicket;
  CGSize _fitViewport;
}
- (instancetype)initWithURL:(NSURL *)url { if ((self = [super init])) _url = url; return self; }
- (instancetype)initWithLocalFile:(NSURL *)file { if ((self = [super init])) { _localFile = file; } return self; }
- (instancetype)initWithMemoResource:(NSDictionary *)resource generation:(NSUInteger)generation {
  if ((self = [super init])) {
    _memoResource = [resource copy];
    _memoGeneration = generation;
    _localFile = [LBMemosClient.shared cachedResource:resource];
  }
  return self;
}
- (void)viewDidLoad {
  [super viewDidLoad];
  self.view.backgroundColor = UIColor.clearColor;
  if (self.previewMemoGeneration) {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(previewAccountChanged:) name:LBMemosDidChange object:nil];
  }
  if (!_embeddedInGallery) {
    self.title = @"图片预览";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(close)];
    self.navigationItem.leftBarButtonItem.accessibilityLabel = @"关闭图片预览";
    UIBarButtonItem *more = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"ellipsis.circle"] menu:nil];
    more.accessibilityLabel = @"图片操作";
    __weak typeof(self) weakSelf = self;
    more.menu = LBImageActions(self, more, nil, ^(void (^ready)(UIImage *, NSURL *)) {
      [weakSelf provideImage:ready];
    });
    self.navigationItem.rightBarButtonItem = more;
  }
  _scroll = [UIScrollView new]; _scroll.delegate = self; _scroll.translatesAutoresizingMaskIntoConstraints = NO;
  _scroll.minimumZoomScale = 1; _scroll.maximumZoomScale = 5; _scroll.bouncesZoom = YES;
  _scroll.showsHorizontalScrollIndicator = NO; _scroll.showsVerticalScrollIndicator = NO;
  [self.view addSubview:_scroll];
  [NSLayoutConstraint activateConstraints:@[
    [_scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
    [_scroll.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
    [_scroll.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
    [_scroll.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor]]];
  _image = [UIImageView new]; _image.contentMode = UIViewContentModeScaleAspectFit;
  _image.accessibilityLabel = @"图片；双指缩放，双击放大，下滑退出"; _image.isAccessibilityElement = YES;
  _image.image = self.previewImage;
  self.previewImage = nil;
  [_scroll addSubview:_image];
  UITapGestureRecognizer *doubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(zoom:)];
  doubleTap.numberOfTapsRequired = 2; [_scroll addGestureRecognizer:doubleTap];
  _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
  _spinner.color = UIColor.whiteColor; _spinner.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:_spinner];
  _status = [UILabel new]; _status.textColor = UIColor.whiteColor; _status.textAlignment = NSTextAlignmentCenter;
  _status.font = [LBTheme textStyle:UIFontTextStyleBody]; _status.numberOfLines = 0;
  _status.translatesAutoresizingMaskIntoConstraints = NO; [self.view addSubview:_status];
  _retry = [LBHitButton buttonWithType:UIButtonTypeSystem]; [_retry setTitle:@"重试" forState:UIControlStateNormal];
  _retry.translatesAutoresizingMaskIntoConstraints = NO; [_retry addTarget:self action:@selector(loadImage) forControlEvents:UIControlEventTouchUpInside];
  [self.view addSubview:_retry];
  [NSLayoutConstraint activateConstraints:@[
    [_spinner.centerXAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.centerXAnchor],
    [_spinner.centerYAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.centerYAnchor constant:-28],
    [_status.centerXAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.centerXAnchor],
    [_status.centerYAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.centerYAnchor],
    [_status.widthAnchor constraintLessThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.widthAnchor multiplier:.85],
    [_retry.topAnchor constraintEqualToAnchor:_status.bottomAnchor constant:12],
    [_retry.centerXAnchor constraintEqualToAnchor:_status.centerXAnchor],
    [_retry.heightAnchor constraintGreaterThanOrEqualToConstant:44]]];
  [self loadImage];
}
- (void)decodeImageFile:(NSURL *)file data:(NSData *)data generation:(NSUInteger)generation {
  if (!file && !data.length) { [self failImage]; return; }
  _decodeTicket = [NSObject new];
  __weak NSObject *ticket = _decodeTicket;
  __weak typeof(self) weakSelf = self;
  dispatch_async(LBReaderImageQueue(), ^{
    // A cancelled page must not start an expensive decode or retain a
    // controller on the worker thread while checking if the work is stale.
    if (!ticket) return;
    NSDictionary *options = @{(id)kCGImageSourceShouldCache:@NO};
    CGImageSourceRef source = file
        ? CGImageSourceCreateWithURL((__bridge CFURLRef)file, (__bridge CFDictionaryRef)options)
        : CGImageSourceCreateWithData((__bridge CFDataRef)data, (__bridge CFDictionaryRef)options);
    UIImage *decoded = nil;
    if (source) {
      CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)@{
        (id)kCGImageSourceCreateThumbnailFromImageAlways:@YES, (id)kCGImageSourceCreateThumbnailWithTransform:@YES,
        (id)kCGImageSourceThumbnailMaxPixelSize:@2560, (id)kCGImageSourceShouldCacheImmediately:@YES});
      if (image) { decoded = [UIImage imageWithCGImage:image]; CGImageRelease(image); }
      CFRelease(source);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      typeof(self) owner = weakSelf;
      if (!owner || generation != owner->_imageGeneration || !ticket) return;
      owner->_decodeTicket = nil;
      [owner->_spinner stopAnimating];
      if (!decoded) { [owner failImage]; return; }
      owner->_image.image = decoded; owner->_status.hidden = YES; owner->_retry.hidden = YES;
      [owner fitImage];
    });
  });
}
- (void)loadImage {
  _imageGeneration++;
  _decodeTicket = nil;
  [_session invalidateAndCancel]; _session = nil; _bytes = [NSMutableData data]; _accepted = NO;
  if (_memoResource && !_localFile.isFileURL) {
    _localFile = [LBMemosClient.shared cachedResource:_memoResource];
  }
  if (_localFile && _localFile.isFileURL) {
    _status.hidden = YES; _retry.hidden = YES; [_spinner stopAnimating];
    [self decodeImageFile:_localFile data:nil generation:_imageGeneration];
    return;
  }
  if (_memoResource) {
    if (_memoGeneration != LBMemosClient.shared.generation) { [self failImage]; return; }
    _status.text = @"正在加载原图…"; _status.hidden = NO; _retry.hidden = YES; [_spinner startAnimating];
    NSUInteger generation = _imageGeneration;
    NSUInteger memoGen = _memoGeneration;
    __weak typeof(self) weakSelf = self;
    [LBMemosClient.shared downloadResource:_memoResource done:^(NSURL *downloaded, NSError *error) {
      dispatch_async(dispatch_get_main_queue(), ^{
        typeof(self) owner = weakSelf;
        if (!owner || generation != owner->_imageGeneration || memoGen != LBMemosClient.shared.generation) return;
        if (error || !downloaded.isFileURL) { [owner->_spinner stopAnimating]; [owner failImage]; return; }
        owner->_localFile = downloaded;
        [owner decodeImageFile:downloaded data:nil generation:generation];
      });
    }];
    return;
  }
  if (!_url) { [self failImage]; return; }
  _status.text = @"正在加载图片…"; _status.hidden = NO; _retry.hidden = YES; [_spinner startAnimating];
  NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration;
  cfg.HTTPCookieStorage = nil; cfg.HTTPShouldSetCookies = NO; cfg.URLCache = nil; cfg.URLCredentialStorage = nil;
  cfg.timeoutIntervalForRequest = 25; cfg.timeoutIntervalForResource = 45;
  _session = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:NSOperationQueue.mainQueue];
  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:_url];
  [request setValue:@"image/*" forHTTPHeaderField:@"Accept"];
  [[_session dataTaskWithRequest:request] resume];
}
- (void)failImage {
  [_spinner stopAnimating];
  _status.hidden = NO; _status.text = @"图片暂不可用或超过 12 MB，点按重试"; _retry.hidden = NO;
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))completionHandler {
  completionHandler(LBReaderSameOrigin(request.URL, _url) ? request : nil);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
  if (session != _session || ![response isKindOfClass:NSHTTPURLResponse.class]) { completionHandler(NSURLSessionResponseCancel); return; }
  NSString *mime = response.MIMEType.lowercaseString;
  NSInteger status = [(NSHTTPURLResponse *)response statusCode];
  _accepted = LBReaderSameOrigin(response.URL, _url) && status >= 200 && status < 300 &&
    [mime hasPrefix:@"image/"] && ![mime isEqualToString:@"image/svg+xml"] && response.expectedContentLength <= 12 * 1024 * 1024;
  completionHandler(_accepted ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
  if (session != _session) { [task cancel]; return; }
  if (_bytes.length + data.length > 12 * 1024 * 1024) { _accepted = NO; [_bytes setLength:0]; [task cancel]; return; }
  [_bytes appendData:data];
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
  if (session != _session) { [session finishTasksAndInvalidate]; return; }
  NSUInteger generation = _imageGeneration;
  NSData *data = (!error && _accepted && _bytes.length) ? [_bytes copy] : nil;
  _bytes = nil; _session = nil; [session finishTasksAndInvalidate];
  // Mutable transfer state is main-queue confined; decode an immutable snapshot.
  [self decodeImageFile:nil data:data generation:generation];
}
- (void)fitImage {
  if (!_image.image || _scroll.bounds.size.width <= 0 || _scroll.bounds.size.height <= 0) return;
  _fitViewport = _scroll.bounds.size;
  _scroll.zoomScale = 1;
  CGSize size = _image.image.size, bounds = _scroll.bounds.size;
  CGFloat scale = MIN(bounds.width / size.width, bounds.height / size.height);
  _image.frame = CGRectMake(0, 0, size.width * scale, size.height * scale);
  _scroll.contentSize = _image.frame.size; [self centerImage];
}
- (void)viewDidLayoutSubviews {
  [super viewDidLayoutSubviews];
  if (!CGSizeEqualToSize(_fitViewport, _scroll.bounds.size)) [self fitImage];
}
- (UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView { return _image; }
- (void)scrollViewDidZoom:(UIScrollView *)scrollView { [self centerImage]; }
- (void)centerImage {
  CGSize b = _scroll.bounds.size, s = _scroll.contentSize;
  _image.center = CGPointMake(MAX(b.width, s.width) / 2, MAX(b.height, s.height) / 2);
}
- (void)zoom:(UITapGestureRecognizer *)tap {
  BOOL animate = !UIAccessibilityIsReduceMotionEnabled();
  if (_scroll.zoomScale > 1.1) { [_scroll setZoomScale:1 animated:animate]; return; }
  CGPoint p = [tap locationInView:_image]; CGSize b = _scroll.bounds.size;
  [_scroll zoomToRect:CGRectMake(p.x-b.width/6, p.y-b.height/6, b.width/3, b.height/3) animated:animate];
}
- (void)provideImage:(void (^)(UIImage *, NSURL *))ready {
  BOOL current = (!_memoResource || _memoGeneration == LBMemosClient.shared.generation)
      && (!self.previewMemoGeneration || self.previewMemoGeneration.unsignedIntegerValue == LBMemosClient.shared.generation);
  ready(current ? _image.image : nil, current ? _localFile : nil);
}
- (UIScrollView *)lightboxViewport { return _scroll; }
- (BOOL)accessibilityPerformEscape { [self close]; return YES; }
- (void)stopImageLoad {
  _imageGeneration++;
  _decodeTicket = nil;
  [_session invalidateAndCancel]; _session = nil; _bytes = nil; _accepted = NO;
}
- (void)close { [(self.navigationController ?: self) dismissViewControllerAnimated:YES completion:nil]; }
- (void)previewAccountChanged:(NSNotification *)notification {
  if (self.previewMemoGeneration.unsignedIntegerValue == LBMemosClient.shared.generation) return;
  [self stopImageLoad];
  _image.image = nil;
  [(self.navigationController ?: self) dismissViewControllerAnimated:NO completion:nil];
}
- (void)viewDidDisappear:(BOOL)animated { [super viewDidDisappear:animated]; [self stopImageLoad]; }
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; [_session invalidateAndCancel]; }
@end

#pragma mark - Swipeable multi-image gallery
static char LBMemoThumbnailGroupKey;
void LBRegisterMemoThumbnail(LBMemoThumbnailGroup *group, NSUInteger index, UIImageView *thumbnail) {
  [group setObject:thumbnail forKey:@(index)];
  objc_setAssociatedObject(thumbnail, &LBMemoThumbnailGroupKey, group, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

@interface LBImageGalleryController () <UIPageViewControllerDataSource, UIPageViewControllerDelegate>
@property (nonatomic, strong, nullable) UIImage *previewImage;
- (UIScrollView *)lightboxViewport;
@end

static void LBPresentReaderLightbox(UIViewController *from, UIViewController *viewer, LBLightboxAnchorProvider source) {
  if (!from.viewIfLoaded.window || from.presentedViewController || !viewer) return;
  BOOL gallery = [viewer isKindOfClass:LBImageGalleryController.class];
  UIImage *placeholder = source ? source().previewImage : nil;
  if (gallery) ((LBImageGalleryController *)viewer).previewImage = placeholder;
  else ((LBReaderImageController *)viewer).previewImage = placeholder;
  UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:viewer];
  navigation.view.backgroundColor = UIColor.clearColor;
  __weak UIViewController *weakViewer = viewer;
  __weak UINavigationController *weakNavigation = navigation;
  LBInstallImageLightbox(navigation, source, ^UIScrollView *{
    return gallery ? [(LBImageGalleryController *)weakViewer lightboxViewport] : [(LBReaderImageController *)weakViewer lightboxViewport];
  }, ^NSArray<UIView *> *{
    UINavigationBar *bar = weakNavigation.navigationBar;
    return bar ? @[bar] : @[];
  }, UIColor.blackColor);
  [from presentViewController:navigation animated:YES completion:nil];
}

void LBPresentMemoLightbox(UIViewController *from, UIViewController *viewer, UIView *tappedThumbnail) {
  LBMemoThumbnailGroup *group = objc_getAssociatedObject(tappedThumbnail, &LBMemoThumbnailGroupKey);
  LBImageGalleryController *gallery = [viewer isKindOfClass:LBImageGalleryController.class] ? (LBImageGalleryController *)viewer : nil;
  BOOL isGallery = gallery != nil;
  if (!isGallery) ((LBReaderImageController *)viewer).previewMemoGeneration = @(LBMemosClient.shared.generation);
  __weak LBImageGalleryController *weakGallery = gallery;
  NSValue *activation = LBConsumeLightboxTap(tappedThumbnail);
  __weak UIView *weakThumbnail = tappedThumbnail;
  LBPresentReaderLightbox(from, viewer, ^LBLightboxAnchor *{
    UIImageView *target = isGallery ? [group objectForKey:@(weakGallery.currentIndex)] : (UIImageView *)weakThumbnail;
    if (![target isKindOfClass:UIImageView.class] || (group && objc_getAssociatedObject(target, &LBMemoThumbnailGroupKey) != group)) return nil;
    LBLightboxAnchor *anchor = [LBLightboxAnchor anchorWithView:target rect:CGRectNull];
    if (activation && target == weakThumbnail) anchor.activationPoint = activation.CGPointValue;
    anchor.previewImage = target.image;
    return anchor;
  });
}
@implementation LBImageGalleryController {
  NSArray<NSDictionary *> *_memoResources;
  NSArray<NSURL *> *_localFiles;
  NSUInteger _memoGeneration;
  NSUInteger _currentIndex;
}
- (instancetype)initWithMemoResources:(NSArray<NSDictionary *> *)resources initialIndex:(NSUInteger)index generation:(NSUInteger)generation {
  if ((self = [super initWithTransitionStyle:UIPageViewControllerTransitionStyleScroll
                       navigationOrientation:UIPageViewControllerNavigationOrientationHorizontal
                                     options:@{ UIPageViewControllerOptionInterPageSpacingKey: @16 }])) {
    _memoResources = [resources copy] ?: @[];
    _memoGeneration = generation;
    _currentIndex = _memoResources.count ? MIN(index, _memoResources.count - 1) : 0;
  }
  return self;
}
- (instancetype)initWithLocalFiles:(NSArray<NSURL *> *)files initialIndex:(NSUInteger)index {
  if ((self = [super initWithTransitionStyle:UIPageViewControllerTransitionStyleScroll
                       navigationOrientation:UIPageViewControllerNavigationOrientationHorizontal
                                     options:@{ UIPageViewControllerOptionInterPageSpacingKey: @16 }])) {
    _localFiles = [files copy] ?: @[];
    _currentIndex = _localFiles.count ? MIN(index, _localFiles.count - 1) : 0;
  }
  return self;
}
- (NSUInteger)totalCount {
  return _memoResources.count ? _memoResources.count : _localFiles.count;
}
- (LBReaderImageController *)pageAtIndex:(NSUInteger)index {
  if (index >= [self totalCount]) return nil;
  LBReaderImageController *page = nil;
  if (_memoResources.count) {
    page = [[LBReaderImageController alloc] initWithMemoResource:_memoResources[index] generation:_memoGeneration];
  } else {
    page = [[LBReaderImageController alloc] initWithLocalFile:_localFiles[index]];
  }
  page.embeddedInGallery = YES;
  page.pageIndex = index;
  return page;
}
- (void)viewDidLoad {
  [super viewDidLoad];
  self.view.backgroundColor = UIColor.clearColor;
  self.dataSource = self;
  self.delegate = self;
  self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(closeGallery)];
  self.navigationItem.leftBarButtonItem.accessibilityLabel = @"关闭图片预览";
  UIBarButtonItem *more = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"ellipsis.circle"] menu:nil];
  more.accessibilityLabel = @"图片操作";
  __weak typeof(self) weakSelf = self;
  more.menu = LBImageActions(self, more, nil, ^(void (^ready)(UIImage *, NSURL *)) {
    LBReaderImageController *page = (id)weakSelf.viewControllers.firstObject;
    if (page) [page provideImage:ready];
  });
  self.navigationItem.rightBarButtonItem = more;
  UINavigationBarAppearance *bar = [UINavigationBarAppearance new];
  [bar configureWithTransparentBackground];
  bar.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35];
  bar.titleTextAttributes = @{ NSForegroundColorAttributeName: UIColor.whiteColor, NSFontAttributeName: [LBTheme rounded:15 weight:UIFontWeightSemibold] };
  self.navigationItem.standardAppearance = bar;
  self.navigationItem.scrollEdgeAppearance = bar;
  self.navigationController.navigationBar.tintColor = UIColor.whiteColor;
  LBReaderImageController *initial = [self pageAtIndex:_currentIndex];
  if (initial) {
    initial.previewImage = self.previewImage;
    self.previewImage = nil;
    [self setViewControllers:@[ initial ] direction:UIPageViewControllerNavigationDirectionForward animated:NO completion:nil];
  }
  [self updateTitleAndPrefetch];
  if (_memoResources.count) {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(memosChanged:) name:LBMemosDidChange object:nil];
  }
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)memosChanged:(NSNotification *)note {
  (void)note;
  if (_memoResources.count && _memoGeneration != LBMemosClient.shared.generation) {
    [self dismissViewControllerAnimated:NO completion:nil];
  }
}
- (void)updateTitleAndPrefetch {
  NSUInteger total = [self totalCount];
  self.title = total > 1 ? [NSString stringWithFormat:@"%lu / %lu", (unsigned long)(_currentIndex + 1), (unsigned long)total] : @"图片预览";
  if (_memoResources.count && _memoGeneration == LBMemosClient.shared.generation && LBReaderMayPrewarm()) {
    for (NSInteger delta = -1; delta <= 1; delta += 2) {
      NSInteger idx = (NSInteger)_currentIndex + delta;
      if (idx >= 0 && idx < (NSInteger)_memoResources.count) {
        NSDictionary *res = _memoResources[(NSUInteger)idx];
        if (![LBMemosClient.shared cachedResource:res]) {
          [LBMemosClient.shared downloadResource:res done:^(NSURL *file, NSError *error) { (void)file; (void)error; }];
        }
      }
    }
  }
}
- (UIScrollView *)lightboxViewport {
  return [(LBReaderImageController *)self.viewControllers.firstObject lightboxViewport];
}
- (BOOL)accessibilityPerformEscape { [self closeGallery]; return YES; }
- (void)closeGallery {
  [self dismissViewControllerAnimated:YES completion:nil];
}
- (UIViewController *)pageViewController:(UIPageViewController *)pvc viewControllerBeforeViewController:(UIViewController *)vc {
  (void)pvc;
  if (![vc isKindOfClass:LBReaderImageController.class]) return nil;
  NSUInteger idx = ((LBReaderImageController *)vc).pageIndex;
  return idx > 0 ? [self pageAtIndex:idx - 1] : nil;
}
- (UIViewController *)pageViewController:(UIPageViewController *)pvc viewControllerAfterViewController:(UIViewController *)vc {
  (void)pvc;
  if (![vc isKindOfClass:LBReaderImageController.class]) return nil;
  NSUInteger idx = ((LBReaderImageController *)vc).pageIndex;
  return (idx + 1 < [self totalCount]) ? [self pageAtIndex:idx + 1] : nil;
}
- (void)pageViewController:(UIPageViewController *)pvc didFinishAnimating:(BOOL)finished previousViewControllers:(NSArray<UIViewController *> *)prev transitionCompleted:(BOOL)completed {
  (void)pvc; (void)finished; (void)prev;
  if (!completed) return;
  UIViewController *current = self.viewControllers.firstObject;
  if ([current isKindOfClass:LBReaderImageController.class]) {
    _currentIndex = ((LBReaderImageController *)current).pageIndex;
    [self updateTitleAndPrefetch];
  }
}
@end

#pragma mark - Non-recognizing touch observer
// Observe touch-down, not pan recognition/touch-up. A tap, long press or a pan
// shorter than UIKit's recognition threshold must revoke pending top resets too.
@interface LBReaderTouchObserver : UIGestureRecognizer
@property (nonatomic, copy) void (^onTouch)(void);
@end
@implementation LBReaderTouchObserver
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
  if (self.onTouch) self.onTouch();
  self.state = UIGestureRecognizerStateFailed;
}
@end

#pragma mark - Weak bridge, isolated from page JavaScript
@interface LBReaderBridge : NSObject <WKScriptMessageHandler>
@property (nonatomic, weak) id<WKScriptMessageHandler> target;
@end
@implementation LBReaderBridge
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
  [self.target userContentController:controller didReceiveScriptMessage:message];
}
@end

static NSString *LBReaderCoreScript(NSURL *dir) {
  static NSString *cachedReaderScript = nil;
  static dispatch_once_t scriptOnce;
  dispatch_once(&scriptOnce, ^{
    NSMutableString *joined = [NSMutableString string];
    for (NSString *name in @[ @"vendor/marked.umd.js", @"vendor/katex.min.js", @"vendor/site-highlight.js", @"reader-mermaid.js", @"reader.js" ]) {
      NSString *source = [NSString stringWithContentsOfURL:[dir URLByAppendingPathComponent:name] encoding:NSUTF8StringEncoding error:nil];
      if (source) [joined appendFormat:@"\n%@\n;", source];
    }
    cachedReaderScript = [joined copy];
  });
  return cachedReaderScript;
}

// The bundled diagram engine is several MB. Keep it evictable, unlike the
// small core decoder used by every article. A visible render owns its string.
static NSCache<NSString *, NSString *> *LBReaderDiagramCache(void) {
  static NSCache *cache;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ cache = [NSCache new]; cache.countLimit = 1; });
  return cache;
}

NSString *LBReaderMermaidScript(NSURL *dir) {
  NSCache *cache = LBReaderDiagramCache();
  @synchronized (cache) {
    NSString *script = [cache objectForKey:@"mermaid"];
    if (script) return script;
    script = [NSString stringWithContentsOfURL:[dir URLByAppendingPathComponent:@"vendor/mermaid.min.js"] encoding:NSUTF8StringEncoding error:nil];
    if (script.length) [cache setObject:script forKey:@"mermaid"];
    return script ?: @"";
  }
}

static BOOL LBPostNeedsMermaid(NSDictionary *post) {
  NSString *md = LBReaderString(post[@"markdown"]);
  if (md.length && [md rangeOfString:@"mermaid" options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
  NSString *html = LBReaderString(post[@"html"]);
  if (html.length && [html rangeOfString:@"mermaid" options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
  return NO;
}

static NSString *LBReaderMetaTextForPost(NSDictionary *post, BOOL memoPreview) {
  NSString *created = LBReaderDateText(post[@"createdAt"], post[@"createdAtString"]);
  NSString *updated = LBReaderDateText(post[@"updatedAt"], post[@"updatedAtString"]);
  NSString *published = LBReaderDateText(post[@"publishedAt"], post[@"publishedAtString"]);
  if (memoPreview) return published.length ? published : @"";
  BOOL isPublished = [post[@"publish"] boolValue];
  NSString *cDay = [created componentsSeparatedByString:@" "].firstObject;
  NSString *pDay = [published componentsSeparatedByString:@" "].firstObject;
  NSString *uDay = [updated componentsSeparatedByString:@" "].firstObject;
  if (isPublished) {
    NSString *primary = pDay.length ? pDay : (cDay.length ? cDay : @"时间未知");
    NSString *update = uDay.length ? uDay : primary;
    return [NSString stringWithFormat:@"发布：%@    更新：%@", primary, update];
  } else {
    NSString *primary = cDay.length ? cDay : (pDay.length ? pDay : @"时间未知");
    NSString *update = uDay.length ? uDay : primary;
    return [NSString stringWithFormat:@"创建：%@    更新：%@", primary, update];
  }
}

static NSString *LBReaderContentSignature(NSDictionary *post) {
  return [NSString stringWithFormat:@"%@|%@|%@|%@|%@|%@",
      LBReaderString(post[@"id"]),
      post[@"updatedAt"] ?: @0,
      post[@"publishedAt"] ?: @0,
      @([post[@"publish"] boolValue]),
      LBReaderString(post[@"title"]),
      LBReaderString(post[@"summary"])];
}

static NSCache<NSString *, NSDictionary *> *LBArticleBodyCache(void) {
  static NSCache<NSString *, NSDictionary *> *cache;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    cache = [NSCache new];
    cache.countLimit = 48;
    cache.totalCostLimit = 16 * 1024 * 1024;
  });
  return cache;
}

static NSString *LBArticleBodyCacheKey(NSString *rootPath, NSString *postId) {
  if (!rootPath.length || !postId.length) return nil;
  return [NSString stringWithFormat:@"%@|%@", rootPath, postId];
}

static NSDictionary *LBReaderBuildPayload(NSDictionary *post, NSURL *site, LBReaderResources *resources,
                                          BOOL memoPreview, NSUInteger loadGeneration, BOOL initialTopPending) {
  NSMutableArray *posts = [NSMutableArray array];
  for (NSDictionary *item in LBSiteData.shared.posts ?: @[]) {
    [posts addObject:@{@"id":LBReaderString(item[@"id"]), @"slug":LBReaderString(item[@"slug"]),
      @"title":LBReaderString(item[@"title"]), @"summary":LBReaderString(item[@"summary"])}];
  }
  NSString *meta = LBReaderMetaTextForPost(post, memoPreview);
  BOOL editorPreview = [post[@"isEditorPreview"] boolValue];
  BOOL allowDataImages = [post[@"isLocalDraft"] boolValue] || editorPreview;
  BOOL hasMarkdown = [post[@"markdown"] isKindOfClass:NSString.class];
  return @{@"html":hasMarkdown || memoPreview ? @"" : LBReaderString(post[@"html"]), @"title":memoPreview ? @"" : LBReaderString(post[@"title"]),
    @"meta":meta, @"summary":LBReaderString(post[@"summary"]), @"site":site.absoluteString ?: @"https://huowenlong.com/", @"posts":posts,
    @"initialTopGeneration":[NSString stringWithFormat:@"%lu", (unsigned long)loadGeneration], @"initialTopCancelled":@(!initialTopPending),
    @"hasMarkdown":@(hasMarkdown),
    @"bodyFormat":memoPreview ? @"markdown" : LBReaderString(post[@"bodyFormat"]),
    @"isEditorPreview":@(editorPreview), @"noteID":LBReaderString(post[@"id"]),
    @"previewAnchor":editorPreview ? LBReaderString(post[@"previewAnchor"]) : @"",
    @"previewRatio":@(editorPreview ? MIN(1.0, MAX(0.0, [post[@"previewRatio"] doubleValue])) : 0.0),
    @"resourceBase":resources ? [NSString stringWithFormat:@"lbreader-resource://%@/", resources.host] : @"",
    @"memoSiteStyle":@(memoPreview),
    @"systemFont":@(LBTheme.usesSystemFont),
    @"allowDataImages":@(allowDataImages),
    @"markdown":LBReaderString(post[@"markdown"]), @"isMemo":@(memoPreview)};
}

static NSURL *LBReaderSiteURL(NSDictionary *post) {
  NSString *base = LBStore.siteURL ?: @"https://huowenlong.com";
  if (![base hasSuffix:@"/"]) base = [base stringByAppendingString:@"/"];
  NSURL *site = [NSURL URLWithString:base];
  if ([post[@"readerBaseURL"] isKindOfClass:NSString.class]) {
    NSURL *override = [NSURL URLWithString:post[@"readerBaseURL"]];
    if (override) site = override;
  }
  return site;
}

static CGRect LBReaderViewportBounds(void) {
  for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
    if (s.activationState == UISceneActivationStateForegroundActive && [s isKindOfClass:UIWindowScene.class]) {
      UIWindowScene *ws = (UIWindowScene *)s;
      if ([ws respondsToSelector:@selector(screen)] && ws.screen.bounds.size.width > 60) {
        return ws.screen.bounds;
      }
    }
  }
  return CGRectMake(0, 0, 390, 844);
}

/// Single-use standby WKWebView holding a blank, non-persistent index.html with
/// the fast ~250 KB core script already parsed so local articles open instantly.
@interface LBReaderWarmStandby : NSObject <WKScriptMessageHandler>
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) WKContentWorld *world;
@property (nonatomic, strong) LBReaderResources *resources;
@property (nonatomic, strong) LBReaderBridge *bridge;
@property (nonatomic, copy) NSString *token;
@property (nonatomic, copy) NSString *rootPath;
@property (nonatomic) BOOL ready;
@property (nonatomic, copy, nullable) void (^onReady)(void);
@end
@implementation LBReaderWarmStandby
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
  (void)controller;
  if (message.webView != _webView || !message.frameInfo.mainFrame || ![message.body isKindOfClass:NSDictionary.class]) return;
  NSDictionary *body = message.body;
  if ([body[@"token"] isEqual:_token] && [body[@"type"] isEqual:@"ready"]) {
    _ready = YES;
    void (^cb)(void) = _onReady;
    _onReady = nil;
    if (cb) cb();
  }
}
@end

/// Pre-rendered, ready-to-display WKWebView bound to one article snapshot so
/// Frame 1 of the card zoom expansion already shows the full formatted article.
@interface LBReaderPreRenderedEntry : NSObject <WKScriptMessageHandler>
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) WKContentWorld *world;
@property (nonatomic, strong) LBReaderResources *resources;
@property (nonatomic, strong) LBReaderBridge *bridge;
@property (nonatomic, copy) NSString *token;
@property (nonatomic, copy) NSString *rootPath;
@property (nonatomic, copy) NSString *postId;
@property (nonatomic, copy) NSString *signature;
@property (nonatomic, copy) NSDictionary *fullPost;
@property (nonatomic) BOOL rendering;
@property (nonatomic) BOOL rendered;
@property (nonatomic) BOOL failed;
@property (nonatomic, copy, nullable) void (^onRenderComplete)(BOOL ok);
@end
@implementation LBReaderPreRenderedEntry
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
  (void)controller; (void)message;
}
@end

static LBReaderWarmStandby *LBSharedWarmStandby = nil;
static BOOL LBWarmStandbyScheduled = NO;
static BOOL LBWarmStandbyPreparing = NO;
static NSMutableArray<LBReaderPreRenderedEntry *> *LBReaderPreRenderedPool = nil;
static NSUInteger LBReaderPrewarmGeneration = 0;
static NSTimeInterval LBReaderResumeAfter = 0;
static void LBCancelSpeculativeBodyJobs(void);

static void LBEnsurePreRenderedPool(void) {
  if (!LBReaderPreRenderedPool) LBReaderPreRenderedPool = [NSMutableArray array];
}

static void LBDisposePreRenderedEntry(LBReaderPreRenderedEntry *entry) {
  if (!entry) return;
  entry.onRenderComplete = nil;
  entry.bridge.target = nil;
  [entry.webView stopLoading];
  [entry.webView.configuration.userContentController removeScriptMessageHandlerForName:@"reader" contentWorld:entry.world];
}

static void LBReleaseWarmStandby(void) {
  LBReaderWarmStandby *standby = LBSharedWarmStandby;
  LBSharedWarmStandby = nil;
  standby.onReady = nil;
  standby.bridge.target = nil;
  [standby.webView stopLoading];
  [standby.webView.configuration.userContentController removeScriptMessageHandlerForName:@"reader" contentWorld:standby.world];
}

static void LBDropSpeculativeReaderState(void) {
  // Called on main. Claimed entries and jobs serving a visible reader are
  // deliberately not part of this eviction.
  LBReaderPrewarmGeneration++;
  LBCancelSpeculativeBodyJobs();
  [LBArticleBodyCache() removeAllObjects];
  for (LBReaderPreRenderedEntry *entry in LBReaderPreRenderedPool) LBDisposePreRenderedEntry(entry);
  [LBReaderPreRenderedPool removeAllObjects];
  LBSharedWarmStandby.onReady = nil;
}

static BOOL LBReaderAllowsSpeculation(UIApplicationState state, BOOL lowPower,
                                      NSProcessInfoThermalState thermal, NSTimeInterval uptime) {
  return state == UIApplicationStateActive && !lowPower &&
      thermal < NSProcessInfoThermalStateSerious && uptime >= LBReaderResumeAfter;
}

BOOL LBReaderMayPrewarm(void) {
  NSProcessInfo *process = NSProcessInfo.processInfo;
  NSProcessInfoThermalState thermal = process.thermalState;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSString *name in @[ UIApplicationDidEnterBackgroundNotification, UIApplicationDidReceiveMemoryWarningNotification,
                              NSProcessInfoPowerStateDidChangeNotification, NSProcessInfoThermalStateDidChangeNotification ]) {
      [center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        if ([note.name isEqualToString:UIApplicationDidReceiveMemoryWarningNotification]) {
          // A delayed replenish or scrolling prefetch must not immediately
          // recreate the very web processes iOS just asked us to release.
          LBReaderResumeAfter = NSProcessInfo.processInfo.systemUptime + 30;
        } else if (![note.name isEqualToString:UIApplicationDidEnterBackgroundNotification] && LBReaderMayPrewarm()) {
          return;
        }
        LBDropSpeculativeReaderState();
        LBReleaseWarmStandby();
        [LBReaderDiagramCache() removeAllObjects];
      }];
    }
  });
  return LBReaderAllowsSpeculation(UIApplication.sharedApplication.applicationState,
      process.lowPowerModeEnabled, thermal, process.systemUptime);
}

static void LBReplenishWarmStandby(void) {
  if (!NSThread.isMainThread) {
    dispatch_async(dispatch_get_main_queue(), ^{ LBReplenishWarmStandby(); });
    return;
  }
  if (!LBReaderMayPrewarm() || LBWarmStandbyPreparing) return;
  NSURL *root = LBMdStore.shared.articlesFolderURL.URLByResolvingSymlinksInPath.URLByStandardizingPath;
  if (!root.path.length) return;
  if ([LBSharedWarmStandby.rootPath isEqualToString:root.path]) return;
  LBReleaseWarmStandby();
  NSURL *dir = [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@"Reader" isDirectory:YES];
  NSURL *entry = [dir URLByAppendingPathComponent:@"index.html"];
  if (![NSFileManager.defaultManager fileExistsAtPath:entry.path]) return;

  NSUInteger generation = LBReaderPrewarmGeneration;
  LBWarmStandbyPreparing = YES;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSString *core = LBReaderCoreScript(dir);
    dispatch_async(dispatch_get_main_queue(), ^{
      LBWarmStandbyPreparing = NO;
      if (!core.length || generation != LBReaderPrewarmGeneration || !LBReaderMayPrewarm()) return;
      NSURL *currentRoot = LBMdStore.shared.articlesFolderURL.URLByResolvingSymlinksInPath.URLByStandardizingPath;
      if (!currentRoot.path.length) return;
      if (![root.path isEqualToString:currentRoot.path] || LBSharedWarmStandby) return;
      LBReaderWarmStandby *standby = [LBReaderWarmStandby new];
      standby.rootPath = currentRoot.path;
      standby.token = NSUUID.UUID.UUIDString;
      standby.world = [WKContentWorld worldWithName:@"LongBlogReader"];
      standby.resources = [[LBReaderResources alloc] initWithRoot:currentRoot];
      standby.bridge = [LBReaderBridge new];
      standby.bridge.target = standby;

      WKWebViewConfiguration *config = [WKWebViewConfiguration new];
      [config setURLSchemeHandler:standby.resources forURLScheme:@"lbreader-resource"];
      config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
      config.defaultWebpagePreferences.allowsContentJavaScript = YES;
      config.preferences.javaScriptCanOpenWindowsAutomatically = NO;
      [config.userContentController addScriptMessageHandler:standby.bridge contentWorld:standby.world name:@"reader"];
      NSMutableString *script = [core mutableCopy];
      [script appendFormat:@"\n(()=>{const token='%@';const send=b=>window.webkit.messageHandlers.reader.postMessage({...b,token});window.LBReaderRender=payload=>{try{const result=window.LBReader.render(payload,document,send);if(payload.isMemo)window.LBMemoPreviewDidRender(payload);return result}catch(e){send({type:'error',value:''});throw new Error('Reader render failed')}};send({type:'ready',value:''});})();", standby.token];
      WKUserScript *userScript = [[WKUserScript alloc] initWithSource:script injectionTime:WKUserScriptInjectionTimeAtDocumentEnd forMainFrameOnly:YES inContentWorld:standby.world];
      [config.userContentController addUserScript:userScript];

      WKWebView *web = [[WKWebView alloc] initWithFrame:LBReaderViewportBounds() configuration:config];
      web.opaque = NO;
      web.backgroundColor = UIColor.clearColor;
      web.scrollView.backgroundColor = UIColor.clearColor;
      standby.webView = web;
      LBSharedWarmStandby = standby;
      [web loadFileURL:entry allowingReadAccessToURL:dir];
    });
  });
}

static void LBScheduleWarmStandbyReplenish(void) {
  if (!LBReaderMayPrewarm() || LBSharedWarmStandby) return;
  if (LBWarmStandbyScheduled) return;
  NSUInteger generation = LBReaderPrewarmGeneration;
  LBWarmStandbyScheduled = YES;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    LBWarmStandbyScheduled = NO;
    if (generation == LBReaderPrewarmGeneration) LBReplenishWarmStandby();
  });
}

static void LBPreRenderArticleIntoPool(NSDictionary *fullPost, NSString *rootPath, NSUInteger generation) {
  if (!NSThread.isMainThread) {
    dispatch_async(dispatch_get_main_queue(), ^{ LBPreRenderArticleIntoPool(fullPost, rootPath, generation); });
    return;
  }
  if (generation != LBReaderPrewarmGeneration || !LBReaderMayPrewarm()) return;
  NSString *postId = LBReaderString(fullPost[@"id"]);
  if (!postId.length || !rootPath.length || LBPostNeedsMermaid(fullPost)) return;
  NSString *activeRoot = LBMdStore.shared.articlesFolderURL.URLByResolvingSymlinksInPath.URLByStandardizingPath.path;
  if (![activeRoot isEqualToString:rootPath]) return;

  LBEnsurePreRenderedPool();
  NSString *sig = LBReaderContentSignature(fullPost);
  for (LBReaderPreRenderedEntry *existing in [LBReaderPreRenderedPool copy]) {
    if ([existing.postId isEqualToString:postId] && [existing.rootPath isEqualToString:rootPath]) {
      if ([existing.signature isEqualToString:sig] && !existing.failed) {
        [LBReaderPreRenderedPool removeObject:existing];
        [LBReaderPreRenderedPool addObject:existing];
        return;
      }
      [LBReaderPreRenderedPool removeObject:existing];
      LBDisposePreRenderedEntry(existing);
    }
  }

  if (!LBSharedWarmStandby || ![LBSharedWarmStandby.rootPath isEqualToString:rootPath]) {
    LBReplenishWarmStandby();
    return;
  }
  if (!LBSharedWarmStandby.ready) {
    __weak LBReaderWarmStandby *weakStandby = LBSharedWarmStandby;
    LBSharedWarmStandby.onReady = ^{
      if (weakStandby) LBPreRenderArticleIntoPool(fullPost, rootPath, generation);
    };
    return;
  }

  LBReaderWarmStandby *standby = LBSharedWarmStandby;
  LBSharedWarmStandby = nil;
  LBScheduleWarmStandbyReplenish();

  LBReaderPreRenderedEntry *entry = [LBReaderPreRenderedEntry new];
  entry.webView = standby.webView;
  entry.world = standby.world;
  entry.resources = standby.resources;
  entry.bridge = standby.bridge;
  entry.bridge.target = entry;
  entry.token = standby.token;
  entry.rootPath = rootPath;
  entry.postId = postId;
  entry.signature = sig;
  entry.fullPost = fullPost;
  entry.rendering = YES;

  while (LBReaderPreRenderedPool.count >= 2) {
    LBReaderPreRenderedEntry *evict = LBReaderPreRenderedPool.firstObject;
    [LBReaderPreRenderedPool removeObjectAtIndex:0];
    LBDisposePreRenderedEntry(evict);
  }
  [LBReaderPreRenderedPool addObject:entry];

  NSURL *site = LBReaderSiteURL(fullPost);
  NSDictionary *payload = LBReaderBuildPayload(fullPost, site, entry.resources, NO, 1, YES);
  __weak LBReaderPreRenderedEntry *weakEntry = entry;
  [entry.webView callAsyncJavaScript:@"return window.LBReaderRender(payload);" arguments:@{@"payload":payload} inFrame:nil inContentWorld:entry.world completionHandler:^(id result, NSError *error) {
    (void)result;
    // The pool or the visible reader owns a live attempt. An abandoned
    // WebKit callback must not keep its off-screen view or article alive.
    LBReaderPreRenderedEntry *strongEntry = weakEntry;
    if (!strongEntry) return;
    strongEntry.rendering = NO;
    strongEntry.rendered = (error == nil);
    strongEntry.failed = (error != nil);
    void (^cb)(BOOL) = strongEntry.onRenderComplete;
    strongEntry.onRenderComplete = nil;
    if (cb) cb(error == nil);
    if (error && [LBReaderPreRenderedPool containsObject:strongEntry]) {
      [LBReaderPreRenderedPool removeObject:strongEntry];
      LBDisposePreRenderedEntry(strongEntry);
    }
  }];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    LBReaderPreRenderedEntry *entry = weakEntry;
    if (!entry.rendering || ![LBReaderPreRenderedPool containsObject:entry]) return;
    [LBReaderPreRenderedPool removeObject:entry];
    LBDisposePreRenderedEntry(entry);
  });
}

static LBReaderPreRenderedEntry *LBClaimPreRenderedEntry(NSString *postId, NSString *rootPath, NSString *signature) {
  if (!postId.length || !rootPath.length) return nil;
  LBEnsurePreRenderedPool();
  for (NSInteger i = (NSInteger)LBReaderPreRenderedPool.count - 1; i >= 0; i--) {
    LBReaderPreRenderedEntry *entry = LBReaderPreRenderedPool[(NSUInteger)i];
    if ([entry.postId isEqualToString:postId] && [entry.rootPath isEqualToString:rootPath]) {
      [LBReaderPreRenderedPool removeObjectAtIndex:(NSUInteger)i];
      if (!entry.failed && [entry.signature isEqualToString:signature]) {
        return entry;
      }
      LBDisposePreRenderedEntry(entry);
    }
  }
  return nil;
}

// All requests enter on main (table prefetch/highlight or detail construction).
// The queue bounds disk contention; a tap promotes a queued prefetch instead
// of doing a second read/parse of the very same local file.
@interface LBReaderBodyJob : NSObject
@property (nonatomic, strong) NSBlockOperation *operation;
@property (nonatomic, strong) NSMutableArray *readers;
@property (nonatomic) BOOL preRender;
@property (nonatomic) BOOL foreground;
@end
@implementation LBReaderBodyJob
@end

static NSMutableDictionary<NSArray *, LBReaderBodyJob *> *LBReaderBodyJobs;

static void LBCancelSpeculativeBodyJobs(void) {
  for (NSArray *key in LBReaderBodyJobs.allKeys) {
    LBReaderBodyJob *job = LBReaderBodyJobs[key];
    // A started prefetch can be promoted by attaching a reader callback.
    if (job.readers.count) continue;
    [job.operation cancel];
    [LBReaderBodyJobs removeObjectForKey:key];
  }
}

static void LBRequestLocalBody(NSDictionary *item, NSString *rootPath, BOOL preRender,
                               NSOperationQueuePriority priority, void (^reader)(NSDictionary *)) {
  static NSOperationQueue *io, *foregroundIO;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    io = [NSOperationQueue new]; io.maxConcurrentOperationCount = 1;
    io.qualityOfService = NSQualityOfServiceUtility;
    foregroundIO = [NSOperationQueue new]; foregroundIO.maxConcurrentOperationCount = 2;
    foregroundIO.qualityOfService = NSQualityOfServiceUserInitiated;
    LBReaderBodyJobs = [NSMutableDictionary dictionary];
  });
  NSMutableDictionary<NSArray *, LBReaderBodyJob *> *jobs = LBReaderBodyJobs;
  NSString *postId = LBReaderString(item[@"id"]), *sig = LBReaderContentSignature(item);
  NSString *cacheKey = LBArticleBodyCacheKey(rootPath, postId);
  if (!cacheKey) { if (reader) reader(nil); return; }
  NSUInteger generation = LBReaderPrewarmGeneration;
  NSDictionary *cached = [LBArticleBodyCache() objectForKey:cacheKey];
  if (cached && [LBReaderContentSignature(cached) isEqualToString:sig]) {
    if (reader) reader(cached);
    else if (preRender) LBPreRenderArticleIntoPool(cached, rootPath, generation);
    return;
  }
  NSArray *key = @[rootPath, postId, sig, @(generation)];
  LBReaderBodyJob *job = jobs[key];
  if (job) {
    if (reader && !job.foreground && !job.operation.executing) {
      // Move a queued speculative read onto the foreground lane. An operation
      // already reading this same file is shared rather than loading it twice.
      [job.operation cancel];
    } else {
      job.preRender |= preRender;
      if (reader) [job.readers addObject:[reader copy]];
      if (priority > job.operation.queuePriority) job.operation.queuePriority = priority;
      return;
    }
  }
  // Repeated table prefetch callbacks can outrun serial disk access during a
  // fling. Reserve the high-priority path for highlighted and opened rows.
  if (!reader && priority == NSOperationQueuePriorityLow && jobs.count >= 20) return;
  job = [LBReaderBodyJob new]; job.preRender = preRender;
  job.foreground = reader != nil;
  job.readers = [NSMutableArray array]; if (reader) [job.readers addObject:[reader copy]];
  jobs[key] = job;
  NSDictionary *snapshot = [item copy];
  __weak LBReaderBodyJob *request = job;
  NSBlockOperation *op = [NSBlockOperation blockOperationWithBlock:^{
    NSDictionary *loaded = [LBMdStore.shared loadArticle:postId];
    NSString *file = [loaded[@"filePath"] stringByResolvingSymlinksInPath].stringByStandardizingPath;
    NSMutableDictionary *merged = nil;
    if (LBReaderBodyInsideRoot(rootPath.fileSystemRepresentation, file.fileSystemRepresentation)) {
      merged = [snapshot mutableCopy]; [merged addEntriesFromDictionary:loaded];
    }
    NSDictionary *full = [merged copy];
    dispatch_async(dispatch_get_main_queue(), ^{
      LBReaderBodyJob *finished = request;
      if (!finished || jobs[key] != finished) return;
      [jobs removeObjectForKey:key];
      NSString *activeRoot = LBMdStore.shared.articlesFolderURL.URLByResolvingSymlinksInPath.URLByStandardizingPath.path;
      NSDictionary *current = [activeRoot isEqualToString:rootPath] ? full : nil;
      if (current && generation == LBReaderPrewarmGeneration && LBReaderMayPrewarm()) {
        NSUInteger cost = sizeof(unichar) * (LBReaderString(current[@"markdown"]).length + LBReaderString(current[@"html"]).length);
        [LBArticleBodyCache() setObject:current forKey:cacheKey cost:cost];
      }
      for (void (^done)(NSDictionary *) in finished.readers) done(current);
      // A live reader already owns rendering; don't launch a competing hidden DOM.
      if (!finished.readers.count && finished.preRender && current && generation == LBReaderPrewarmGeneration)
        LBPreRenderArticleIntoPool(current, rootPath, generation);
    });
  }];
  op.queuePriority = priority;
  job.operation = op;
  [(reader ? foregroundIO : io) addOperation:op];
}

@interface LBPostReaderViewController () <WKNavigationDelegate, WKScriptMessageHandler, QLPreviewControllerDataSource>
@end

NSString *const LBArticleNavigationActionsIdentifier = @"longBlog.article.actions";

@implementation LBPostReaderViewController {
  NSDictionary *_post;
  WKWebView *_web;
  WKContentWorld *_world;
  LBReaderBridge *_bridge;
  LBReaderTouchObserver *_touchObserver;
  NSURL *_entry, *_site;
  LBReaderResources *_resources;
  NSString *_resourceRootPath;
  NSURL *_previewFile;
  NSString *_token;
  UIView *_notice;
  NSArray<NSDictionary *> *_articleContents;
  UIBarButtonItem *_articleMoreItem;
  UIBarButtonItem *_articleContentsItem;
  BOOL _readerChromeAppeared;
  UIView *_surfaceVeil;
  UIActivityIndicatorView *_spinner;
  LBReaderPreRenderedEntry *_claimedInFlight;
  NSString *_bodyFailure;
  BOOL _ready, _rendering, _rendered, _bodyLoaded, _usedWarmStandby, _usedMermaidReader;
  // Initial positioning is a load-scoped capability, revoked on ANY native or
  // DOM interaction. Layout/font/diagram callbacks can never re-arm it.
  BOOL _initialTopPending, _initialTopDOMSettled;
  NSUInteger _initialTopCompletionGeneration;
  NSUInteger _loadGeneration;
  NSUInteger _bodyRequest;
  NSUInteger _lightboxRequest;
}
+ (void)prewarmReader {
  static dispatch_once_t appearOnce;
  dispatch_once(&appearOnce, ^{
    for (NSString *noteName in @[ LBAppearanceDidChange, LBFontModeDidChange ]) {
      [NSNotificationCenter.defaultCenter addObserverForName:noteName object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        (void)n;
        [self invalidatePrewarmedCache];
      }];
    }
  });
  LBReplenishWarmStandby();
}
+ (void)prewarmBodyOnly:(NSArray<NSDictionary *> *)articles {
  if (!articles.count || !LBReaderMayPrewarm()) return;
  NSString *rootPath = LBMdStore.shared.articlesFolderURL.URLByResolvingSymlinksInPath.URLByStandardizingPath.path;
  if (!rootPath.length) return;
  for (NSDictionary *item in articles)
    LBRequestLocalBody(item, rootPath, NO, NSOperationQueuePriorityLow, nil);
}
+ (void)invalidatePrewarmedCache {
  void (^clear)(void) = ^{
    LBDropSpeculativeReaderState();
    NSString *activeRoot = LBMdStore.shared.articlesFolderURL.URLByResolvingSymlinksInPath.URLByStandardizingPath.path;
    if (![LBSharedWarmStandby.rootPath isEqualToString:activeRoot]) LBReleaseWarmStandby();
  };
  if (NSThread.isMainThread) clear();
  else dispatch_async(dispatch_get_main_queue(), clear);
}
+ (void)prewarmArticles:(NSArray<NSDictionary *> *)articles {
  if (!articles.count || !LBReaderMayPrewarm()) return;
  NSArray<NSDictionary *> *slice = [articles subarrayWithRange:NSMakeRange(0, MIN(articles.count, (NSUInteger)20))];
  NSString *rootPath = LBMdStore.shared.articlesFolderURL.URLByResolvingSymlinksInPath.URLByStandardizingPath.path;
  if (!rootPath.length) return;
  LBReplenishWarmStandby();
  NSUInteger i = 0;
  for (NSDictionary *item in slice) {
    BOOL nearTop = i++ < 2;
    LBRequestLocalBody(item, rootPath, nearTop, nearTop ? NSOperationQueuePriorityNormal : NSOperationQueuePriorityLow, nil);
  }
}
+ (void)prewarmPost:(NSDictionary *)post {
  if (!LBReaderMayPrewarm()) return;
  NSString *postId = LBReaderString(post[@"id"]);
  NSString *rootPath = LBMdStore.shared.articlesFolderURL.URLByResolvingSymlinksInPath.URLByStandardizingPath.path;
  if (!postId.length || !rootPath.length) return;
  LBRequestLocalBody(post, rootPath, YES, NSOperationQueuePriorityHigh, nil);
}
- (instancetype)initWithPost:(NSDictionary *)post {
  if ((self = [super init])) {
    _post = [post copy];
    NSString *postId = LBReaderString(_post[@"id"]);
    if (![self memoPreview] && ![_post[@"isEditorPreview"] boolValue] && postId.length && ![_post[@"markdown"] isKindOfClass:NSString.class]) {
      [self requestLocalBody];
    } else {
      _bodyLoaded = YES;
    }
  }
  return self;
}
- (void)requestLocalBody {
  _bodyFailure = nil;
  NSUInteger request = ++_bodyRequest;
  NSString *rootPath = LBMdStore.shared.articlesFolderURL.URLByResolvingSymlinksInPath.URLByStandardizingPath.path;
  __weak typeof(self) weakSelf = self;
  LBRequestLocalBody(_post, rootPath, NO, NSOperationQueuePriorityVeryHigh, ^(NSDictionary *full) {
    typeof(self) owner = weakSelf;
    if (!owner || owner->_bodyRequest != request || owner->_bodyLoaded) return;
    // Older catalog entries can carry a complete HTML body. A bare list row
    // has only a summary and cannot turn a failed local read into success.
    if (!full && !LBReaderString(owner->_post[@"html"]).length) {
      owner->_bodyFailure = @"无法读取本机的文章正文，请检查工作区后重试。";
      if (owner.isViewLoaded) [owner showFailure:owner->_bodyFailure];
      return;
    }
    if (full) owner->_post = full;
    owner->_bodyLoaded = YES;
    if (owner.isViewLoaded) [owner renderPost];
  });
  if (_bodyLoaded || _bodyFailure) return;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    typeof(self) owner = weakSelf;
    if (!owner || owner->_bodyRequest != request || owner->_bodyLoaded || owner->_bodyFailure) return;
    owner->_bodyRequest++;
    owner->_bodyFailure = @"读取本机正文超时，请点按重试。";
    if (owner.isViewLoaded) [owner showFailure:owner->_bodyFailure];
  });
}
- (void)applySurfaceVeilColor {
  if (!_surfaceVeil) return;
  BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
  _surfaceVeil.backgroundColor = [LBTheme.surface colorWithAlphaComponent:dark ? 0.52 : 0.42];
}
- (void)viewDidLoad {
  [super viewDidLoad];
  self.view.clipsToBounds = YES;
  self.view.backgroundColor = [self memoPreview] ? LBTheme.paper : UIColor.clearColor;
  if (![self memoPreview]) {
    // Match LBCardCell & LBMemoContentView warm aurora + translucent frosted surface
    // identically so card-to-detail expansion has zero palette jump.
    LBAuroraView *aurora = [LBAuroraView new];
    aurora.translatesAutoresizingMaskIntoConstraints = NO;
    aurora.userInteractionEnabled = NO;
    aurora.accessibilityElementsHidden = YES;
    aurora.alpha = 1.0;
    [self.view insertSubview:aurora atIndex:0];
    _surfaceVeil = [UIView new];
    _surfaceVeil.translatesAutoresizingMaskIntoConstraints = NO;
    _surfaceVeil.userInteractionEnabled = NO;
    [self.view insertSubview:_surfaceVeil aboveSubview:aurora];
    [NSLayoutConstraint activateConstraints:@[
      [aurora.topAnchor constraintEqualToAnchor:self.view.topAnchor],
      [aurora.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
      [aurora.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
      [aurora.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
      [_surfaceVeil.topAnchor constraintEqualToAnchor:self.view.topAnchor],
      [_surfaceVeil.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
      [_surfaceVeil.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
      [_surfaceVeil.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
    ]];
    [self applySurfaceVeilColor];
    [self registerForTraitChanges:@[ UITraitUserInterfaceStyle.class ] withAction:@selector(applySurfaceVeilColor)];
  }
  if ([self memoPreview]) [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(memosConnectionChanged:) name:LBMemosDidChange object:nil];
  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(fontModeDidChange:) name:LBFontModeDidChange object:nil];
  // Article title belongs to the site-styled document header, never duplicated in chrome.
  self.navigationItem.title = [self memoPreview] ? ([self hasPublishedDate] ? @"说说预览" : @"草稿预览") : @"";
  self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
  self.navigationItem.subtitle = nil;
  if ([self memoPreview] || [_post[@"isEditorPreview"] boolValue]) {
    // Previews never edit/publish/delete underneath the open editor.
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(closePreview)];
  } else {
    [self updateArticleNavigationActions];
  }
  _site = LBReaderSiteURL(_post);

  _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
  _spinner.translatesAutoresizingMaskIntoConstraints = NO; [self.view addSubview:_spinner];
  [NSLayoutConstraint activateConstraints:@[[_spinner.centerXAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.centerXAnchor], [_spinner.centerYAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.centerYAnchor]]];
  [self mountReaderWebViewAllowingWarm:YES];
}
- (void)mountReaderWebViewAllowingWarm:(BOOL)allowWarm {
  NSUInteger generation = ++_loadGeneration;
  [self clearArticleContents];
  _ready = NO; _rendering = NO; _rendered = NO;
  _initialTopPending = YES; _initialTopDOMSettled = NO; _initialTopCompletionGeneration = 0;
  _claimedInFlight.onRenderComplete = nil;
  _claimedInFlight = nil;
  if (_web) {
    [_web stopLoading];
    _web.navigationDelegate = nil;
    [_web.configuration.userContentController removeScriptMessageHandlerForName:@"reader" contentWorld:_world];
    [_web removeFromSuperview];
    _web = nil;
    _bridge = nil;
    _touchObserver = nil;
  }
  if (_bodyFailure) { [self showFailure:_bodyFailure]; return; }
  NSURL *dir = [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@"Reader" isDirectory:YES];
  _entry = [dir URLByAppendingPathComponent:@"index.html"];
  if (!LBReaderHTTPS(_site) || ![NSFileManager.defaultManager fileExistsAtPath:_entry.path]) {
    [self showFailure:@"站点地址必须为 HTTPS，且应用必须包含 Reader 资源。"];
    return;
  }
  _usedMermaidReader = NO;
  _usedWarmStandby = NO;
  BOOL claimedPreRendered = NO;
  LBReaderPreRenderedEntry *preRendered = nil;
  NSString *activeRootPath = LBMdStore.shared.articlesFolderURL.URLByResolvingSymlinksInPath.URLByStandardizingPath.path;

  if (allowWarm && ![self memoPreview] && ![_post[@"isEditorPreview"] boolValue] && activeRootPath.length) {
    NSString *postId = LBReaderString(_post[@"id"]);
    preRendered = LBClaimPreRenderedEntry(postId, activeRootPath, LBReaderContentSignature(_post));
  }

  if (preRendered) {
    _web = preRendered.webView;
    _world = preRendered.world;
    _resources = preRendered.resources;
    _resourceRootPath = preRendered.rootPath;
    _token = preRendered.token;
    _bridge = preRendered.bridge;
    _bridge.target = self;
    if (preRendered.fullPost) _post = preRendered.fullPost;
    _bodyLoaded = YES;
    _usedWarmStandby = YES;
    claimedPreRendered = YES;
    LBScheduleWarmStandbyReplenish();
  } else if (allowWarm && ![self memoPreview] && LBSharedWarmStandby && LBSharedWarmStandby.ready &&
      activeRootPath.length && [LBSharedWarmStandby.rootPath isEqualToString:activeRootPath]) {
    LBReaderWarmStandby *standby = LBSharedWarmStandby;
    LBSharedWarmStandby = nil;
    _web = standby.webView;
    _world = standby.world;
    _resources = standby.resources;
    _resourceRootPath = standby.rootPath;
    _token = standby.token;
    _bridge = standby.bridge;
    _bridge.target = self;
    _usedWarmStandby = YES;
    LBScheduleWarmStandbyReplenish();
  } else {
    _token = NSUUID.UUID.UUIDString; _world = [WKContentWorld worldWithName:@"LongBlogReader"];
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    if (![self memoPreview]) {
      _resources = [[LBReaderResources alloc] initWithRoot:LBMdStore.shared.articlesFolderURL];
      _resourceRootPath = activeRootPath;
      [config setURLSchemeHandler:_resources forURLScheme:@"lbreader-resource"];
    } else {
      _resourceRootPath = nil;
    }
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    config.defaultWebpagePreferences.allowsContentJavaScript = YES;
    config.preferences.javaScriptCanOpenWindowsAutomatically = NO;
    _bridge = [LBReaderBridge new]; _bridge.target = self;
    [config.userContentController addScriptMessageHandler:_bridge contentWorld:_world name:@"reader"];
    NSString *coreScript = LBReaderCoreScript(dir);
    if (!coreScript.length) { [self showFailure:@"阅读器资源缺失，请更新应用后重试。"]; return; }
    NSMutableString *script = [coreScript mutableCopy];
    // Trusted, constant memo-only chrome; author Markdown never becomes CSS or JS.
    // Keep shared Reader assets/article rendering unchanged and preserve their CSP.
    if ([self memoPreview]) [script appendString:
        @"\n(()=>{document.documentElement.classList.add('lb-memo-preview');"
         "const style=document.createElement('style');style.textContent='html.lb-memo-preview #title:empty,html.lb-memo-preview #meta:empty{display:none}html.lb-memo-preview .memo-preview-empty{color:var(--muted-foreground);text-align:center;padding:48px 0}';document.head.appendChild(style);"
         "window.LBMemoPreviewDidRender=payload=>{if(!payload.markdown.trim()){const p=document.createElement('p');p.className='memo-preview-empty';p.textContent='暂无内容';p.setAttribute('role','status');document.getElementById('content').replaceChildren(p);}};})();"];
    [script appendFormat:@"\n(()=>{const token='%@';const send=b=>window.webkit.messageHandlers.reader.postMessage({...b,token});window.LBReaderRender=payload=>{try{const result=window.LBReader.render(payload,document,send);if(payload.isMemo)window.LBMemoPreviewDidRender(payload);return result}catch(e){send({type:'error',value:''});throw new Error('Reader render failed')}};send({type:'ready',value:''});})();", _token];
    WKUserScript *userScript = [[WKUserScript alloc] initWithSource:script injectionTime:WKUserScriptInjectionTimeAtDocumentEnd forMainFrameOnly:YES inContentWorld:_world];
    [config.userContentController addUserScript:userScript];
    _web = [[WKWebView alloc] initWithFrame:CGRectZero configuration:config];
    if (![self memoPreview]) LBScheduleWarmStandbyReplenish();
  }
  _web.navigationDelegate = self; _web.translatesAutoresizingMaskIntoConstraints = NO;
  _web.opaque = NO;
  if ([self memoPreview]) {
    _web.backgroundColor = LBTheme.paper;
  } else {
    _web.backgroundColor = UIColor.clearColor;
  }
  _web.scrollView.backgroundColor = UIColor.clearColor;
  // Article (and memo preview) WebKit lives inside the safe area. UIKit must not
  // add/restore a second navigation-bar inset after JS positioned the document at zero.
  _web.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
  _web.scrollView.automaticallyAdjustsScrollIndicatorInsets = NO;
  _web.scrollView.alwaysBounceVertical = YES;
  _touchObserver = [LBReaderTouchObserver new];
  _touchObserver.cancelsTouchesInView = NO; _touchObserver.delaysTouchesBegan = NO; _touchObserver.delaysTouchesEnded = NO;
  __weak typeof(self) weakTouchOwner = self;
  _touchObserver.onTouch = ^{ [weakTouchOwner cancelInitialReaderTop]; };
  [_web addGestureRecognizer:_touchObserver];
  [_web.scrollView.panGestureRecognizer addTarget:self action:@selector(readerPanChanged:)];
  _web.scrollView.topEdgeEffect.style = UIScrollEdgeEffectStyle.softStyle;
  _web.scrollView.topEdgeEffect.hidden = YES;
  _web.scrollView.bottomEdgeEffect.hidden = YES;
  [self.view insertSubview:_web belowSubview:_spinner];
  [self setContentScrollView:_web.scrollView forEdge:NSDirectionalRectEdgeTop | NSDirectionalRectEdgeBottom];
  [NSLayoutConstraint activateConstraints:@[
    [_web.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
    [_web.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    [_web.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
    [_web.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor]]];
  __weak typeof(self) weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 160 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    typeof(self) owner = weakSelf;
    if (owner && owner->_loadGeneration == generation && !owner->_rendered && !owner->_notice) [owner->_spinner startAnimating];
  });
  if (claimedPreRendered) {
    _initialTopDOMSettled = YES;
    _ready = YES; _web.hidden = NO;
    if (preRendered.rendered) {
      [self finishRenderWithResult:nil generation:generation];
    } else {
      _rendering = YES;
      _claimedInFlight = preRendered;
      preRendered.onRenderComplete = ^(BOOL ok) {
        typeof(self) owner = weakSelf;
        if (!owner || owner->_loadGeneration != generation) return;
        if (!ok) { [owner renderFailed:@"预热文章暂时无法显示。请重试。"]; return; }
        [owner finishRenderWithResult:nil generation:generation];
      };
      [self watchRenderForGeneration:generation timeout:3];
    }
  } else if (_usedWarmStandby) {
    _ready = YES; _web.hidden = NO;
    [self renderPost];
  } else {
    [_web loadFileURL:_entry allowingReadAccessToURL:dir];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      typeof(self) owner = weakSelf;
      if (owner && owner->_loadGeneration == generation && !owner->_ready && !owner->_notice) {
        [owner renderFailed:@"阅读器初始化超时。请点按重试。"];
      }
    });
  }
}
- (void)renderFailed:(NSString *)message {
  if (_usedWarmStandby && !_rendered && !_notice) [self mountReaderWebViewAllowingWarm:NO];
  else [self showFailure:message];
}
- (void)showFailure:(NSString *)message {
  _loadGeneration++;
  [self clearArticleContents];
  _ready = NO; _rendering = NO; _rendered = NO; _initialTopPending = NO;
  _claimedInFlight.onRenderComplete = nil;
  _claimedInFlight = nil;
  [_web stopLoading];
  [_spinner stopAnimating]; [_notice removeFromSuperview]; _web.hidden = YES;
  __weak typeof(self) weakSelf = self;
  _notice = LBNotice(@"exclamationmark.triangle", @"文章暂时无法显示", message, @"重试", ^{ [weakSelf retry]; });
  _notice.translatesAutoresizingMaskIntoConstraints = NO; [self.view addSubview:_notice];
  [NSLayoutConstraint activateConstraints:@[
    [_notice.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
    [_notice.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
    [_notice.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
    [_notice.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor]]];
}
- (void)cancelInitialReaderTop {
  if (!_initialTopPending) return;
  _initialTopPending = NO;
  if (_ready) [_web callAsyncJavaScript:@"window.LBReaderStopInitialTop?.();" arguments:@{} inFrame:nil inContentWorld:_world completionHandler:nil];
}
- (void)readerPanChanged:(UIPanGestureRecognizer *)pan {
  if (pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged) [self cancelInitialReaderTop];
}
- (void)viewDidLayoutSubviews {
  [super viewDidLayoutSubviews];
  // Native navigation transitions and safe-area changes can finish AFTER the
  // isolated-world render callback. Keep the guarded session until both settle.
  if (_initialTopPending) [self resetReaderToTop];
  [self finishInitialReaderTopIfPossible];
}
- (void)viewDidAppear:(BOOL)animated {
  [super viewDidAppear:animated];
  // Does not re-arm: image/QuickLook/editor dismissal preserves reading position.
  [self finishInitialReaderTopIfPossible];
  _readerChromeAppeared = YES;
  // The warm renderer can finish before UIKit has attached the navigation item.
  // Let its first appearance settle before changing the visible Glass group.
  __weak typeof(self) weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf applyArticleContentsItem]; });
}
- (void)viewWillDisappear:(BOOL)animated {
  [super viewWillDisappear:animated];
  _readerChromeAppeared = NO;
}
- (void)finishInitialReaderTopIfPossible {
  if (!_initialTopPending || !_initialTopDOMSettled || !self.view.window) return;
  NSUInteger generation = _loadGeneration;
  if (_initialTopCompletionGeneration == generation) return;
  _initialTopCompletionGeneration = generation;
  __weak typeof(self) weakSelf = self;
  void (^complete)(void) = ^{
    dispatch_async(dispatch_get_main_queue(), ^{
      typeof(self) owner = weakSelf;
      if (!owner || owner->_loadGeneration != generation || !owner->_initialTopPending) return;
      [owner resetReaderToTop];
      owner->_initialTopPending = NO;
    });
  };
  id<UIViewControllerTransitionCoordinator> coordinator = self.transitionCoordinator;
  if (!coordinator || ![coordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> context) { complete(); }]) complete();
}
// Editor preview positions itself in the DOM (caret anchor); a native reset to
// the top would fight that and land the author at the document start.
- (BOOL)positionsPreviewInDOM {
  return [_post[@"isEditorPreview"] boolValue] &&
      (LBReaderString(_post[@"previewAnchor"]).length || [_post[@"previewRatio"] doubleValue] > 0);
}
- (void)resetReaderToTop {
  if ([self positionsPreviewInDOM]) return;
  if (!_initialTopPending || !_web || _web.scrollView.dragging || _web.scrollView.tracking || _web.scrollView.decelerating) return;
  [_web layoutIfNeeded];
  UIEdgeInsets inset = _web.scrollView.adjustedContentInset;
  [_web.scrollView setContentOffset:CGPointMake(-inset.left, -inset.top) animated:NO];
}
- (void)retry {
  if (![self memosPreviewCurrent]) return;
  [_notice removeFromSuperview]; _notice = nil;
  if (!_bodyLoaded) [self requestLocalBody];
  [self mountReaderWebViewAllowingWarm:NO];
}
- (BOOL)memoPreview { return [_post[@"isPrivateMemoPreview"] boolValue] || _post[@"memosGeneration"] != nil; }
- (BOOL)hasPublishedDate {
  id value = _post[@"publishedAt"];
  if (![value isKindOfClass:NSNumber.class]) return NO;
  double milliseconds = [value doubleValue];
  return isfinite(milliseconds) && milliseconds > 0 && milliseconds < 253402300800000.0;
}
- (void)closePreview {
  UINavigationController *nav = self.navigationController;
  if (nav.presentingViewController && nav.viewControllers.firstObject == self) [self dismissViewControllerAnimated:YES completion:nil];
  else [nav popViewControllerAnimated:YES];
}
- (BOOL)memosPreviewCurrent {
  return !_post[@"memosGeneration"] || [_post[@"memosGeneration"] unsignedIntegerValue] == LBMemosClient.shared.generation;
}
- (void)memosConnectionChanged:(NSNotification *)note {
  if ([self memosPreviewCurrent]) return;
  _loadGeneration++; _ready = NO; _rendered = NO;
  _post = @{@"memosGeneration":@0};
  [_web stopLoading];
  [_web loadHTMLString:@"<html><body></body></html>" baseURL:nil];
  [_web removeFromSuperview]; _web = nil;
  [self showFailure:@"Memos账户已变更，已清除此私密预览。请返回说说列表。"];
}
- (void)fontModeDidChange:(NSNotification *)note {
  (void)note;
  if (!_web || !_world || !_ready) return;
  NSString *js = LBTheme.usesSystemFont
      ? @"document.documentElement.dataset.font='system';"
      : @"delete document.documentElement.dataset.font;";
  [_web evaluateJavaScript:js inFrame:nil inContentWorld:_world completionHandler:nil];
}
- (NSString *)currentMetaText {
  NSString *created = LBReaderDateText(_post[@"createdAt"], _post[@"createdAtString"]);
  NSString *updated = LBReaderDateText(_post[@"updatedAt"], _post[@"updatedAtString"]);
  NSString *published = LBReaderDateText(_post[@"publishedAt"], _post[@"publishedAtString"]);
  if ([self memoPreview]) {
    return published.length ? published : @"";
  }
  BOOL isPublished = [_post[@"publish"] boolValue];
  NSString *cDay = [created componentsSeparatedByString:@" "].firstObject;
  NSString *pDay = [published componentsSeparatedByString:@" "].firstObject;
  NSString *uDay = [updated componentsSeparatedByString:@" "].firstObject;
  if (isPublished) {
    NSString *primary = pDay.length ? pDay : (cDay.length ? cDay : @"时间未知");
    NSString *update = uDay.length ? uDay : primary;
    return [NSString stringWithFormat:@"发布：%@    更新：%@", primary, update];
  } else {
    NSString *primary = cDay.length ? cDay : (pDay.length ? pDay : @"时间未知");
    NSString *update = uDay.length ? uDay : primary;
    return [NSString stringWithFormat:@"创建：%@    更新：%@", primary, update];
  }
}

- (void)updateMetaTextInDOM {
  if (!_web) return;
  NSString *meta = [self currentMetaText];
  NSString *escaped = [[meta stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"] stringByReplacingOccurrencesOfString:@"'" withString:@"\\'"];
  NSString *js = [NSString stringWithFormat:@"const m = document.getElementById('meta'); if (m) { m.textContent = '%@'; }", escaped];
  [_web evaluateJavaScript:js completionHandler:nil];
}

- (void)watchRenderForGeneration:(NSUInteger)generation timeout:(NSTimeInterval)timeout {
  __weak typeof(self) weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    typeof(self) owner = weakSelf;
    if (owner && owner->_loadGeneration == generation && owner->_rendering) {
      [owner renderFailed:@"文章排版超时。请重试，或使用右上角打开网页版。"];
    }
  });
}
- (void)loadMermaidForGeneration:(NSUInteger)generation {
  NSURL *dir = _entry.URLByDeletingLastPathComponent;
  __weak typeof(self) weakSelf = self;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSString *source = LBReaderMermaidScript(dir);
    dispatch_async(dispatch_get_main_queue(), ^{
      typeof(self) owner = weakSelf;
      if (!owner || owner->_loadGeneration != generation || !owner->_rendered) return;
      WKWebView *web = owner->_web;
      WKContentWorld *world = owner->_world;
      void (^finish)(void) = ^{
        typeof(self) current = weakSelf;
        if (!current || current->_loadGeneration != generation || current->_web != web) return;
        [web callAsyncJavaScript:@"window.LBReaderFinishMermaid?.(generation);"
            arguments:@{@"generation":[@(generation) stringValue]} inFrame:nil inContentWorld:world completionHandler:nil];
      };
      // Only the bundled engine enters the isolated world. The native render
      // already displayed the article; diagram failure is handled in its block.
      if (!source.length) { finish(); return; }
      [web evaluateJavaScript:source inFrame:nil inContentWorld:world completionHandler:^(id result, NSError *error) {
        finish();
      }];
    });
  });
}
- (void)finishRenderWithResult:(id)result generation:(NSUInteger)generation {
  if (_loadGeneration != generation) return;
  _claimedInFlight = nil;
  _rendering = NO; _rendered = YES;
  BOOL needsMermaid = [result isKindOfClass:NSDictionary.class] && [result[@"needsMermaidEngine"] isEqual:@YES];
  _usedMermaidReader = needsMermaid;
  [_spinner stopAnimating];
  [self loadArticleContentsForGeneration:generation];
  [self resetReaderToTop];
  [self finishInitialReaderTopIfPossible];
  // UIKit can recalculate safe-area insets on the next layout pass.
  __weak typeof(self) weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    typeof(self) owner = weakSelf;
    if (!owner || owner->_loadGeneration != generation) return;
    [owner resetReaderToTop];
    if (needsMermaid) [owner loadMermaidForGeneration:generation];
  });
}

- (void)updateArticleNavigationActions {
  if (!_articleMoreItem) {
    _articleMoreItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"ellipsis"] menu:[self postActionMenu]];
    _articleMoreItem.accessibilityLabel = @"文章操作";
    _articleMoreItem.identifier = LBArticleNavigationActionsIdentifier;
    _articleContentsItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"list.bullet.indent"]
        style:UIBarButtonItemStylePlain target:self action:@selector(showArticleContents)];
    _articleContentsItem.accessibilityLabel = @"文章目录";
    _articleContentsItem.identifier = @"longBlog.article.contents";
    self.navigationItem.rightBarButtonItems = @[_articleMoreItem];
  } else {
    _articleMoreItem.menu = [self postActionMenu];
  }
}

- (void)applyArticleContentsItem {
  UINavigationController *navigation = self.navigationController;
  if (!_articleMoreItem || !_readerChromeAppeared || navigation.topViewController != self) return;
  NSArray<UIBarButtonItem *> *items = _articleContents.count ? @[_articleMoreItem, _articleContentsItem] : @[_articleMoreItem];
  if ([self.navigationItem.rightBarButtonItems isEqualToArray:items]) return;
  // Retain the ellipsis as the anchor while UIKit expands or contracts its
  // shared Glass background for the contents item.
  [self.navigationItem setRightBarButtonItems:items animated:!UIAccessibilityIsReduceMotionEnabled()];
}

- (void)clearArticleContents {
  if (!_articleContents) return;
  _articleContents = nil;
  [self applyArticleContentsItem];
}

- (void)loadArticleContentsForGeneration:(NSUInteger)generation {
  if ([self memoPreview] || [_post[@"isEditorPreview"] boolValue]) return;
  __weak typeof(self) weakSelf = self;
  [_web callAsyncJavaScript:@"return window.LBReaderContents?.() ?? [];" arguments:@{} inFrame:nil inContentWorld:_world
      completionHandler:^(id result, NSError *error) {
    typeof(self) owner = weakSelf;
    if (!owner || error || generation != owner->_loadGeneration || ![result isKindOfClass:NSArray.class]) return;
    NSArray *headings = result;
    if (!headings.count) return;
    for (id heading in headings) {
      if (![heading isKindOfClass:NSDictionary.class] || !LBReaderString(heading[@"title"]).length ||
          ![heading[@"level"] isKindOfClass:NSNumber.class]) return;
      NSInteger level = [heading[@"level"] integerValue];
      if (level < 1 || level > 6) return;
    }
    owner->_articleContents = [headings copy];
    [owner applyArticleContentsItem];
  }];
}

- (void)showArticleContents {
  if (!_articleContents.count || ![self canActOnReader]) return;
  NSUInteger generation = _loadGeneration;
  __weak typeof(self) weakSelf = self;
  LBArticleContentsController *contents = [[LBArticleContentsController alloc] initWithHeadings:_articleContents selection:^(NSUInteger index) {
    typeof(self) owner = weakSelf;
    if (!owner || owner->_loadGeneration != generation || owner.navigationController.topViewController != owner) return;
    [owner cancelInitialReaderTop];
    [owner->_web callAsyncJavaScript:@"window.LBReaderJumpToHeading(index, reduceMotion);"
        arguments:@{@"index":@(index), @"reduceMotion":@(UIAccessibilityIsReduceMotionEnabled())}
        inFrame:nil inContentWorld:owner->_world completionHandler:nil];
  }];
  LBNavigationController *navigation = [[LBNavigationController alloc] initWithRootViewController:contents];
  navigation.modalPresentationStyle = UIModalPresentationPageSheet;
  navigation.sheetPresentationController.detents = @[UISheetPresentationControllerDetent.largeDetent];
  navigation.sheetPresentationController.prefersGrabberVisible = YES;
  [self presentViewController:navigation animated:YES completion:nil];

  __weak LBArticleContentsController *weakContents = contents;
  [_web callAsyncJavaScript:@"return window.LBReaderCurrentHeading();" arguments:@{} inFrame:nil inContentWorld:_world
      completionHandler:^(id result, NSError *error) {
    if ([result isKindOfClass:NSNumber.class]) [weakContents markCurrentHeading:[result unsignedIntegerValue]];
  }];
}

- (void)renderPost {
  if (!_ready || _rendering || _rendered || !_bodyLoaded || _notice || ![self memosPreviewCurrent]) return;
  NSMutableDictionary *payload = [LBReaderBuildPayload(_post, _site, _resources, [self memoPreview], _loadGeneration, _initialTopPending) mutableCopy];
  payload[@"deferMermaidEngine"] = @YES;
  _rendering = YES;
  NSUInteger generation = _loadGeneration;
  __weak typeof(self) weakSelf = self;
  [_web callAsyncJavaScript:@"return window.LBReaderRender(payload);" arguments:@{@"payload":payload} inFrame:nil inContentWorld:_world completionHandler:^(id result, NSError *error) {
    typeof(self) owner = weakSelf;
    if (!owner || owner->_loadGeneration != generation) return;
    if (error || ![result isKindOfClass:NSDictionary.class]) {
      [owner renderFailed:@"文章格式不受支持或内容过大。请重试，或使用右上角打开网页版。"];
      return;
    }
    [owner finishRenderWithResult:result generation:generation];
  }];
  [self watchRenderForGeneration:generation timeout:_usedWarmStandby ? 4 : 8];
}
- (BOOL)canActOnReader {
  UINavigationController *nav = self.navigationController;
  return self.isViewLoaded && self.view.window && nav.topViewController == self &&
      !nav.transitionCoordinator && !self.presentedViewController && !self.isBeingDismissed && !self.isMovingFromParentViewController;
}
- (void)presentLightboxViewer:(UIViewController *)viewer {
  if (!viewer) return;
  NSUInteger generation = _loadGeneration, request = ++_lightboxRequest;
  __weak typeof(self) weakSelf = self;
  LBResolveWebLightboxAnchor(_web, _world, ^(LBLightboxAnchor *anchor) {
    typeof(self) owner = weakSelf;
    if (!owner || owner->_lightboxRequest != request || owner->_loadGeneration != generation ||
        ![owner memosPreviewCurrent] || ![owner canActOnReader]) return;
    LBLightboxAnchorProvider source = ^LBLightboxAnchor *{
      typeof(self) current = weakSelf;
      return current && current->_loadGeneration == generation ? anchor : nil;
    };
    if ([viewer isKindOfClass:LBDiagramPreviewController.class]) {
      [(LBDiagramPreviewController *)viewer presentFrom:owner anchor:source];
    } else {
      LBPresentReaderLightbox(owner, viewer, source);
    }
  });
}
- (BOOL)isEntry:(NSURL *)url { return url.isFileURL && [url.URLByStandardizingPath.path isEqualToString:_entry.URLByStandardizingPath.path]; }
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
  if (_notice || ![self memosPreviewCurrent]) return;
  // No arbitrary page may call this bridge: isolated world + main frame + exact bundled file + nonce.
  if (message.webView != _web || !message.frameInfo.mainFrame || ![self isEntry:message.frameInfo.request.URL] ||
      ![message.name isEqualToString:@"reader"] || ![message.body isKindOfClass:NSDictionary.class]) return;
  NSDictionary *body = message.body;
  if (body.count != 3 || ![body[@"token"] isKindOfClass:NSString.class] || ![body[@"token"] isEqualToString:_token] ||
      ![body[@"type"] isKindOfClass:NSString.class] || ![body[@"value"] isKindOfClass:NSString.class]) return;
  NSString *type = body[@"type"], *value = body[@"value"];
  // Only the exact diagram action gets the larger bounded image allowance.
  // Nonce/main-frame/entry/schema validation above remains mandatory.
  if ([type isEqualToString:@"diagram"]) {
    if (!_ready || !_rendered || value.length > 8000000 || ![self canActOnReader]) return;
    NSNumber *generation = [self memoPreview] ? @(LBMemosClient.shared.generation) : nil;
    LBDiagramPreviewController *preview = [LBDiagramPreviewController previewWithDataURL:value memoGeneration:generation];
    [self presentLightboxViewer:preview];
    return;
  }
  if (value.length > 262144) return;
  if ([type isEqualToString:@"ready"]) { if (!value.length && !_ready) { _ready = YES; [self renderPost]; } return; }
  if (!_ready) return;
  // Trusted renderer lifecycle, not an author-controlled article action. A
  // load-generation value prevents late Mermaid/font callbacks from an old DOM.
  if ([type isEqualToString:@"initial-top-interacted"] || [type isEqualToString:@"initial-top-settled"]) {
    if (![value isEqualToString:[NSString stringWithFormat:@"%lu", (unsigned long)_loadGeneration]]) return;
    if ([type isEqualToString:@"initial-top-interacted"]) [self cancelInitialReaderTop];
    else { _initialTopDOMSettled = YES; [self resetReaderToTop]; [self finishInitialReaderTopIfPossible]; }
    return;
  }
  if ([type isEqualToString:@"error"]) return; // The generation-checked render result owns failure and retry.
  if (!_rendered || ![self canActOnReader]) return;
  if ([type isEqualToString:@"copy"]) {
    UIPasteboard.generalPasteboard.string = value;
    [[UISelectionFeedbackGenerator new] selectionChanged];
    return;
  }
  if ([type isEqualToString:@"post"]) {
    if (value.length > 200) return;
    for (NSDictionary *post in LBSiteData.shared.posts ?: @[]) {
      if ([LBReaderString(post[@"id"]) isEqualToString:value]) {
        [self.navigationController pushViewController:[[LBPostReaderViewController alloc] initWithPost:post] animated:YES]; return;
      }
    }
    return;
  }
  if (value.length > 4096 || [value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return;
  NSURL *url = [NSURL URLWithString:value];
  if (![self memoPreview] && [url.scheme.lowercaseString isEqualToString:@"lbreader-resource"]) {
    NSURL *file = [_resources fileForURL:url];
    if (!file) return;
    UTType *fileType = [UTType typeWithFilenameExtension:file.pathExtension];
    if ([type isEqualToString:@"image"] && [fileType conformsToType:UTTypeImage]) {
      [self presentLightboxViewer:[[LBReaderImageController alloc] initWithLocalFile:file]];
    } else if ([type isEqualToString:@"attachment"]) {
      if ([fileType conformsToType:UTTypeImage] && ![fileType conformsToType:UTTypeSVG]) {
        LBPresentReaderLightbox(self, [[LBReaderImageController alloc] initWithLocalFile:file], nil);
      } else if ([fileType conformsToType:UTTypeAudio] || [fileType conformsToType:UTTypeMovie]) {
        AVPlayerViewController *player = [AVPlayerViewController new]; player.player = [AVPlayer playerWithURL:file];
        [self presentViewController:player animated:YES completion:^{ [player.player play]; }];
      } else {
        _previewFile = file;
        QLPreviewController *preview = [QLPreviewController new]; preview.dataSource = self;
        [self presentViewController:preview animated:YES completion:nil];
      }
    }
    return;
  }
  if (!LBReaderHTTPS(url)) return;
  if ([type isEqualToString:@"image"] && LBReaderSameOrigin(url, _site)) {
    if (self.presentedViewController) return;
    [self presentLightboxViewer:[[LBReaderImageController alloc] initWithURL:url]];
  } else if ([type isEqualToString:@"attachment"]) {
    UTType *fileType = [UTType typeWithFilenameExtension:url.pathExtension];
    if ([fileType conformsToType:UTTypeAudio] || [fileType conformsToType:UTTypeMovie]) {
      AVPlayerViewController *player = [AVPlayerViewController new]; player.player = [AVPlayer playerWithURL:url];
      [self presentViewController:player animated:YES completion:^{ [player.player play]; }];
    } else {
      __weak typeof(self) weakSelf = self;
      NSURLSessionDownloadTask *task = [NSURLSession.sharedSession downloadTaskWithURL:url completionHandler:^(NSURL *location, NSURLResponse *response, NSError *error) {
        if (!location || error) {
          dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf openLink:url]; });
          return;
        }
        // `?f=a.pdf` style URLs have lastPathComponent "/", which previously
        // resolved to tmp itself and removed the whole temporary directory.
        NSString *name = url.lastPathComponent.length > 1 ? url.lastPathComponent : @"document.pdf";
        NSURL *folder = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
        NSURL *destURL = [folder URLByAppendingPathComponent:name];
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 200;
        if (status < 200 || status >= 300 ||
            ![NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil] ||
            ![NSFileManager.defaultManager moveItemAtURL:location toURL:destURL error:nil]) {
          dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf openLink:url]; });
          return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
          LBPostReaderViewController *strongSelf = weakSelf;
          if (!strongSelf) return;
          strongSelf->_previewFile = destURL;
          QLPreviewController *preview = [QLPreviewController new]; preview.dataSource = strongSelf;
          [strongSelf presentViewController:preview animated:YES completion:nil];
        });
      }];
      [task resume];
    }
  } else if ([type isEqualToString:@"link"]) [self openLink:url];
}
- (NSInteger)numberOfPreviewItemsInPreviewController:(QLPreviewController *)controller { return _previewFile ? 1 : 0; }
- (id<QLPreviewItem>)previewController:(QLPreviewController *)controller previewItemAtIndex:(NSInteger)index { return _previewFile; }
- (void)openLink:(NSURL *)url {
  if (![self canActOnReader] || !LBReaderHTTPS(url)) return;
  if (LBReaderSameOrigin(url, _site)) {
    NSArray<NSString *> *parts = url.path.pathComponents;
    if (parts.count == 3 && [parts[1] isEqualToString:@"blog"]) {
      NSString *key = parts[2].stringByRemovingPercentEncoding ?: parts[2];
      for (NSDictionary *post in LBSiteData.shared.posts ?: @[]) {
        if ([LBReaderString(post[@"slug"]) isEqualToString:key] || [LBReaderString(post[@"id"]) isEqualToString:key]) {
          [self.navigationController pushViewController:[[LBPostReaderViewController alloc] initWithPost:post] animated:YES]; return;
        }
      }
      UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"文章尚未同步" message:@"返回文章列表下拉刷新后重试。" preferredStyle:UIAlertControllerStyleAlert];
      [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
      [self presentViewController:alert animated:YES completion:nil]; return;
    }
  }
  LBOpenURL(self, url);
}
- (void)showArticleDetails {
  if (![self canActOnReader] || [self memoPreview]) return;
  NSMutableArray<NSString *> *lines = [NSMutableArray array];
  for (NSArray<NSString *> *field in @[@[@"创建", @"createdAt", @"createdAtString"], @[@"发布", @"publishedAt", @"publishedAtString"], @[@"更新", @"updatedAt", @"updatedAtString"]]) {
    NSString *exact = LBReaderDateText(_post[field[1]], _post[field[2]]);
    // Preserve unparseable legacy metadata verbatim, rather than silently lose
    // it. A missing publication time must not be synthesized from creation.
    NSString *original = LBReaderString(_post[field[2]]);
    if (!original.length) original = LBReaderString(_post[field[1]]);
    NSString *display = exact.length ? exact : (original.length ? original : @"未记录");
    [lines addObject:[NSString stringWithFormat:@"%@：%@", field[0], display]];
  }
  NSString *zone = NSTimeZone.localTimeZone.name;
  [lines addObject:[NSString stringWithFormat:@"\n时区：%@（当前设备）", zone]];
  UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"详情" message:[lines componentsJoinedByString:@"\n"] preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
  [self presentViewController:alert animated:YES completion:nil];
}
- (UIMenu *)postActionMenu {
  __weak typeof(self) weakSelf = self;
  UIAction *details = [UIAction actionWithTitle:@"详情…" image:[UIImage systemImageNamed:@"info.circle"] identifier:nil handler:^(UIAction *a) {
    [weakSelf showArticleDetails];
  }];
  UIAction *edit = [UIAction actionWithTitle:@"编辑文章" image:[UIImage systemImageNamed:@"square.and.pencil"] identifier:nil handler:^(UIAction *a) {
    [weakSelf editCurrentPost];
  }];
  UIAction *publish = [UIAction actionWithTitle:@"发布文章" image:[UIImage systemImageNamed:@"paperplane"] identifier:nil handler:^(UIAction *a) {
    [weakSelf publishCurrentPost];
  }];
  UIAction *unpub = [UIAction actionWithTitle:@"下架文章…" image:[UIImage systemImageNamed:@"archivebox"] identifier:nil handler:^(UIAction *a) {
    [weakSelf unpublishCurrentPost];
  }];
  UIAction *safari = [UIAction actionWithTitle:@"在浏览器中查看" image:[UIImage systemImageNamed:@"safari"] identifier:nil handler:^(UIAction *a) {
    [weakSelf openLive];
  }];
  UIAction *del = [UIAction actionWithTitle:@"永久删除文章…" image:[UIImage systemImageNamed:@"trash"] identifier:nil handler:^(UIAction *a) {
    [weakSelf confirmDeleteCurrentPost];
  }];
  del.attributes = UIMenuElementAttributesDestructive;

  BOOL published = [_post[@"publish"] boolValue];
  if (published) {
    UIMenu *readGroup = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[ details, safari ]];
    UIMenu *editGroup = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[ edit, unpub ]];
    return [UIMenu menuWithChildren:@[ readGroup, editGroup ]];
  }
  UIMenu *readGroup = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[ details ]];
  UIMenu *editGroup = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[ edit, publish ]];
  UIMenu *dangerGroup = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[ del ]];
  return [UIMenu menuWithChildren:@[ readGroup, editGroup, dangerGroup ]];
}

- (void)editCurrentPost {
  NSString *noteId = _post[@"id"] ?: _post[@"slug"];
  if (!noteId.length) return;

  NSDictionary *full = [LBMdStore.shared loadArticle:noteId] ?: _post;
  NSMutableDictionary *postData = [full mutableCopy];
  if (![postData[@"markdown"] length] && [postData[@"html"] length]) {
    postData[@"markdown"] = LBHTMLToMarkdown(postData[@"html"]);
  }
  LBPostEditor *editor = [[LBPostEditor alloc] initWithPost:postData saved:^(NSDictionary *savedPost) {
    dispatch_async(dispatch_get_main_queue(), ^{
      [LBPostReaderViewController invalidatePrewarmedCache];
      NSDictionary *refreshed = [LBMdStore.shared loadArticle:noteId];
      if (refreshed) {
        self->_post = refreshed;
        self.navigationItem.title = @"";
        [self retry];
        [self updateArticleNavigationActions];
      } else {
        [self.navigationController popViewControllerAnimated:YES];
      }
    });
  }];
  LBNavigationController *nav = [[LBNavigationController alloc] initWithRootViewController:editor];
  [self presentViewController:nav animated:YES completion:nil];
}

- (void)finishPublication:(NSError *)error {
  dispatch_async(dispatch_get_main_queue(), ^{
    if (error) {
      UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"操作未完成" message:error.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
      [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
      if (!self.presentedViewController) [self presentViewController:alert animated:YES completion:nil];
      return;
    }
    [LBPostReaderViewController invalidatePrewarmedCache];
    NSDictionary *full = [LBMdStore.shared loadArticle:LBReaderString(self->_post[@"id"])];
    if (full) self->_post = full;
    self.navigationItem.title = @"";
    [self updateArticleNavigationActions];
    [self updateMetaTextInDOM];
    [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeSuccess];
  });
}
- (void)publishCurrentPost {
  NSString *noteId = LBReaderString(_post[@"id"]);
  if (!noteId.length) return;
  NSError *err = nil;
  BOOL ok = [LBMdStore.shared stagePublishArticle:noteId error:&err];
  [self finishPublication:ok ? nil : err];
}

- (void)unpublishCurrentPost {
  NSString *noteId = _post[@"id"] ?: _post[@"slug"];
  if (!noteId.length) return;
  UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"下架文章？" message:@"文章将转为草稿并暂存，可在文章列表点击右上角「保存预览」一并提交到 GitHub。" preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
  [alert addAction:[UIAlertAction actionWithTitle:@"下架文章" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
    NSError *err = nil;
    BOOL ok = [LBMdStore.shared stageUnpublishArticle:noteId error:&err];
    [self finishPublication:ok ? nil : err];
  }]];
  [self presentViewController:alert animated:YES completion:nil];
}

- (void)confirmDeleteCurrentPost {
  NSString *noteId = _post[@"id"] ?: _post[@"slug"];
  if (!noteId.length || [_post[@"publish"] boolValue]) return;
  UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"确认永久删除草稿？"
                                                               message:@"将删除本地草稿及其附件。此操作不可撤销。"
                                                        preferredStyle:UIAlertControllerStyleAlert];
  [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
  [alert addAction:[UIAlertAction actionWithTitle:@"永久删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
    __weak typeof(self) weakSelf = self;
    if (LBNavigationDeletionActive(self)) return;
    dispatch_block_t finishDeletion = LBBeginNavigationDeletion(self, nil);
    [LBMdStore.shared deleteLocalDraft:noteId done:^(NSError *error) {
      finishDeletion();
      dispatch_async(dispatch_get_main_queue(), ^{
        typeof(self) owner = weakSelf;
        if (!owner) return;
        if (error) { [owner finishPublication:error]; return; }
        [LBPostReaderViewController invalidatePrewarmedCache];
        [owner.navigationController popViewControllerAnimated:YES];
      });
    }];
  }]];
  [self presentViewController:alert animated:YES completion:nil];
}

- (void)openLive {
  NSString *slug = [LBReaderString(_post[@"slug"]) stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
  NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"blog/%@/", slug] relativeToURL:_site].absoluteURL;
  if (LBReaderSameOrigin(url, _site)) LBOpenURL(self, url);
}
- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
  // The WebView itself never navigates to network pages, arbitrary files, custom schemes or frames.
  BOOL allow = action.targetFrame.mainFrame && [self isEntry:action.request.URL] && action.navigationType != WKNavigationTypeLinkActivated;
  decisionHandler(allow ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}
- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
  if (webView != _web || _ready || _notice || ![self isEntry:webView.URL]) return;
  NSUInteger generation = _loadGeneration;
  __weak typeof(self) weakSelf = self;
  // An early script message can be lost as WebKit installs a fresh process.
  // Probe the same isolated, bundled document before waiting for the deadline.
  [webView callAsyncJavaScript:@"return typeof window.LBReaderRender === 'function' && typeof window.LBReader?.render === 'function';"
      arguments:@{} inFrame:nil inContentWorld:_world completionHandler:^(id result, NSError *error) {
    typeof(self) owner = weakSelf;
    if (!owner || owner->_loadGeneration != generation || owner->_ready || owner->_notice || error || ![result isEqual:@YES]) return;
    owner->_ready = YES;
    [owner renderPost];
  }];
}
- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
  if (webView == _web && !_notice && error.code != NSURLErrorCancelled) [self renderFailed:@"本地阅读器加载失败，请重试。"];
}
- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
  if (webView == _web && !_notice && error.code != NSURLErrorCancelled) [self renderFailed:@"本地阅读器无法打开，请重试。"];
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
  if (webView == _web && !_notice) [self renderFailed:@"阅读器已释放内存，请点按重试。"];
}
- (void)dealloc {
  [NSNotificationCenter.defaultCenter removeObserver:self];
  NSString *postId = LBReaderString(_post[@"id"]);
  NSString *activeRoot = LBMdStore.shared.articlesFolderURL.URLByResolvingSymlinksInPath.URLByStandardizingPath.path;
  BOOL canRecycle = NSThread.isMainThread && LBReaderMayPrewarm() && ![self memoPreview] && ![_post[@"isEditorPreview"] boolValue] &&
      !_usedMermaidReader && _ready && _rendered && !_notice && _web && _bridge && _resources && _world &&
      _token.length && postId.length && activeRoot.length &&
      [_resourceRootPath isEqualToString:activeRoot];
  if (canRecycle) {
    [_web.scrollView.panGestureRecognizer removeTarget:self action:@selector(readerPanChanged:)];
    if (_touchObserver) { [_web removeGestureRecognizer:_touchObserver]; _touchObserver = nil; }
    _web.navigationDelegate = nil;
    [_web removeFromSuperview];
    _web.translatesAutoresizingMaskIntoConstraints = YES;
    _web.frame = LBReaderViewportBounds();
    UIEdgeInsets inset = _web.scrollView.adjustedContentInset;
    [_web.scrollView setContentOffset:CGPointMake(-inset.left, -inset.top) animated:NO];
    LBEnsurePreRenderedPool();
    NSString *sig = LBReaderContentSignature(_post);
    for (LBReaderPreRenderedEntry *existing in [LBReaderPreRenderedPool copy]) {
      if ([existing.postId isEqualToString:postId] && [existing.rootPath isEqualToString:activeRoot]) {
        [LBReaderPreRenderedPool removeObject:existing];
        LBDisposePreRenderedEntry(existing);
      }
    }
    while (LBReaderPreRenderedPool.count >= 2) {
      LBReaderPreRenderedEntry *evict = LBReaderPreRenderedPool.firstObject;
      [LBReaderPreRenderedPool removeObjectAtIndex:0];
      LBDisposePreRenderedEntry(evict);
    }
    LBReaderPreRenderedEntry *recycled = [LBReaderPreRenderedEntry new];
    recycled.webView = _web;
    recycled.world = _world;
    recycled.resources = _resources;
    recycled.bridge = _bridge;
    recycled.bridge.target = recycled;
    recycled.token = _token;
    recycled.rootPath = activeRoot;
    recycled.postId = postId;
    recycled.signature = sig;
    recycled.fullPost = _post;
    recycled.rendering = NO;
    recycled.rendered = YES;
    recycled.failed = NO;
    [LBReaderPreRenderedPool addObject:recycled];
    return;
  }
  [_web.configuration.userContentController removeScriptMessageHandlerForName:@"reader" contentWorld:_world];
}
@end
