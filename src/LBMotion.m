#import "LBMotion.h"
#import "LB.h"
#import <objc/runtime.h>

static const LBMotionValues LBMotionDefaults[LBMotionKindCount] = {
  [LBMotionList] = { .24, 8, .030, 0 },
  [LBMotionDisclosure] = { .28, 6, .040, 0 },
  [LBMotionSheet] = { .36, 8, .025, 0 },
  [LBMotionPreview] = { .52, .78, .060, .78 },
  [LBMotionTab] = { .24, 8, 0, 0 },
  [LBMotionNavigation] = { .58, 8, .026, .90 },
  [LBMotionToolbar] = { .26, 10, .030, 0 },
};
#if DEBUG
static LBMotionValues LBTunedMotion[LBMotionKindCount];
static NSUInteger LBChangedMotion;
static CGFloat LBMotionSpeed = 1;
static CGFloat LBMotionReplaySpeed = 1;
static BOOL (^LBMotionReplayBlocks[LBMotionKindCount])(void);

void LBRememberMotionReplay(LBMotionKind kind, BOOL (^replay)(void)) {
  LBMotionReplayBlocks[kind] = [replay copy];
}
void LBRememberNavigationReplay(UIViewController *detail, UIViewController *source) {
  __weak UIViewController *weakDetail = detail, *weakSource = source;
  LBRememberMotionReplay(LBMotionNavigation, ^BOOL{
    UIViewController *current = weakDetail, *list = weakSource;
    UINavigationController *navigation = current.navigationController;
    NSArray *stack = navigation.viewControllers;
    if (!current.viewIfLoaded.window || !list || navigation.topViewController != current ||
        navigation.transitionCoordinator || navigation.presentedViewController || current.presentedViewController ||
        stack.count < 2 || stack[stack.count - 2] != list) return NO;
    [navigation popViewControllerAnimated:NO];
    if (navigation.topViewController != list) return NO;
    [navigation pushViewController:current animated:YES];
    return YES;
  });
}
LBMotionValues LBMotionDefaultValues(LBMotionKind kind) { return LBMotionDefaults[kind]; }
LBMotionValues LBMotionTunedValues(LBMotionKind kind) {
  return LBChangedMotion & (1U << kind) ? LBTunedMotion[kind] : LBMotionDefaults[kind];
}
void LBSetMotionTunedValues(LBMotionKind kind, LBMotionValues values) {
  LBChangedMotion |= 1U << kind;
  LBTunedMotion[kind] = values;
}
CGFloat LBMotionTuningSpeed(void) { return LBMotionSpeed; }
void LBSetMotionTuningSpeed(CGFloat speed) { LBMotionSpeed = speed; }
BOOL LBReplayMotion(LBMotionKind kind, CGFloat speed) {
  LBMotionReplaySpeed = speed;
  BOOL replayed = LBMotionReplayBlocks[kind] && LBMotionReplayBlocks[kind]();
  LBMotionReplaySpeed = 1;
  return replayed;
}

#endif

LBMotionValues LBMotionValuesForKind(LBMotionKind kind) {
  LBMotionValues values = LBMotionDefaults[kind];
#if DEBUG
  if (LBChangedMotion & (1U << kind)) values = LBTunedMotion[kind];
  values.duration /= LBMotionSpeed * LBMotionReplaySpeed;
  values.lag /= LBMotionSpeed * LBMotionReplaySpeed;
#endif
  return values;
}

UICubicTimingParameters *LBMotionEaseOut(void) {
  return [[UICubicTimingParameters alloc] initWithControlPoint1:CGPointMake(.22, 1)
                                                controlPoint2:CGPointMake(.36, 1)];
}

UICubicTimingParameters *LBMotionNavigationCurve(void) {
  return [[UICubicTimingParameters alloc] initWithControlPoint1:CGPointMake(.24, .68)
                                                controlPoint2:CGPointMake(.16, 1)];
}

/// Additive motion leaves the original control geometry and hit targets alone.
static void LBAnimateLayerEntry(UIView *view, NSString *key, NSString *axis, CGFloat offset, CGFloat opacity,
                                NSTimeInterval duration, NSTimeInterval lag) {
  CALayer *layer = view.layer;
  [layer removeAnimationForKey:key];
  if (!view.window) return;
  BOOL reduce = UIAccessibilityIsReduceMotionEnabled();
  NSTimeInterval interval = reduce ? .15 : duration;
  CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
  fade.fromValue = @(layer.opacity * opacity);
  fade.toValue = @(layer.opacity);
  fade.duration = reduce ? interval : interval * .62;
  fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
  fade.fillMode = kCAFillModeBoth;
  NSMutableArray *animations = [NSMutableArray arrayWithObject:fade];
  if (!reduce && offset != 0) {
    CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:axis];
    slide.additive = YES;
    slide.fromValue = @(offset);
    slide.toValue = @0;
    slide.duration = interval;
    [animations addObject:slide];
  }
  CAAnimationGroup *entry = [CAAnimationGroup animation];
  entry.animations = animations;
  entry.duration = interval;
  entry.fillMode = kCAFillModeBackwards;
  entry.beginTime = [layer convertTime:CACurrentMediaTime() fromLayer:nil] + (reduce ? 0 : lag);
  entry.timingFunction = [CAMediaTimingFunction functionWithControlPoints:.22 :1 :.36 :1];
  [layer addAnimation:entry forKey:key];
}

static NSString * const LBToolbarEntryKey = @"longBlog.toolbarEntry";
void LBAnimateToolbarRows(NSArray<UIView *> *rows) {
  LBMotionValues values = LBMotionValuesForKind(LBMotionToolbar);
  [rows enumerateObjectsUsingBlock:^(UIView *row, NSUInteger index, BOOL *stop) {
    CGFloat direction = row.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft ? 1 : -1;
    LBAnimateLayerEntry(row, LBToolbarEntryKey, @"transform.translation.x", direction * values.offset, .72,
        values.duration, values.lag * (index == 0 ? 2.0 / 3.0 : 1 + MIN(index - 1, 4U) * .45));
  }];
}

void LBClearToolbarRows(NSArray<UIView *> *rows) {
  for (UIView *row in rows) [row.layer removeAnimationForKey:LBToolbarEntryKey];
}

void LBAnimateStatusEntry(UIView *status) {
  if (status) LBAnimateLayerEntry(status, @"longBlog.statusEntry", @"transform.translation.y", 3, .76, .20, 0);
}

static const char LBStatusFeedbackKey;
void LBUpdateNavigationFeedback(UIImageView *icon, UILabel *label, NSString *text, NSString *symbol,
                                NSString *phase, BOOL rotating, BOOL bounce) {
  if (!icon || !label) return;
  NSArray *previous = objc_getAssociatedObject(icon, &LBStatusFeedbackKey);
  BOOL reduce = UIAccessibilityIsReduceMotionEnabled();
  BOOL glyphChanged = ![previous.firstObject isEqual:symbol];
  BOOL phaseChanged = ![previous.lastObject isEqual:phase];
  BOOL preferenceChanged = [previous[1] boolValue] != reduce;
  BOOL contentChanged = ![label.text isEqualToString:text];
  if (contentChanged) label.text = text;
  if (glyphChanged || preferenceChanged) LBSetNavigationActivitySymbol(icon, symbol, rotating, bounce && previous != nil);
  if (previous && phaseChanged && contentChanged) LBAnimateStatusEntry(label);
  if (glyphChanged || phaseChanged || preferenceChanged)
    objc_setAssociatedObject(icon, &LBStatusFeedbackKey, @[symbol, @(reduce), phase], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

@interface LBListMotionState : NSObject
@property (nonatomic, strong) UIViewPropertyAnimator *moving;
@property (nonatomic, strong) UIViewPropertyAnimator *leaving;
@property (nonatomic, strong) NSHashTable<UITableViewCell *> *cells;
@property (nonatomic, copy) NSDictionary<NSString *, UIView *> *snapshots;
@end
@implementation LBListMotionState
@end

static const char LBListMotionKey;
static LBListMotionState *LBListState(UITableView *table) {
  return objc_getAssociatedObject(table, &LBListMotionKey);
}

void LBResetListMotionCell(UITableView *table, UITableViewCell *cell) {
  NSHashTable *cells = LBListState(table).cells;
  if (![cells containsObject:cell]) return;
  [cell.layer removeAnimationForKey:@"transform"];
  [cell.layer removeAnimationForKey:@"opacity"];
  cell.transform = CGAffineTransformIdentity;
  cell.alpha = 1;
  [cells removeObject:cell];
}

void LBClearListMotion(UITableView *table) {
  LBListMotionState *state = LBListState(table);
  if (state.moving.state == UIViewAnimatingStateActive) [state.moving stopAnimation:YES];
  if (state.leaving.state == UIViewAnimatingStateActive) [state.leaving stopAnimation:YES];
  for (UITableViewCell *cell in state.cells.allObjects) LBResetListMotionCell(table, cell);
  for (UIView *snapshot in state.snapshots.allValues) [snapshot removeFromSuperview];
  if (state) objc_setAssociatedObject(table, &LBListMotionKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void LBFreezeListMotion(UITableView *table) {
  LBListMotionState *state = LBListState(table);
  NSArray<UITableViewCell *> *cells = state.cells.allObjects;
  if (!cells.count) return;
  NSMutableArray<NSValue *> *transforms = [NSMutableArray arrayWithCapacity:cells.count];
  for (UITableViewCell *cell in cells) {
    CALayer *layer = cell.layer.presentationLayer ?: cell.layer;
    [transforms addObject:[NSValue valueWithCGAffineTransform:layer.affineTransform]];
  }
  LBClearListMotion(table);
  LBListMotionState *frozen = [LBListMotionState new];
  frozen.cells = [NSHashTable weakObjectsHashTable];
  [cells enumerateObjectsUsingBlock:^(UITableViewCell *cell, NSUInteger index, BOOL *stop) {
    cell.transform = transforms[index].CGAffineTransformValue;
    [frozen.cells addObject:cell];
  }];
  objc_setAssociatedObject(table, &LBListMotionKey, frozen, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static CGRect LBRowFrame(UIView *row, UIView *viewport) {
  CALayer *layer = row.layer.presentationLayer ?: row.layer;
  return [row.superview convertRect:layer.frame toView:viewport];
}

static NSIndexPath *LBRowPath(NSUInteger index) {
  return [NSIndexPath indexPathForRow:(NSInteger)index inSection:0];
}

static void LBRestoreListPosition(UITableView *table, NSArray<NSString *> *identifiers,
                                  NSString *anchor, CGFloat distance, LBListScrollContinuity scroll) {
  if (scroll == LBListFollowBottom && identifiers.count) {
    [table scrollToRowAtIndexPath:LBRowPath(identifiers.count - 1) atScrollPosition:UITableViewScrollPositionBottom animated:NO];
    [table layoutIfNeeded];
  } else if (anchor && !table.refreshControl.isRefreshing && !table.dragging && !table.decelerating) {
    NSUInteger index = [identifiers indexOfObject:anchor];
    if (index == NSNotFound) return;
    UIEdgeInsets inset = table.adjustedContentInset;
    CGFloat bottom = MAX(-inset.top, table.contentSize.height + inset.bottom - table.bounds.size.height);
    CGFloat y = CGRectGetMinY([table rectForRowAtIndexPath:LBRowPath(index)]) - distance;
    [table setContentOffset:CGPointMake(table.contentOffset.x, MAX(-inset.top, MIN(bottom, y))) animated:NO];
    [table layoutIfNeeded];
  }
}

BOOL LBApplyListMotion(UITableView *table, NSArray<NSString *> *oldIDs, NSArray<NSString *> *newIDs,
                       NSArray *oldSignatures, NSArray *newSignatures, LBListScrollContinuity scroll,
                       BOOL animated, dispatch_block_t update) {
  if (!table.window || table.hasUncommittedUpdates || table.editing || !oldIDs || !newIDs ||
      oldSignatures.count != oldIDs.count || newSignatures.count != newIDs.count ||
      (NSUInteger)[table numberOfRowsInSection:0] != oldIDs.count) return NO;
  for (id identifier in newIDs) if (![identifier isKindOfClass:NSString.class] || ![identifier length]) return NO;
  for (id identifier in oldIDs) if (![identifier isKindOfClass:NSString.class] || ![identifier length]) return NO;
  NSSet<NSString *> *newSet = [NSSet setWithArray:newIDs];
  if (newSet.count != newIDs.count || [NSSet setWithArray:oldIDs].count != oldIDs.count) return NO;
  BOOL structureChanged = ![newIDs isEqualToArray:oldIDs];
  BOOL animateChange = animated && structureChanged;
  BOOL reduce = UIAccessibilityIsReduceMotionEnabled();
  UIView *viewport = table.superview;
  NSMutableDictionary<NSString *, NSValue *> *frames = [NSMutableDictionary dictionary];
  NSMutableDictionary<NSString *, NSNumber *> *opacities = [NSMutableDictionary dictionary];
  NSMutableDictionary<NSString *, UIView *> *snapshots = [NSMutableDictionary dictionary];
  NSString *anchor = nil;
  CGFloat anchorDistance = 0;
  [table layoutIfNeeded];
  if (animateChange) {
    [LBListState(table).snapshots enumerateKeysAndObjectsUsingBlock:^(NSString *identifier, UIView *snapshot, BOOL *stop) {
      frames[identifier] = [NSValue valueWithCGRect:LBRowFrame(snapshot, viewport)];
      opacities[identifier] = @((snapshot.layer.presentationLayer ?: snapshot.layer).opacity);
      snapshots[identifier] = snapshot;
    }];
  }
  for (NSIndexPath *path in [table.indexPathsForVisibleRows sortedArrayUsingSelector:@selector(compare:)]) {
    if ((NSUInteger)path.row >= oldIDs.count) continue;
    NSString *identifier = oldIDs[path.row];
    UITableViewCell *cell = [table cellForRowAtIndexPath:path];
    if (!cell) continue;
    if (structureChanged && scroll == LBListKeepVisibleRow && !anchor && [newSet containsObject:identifier]) {
      anchor = identifier;
      anchorDistance = CGRectGetMinY([table rectForRowAtIndexPath:path]) - table.contentOffset.y;
    }
    if (!animateChange) continue;
    frames[identifier] = [NSValue valueWithCGRect:LBRowFrame(cell, viewport)];
    opacities[identifier] = @((cell.layer.presentationLayer ?: cell.layer).opacity);
    if (reduce || ![newSet containsObject:identifier]) {
      UIView *snapshot = [cell snapshotViewAfterScreenUpdates:NO];
      if (snapshot) snapshots[identifier] = snapshot;
    }
  }
  if (structureChanged) LBClearListMotion(table);

  NSMutableDictionary<NSString *, id> *before = [NSMutableDictionary dictionaryWithCapacity:oldIDs.count];
  [oldIDs enumerateObjectsUsingBlock:^(NSString *identifier, NSUInteger index, BOOL *stop) {
    before[identifier] = oldSignatures[index];
  }];
  NSMutableArray<NSIndexPath *> *changed = [NSMutableArray array];
  [newIDs enumerateObjectsUsingBlock:^(NSString *identifier, NSUInteger index, BOOL *stop) {
    id signature = before[identifier];
    if (signature && ![signature isEqual:newSignatures[index]]) [changed addObject:LBRowPath(index)];
  }];

  [UIView performWithoutAnimation:^{
    if (structureChanged) {
      NSOrderedCollectionDifference<NSString *> *difference = [newIDs differenceFromArray:oldIDs
          withOptions:NSOrderedCollectionDifferenceCalculationInferMoves];
      [table performBatchUpdates:^{
        update();
        for (NSOrderedCollectionChange<NSString *> *change in difference.removals) {
          NSIndexPath *source = LBRowPath(change.index);
          if (change.associatedIndex == NSNotFound) [table deleteRowsAtIndexPaths:@[source] withRowAnimation:UITableViewRowAnimationNone];
          else [table moveRowAtIndexPath:source toIndexPath:LBRowPath(change.associatedIndex)];
        }
        for (NSOrderedCollectionChange<NSString *> *change in difference.insertions) {
          if (change.associatedIndex == NSNotFound) [table insertRowsAtIndexPaths:@[LBRowPath(change.index)] withRowAnimation:UITableViewRowAnimationNone];
        }
      } completion:nil];
    } else {
      update();
    }
    if (changed.count) [table reconfigureRowsAtIndexPaths:changed];
    if (structureChanged || changed.count) [table layoutIfNeeded];
    LBRestoreListPosition(table, newIDs, anchor, anchorDistance, scroll);
  }];
  if (!animateChange) return YES;
#if DEBUG
  __weak UITableView *replayTable = table;
  LBRememberMotionReplay(LBMotionList, ^BOOL{
    UITableView *target = replayTable;
    if (!target.window || !target.visibleCells.count) return NO;
    LBClearListMotion(target);
    LBMotionValues preset = LBMotionValuesForKind(LBMotionList);
    BOOL reduced = UIAccessibilityIsReduceMotionEnabled();
    [target.visibleCells enumerateObjectsUsingBlock:^(UITableViewCell *cell, NSUInteger index, BOOL *stop) {
      cell.alpha = 0;
      if (!reduced) cell.transform = CGAffineTransformMakeTranslation(0, preset.offset);
      [UIView animateWithDuration:reduced ? .15 : preset.duration delay:reduced ? 0 : MIN(index, 7U) * preset.lag
          options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
          animations:^{ cell.alpha = 1; cell.transform = CGAffineTransformIdentity; } completion:nil];
    }];
    return YES;
  });
#endif

  LBMotionValues values = LBMotionValuesForKind(LBMotionList);
  LBListMotionState *state = [LBListMotionState new];
  state.cells = [NSHashTable weakObjectsHashTable];
  NSMutableArray<UITableViewCell *> *appearing = [NSMutableArray array];
  NSMutableArray<UITableViewCell *> *moving = [NSMutableArray array];
  NSArray<NSIndexPath *> *visible = [table.indexPathsForVisibleRows sortedArrayUsingSelector:@selector(compare:)];
  for (NSIndexPath *path in visible) {
    UITableViewCell *cell = [table cellForRowAtIndexPath:path];
    if (!cell || (NSUInteger)path.row >= newIDs.count) continue;
    NSString *identifier = newIDs[path.row];
    NSValue *priorFrame = frames[identifier];
    CGFloat delta = priorFrame ? CGRectGetMinY(priorFrame.CGRectValue) - CGRectGetMinY([cell convertRect:cell.bounds toView:viewport]) : values.offset;
    BOOL move = fabs(delta) > .5;
    if (!reduce && (move || !priorFrame)) {
      cell.transform = priorFrame ? CGAffineTransformMakeTranslation(0, delta) : CGAffineTransformMake(.995, 0, 0, .985, 0, delta);
      [moving addObject:cell];
    }
    cell.alpha = !priorFrame || (reduce && move) ? 0 : [opacities[identifier] doubleValue];
    if (cell.alpha < 1) [appearing addObject:cell];
    if (!reduce || !move) [snapshots removeObjectForKey:identifier];
  }
  for (UITableViewCell *cell in moving) [state.cells addObject:cell];
  for (UITableViewCell *cell in appearing) [state.cells addObject:cell];
  [snapshots enumerateKeysAndObjectsUsingBlock:^(NSString *identifier, UIView *snapshot, BOOL *stop) {
    snapshot.frame = [table convertRect:frames[identifier].CGRectValue fromView:viewport];
    snapshot.alpha = [opacities[identifier] doubleValue];
    snapshot.userInteractionEnabled = NO;
    snapshot.accessibilityElementsHidden = YES;
    [table addSubview:snapshot];
  }];
  state.snapshots = snapshots;
  if (!state.cells.count && !snapshots.count) return YES;
  objc_setAssociatedObject(table, &LBListMotionKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

  // Animate the visible rows only. A new query samples these presentation frames.
  NSTimeInterval lag = reduce ? 0 : values.lag;
  NSTimeInterval duration = reduce ? .15 : values.duration + MIN(7, MAX(0, (NSInteger)appearing.count - 1)) * lag;
  state.moving = [[UIViewPropertyAnimator alloc] initWithDuration:duration timingParameters:LBMotionEaseOut()];
  [state.moving addAnimations:^{
    for (UITableViewCell *cell in moving) cell.transform = CGAffineTransformIdentity;
  } delayFactor:snapshots.count && !reduce ? .22 : 0];
  [appearing enumerateObjectsUsingBlock:^(UITableViewCell *cell, NSUInteger index, BOOL *stop) {
    CGFloat delay = MIN(.72, MIN(index, 7U) * lag / duration);
    [state.moving addAnimations:^{ cell.alpha = 1; } delayFactor:delay];
  }];
  state.leaving = [[UIViewPropertyAnimator alloc] initWithDuration:reduce ? .15 : .13 curve:UIViewAnimationCurveEaseInOut animations:^{
    for (UIView *snapshot in snapshots.allValues) snapshot.alpha = 0;
  }];
  __weak UITableView *weakTable = table;
  __weak LBListMotionState *weakState = state;
  [state.moving addCompletion:^(UIViewAnimatingPosition position) {
    if (weakState && LBListState(weakTable) == weakState) LBClearListMotion(weakTable);
  }];
  [state.leaving startAnimation];
  [state.moving startAnimation];
  return YES;
}


static NSArray<UIView *> *LBVisibleSheetContent(UINavigationController *navigation) {
  NSMutableArray<UIView *> *views = [NSMutableArray array];
  for (UIView *view in navigation.topViewController.view.subviews) {
    if (!view.hidden && view.alpha >= .99 && CGAffineTransformIsIdentity(view.transform) &&
        ![view isKindOfClass:LBAuroraView.class] && ![view isKindOfClass:UIActivityIndicatorView.class]) {
      [views addObject:view];
    }
  }
  return views;
}

static void LBAnimateSheetContent(NSArray<UIView *> *views, BOOL entering) {
  LBMotionValues values = LBMotionValuesForKind(LBMotionSheet);
  for (UIView *view in views) {
    view.alpha = .72;
    view.transform = CGAffineTransformMakeTranslation(0, values.offset);
  }
  UIViewPropertyAnimator *animator = [[UIViewPropertyAnimator alloc] initWithDuration:values.duration * .72 timingParameters:LBMotionEaseOut()];
  [animator addAnimations:^{
    for (UIView *view in views) {
      view.alpha = 1;
      view.transform = CGAffineTransformIdentity;
    }
  }];
  [animator startAnimationAfterDelay:entering ? values.lag : 0];
}

void LBPresentStagedSheet(UIViewController *presenter, UINavigationController *navigation, void (^completion)(void)) {
  if (UIAccessibilityIsReduceMotionEnabled()) {
    navigation.preferredTransition = [UIViewControllerTransition crossDissolveTransition];
    [presenter presentViewController:navigation animated:YES completion:completion];
    return;
  }
  NSArray<UIView *> *views = LBVisibleSheetContent(navigation);
  LBAnimateSheetContent(views, YES);
#if DEBUG
  __weak UINavigationController *weakNavigation = navigation;
  LBRememberMotionReplay(LBMotionSheet, ^BOOL{
    UINavigationController *current = weakNavigation;
    if (!current.viewIfLoaded.window || current.isBeingDismissed || UIAccessibilityIsReduceMotionEnabled()) return NO;
    LBAnimateSheetContent(LBVisibleSheetContent(current), NO);
    return YES;
  });
#endif
  [presenter presentViewController:navigation animated:YES completion:completion];
}
