#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSUInteger, LBMotionKind) {
  LBMotionList, LBMotionDisclosure, LBMotionSheet, LBMotionPreview,
  LBMotionTab, LBMotionNavigation, LBMotionToolbar, LBMotionKindCount
};

typedef struct {
  NSTimeInterval duration;
  CGFloat offset;
  NSTimeInterval lag;
  CGFloat damping;
} LBMotionValues;

LBMotionValues LBMotionValuesForKind(LBMotionKind kind);
UICubicTimingParameters *LBMotionEaseOut(void);
UICubicTimingParameters *LBMotionNavigationCurve(void);
void LBAnimateToolbarRows(NSArray<UIView *> *rows);
void LBClearToolbarRows(NSArray<UIView *> *rows);
void LBAnimateStatusEntry(UIView * _Nullable status);
void LBUpdateNavigationFeedback(UIImageView *icon, UILabel *label, NSString *text, NSString *symbol,
                                NSString *phase, BOOL rotating, BOOL bounce);

typedef NS_ENUM(NSUInteger, LBListScrollContinuity) {
  LBListKeepOffset, LBListKeepVisibleRow, LBListFollowBottom
};

/// Section-zero list changes. update installs the new data-source snapshot synchronously.
BOOL LBApplyListMotion(UITableView *table, NSArray<NSString *> * _Nullable oldIDs, NSArray<NSString *> * _Nullable newIDs,
                       NSArray * _Nullable oldSignatures, NSArray *newSignatures,
                       LBListScrollContinuity scroll, BOOL animated, dispatch_block_t update);
void LBClearListMotion(UITableView * _Nullable table);
void LBFreezeListMotion(UITableView * _Nullable table);
void LBResetListMotionCell(UITableView *table, UITableViewCell *cell);
/// Preserve UIKit's presentation and gesture while staging the sheet's content.
void LBPresentStagedSheet(UIViewController *presenter, UINavigationController *navigation,
                           void (^ _Nullable completion)(void));

#if DEBUG
void LBPresentMotionTuning(UIViewController *source);
void LBRememberMotionReplay(LBMotionKind kind, BOOL (^replay)(void));
void LBRememberNavigationReplay(UIViewController *detail, UIViewController *source);
LBMotionValues LBMotionTunedValues(LBMotionKind kind);
LBMotionValues LBMotionDefaultValues(LBMotionKind kind);
void LBSetMotionTunedValues(LBMotionKind kind, LBMotionValues values);
CGFloat LBMotionTuningSpeed(void);
void LBSetMotionTuningSpeed(CGFloat speed);
BOOL LBReplayMotion(LBMotionKind kind, CGFloat speed);
#endif

NS_ASSUME_NONNULL_END
