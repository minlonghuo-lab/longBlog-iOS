#import "LBArticleContents.h"
#import "LB.h"

@interface LBContentsEntry : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic) NSUInteger index, level, depth;
@property (nonatomic) NSUInteger lastChild;
@property (nonatomic) NSUInteger railsAbove, railsBelow;
@end
@implementation LBContentsEntry
@end

static NSArray<LBContentsEntry *> *LBContentsTree(NSArray<NSDictionary *> *headings) {
  NSMutableArray<LBContentsEntry *> *entries = [NSMutableArray array];
  NSMutableArray<LBContentsEntry *> *parents = [NSMutableArray array];
  NSUInteger lastRoot = 0;
  for (NSUInteger index = 0; index < headings.count; index++) {
    NSDictionary *heading = headings[index];
    LBContentsEntry *entry = [LBContentsEntry new];
    entry.title = heading[@"title"];
    entry.index = index;
    entry.level = [heading[@"level"] unsignedIntegerValue];
    entry.lastChild = NSNotFound;
    while (parents.count && parents.lastObject.level >= entry.level) [parents removeLastObject];
    entry.depth = parents.count;
    if (parents.count) parents.lastObject.lastChild = entries.count;
    else lastRoot = entries.count;
    [entries addObject:entry];
    [parents addObject:entry];
  }

  NSMutableIndexSet *ends[6];
  for (NSUInteger depth = 0; depth < 6; depth++) ends[depth] = [NSMutableIndexSet indexSet];
  NSUInteger openRails = 0;
  for (NSUInteger index = 0; index < entries.count; index++) {
    LBContentsEntry *entry = entries[index];
    entry.railsAbove = openRails | (index <= lastRoot && index > 0 ? 1 : 0);
    for (NSUInteger depth = 0; depth < 6; depth++) {
      if ([ends[depth] containsIndex:index]) openRails &= ~((NSUInteger)1 << depth);
    }
    if (entry.lastChild != NSNotFound) {
      [ends[entry.depth] addIndex:entry.lastChild];
      openRails |= (NSUInteger)1 << entry.depth;
    }
    entry.railsBelow = openRails | (index < lastRoot ? 1 : 0);
  }
  return entries;
}

static const CGFloat LBContentsRailInset = 17;
static const CGFloat LBContentsRailStep = 17;

@interface LBContentsBranchView : UIView
@property (nonatomic, strong) LBContentsEntry *entry;
@property (nonatomic) BOOL current;
@end
@implementation LBContentsBranchView
- (void)drawRect:(CGRect)rect {
  CGFloat middle = CGRectGetMidY(self.bounds);
  UIBezierPath *rails = [UIBezierPath bezierPath];
  rails.lineWidth = 1;
  for (NSUInteger depth = 0; depth < 6; depth++) {
    NSUInteger mask = (NSUInteger)1 << depth;
    CGFloat x = LBContentsRailInset + LBContentsRailStep * depth;
    if (_entry.railsAbove & mask) {
      [rails moveToPoint:CGPointMake(x, 0)];
      [rails addLineToPoint:CGPointMake(x, middle)];
    }
    if (_entry.railsBelow & mask) {
      [rails moveToPoint:CGPointMake(x, middle)];
      [rails addLineToPoint:CGPointMake(x, CGRectGetMaxY(self.bounds))];
    }
  }
  CGFloat nodeX = LBContentsRailInset + LBContentsRailStep * _entry.depth;
  if (_entry.depth) {
    [rails moveToPoint:CGPointMake(nodeX - LBContentsRailStep, middle)];
    [rails addLineToPoint:CGPointMake(nodeX, middle)];
  }
  [[LBTheme.muted colorWithAlphaComponent:0.35] setStroke];
  [rails stroke];
  CGFloat diameter = _entry.depth ? 5 : 6;
  UIColor *dot = _current ? LBTheme.accent : LBTheme.muted;
  [[dot colorWithAlphaComponent:_current ? 1 : 0.65] setFill];
  [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(nodeX - diameter / 2, middle - diameter / 2, diameter, diameter)] fill];
}
@end

@interface LBArticleContentsCell : UITableViewCell
- (void)configure:(LBContentsEntry *)entry;
@end
@implementation LBArticleContentsCell {
  UIView *_highlight;
  LBContentsBranchView *_branches;
  UILabel *_heading;
  NSLayoutConstraint *_indent;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
  if ((self = [super initWithStyle:style reuseIdentifier:identifier])) {
    self.backgroundColor = UIColor.clearColor;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    self.isAccessibilityElement = YES;

    _highlight = [UIView new];
    _highlight.translatesAutoresizingMaskIntoConstraints = NO;
    _highlight.backgroundColor = [LBTheme.accent colorWithAlphaComponent:0.13];
    _highlight.layer.cornerRadius = 13;
    _highlight.layer.cornerCurve = kCACornerCurveContinuous;
    _highlight.hidden = YES;
    [self.contentView addSubview:_highlight];

    _branches = [LBContentsBranchView new];
    _branches.translatesAutoresizingMaskIntoConstraints = NO;
    _branches.backgroundColor = UIColor.clearColor;
    _branches.opaque = NO;
    _branches.contentMode = UIViewContentModeRedraw;
    _branches.userInteractionEnabled = NO;
    [self.contentView addSubview:_branches];

    _heading = [UILabel new];
    _heading.translatesAutoresizingMaskIntoConstraints = NO;
    _heading.numberOfLines = 0;
    [self.contentView addSubview:_heading];
    _indent = [_heading.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor];
    [NSLayoutConstraint activateConstraints:@[
      [_highlight.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:5],
      [_highlight.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-5],
      [_highlight.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:1],
      [_highlight.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-1],
      [_branches.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
      [_branches.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
      [_branches.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
      [_branches.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor],
      _indent,
      [_heading.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-15],
      [_heading.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:10],
      [_heading.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-10],
      [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:44],
    ]];
  }
  return self;
}
- (void)configure:(LBContentsEntry *)entry {
  _branches.entry = entry;
  _heading.text = entry.title;
  _heading.font = [LBTheme textStyle:entry.depth ? UIFontTextStyleSubheadline : UIFontTextStyleHeadline];
  _heading.textColor = entry.depth ? LBTheme.muted : LBTheme.ink;
  _indent.constant = LBContentsRailInset + LBContentsRailStep * entry.depth + 13;
  self.accessibilityLabel = entry.title;
  self.accessibilityHint = @"跳转到这一节";
  [self updateHighlight];
}
- (void)setSelected:(BOOL)selected animated:(BOOL)animated {
  [super setSelected:selected animated:animated];
  [self updateHighlight];
}
- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated {
  [super setHighlighted:highlighted animated:animated];
  [self updateHighlight];
}
- (void)updateHighlight {
  _highlight.hidden = !self.selected && !self.highlighted;
  _branches.current = self.selected;
  [_branches setNeedsDisplay];
  self.accessibilityTraits = UIAccessibilityTraitButton | (self.selected ? UIAccessibilityTraitSelected : 0);
}
@end

@interface LBArticleContentsController () <UITableViewDataSource, UITableViewDelegate>
@end
@implementation LBArticleContentsController {
  NSArray<LBContentsEntry *> *_entries;
  void (^_selection)(NSUInteger);
  UITableView *_table;
  BOOL _closing;
}
- (instancetype)initWithHeadings:(NSArray<NSDictionary *> *)headings selection:(void (^)(NSUInteger))selection {
  if ((self = [super init])) {
    _entries = LBContentsTree(headings);
    _selection = [selection copy];
  }
  return self;
}
- (void)viewDidLoad {
  [super viewDidLoad];
  self.title = @"文章目录";
  self.view.backgroundColor = LBTheme.paper;
  UIBarButtonItem *close = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"xmark"]
      style:UIBarButtonItemStylePlain target:self action:@selector(closeContents)];
  close.accessibilityLabel = @"关闭目录";
  self.navigationItem.rightBarButtonItem = close;

  _table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
  _table.translatesAutoresizingMaskIntoConstraints = NO;
  _table.backgroundColor = UIColor.clearColor;
  _table.separatorStyle = UITableViewCellSeparatorStyleNone;
  _table.contentInset = UIEdgeInsetsMake(6, 0, 14, 0);
  _table.rowHeight = UITableViewAutomaticDimension;
  _table.estimatedRowHeight = 44;
  [_table registerClass:LBArticleContentsCell.class forCellReuseIdentifier:@"heading"];
  _table.dataSource = self;
  _table.delegate = self;
  [self.view addSubview:_table];
  [NSLayoutConstraint activateConstraints:@[
    [_table.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
    [_table.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    [_table.leadingAnchor constraintEqualToAnchor:self.view.readableContentGuide.leadingAnchor],
    [_table.trailingAnchor constraintEqualToAnchor:self.view.readableContentGuide.trailingAnchor],
  ]];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return _entries.count; }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
  LBArticleContentsCell *cell = [tableView dequeueReusableCellWithIdentifier:@"heading" forIndexPath:path];
  [cell configure:_entries[path.row]];
  return cell;
}
- (void)markCurrentHeading:(NSUInteger)index {
  if (_closing || self.isBeingDismissed || index >= _entries.count || _table.indexPathForSelectedRow) return;
  [_table selectRowAtIndexPath:[NSIndexPath indexPathForRow:index inSection:0] animated:NO
      scrollPosition:UITableViewScrollPositionNone];
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
  if (_closing) return;
  _closing = YES;
  NSUInteger index = _entries[path.row].index;
  void (^selection)(NSUInteger index) = _selection;
  [self dismissViewControllerAnimated:YES completion:^{ if (selection) selection(index); }];
}
- (void)closeContents {
  [self dismissViewControllerAnimated:YES completion:nil];
}
- (BOOL)accessibilityPerformEscape {
  [self closeContents];
  return YES;
}
@end
