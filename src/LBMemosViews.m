#import "LBMemos.h"
#import "LBPostReader.h"
#import <QuickLook/QuickLook.h>

void LBMemosShowError(UIViewController *from, NSError *error) {
  if (!from.viewIfLoaded.window || from.presentedViewController) return;
  UIAlertController *a = [UIAlertController alertControllerWithTitle:@"操作未完成" message:error.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
  [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
  [from presentViewController:a animated:YES completion:nil];
}
NSString *LBMemoVisibility(NSString *value) {
  if ([value isEqual:@"PRIVATE"]) return @"仅自己";
  if ([value isEqual:@"PROTECTED"]) return @"登录可见";
  return @"公开";
}
NSString *LBMemoPlain(NSString *markdown) {
  if (![markdown isKindOfClass:NSString.class] || !markdown.length) return @"";
  static NSCache<NSString *, NSString *> *cache;
  static NSArray<NSRegularExpression *> *regexes;
  static NSArray<NSString *> *replacements;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    cache = [NSCache new];
    cache.countLimit = 256;
    NSArray<NSArray<NSString *> *> *specs = @[
      @[ @"!\\[[^\\]]*\\]\\([^)]*\\)", @"[图片]" ],
      @[ @"\\[([^\\]]+)\\]\\([^)]*\\)", @"$1" ],
      @[ @"(?m)^#{1,6}\\s+", @"" ],
      @[ @"(\\*\\*|__|~~)", @"" ]
    ];
    NSMutableArray<NSRegularExpression *> *r = [NSMutableArray arrayWithCapacity:specs.count];
    NSMutableArray<NSString *> *p = [NSMutableArray arrayWithCapacity:specs.count];
    for (NSArray<NSString *> *pair in specs) {
      NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pair[0] options:0 error:nil];
      if (re) { [r addObject:re]; [p addObject:pair[1]]; }
    }
    regexes = [r copy];
    replacements = [p copy];
  });
  NSString *cached = [cache objectForKey:markdown];
  if (cached) return cached;
  NSMutableString *s = [markdown mutableCopy];
  for (NSUInteger i = 0; i < regexes.count; i++) {
    [regexes[i] replaceMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:replacements[i]];
  }
  NSString *result = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (markdown.length <= 4096) [cache setObject:result forKey:markdown];
  return result;
}
UIViewController *LBMemoMarkdownPreview(NSDictionary *memo) {
  NSString *content = [memo[@"content"] isKindOfClass:NSString.class] ? memo[@"content"] : @"";
  NSNumber *created = [memo[@"createdTs"] isKindOfClass:NSNumber.class] ? memo[@"createdTs"] : nil;
  double seconds = created.doubleValue;
  BOOL hasCreationDate = created && isfinite(seconds) && seconds > 0 && seconds < 253402300800.0;
  NSMutableDictionary *post = [@{ @"id":@"memo-preview", @"title":hasCreationDate ? @"说说预览" : @"草稿预览",
      @"html":@"", @"markdown":content, @"isPrivateMemoPreview":@YES,
      @"readerBaseURL":[LBMemosClient.shared.baseURL stringByAppendingString:@"/"],
      @"memosGeneration":@(LBMemosClient.shared.generation) } mutableCopy];
  // Missing/zero/invalid time is intentionally absent, never an epoch placeholder.
  if (hasCreationDate) post[@"publishedAt"] = @(seconds * 1000);
  return [[LBPostReaderViewController alloc] initWithPost:post];
}

void LBMemosPresentConnection(UIViewController *from) {
  LBPresentSettings(from);
}
