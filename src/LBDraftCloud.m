#import "LBDraftCloud.h"
#import "LBMdStore.h"
#import <CommonCrypto/CommonDigest.h>
#import <TargetConditionals.h>

NSString *const LBDraftCloudDidChange = @"LBDraftCloudDidChange";
NSString *const LBDraftCloudImportedDrafts = @"LBDraftCloudImportedDrafts";
const unsigned long long LBDraftCloudPackageLimit = 128ULL * 1024 * 1024;

static NSString *const FolderKey = @"LBDraftCloudFolderSelection";
static NSString *const EnabledKey = @"LBDraftCloudEnabled";
static NSString *const RemovedDigest = @"removed";

static NSString *DraftSHA(NSData *data) {
  unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
  CC_SHA256(data.bytes, (CC_LONG)data.length, bytes);
  NSMutableString *digest = [NSMutableString stringWithCapacity:sizeof(bytes) * 2];
  for (NSUInteger i = 0; i < sizeof(bytes); i++) [digest appendFormat:@"%02x", bytes[i]];
  return digest;
}

NSString *LBDraftCloudFilesDigest(NSDictionary<NSString *, NSData *> *files) {
  NSMutableArray<NSArray<NSString *> *> *manifest = [NSMutableArray array];
  for (NSString *path in [files.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
    [manifest addObject:@[path, DraftSHA(files[path])]];
  }
  return DraftSHA([NSJSONSerialization dataWithJSONObject:manifest options:NSJSONWritingWithoutEscapingSlashes error:nil]);
}

static NSString *DraftFileName(NSString *noteID) {
  return [DraftSHA([noteID dataUsingEncoding:NSUTF8StringEncoding]) stringByAppendingPathExtension:@"lbdraft"];
}

static BOOL ValidDraftPath(NSString *path) {
  if (![path isKindOfClass:NSString.class] || path.length > 1024 ||
      [path containsString:@"\\"] || [path containsString:@"%"] ||
      [path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return NO;
  if ([path isEqual:@"index.md"] || [path isEqual:@"index.html"]) return YES;
  if (![path hasPrefix:@"assets/"]) return NO;
  for (NSString *component in [path componentsSeparatedByString:@"/"]) {
    if (!component.length || [component hasPrefix:@"."]) return NO;
  }
  return YES;
}

static NSDictionary *ReadDraftPackage(NSURL *url, NSString *name) {
  NSDictionary *info = [NSFileManager.defaultManager attributesOfItemAtPath:url.path error:nil];
  if (![info[NSFileType] isEqual:NSFileTypeRegular] ||
      [info[NSFileSize] unsignedLongLongValue] > LBDraftCloudPackageLimit + 4 * 1024 * 1024) return nil;
  NSData *data = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:nil];
  id package = data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil] : nil;
  if (![package isKindOfClass:NSDictionary.class] || ![package[@"version"] isEqual:@1]) return nil;
  NSString *noteID = package[@"id"];
  if (![noteID isKindOfClass:NSString.class] || !noteID.length || noteID.length > 160 ||
      ![DraftFileName(noteID) isEqual:name]) return nil;
  id files = package[@"files"];
  if (![files isKindOfClass:NSDictionary.class] || ![package[@"removed"] isKindOfClass:NSNumber.class]) return nil;
  if ([package[@"removed"] boolValue]) return [files count] == 0 &&
      [package[@"digest"] isEqual:RemovedDigest] ? package : nil;
  if (![files[@"index.md"] isKindOfClass:NSData.class] || [files count] > 1024) return nil;
  unsigned long long size = 0;
  NSMutableSet *paths = [NSMutableSet set];
  for (NSString *path in files) {
    if (!ValidDraftPath(path) || ![files[path] isKindOfClass:NSData.class]) return nil;
    NSString *normalized = path.precomposedStringWithCanonicalMapping.lowercaseString;
    if ([paths containsObject:normalized]) return nil;
    [paths addObject:normalized];
    size += [files[path] length];
    if (size > LBDraftCloudPackageLimit) return nil;
  }
  return [package[@"digest"] isEqual:LBDraftCloudFilesDigest(files)] ? package : nil;
}

static BOOL CloudFileReady(NSURL *url) {
  NSNumber *ubiquitous = nil;
  if (![url getResourceValue:&ubiquitous forKey:NSURLIsUbiquitousItemKey error:nil] || !ubiquitous.boolValue) return YES;
  NSString *status = nil;
  [url getResourceValue:&status forKey:NSURLUbiquitousItemDownloadingStatusKey error:nil];
  if (!status || [status isEqual:NSURLUbiquitousItemDownloadingStatusCurrent]) return YES;
  [NSFileManager.defaultManager startDownloadingUbiquitousItemAtURL:url error:nil];
  return NO;
}

static BOOL CloudFileUploading(NSURL *url) {
  NSNumber *ubiquitous = nil, *uploaded = nil;
  [url getResourceValue:&ubiquitous forKey:NSURLIsUbiquitousItemKey error:nil];
  [url getResourceValue:&uploaded forKey:NSURLUbiquitousItemIsUploadedKey error:nil];
  return ubiquitous.boolValue && uploaded && !uploaded.boolValue;
}

static NSString *FolderPath(NSURL *url) {
  NSString *path = url.URLByResolvingSymlinksInPath.path.stringByStandardizingPath;
  return [path hasPrefix:@"/private/"] ? [path substringFromIndex:8] : path;
}

static BOOL FoldersOverlap(NSURL *a, NSURL *b) {
  NSString *left = FolderPath(a), *right = FolderPath(b);
  if (!left.length || !right.length) return NO;
  NSString *leftPrefix = [left hasSuffix:@"/"] ? left : [left stringByAppendingString:@"/"];
  NSString *rightPrefix = [right hasSuffix:@"/"] ? right : [right stringByAppendingString:@"/"];
  return [left isEqual:right] || [left hasPrefix:rightPrefix] || [right hasPrefix:leftPrefix];
}

static BOOL FolderIsWritable(NSURL *url) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSDictionary *info = [fm attributesOfItemAtPath:url.path error:nil];
  return [info[NSFileType] isEqual:NSFileTypeDirectory] &&
      [fm isReadableFileAtPath:url.path] && [fm isWritableFileAtPath:url.path];
}

static NSURL *DraftsDirectory(NSURL *selected, NSString *repository) {
  NSArray<NSString *> *components = @[@"Drafts-v1", DraftSHA([repository dataUsingEncoding:NSUTF8StringEncoding])];
  NSFileManager *fm = NSFileManager.defaultManager;
  NSURL *existing = selected;
  for (NSString *component in components) {
    existing = [existing URLByAppendingPathComponent:component isDirectory:YES];
    NSDictionary *info = [fm attributesOfItemAtPath:existing.path error:nil];
    if (!info) { existing = nil; break; }
    if (![info[NSFileType] isEqual:NSFileTypeDirectory]) return nil;
  }
  if (existing) return existing;

  __block NSURL *folder = nil;
  [[[NSFileCoordinator alloc] initWithFilePresenter:nil] coordinateWritingItemAtURL:selected options:0
      error:nil byAccessor:^(NSURL *url) {
    NSURL *current = url;
    for (NSString *component in components) {
      current = [current URLByAppendingPathComponent:component isDirectory:YES];
      NSDictionary *info = [fm attributesOfItemAtPath:current.path error:nil];
      if (!info) {
        [fm createDirectoryAtURL:current withIntermediateDirectories:NO attributes:nil error:nil];
        info = [fm attributesOfItemAtPath:current.path error:nil];
      }
      if (![info[NSFileType] isEqual:NSFileTypeDirectory]) return;
    }
    folder = current;
  }];
  return folder;
}

static NSArray<NSURL *> *DraftsInDirectory(NSURL *folder) {
  __block NSArray<NSURL *> *items = nil;
  [[[NSFileCoordinator alloc] initWithFilePresenter:nil] coordinateReadingItemAtURL:folder options:0
      error:nil byAccessor:^(NSURL *url) {
    items = [NSFileManager.defaultManager contentsOfDirectoryAtURL:url includingPropertiesForKeys:nil options:0 error:nil];
  }];
  return items;
}

static NSDictionary *ReadCloudDraft(NSURL *url) {
  __block NSDictionary *package = nil;
  [[[NSFileCoordinator alloc] initWithFilePresenter:nil] coordinateReadingItemAtURL:url options:0 error:nil byAccessor:^(NSURL *readURL) {
    package = ReadDraftPackage(readURL, url.lastPathComponent);
  }];
  return package;
}

// Recheck the value inside the coordinated write. When two devices upload before
// iCloud sees the other, the file version conflicts are picked up on the next pass.
static BOOL WriteCloudDraft(NSURL *url, NSString *noteID, NSDictionary *files, NSString *digest,
                            NSString *expected, BOOL (^stillAllowed)(void)) {
  NSDictionary *package = @{@"version":@1, @"id":noteID, @"removed":@(!files), @"files":files ?: @{}, @"digest":digest};
  NSData *data = [NSPropertyListSerialization dataWithPropertyList:package format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
  if (!data) return NO;
  __block BOOL written = NO;
  [[[NSFileCoordinator alloc] initWithFilePresenter:nil] coordinateWritingItemAtURL:url
      options:expected ? NSFileCoordinatorWritingForReplacing : 0 error:nil byAccessor:^(NSURL *writeURL) {
    if (!stillAllowed()) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    if (expected) {
      if (!CloudFileReady(writeURL) || ![ReadDraftPackage(writeURL, url.lastPathComponent)[@"digest"] isEqual:expected]) return;
      written = [data writeToURL:writeURL options:NSDataWritingAtomic error:nil];
    } else {
      NSString *placeholderName = [NSString stringWithFormat:@".%@.icloud", url.lastPathComponent];
      NSURL *placeholder = [writeURL.URLByDeletingLastPathComponent URLByAppendingPathComponent:placeholderName];
      if ([fm fileExistsAtPath:writeURL.path] || [fm fileExistsAtPath:placeholder.path]) return;
      NSURL *staged = [writeURL.URLByDeletingLastPathComponent URLByAppendingPathComponent:
          [@".longblog-upload-" stringByAppendingString:NSUUID.UUID.UUIDString]];
      if ([data writeToURL:staged options:NSDataWritingAtomic error:nil]) {
        written = stillAllowed() && [fm moveItemAtURL:staged toURL:writeURL error:nil];
        if (!written) [fm removeItemAtURL:staged error:nil];
      }
    }
  }];
  return written;
}

@interface LBDraftFolderPresenter : NSObject <NSFilePresenter>
@property (nonatomic, copy, readonly) NSURL *presentedItemURL;
@property (nonatomic, readonly) NSOperationQueue *presentedItemOperationQueue;
- (instancetype)initWithFolder:(NSURL *)folder changed:(dispatch_block_t)changed;
- (void)stop;
@end

@implementation LBDraftFolderPresenter {
  dispatch_block_t _changed;
  BOOL _scoped;
}
- (instancetype)initWithFolder:(NSURL *)folder changed:(dispatch_block_t)changed {
  if (!(self = [super init])) return nil;
  _scoped = [folder startAccessingSecurityScopedResource];
#if TARGET_OS_IOS
  if (!_scoped) return nil;
#endif
  _presentedItemURL = folder;
  _presentedItemOperationQueue = [NSOperationQueue new];
  _presentedItemOperationQueue.maxConcurrentOperationCount = 1;
  _changed = [changed copy];
  [NSFileCoordinator addFilePresenter:self];
  return self;
}
- (void)stop {
  [NSFileCoordinator removeFilePresenter:self];
  if (_scoped) [_presentedItemURL stopAccessingSecurityScopedResource];
  _scoped = NO;
}
- (void)presentedItemDidChange { _changed(); }
- (void)presentedSubitemDidAppearAtURL:(NSURL *)url { _changed(); }
- (void)presentedSubitemDidChangeAtURL:(NSURL *)url { _changed(); }
- (void)presentedItemDidMoveToURL:(NSURL *)newURL { _changed(); }
- (void)presentedSubitemAtURL:(NSURL *)oldURL didMoveToURL:(NSURL *)newURL { _changed(); }
- (void)accommodatePresentedItemDeletionWithCompletionHandler:(void (^)(NSError *))done {
  done(nil);
  _changed();
}
- (void)accommodatePresentedSubitemDeletionAtURL:(NSURL *)url completionHandler:(void (^)(NSError *))done {
  done(nil);
  _changed();
}
@end

@interface LBDraftCloud ()
@property (nonatomic, readwrite) BOOL syncing;
@property (nonatomic, readwrite) NSUInteger inspectedDrafts;
@property (nonatomic, readwrite) NSUInteger totalDrafts;
@property (nonatomic, copy, readwrite) NSString *statusTitle;
@property (nonatomic, copy, readwrite) NSString *statusDetail;
@property (nonatomic, strong, readwrite, nullable) NSDate *lastSync;
@property (atomic, copy) NSSet<NSString *> *protectedDraftIDs;
@property (atomic, copy, nullable) NSDictionary *folderSelection;
@end

@implementation LBDraftCloud {
  dispatch_queue_t _io, _local;
  BOOL (^_allowed)(void);
  NSMapTable<id, NSString *> *_editors;
  LBDraftFolderPresenter *_presenter;
  LBMdStore *_store;
  NSUserDefaults *_defaults;
  dispatch_block_t _scheduled;
  NSMutableArray<void (^)(BOOL)> *_completions;
  BOOL _dirty, _foreground;
  NSTimeInterval _retryDelay;
}

+ (instancetype)shared {
  static LBDraftCloud *service;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ service = [LBDraftCloud new]; });
  return service;
}

- (instancetype)init {
  return [self initWithStore:nil defaults:NSUserDefaults.standardUserDefaults];
}

- (instancetype)initWithStore:(LBMdStore *)store defaults:(NSUserDefaults *)defaults {
  if ((self = [super init])) {
    _store = store;
    _defaults = defaults;
    NSDictionary *selection = [_defaults dictionaryForKey:FolderKey];
    if ([selection[@"bookmark"] isKindOfClass:NSData.class] && [selection[@"id"] isKindOfClass:NSString.class] &&
        [selection[@"name"] isKindOfClass:NSString.class]) _folderSelection = [selection copy];
    _io = dispatch_queue_create_with_target("com.huowenlong.longblog.draft-cloud", DISPATCH_QUEUE_SERIAL,
        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    _editors = [NSMapTable weakToStrongObjectsMapTable];
    _completions = [NSMutableArray array];
    if ([_folderSelection[@"requiresSelection"] boolValue]) {
      _statusTitle = @"请重新选择文件夹";
      _statusDetail = @"iCloud 账户状态已更改。请重新选择同步文件夹。";
    } else {
      _statusTitle = _folderSelection ? @"等待同步" : @"尚未选择文件夹";
      _statusDetail = _folderSelection ? @"文章草稿始终先保存在本机。" : @"请在两台设备上选择同一个 iCloud Drive 文件夹。";
    }
  }
  return self;
}

- (BOOL)enabled {
  NSDictionary *selection = self.folderSelection;
  return selection && ![selection[@"requiresSelection"] boolValue] && [_defaults boolForKey:EnabledKey];
}

- (void)setEnabled:(BOOL)enabled {
  [_defaults setBool:enabled forKey:EnabledKey];
  if (!enabled) [self stopPresenter];
  if (enabled) [self requestSync];
  else if (![self.folderSelection[@"requiresSelection"] boolValue]) {
    self.lastSync = nil;
    [self show:@"已暂停" detail:@"草稿仍可在本机编辑和保存。"];
  }
}

- (void)startWithLocalQueue:(dispatch_queue_t)queue allowed:(BOOL (^)(void))allowed {
  if (_local) return;
  _local = queue;
  _allowed = [allowed copy];
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  [center addObserver:self selector:@selector(sourceChanged:) name:LBMdStoreDidChange object:nil];
  [center addObserver:self selector:@selector(sourceChanged:) name:NSUbiquityIdentityDidChangeNotification object:nil];
}

- (LBMdStore *)store { return _store ?: LBMdStore.shared; }

- (NSString *)folderName { return self.folderSelection[@"name"]; }

- (BOOL)selectFolder:(NSURL *)url error:(NSError **)error {
  NSError *reason = nil;
  NSData *bookmark = nil;
  BOOL scoped = [url startAccessingSecurityScopedResource];
#if TARGET_OS_IOS
  BOOL accessible = scoped;
  NSURLBookmarkCreationOptions options = 0;
#else
  BOOL accessible = YES; // The desktop build is unsandboxed.
  NSURLBookmarkCreationOptions options = NSURLBookmarkCreationWithSecurityScope;
#endif
  if (!url.isFileURL || !accessible || !FolderIsWritable(url)) {
    reason = [NSError errorWithDomain:@"LBDraftCloud" code:1 userInfo:@{NSLocalizedDescriptionKey:@"无法写入所选文件夹。请在 iCloud Drive 选择可编辑的文件夹。"}];
  } else if (FoldersOverlap(url, self.store.articlesFolderURL)) {
    reason = [NSError errorWithDomain:@"LBDraftCloud" code:2 userInfo:@{NSLocalizedDescriptionKey:@"请选择和本机文章工作区分开的 iCloud Drive 文件夹。"}];
  } else {
    bookmark = [url bookmarkDataWithOptions:options includingResourceValuesForKeys:nil relativeToURL:nil error:&reason];
  }
  if (scoped) [url stopAccessingSecurityScopedResource];
  if (!bookmark.length) {
    if (error) *error = reason ?: [NSError errorWithDomain:@"LBDraftCloud" code:3
        userInfo:@{NSLocalizedDescriptionKey:@"无法记住所选文件夹。请重新选择。"}];
    return NO;
  }

  [self stopPresenter];
  self.folderSelection = @{@"bookmark":bookmark, @"id":NSUUID.UUID.UUIDString, @"name":url.lastPathComponent ?: @"iCloud Drive"};
  [_defaults setObject:self.folderSelection forKey:FolderKey];
  [_defaults setBool:YES forKey:EnabledKey];
  self.lastSync = nil;
  [self show:@"等待同步" detail:@"正在检查所选文件夹。"];
  [self requestSync];
  return YES;
}

- (void)setForeground:(BOOL)foreground {
  _foreground = foreground;
  if (foreground) [self scheduleIn:1];
  else [self stopPresenter];
}

- (void)stopPresenter {
  [_presenter stop];
  _presenter = nil;
}

- (void)watchFolder:(NSURL *)url {
  if (!_foreground || !self.enabled || !url) { [self stopPresenter]; return; }
  if ([_presenter.presentedItemURL isEqual:url]) return;
  [self stopPresenter];
  __weak typeof(self) weakSelf = self;
  _presenter = [[LBDraftFolderPresenter alloc] initWithFolder:url changed:^{
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf scheduleIn:2]; });
  }];
}

- (void)protectDraft:(NSString *)noteID forEditor:(id)editor {
  NSString *previous = [_editors objectForKey:editor];
  if (noteID.length) [_editors setObject:noteID forKey:editor];
  else [_editors removeObjectForKey:editor];
  self.protectedDraftIDs = [NSSet setWithArray:_editors.objectEnumerator.allObjects];
  if (previous.length && ![previous isEqual:noteID]) [self scheduleIn:1];
}

- (void)sourceChanged:(NSNotification *)notification {
  dispatch_async(dispatch_get_main_queue(), ^{
    if ([notification.name isEqual:NSUbiquityIdentityDidChangeNotification]) {
      self.lastSync = nil;
      [self stopPresenter];
      NSMutableDictionary *selection = [self.folderSelection mutableCopy];
      if (selection) {
        selection[@"requiresSelection"] = @YES;
        selection[@"id"] = NSUUID.UUID.UUIDString;
        self.folderSelection = selection;
        [self->_defaults setObject:selection forKey:FolderKey];
        [self show:@"请重新选择文件夹" detail:@"iCloud 账户状态已更改。请重新选择同步文件夹。"];
      }
      return;
    }
    [self scheduleIn:2];
  });
}

- (void)scheduleIn:(NSTimeInterval)seconds {
  if (!_local || !self.enabled || !_foreground || !_allowed()) return;
  if (_scheduled) dispatch_block_cancel(_scheduled);
  __weak typeof(self) weakSelf = self;
  _scheduled = dispatch_block_create(0, ^{ [weakSelf requestSync]; });
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), _scheduled);
}

- (void)reportDraftsInspected:(NSUInteger)inspected total:(NSUInteger)total binding:(NSString *)binding {
  dispatch_async(dispatch_get_main_queue(), ^{
    if (!self.syncing || !self.enabled || !self->_allowed() || ![binding isEqual:self.folderSelection[@"id"]]) return;
    self.inspectedDrafts = inspected;
    self.totalDrafts = total;
    [NSNotificationCenter.defaultCenter postNotificationName:LBDraftCloudDidChange object:self];
  });
}

- (void)show:(NSString *)title detail:(NSString *)detail {
  self.statusTitle = title;
  self.statusDetail = detail;
  [NSNotificationCenter.defaultCenter postNotificationName:LBDraftCloudDidChange object:self];
}

- (void)requestSync { [self requestSyncWithCompletion:nil]; }

- (void)requestSyncWithCompletion:(void (^)(BOOL))completion {
  if (_scheduled) dispatch_block_cancel(_scheduled);
  _scheduled = nil;
  if (!_local || !_allowed()) {
    self.lastSync = nil;
    [self stopPresenter];
    [self show:@"等待登录" detail:@"登录 longBlog 后可同步文章草稿。"];
    if (completion) completion(YES);
    return;
  }
  NSDictionary *selection = self.folderSelection;
  if (!selection) {
    [self show:@"尚未选择文件夹" detail:@"请在两台设备上选择同一个 iCloud Drive 文件夹。"];
    if (completion) completion(YES);
    return;
  }
  if ([selection[@"requiresSelection"] boolValue]) {
    [self show:@"请重新选择文件夹" detail:@"iCloud 账户状态已更改。请重新选择同步文件夹。"];
    if (completion) completion(YES);
    return;
  }
  if (!self.enabled) {
    [self show:@"已暂停" detail:@"草稿仍可在本机编辑和保存。"];
    if (completion) completion(YES);
    return;
  }
  if (completion) [_completions addObject:[completion copy]];
  if (self.syncing) { _dirty = YES; return; }
  self.syncing = YES;
  self.inspectedDrafts = 0;
  self.totalDrafts = 0;
  [self show:@"正在检查同步" detail:@"可继续编辑，本机保存无需等待 iCloud。"];
  NSURL *workspace = self.store.articlesFolderURL;
  NSString *repository = LBStore.repo.lowercaseString;
  dispatch_async(_io, ^{
    NSURL *watchURL = nil;
    NSDictionary *outcome = [self syncWorkspace:workspace repository:repository selection:selection watchURL:&watchURL];
    dispatch_async(dispatch_get_main_queue(), ^{
      self.syncing = NO;
      NSString *selectionID = self.folderSelection[@"id"];
      if (self.enabled && self->_allowed() && [selectionID isEqual:selection[@"id"]] &&
          [repository isEqual:LBStore.repo.lowercaseString] && [workspace isEqual:self.store.articlesFolderURL]) {
        self.lastSync = outcome[@"complete"] ? NSDate.date : self.lastSync;
        [self watchFolder:watchURL];
        [self show:outcome[@"title"] detail:outcome[@"detail"]];
      } else if ([self.folderSelection[@"requiresSelection"] boolValue]) {
        [self show:@"请重新选择文件夹" detail:@"iCloud 账户状态已更改。请重新选择同步文件夹。"];
      } else if (!self.enabled) {
        [self show:@"已暂停" detail:@"草稿仍可在本机编辑和保存。"];
      } else if (!self->_allowed()) {
        [self stopPresenter];
        [self show:@"等待登录" detail:@"登录 longBlog 后可同步文章草稿。"];
      } else {
        self.lastSync = nil;
        [self show:@"等待同步" detail:@"正在检查当前的同步文件夹。"];
        self->_dirty = YES;
      }
      NSArray<void (^)(BOOL)> *completed = [self->_completions copy];
      [self->_completions removeAllObjects];
      for (void (^callback)(BOOL) in completed) callback(outcome[@"retry"] == nil && outcome[@"invalid"] == nil);
      self->_retryDelay = outcome[@"retry"] ? MIN(MAX(12, self->_retryDelay * 2), 120) : 0;
      if (self->_dirty || self->_retryDelay || (watchURL && !outcome[@"invalid"])) {
        NSTimeInterval delay = self->_dirty ? 1 : (self->_retryDelay ?: 120);
        self->_dirty = NO;
        [self scheduleIn:delay];
      }
    });
  });
}

- (BOOL)mayUseWorkspace:(NSURL *)root repository:(NSString *)repo binding:(NSString *)binding editID:(NSString *)noteID {
  __block BOOL allowed;
  dispatch_sync(dispatch_get_main_queue(), ^{
    allowed = self.enabled && self->_allowed() && [repo isEqual:LBStore.repo.lowercaseString] &&
        [root isEqual:self.store.articlesFolderURL] &&
        [binding isEqual:self.folderSelection[@"id"]] &&
        (!noteID || ![self.protectedDraftIDs containsObject:noteID]);
  });
  return allowed;
}

- (BOOL)install:(NSDictionary *)files note:(NSString *)noteID expected:(NSString *)expected
           root:(NSURL *)root repository:(NSString *)repo binding:(NSString *)binding {
  if (![self mayUseWorkspace:root repository:repo binding:binding editID:noteID]) return NO;
  __block BOOL ok;
  dispatch_sync(_local, ^{
    if (!self.enabled || ![binding isEqual:self.folderSelection[@"id"]] ||
        [self.protectedDraftIDs containsObject:noteID] || ([NSThread isMainThread] && !self->_allowed())) return;
    ok = [self.store installCloudDraft:files noteID:noteID expected:expected root:root repository:repo];
  });
  return ok;
}

- (BOOL)preserve:(NSDictionary *)package root:(NSURL *)root repository:(NSString *)repo binding:(NSString *)binding {
  if ([package[@"removed"] boolValue]) return YES;
  NSString *noteID = package[@"id"];
  NSString *hash = DraftSHA([[NSString stringWithFormat:@"%@:%@", noteID, package[@"digest"]] dataUsingEncoding:NSUTF8StringEncoding]);
  NSString *copyID = [@"iCloudConflict" stringByAppendingString:hash];
  NSDictionary *existing = [self.store cloudDraftSnapshot:copyID root:root repository:repo trackedFiles:nil];
  if ([existing[@"state"] isEqual:@"draft"]) return YES;
  if (![existing[@"state"] isEqual:@"missing"]) return NO;
  NSMutableDictionary *files = [package[@"files"] mutableCopy];
  NSCharacterSet *allowed = NSCharacterSet.URLPathAllowedCharacterSet;
  NSString *oldReference = [NSString stringWithFormat:@"/assets/%@/", [noteID stringByAddingPercentEncodingWithAllowedCharacters:allowed]];
  NSString *newReference = [NSString stringWithFormat:@"/assets/%@/", copyID];
  for (NSString *path in @[@"index.md", @"index.html"]) {
    if (!files[path]) continue;
    NSString *text = [[NSString alloc] initWithData:files[path] encoding:NSUTF8StringEncoding];
    if (!text) return NO;
    text = [text stringByReplacingOccurrencesOfString:oldReference withString:newReference];
    if ([path isEqual:@"index.md"]) {
      NSMutableDictionary *meta = [[LBMdStore parseFrontmatterAndBody:text] mutableCopy];
      if ([meta[@"publish"] boolValue] || (meta[@"id"] && ![meta[@"id"] isEqual:noteID])) return NO;
      NSString *body = meta[@"markdown"] ?: @"";
      meta[@"id"] = copyID;
      meta[@"slug"] = copyID;
      meta[@"title"] = [(meta[@"title"] ?: @"未命名文章") stringByAppendingString:@"（iCloud 冲突副本）"];
      text = [LBMdStore serializeFrontmatter:meta body:body];
    }
    files[path] = [text dataUsingEncoding:NSUTF8StringEncoding];
  }
  return [self install:files note:copyID expected:@"missing" root:root repository:repo binding:binding];
}

- (NSDictionary *)syncWorkspace:(NSURL *)root repository:(NSString *)repo selection:(NSDictionary *)selection
                        watchURL:(NSURL **)watchURL {
  if (!repo.length) return @{@"title":@"等待文章工作区", @"detail":@"选定站点的文章工作区后即可同步草稿。"};
  NSURLBookmarkResolutionOptions options = NSURLBookmarkResolutionWithoutUI;
#if TARGET_OS_OSX
  options |= NSURLBookmarkResolutionWithSecurityScope;
#endif
  BOOL stale = NO;
  NSURL *selected = [NSURL URLByResolvingBookmarkData:selection[@"bookmark"] options:options relativeToURL:nil
                             bookmarkDataIsStale:&stale error:nil];
  BOOL scoped = [selected startAccessingSecurityScopedResource];
  @try {
    BOOL accessible = selected.isFileURL && !stale;
#if TARGET_OS_IOS
    accessible = accessible && scoped;
#endif
    if (!accessible || !FolderIsWritable(selected)) return @{
        @"title":@"无法访问同步文件夹", @"detail":@"请重新选择原来的 iCloud Drive 文件夹。", @"invalid":@YES};
    if (FoldersOverlap(selected, root)) return @{
        @"title":@"同步文件夹与工作区重叠", @"detail":@"请选择和本机文章工作区分开的 iCloud Drive 文件夹。", @"invalid":@YES};
    *watchURL = selected;
    return [self reconcileWorkspace:root repository:repo selectedFolder:selected binding:selection[@"id"]];
  } @finally {
    if (scoped) [selected stopAccessingSecurityScopedResource];
  }
}

- (NSDictionary *)reconcileWorkspace:(NSURL *)root repository:(NSString *)repo selectedFolder:(NSURL *)selected
                              binding:(NSString *)binding {
  NSFileManager *fm = NSFileManager.defaultManager;
  if (![self mayUseWorkspace:root repository:repo binding:binding editID:nil]) {
    return @{@"title":@"等待同步", @"detail":@"工作区或文件夹已切换。", @"retry":@YES};
  }

  // Receipts are bound to the folder selection on this device. Switching folders
  // starts a fresh comparison and cannot carry deletions from the old location.
  NSURL *stateURL = [root URLByAppendingPathComponent:@".longblog-icloud-drive-drafts.plist"];
  NSDictionary *stateInfo = [fm attributesOfItemAtPath:stateURL.path error:nil];
  NSDictionary *state = [stateInfo[NSFileType] isEqual:NSFileTypeRegular] ?
      [NSDictionary dictionaryWithContentsOfURL:stateURL] : nil;
  if (stateInfo && (![state[@"binding"] isKindOfClass:NSString.class] ||
                    ![state[@"baselines"] isKindOfClass:NSDictionary.class] ||
                    (state[@"baselines"][repo] && ![state[@"baselines"][repo] isKindOfClass:NSDictionary.class]))) {
    return @{@"title":@"同步已暂停", @"detail":@"本机同步记录无法读取，草稿仍可在本机使用。"};
  }
  if (![state[@"binding"] isEqual:binding]) state = nil;

  NSURL *folder = DraftsDirectory(selected, repo);
  NSArray<NSURL *> *urls = folder ? DraftsInDirectory(folder) : nil;
  if (!urls) return @{@"title":@"等待同步文件夹", @"detail":@"草稿保存在本机，稍后会再次同步。", @"retry":@YES};

  NSDictionary *workspace = [self.store cloudDraftWorkspaceAtRoot:root repository:repo];
  if (!workspace) return @{@"title":@"等待文章工作区", @"detail":@"文章正在处理，稍后继续同步。", @"retry":@YES};

  NSMutableDictionary *allBaselines = [state[@"baselines"] mutableCopy] ?: [NSMutableDictionary dictionary];
  NSMutableDictionary *baseline = [allBaselines[repo] mutableCopy] ?: [NSMutableDictionary dictionary];
  NSArray *ids = workspace[@"ids"];
  NSDictionary *tracked = workspace[@"tracked"];
  NSMutableDictionary<NSString *, NSString *> *notesByFile = [NSMutableDictionary dictionary];
  for (NSString *note in [ids arrayByAddingObjectsFromArray:baseline.allKeys]) {
    if (!note.length || note.length > 160 || (baseline[note] && ![baseline[note] isKindOfClass:NSString.class])) {
      return @{@"title":@"同步已暂停", @"detail":@"本机同步记录无法读取，草稿仍可在本机使用。"};
    }
    if (baseline[note] || !tracked[[note stringByAppendingPathExtension:@"md"]]) notesByFile[DraftFileName(note)] = note;
  }
  NSMutableDictionary<NSString *, NSURL *> *cloud = [NSMutableDictionary dictionary];
  for (NSURL *url in urls) {
    NSString *name = url.lastPathComponent;
    // File Provider may initially expose an undownloaded item as .NAME.icloud.
    if ([name hasPrefix:@"."] && [name hasSuffix:@".lbdraft.icloud"]) {
      NSString *canonical = [[name substringFromIndex:1] stringByDeletingPathExtension];
      NSURL *target = [folder URLByAppendingPathComponent:canonical];
      if (!cloud[canonical]) cloud[canonical] = target;
      [fm startDownloadingUbiquitousItemAtURL:target error:nil];
    } else if ([url.pathExtension isEqual:@"lbdraft"]) {
      cloud[name] = url;
    }
  }

  NSMutableSet *names = [NSMutableSet setWithArray:notesByFile.allKeys];
  [names addObjectsFromArray:cloud.allKeys];
  BOOL pending = NO, blocked = NO, imported = NO;
  NSUInteger inspected = 0;
  NSTimeInterval lastReport = 0;
  for (NSString *name in names) {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (!inspected || now - lastReport > .12) {
      [self reportDraftsInspected:inspected total:names.count binding:binding];
      lastReport = now;
    }
    @autoreleasepool {
      if (![self mayUseWorkspace:root repository:repo binding:binding editID:nil]) { pending = YES; break; }
      inspected++;
      NSURL *remoteURL = cloud[name];
      NSDictionary *remote = nil;
      if (remoteURL) {
        if (!CloudFileReady(remoteURL) || ![fm fileExistsAtPath:remoteURL.path]) { pending = YES; continue; }
        remote = ReadCloudDraft(remoteURL);
        if (!remote) { blocked = YES; continue; }
      }
      NSString *noteID = remote[@"id"] ?: notesByFile[name];
      NSString *prior = baseline[noteID];
      NSString *remoteDigest = remote[@"digest"];
      NSDictionary *local = [self.store cloudDraftSnapshot:noteID root:root repository:repo trackedFiles:tracked];
      if (!local) { blocked = YES; continue; }
      NSString *localState = local[@"state"];
      BOOL priorWasDraft = prior && ![prior isEqual:RemovedDigest];
      if ([localState isEqual:@"held"] || ([localState isEqual:@"published"] && !priorWasDraft)) continue;

      NSArray<NSFileVersion *> *conflicts = remoteURL ? [NSFileVersion unresolvedConflictVersionsOfItemAtURL:remoteURL] : nil;
      BOOL recoverable = YES;
      for (NSFileVersion *version in conflicts) {
        NSDictionary *variant = ReadDraftPackage(version.URL, name);
        if (!variant) { recoverable = NO; break; }
        if (![variant[@"digest"] isEqual:remoteDigest] && ![variant[@"digest"] isEqual:local[@"digest"]]) {
          if (![self preserve:variant root:root repository:repo binding:binding]) { recoverable = NO; break; }
          imported = YES;
        }
        version.resolved = YES;
        [version removeAndReturnError:nil];
      }
      if (!recoverable) { blocked = YES; continue; }

      BOOL draft = [localState isEqual:@"draft"];
      BOOL removed = [remote[@"removed"] boolValue];
      NSString *localDigest = local[@"digest"] ?: RemovedDigest;
      NSString *ack = nil;
      if (remote && [localDigest isEqual:remoteDigest]) {
        ack = remoteDigest;
      } else if (!remote && !draft) {
        continue;
      } else if (remote && !priorWasDraft && !removed && [localState isEqual:@"missing"]) {
        if ([self install:remote[@"files"] note:noteID expected:@"missing" root:root repository:repo binding:binding]) {
          ack = remoteDigest; imported = YES;
        } else pending = YES;
      } else if (remote && draft && [localDigest isEqual:prior]) {
        if ([self install:removed ? nil : remote[@"files"] note:noteID expected:localDigest root:root repository:repo binding:binding]) {
          ack = remoteDigest; imported = YES;
        } else pending = YES;
      } else {
        if (remote && ![remoteDigest isEqual:prior]) {
          // Both sides edited, or a remote tombstone arrived after a local edit.
          NSDictionary *variant = removed && draft ?
              @{@"id":noteID, @"digest":localDigest, @"files":local[@"files"]} : remote;
          if (![self preserve:variant root:root repository:repo binding:binding]) { pending = YES; continue; }
          imported = YES;
          if (removed && draft) {
            if ([self install:nil note:noteID expected:localDigest root:root repository:repo binding:binding]) {
              baseline[noteID] = RemovedDigest;
            } else pending = YES;
            continue;
          }
        }
        NSURL *target = remoteURL ?: [folder URLByAppendingPathComponent:name];
        if ([self mayUseWorkspace:root repository:repo binding:binding editID:nil] &&
            WriteCloudDraft(target, noteID, local[@"files"], localDigest, remoteDigest, ^BOOL{
              return self.enabled && [binding isEqual:self.folderSelection[@"id"]];
            })) {
          ack = localDigest;
          pending = YES;
        } else pending = YES;
      }
      if (ack) baseline[noteID] = ack;
      if (remoteURL && CloudFileUploading(remoteURL)) pending = YES;
    }
  }
  if (inspected) [self reportDraftsInspected:inspected total:names.count binding:binding];
  allBaselines[repo] = baseline;
  BOOL stored = ![binding isEqual:self.folderSelection[@"id"]] || [allBaselines isEqual:state[@"baselines"]] ||
      [@{@"binding":binding, @"baselines":allBaselines} writeToURL:stateURL error:nil];
  if (imported) dispatch_async(dispatch_get_main_queue(), ^{
    [NSNotificationCenter.defaultCenter postNotificationName:LBMdStoreDidChange object:self.store];
    [NSNotificationCenter.defaultCenter postNotificationName:LBDraftCloudImportedDrafts object:self];
  });
  if (blocked || !stored) return @{@"title":@"部分草稿待同步",
      @"detail":@"草稿包上限为 128 MB；也可能有文件不可读或工作区正忙。本机内容已保留。", @"retry":@YES};
  if (pending || imported) return @{@"title":@"等待 iCloud 更新",
      @"detail":@"草稿已保存在本机。iCloud 可用后会自动继续。", @"retry":@YES};
  return @{@"title":@"本机同步完成", @"detail":@"本机已与所选文件夹对齐，iCloud Drive 会传输变更。", @"complete":@YES};
}
@end
