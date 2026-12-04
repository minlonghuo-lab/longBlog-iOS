#import <UIKit/UIKit.h>

@interface LBArticleContentsController : UIViewController
- (instancetype)initWithHeadings:(NSArray<NSDictionary *> *)headings selection:(void (^)(NSUInteger index))selection;
- (void)markCurrentHeading:(NSUInteger)index;
@end
