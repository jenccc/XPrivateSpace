//
//  XPPSMenu.m
//  私密空間左下懸浮選單：私密相簿 / WebDAV 上傳備份設定 / WebDAV 相簿
//
//  注意：本機編譯環境沒有 WebDAV 類的第三方庫，全部用 Foundation 的
//  NSURLSession + 自備 Basic Auth 實作，只用 PUT / MKCOL / PROPFIND 三個方法。
//

#import "XPPSMenu.h"
#import "XPPSAlbum.h"
#import "XPPSRemoteAlbum.h"

#pragma mark - 偏好設定鍵

static NSString *const kXPPSServerKey = @"XPPS.webdav.server";
static NSString *const kXPPSUserKey = @"XPPS.webdav.user";
static NSString *const kXPPSPasswordKey = @"XPPS.webdav.password";
static NSString *const kXPPSDirectoryKey = @"XPPS.webdav.directory";
static NSString *const kXPPSFolderNameKey = @"XPPS.local.folderName";
static NSString *const kXPPSAutoMonthKey = @"XPPS.local.autoMonthFolder";
static NSString *const kXPPSScanAllKey = @"XPPS.local.scanAllFolders";
static NSString *const kXPPSAutoUploadModeKey = @"XPPS.autoUpload.mode";
static NSString *const kXPPSUploadOnNewKey = @"XPPS.autoUpload.onNewFile";
static NSString *const kXPPSDeleteAfterKey = @"XPPS.autoUpload.deleteAfter";
static NSString *const kXPPSRemotePathKey = @"XPPS.webdav.remotePath";
static NSString *const kXPPSShowDownloadOKKey = @"XPPS.toast.downloadSuccess";
static NSString *const kXPPSShowDownloadFailKey = @"XPPS.toast.downloadFailure";
static NSString *const kXPPSShowAutoUploadKey = @"XPPS.toast.autoUpload";

// 新版金鑰字首，以及「舊版金鑰字首」——後者只供一次性搬移，程式不再寫入
static NSString *const kXPPSKeyPrefix = @"XPPS.";
static NSString *const kXPPSLegacyKeyPrefix = @"IGPS.";

// 把舊版（IGPS.*）的設定值一次性複製到新版（XPPS.*），避免已存的密碼／設定失效。
void XPPSMigrateLegacyDefaults(void) {
    static BOOL migrated = NO;
    if (migrated) {
        return;
    }
    migrated = YES;

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSDictionary *all = [defaults dictionaryRepresentation];
    NSUInteger copied = 0;
    for (NSString *key in all) {
        if (![key isKindOfClass:[NSString class]] || ![key hasPrefix:kXPPSLegacyKeyPrefix]) {
            continue;
        }
        NSString *suffix = [key substringFromIndex:kXPPSLegacyKeyPrefix.length];
        // 密碼／手勢摘要綁定了舊的 salt，搬到新鍵也無法驗證，直接不搬（用戶重設一次）
        if ([suffix isEqualToString:@"passcodeHash"] || [suffix isEqualToString:@"patternHash"]) {
            [defaults removeObjectForKey:key];
            continue;
        }
        NSString *newKey = [kXPPSKeyPrefix stringByAppendingString:suffix];
        if ([defaults objectForKey:newKey] == nil) {
            [defaults setObject:all[key] forKey:newKey];
            copied += 1;
        }
    }
    if (copied > 0) {
        [defaults synchronize];
    }
}

static NSString *XPPSDefaultsString(NSString *key, NSString *fallback) {
    NSString *value = [[NSUserDefaults standardUserDefaults] stringForKey:key];
    return value.length > 0 ? value : fallback;
}

#pragma mark - 行為設定（對齊參考 App 的設定模型）

@implementation XPPSSettings

+ (instancetype)shared {
    static XPPSSettings *settings = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        XPPSMigrateLegacyDefaults();
        settings = [[XPPSSettings alloc] init];
    });
    return settings;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        _folderName = XPPSDefaultsString(kXPPSFolderNameKey, @"XP下載");
        _autoMonthFolder = [defaults boolForKey:kXPPSAutoMonthKey];
        _scanAllFolders = [defaults boolForKey:kXPPSScanAllKey];
        _autoUploadMode = [defaults objectForKey:kXPPSAutoUploadModeKey] != nil
            ? [defaults integerForKey:kXPPSAutoUploadModeKey] : 1;
        _uploadOnNewFile = [defaults objectForKey:kXPPSUploadOnNewKey] != nil
            ? [defaults boolForKey:kXPPSUploadOnNewKey] : YES;
        _deleteAfterUpload = [defaults boolForKey:kXPPSDeleteAfterKey];
        _remotePath = XPPSDefaultsString(kXPPSRemotePathKey, @"");
        _showDownloadSuccess = [defaults boolForKey:kXPPSShowDownloadOKKey];
        _showDownloadFailure = [defaults objectForKey:kXPPSShowDownloadFailKey] != nil
            ? [defaults boolForKey:kXPPSShowDownloadFailKey] : YES;
        _showAutoUpload = [defaults objectForKey:kXPPSShowAutoUploadKey] != nil
            ? [defaults boolForKey:kXPPSShowAutoUploadKey] : YES;
    }
    return self;
}

- (void)setFolderName:(NSString *)folderName {
    _folderName = [folderName copy] ?: @"";
    [[NSUserDefaults standardUserDefaults] setObject:_folderName forKey:kXPPSFolderNameKey];
}

- (void)setAutoMonthFolder:(BOOL)autoMonthFolder {
    _autoMonthFolder = autoMonthFolder;
    [[NSUserDefaults standardUserDefaults] setBool:autoMonthFolder forKey:kXPPSAutoMonthKey];
}

- (void)setScanAllFolders:(BOOL)scanAllFolders {
    _scanAllFolders = scanAllFolders;
    [[NSUserDefaults standardUserDefaults] setBool:scanAllFolders forKey:kXPPSScanAllKey];
}

- (void)setAutoUploadMode:(NSInteger)autoUploadMode {
    _autoUploadMode = autoUploadMode;
    [[NSUserDefaults standardUserDefaults] setInteger:autoUploadMode forKey:kXPPSAutoUploadModeKey];
}

- (void)setUploadOnNewFile:(BOOL)uploadOnNewFile {
    _uploadOnNewFile = uploadOnNewFile;
    [[NSUserDefaults standardUserDefaults] setBool:uploadOnNewFile forKey:kXPPSUploadOnNewKey];
}

- (void)setDeleteAfterUpload:(BOOL)deleteAfterUpload {
    _deleteAfterUpload = deleteAfterUpload;
    [[NSUserDefaults standardUserDefaults] setBool:deleteAfterUpload forKey:kXPPSDeleteAfterKey];
}

- (void)setRemotePath:(NSString *)remotePath {
    _remotePath = [remotePath copy] ?: @"";
    [[NSUserDefaults standardUserDefaults] setObject:_remotePath forKey:kXPPSRemotePathKey];
}

- (void)setShowDownloadSuccess:(BOOL)showDownloadSuccess {
    _showDownloadSuccess = showDownloadSuccess;
    [[NSUserDefaults standardUserDefaults] setBool:showDownloadSuccess forKey:kXPPSShowDownloadOKKey];
}

- (void)setShowDownloadFailure:(BOOL)showDownloadFailure {
    _showDownloadFailure = showDownloadFailure;
    [[NSUserDefaults standardUserDefaults] setBool:showDownloadFailure forKey:kXPPSShowDownloadFailKey];
}

- (void)setShowAutoUpload:(BOOL)showAutoUpload {
    _showAutoUpload = showAutoUpload;
    [[NSUserDefaults standardUserDefaults] setBool:showAutoUpload forKey:kXPPSShowAutoUploadKey];
}

- (NSString *)currentMonthFolderName {
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyy-MM";
    return [formatter stringFromDate:[NSDate date]];
}

@end

NSString *XPPSImagesDirectory(void) {
    NSArray<NSString *> *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    if (documents.count == 0) {
        return nil;
    }
    XPPSSettings *settings = [XPPSSettings shared];
    NSString *folder = settings.folderName.length > 0 ? settings.folderName : @"XP下載";
    NSString *directory = [[documents firstObject] stringByAppendingPathComponent:folder];
    if (settings.autoMonthFolder) {
        directory = [directory stringByAppendingPathComponent:[settings currentMonthFolderName]];
    }
    [[NSFileManager defaultManager] createDirectoryAtPath:directory
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    return directory;
}

static NSArray<NSString *> *XPPSLocalImageNames(void) {
    NSString *directory = XPPSImagesDirectory();
    if (directory.length == 0) {
        return @[];
    }
    NSArray<NSString *> *items = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory error:NULL];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *name in items) {
        if ([name hasPrefix:@"."]) {
            continue;
        }
        [names addObject:name];
    }
    [names sortUsingSelector:@selector(compare:)];
    return names;
}

static BOOL XPPSIsImageName(NSString *name) {
    static NSSet<NSString *> *allowed = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        allowed = [NSSet setWithObjects:@"jpg", @"jpeg", @"png", @"webp", @"gif", @"heic", @"heif", nil];
    });
    return [allowed containsObject:name.pathExtension.lowercaseString];
}

static NSString *XPPSAuthHeader(void) {
    NSString *user = XPPSDefaultsString(kXPPSUserKey, @"");
    if (user.length == 0) {
        return nil;
    }
    NSString *pair = [NSString stringWithFormat:@"%@:%@", user, XPPSDefaultsString(kXPPSPasswordKey, @"")];
    NSData *raw = [pair dataUsingEncoding:NSUTF8StringEncoding];
    return [@"Basic " stringByAppendingString:[raw base64EncodedStringWithOptions:0]];
}

static NSURL *XPPSRemoteDirectoryURL(void) {
    NSString *server = XPPSDefaultsString(kXPPSServerKey, @"");
    if (server.length == 0) {
        return nil;
    }
    NSString *base = server;
    while ([base hasSuffix:@"/"]) {
        base = [base substringToIndex:base.length - 1];
    }
    if (base.length == 0) {
        return nil;
    }
    NSString *pathOverride = [XPPSSettings shared].remotePath;
    NSString *directory = pathOverride.length > 0
        ? pathOverride
        : XPPSDefaultsString(kXPPSDirectoryKey, @"/XPPrivateSpace");
    if (![directory hasPrefix:@"/"]) {
        directory = [@"/" stringByAppendingString:directory];
    }
    return [NSURL URLWithString:[base stringByAppendingString:directory]];
}

static NSMutableURLRequest *XPPSRequest(NSURL *url, NSString *method) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 30.0;
    request.HTTPMethod = method;
    NSString *auth = XPPSAuthHeader();
    if (auth) {
        [request setValue:auth forHTTPHeaderField:@"Authorization"];
    }
    return request;
}

static void XPPSShowAlert(UIViewController *presenter, NSString *title, NSString *message) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!presenter) {
            return;
        }
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                      message:message
                                                               preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [presenter presentViewController:alert animated:YES completion:nil];
    });
}

static UITextField *XPPSMakeField(NSString *placeholder, BOOL secure) {
    UITextField *field = [[UITextField alloc] init];
    field.placeholder = placeholder;
    field.secureTextEntry = secure;
    field.textColor = [UIColor whiteColor];
    field.backgroundColor = [UIColor colorWithWhite:0.18 alpha:1.0];
    field.layer.cornerRadius = 8.0;
    field.font = [UIFont systemFontOfSize:14.0];
    field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    field.autocorrectionType = UITextAutocorrectionTypeNo;
    field.clearButtonMode = UITextFieldViewModeWhileEditing;
    UIView *spacer = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 10.0, 1.0)];
    field.leftView = spacer;
    field.leftViewMode = UITextFieldViewModeAlways;
    [field.heightAnchor constraintEqualToConstant:40.0].active = YES;
    return field;
}

#pragma mark - 全螢幕圖片預覽

@interface XPPSPreviewViewController : UIViewController
@property (nonatomic, strong) UIImage *image;
@end

@implementation XPPSPreviewViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];

    UIImageView *imageView = [[UIImageView alloc] initWithImage:self.image];
    imageView.contentMode = UIViewContentModeScaleAspectFit;
    imageView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:imageView];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [imageView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [imageView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [imageView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [imageView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissSelf)];
    [self.view addGestureRecognizer:tap];
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

#pragma mark - 私密相簿（本機）

@interface XPPSLocalAlbumViewController : UITableViewController
@property (nonatomic, copy) NSArray<NSString *> *names;
@end

@implementation XPPSLocalAlbumViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStylePlain];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"私密相簿";
    self.names = XPPSLocalImageNames();
    self.tableView.tableFooterView = [[UIView alloc] init];
    self.tableView.rowHeight = 52.0;
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(doneTapped)];
}

- (void)doneTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSString *)pathAtRow:(NSInteger)row {
    if (row < 0 || (NSUInteger)row >= self.names.count) {
        return nil;
    }
    return [XPPSImagesDirectory() stringByAppendingPathComponent:self.names[(NSUInteger)row]];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.names.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const identifier = @"XPPSLocalCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:identifier];
    }
    NSString *path = [self pathAtRow:indexPath.row];
    NSNumber *size = [[[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL] objectForKey:NSFileSize];
    cell.textLabel.font = [UIFont systemFontOfSize:14.0];
    cell.textLabel.text = path.lastPathComponent ?: @"(無)";
    cell.detailTextLabel.font = [UIFont systemFontOfSize:11.0];
    cell.detailTextLabel.text = size ? [NSByteCountFormatter stringFromByteCount:size.longLongValue
                                                                     countStyle:NSByteCountFormatterCountStyleFile]
                                     : nil;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSString *path = [self pathAtRow:indexPath.row];
    UIImage *image = path.length > 0 ? [UIImage imageWithContentsOfFile:path] : nil;
    if (!image) {
        XPPSShowAlert(self, @"無法開啟", @"檔案不存在或不是可顯示的圖片格式（例如 webp）");
        return;
    }
    XPPSPreviewViewController *preview = [[XPPSPreviewViewController alloc] init];
    preview.image = image;
    preview.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:preview animated:YES completion:nil];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
    trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    __weak typeof(self) weakSelf = self;
    UIContextualAction *deleteAction =
        [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
                                                title:@"刪除"
                                              handler:^(UIContextualAction *action, UIView *sourceView, void (^completion)(BOOL)) {
            typeof(self) strongSelf = weakSelf;
            NSString *path = [strongSelf pathAtRow:indexPath.row];
            if (path.length > 0) {
                [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
            }
            strongSelf.names = XPPSLocalImageNames();
            [strongSelf.tableView reloadData];
            completion(YES);
        }];
    return [UISwipeActionsConfiguration configurationWithActions:@[ deleteAction ]];
}

@end

#pragma mark - WebDAV 上傳備份設定

@interface XPPSWebDAVSettingsViewController : UIViewController
@property (nonatomic, strong) UITextField *serverField;
@property (nonatomic, strong) UITextField *userField;
@property (nonatomic, strong) UITextField *passwordField;
@property (nonatomic, strong) UITextField *directoryField;
@property (nonatomic, strong) UILabel *statusLabel;
@end

@implementation XPPSWebDAVSettingsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"WebDAV 備份設定";
    self.view.backgroundColor = [UIColor colorWithWhite:0.10 alpha:1.0];

    self.serverField = XPPSMakeField(@"https://example.com/dav", NO);
    self.userField = XPPSMakeField(@"帳號", NO);
    self.passwordField = XPPSMakeField(@"密碼", YES);
    self.directoryField = XPPSMakeField(@"/XPPrivateSpace", NO);

    self.serverField.text = XPPSDefaultsString(kXPPSServerKey, @"");
    self.userField.text = XPPSDefaultsString(kXPPSUserKey, @"");
    self.passwordField.text = XPPSDefaultsString(kXPPSPasswordKey, @"");
    self.directoryField.text = XPPSDefaultsString(kXPPSDirectoryKey, @"/XPPrivateSpace");

    self.statusLabel = [[UILabel alloc] init];
    self.statusLabel.textColor = [UIColor colorWithWhite:0.65 alpha:1.0];
    self.statusLabel.font = [UIFont systemFontOfSize:11.0];
    self.statusLabel.numberOfLines = 0;
    self.statusLabel.text = @"密碼以明文存於本 App 的偏好設定，只作本機用途。";

    UIButton *saveButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [saveButton setTitle:@"儲存設定" forState:UIControlStateNormal];
    [saveButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    saveButton.backgroundColor = [UIColor colorWithRed:0.18 green:0.5 blue:0.95 alpha:1.0];
    saveButton.layer.cornerRadius = 8.0;
    [saveButton.heightAnchor constraintEqualToConstant:44.0].active = YES;
    [saveButton addTarget:self action:@selector(saveTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButton *uploadButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [uploadButton setTitle:@"立即上傳全部圖片" forState:UIControlStateNormal];
    [uploadButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    uploadButton.backgroundColor = [UIColor colorWithWhite:0.22 alpha:1.0];
    uploadButton.layer.cornerRadius = 8.0;
    [uploadButton.heightAnchor constraintEqualToConstant:44.0].active = YES;
    [uploadButton addTarget:self action:@selector(uploadAllTapped) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self rowWithTitle:@"伺服器位址（含 WebDAV 路徑）" field:self.serverField],
        [self rowWithTitle:@"帳號" field:self.userField],
        [self rowWithTitle:@"密碼" field:self.passwordField],
        [self rowWithTitle:@"遠端目錄" field:self.directoryField],
        saveButton,
        uploadButton,
        self.statusLabel,
    ]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 14.0;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:16.0],
        [stack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16.0],
        [stack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16.0],
    ]];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(doneTapped)];
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(endEditingTapped)];
    [self.view addGestureRecognizer:tap];
}

- (UIView *)rowWithTitle:(NSString *)title field:(UITextField *)field {
    UILabel *label = [[UILabel alloc] init];
    label.text = title;
    label.textColor = [UIColor colorWithWhite:0.72 alpha:1.0];
    label.font = [UIFont systemFontOfSize:12.0];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[ label, field ]];
    row.axis = UILayoutConstraintAxisVertical;
    row.spacing = 6.0;
    return row;
}

- (void)endEditingTapped {
    [self.view endEditing:YES];
}

- (void)doneTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)saveTapped {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:(self.serverField.text ?: @"") forKey:kXPPSServerKey];
    [defaults setObject:(self.userField.text ?: @"") forKey:kXPPSUserKey];
    [defaults setObject:(self.passwordField.text ?: @"") forKey:kXPPSPasswordKey];
    [defaults setObject:(self.directoryField.text ?: @"") forKey:kXPPSDirectoryKey];
    [defaults synchronize];
    [self.view endEditing:YES];
    self.statusLabel.text = @"已儲存。";
}

- (void)uploadAllTapped {
    NSURL *directory = XPPSRemoteDirectoryURL();
    if (!directory) {
        self.statusLabel.text = @"請先填伺服器位址並按「儲存設定」。";
        return;
    }
    NSArray<NSString *> *names = XPPSLocalImageNames();
    if (names.count == 0) {
        self.statusLabel.text = @"本機沒有可上傳的圖片。";
        return;
    }
    self.statusLabel.text = [NSString stringWithFormat:@"檢查遠端已有檔案（本機 %lu 張）…", (unsigned long)names.count];
    __weak typeof(self) weakSelf = self;
    NSURL *remoteDirectory = directory;
    // 增量上傳：先列出遠端檔名，只送缺少的
    [self ensureRemoteDirectory:remoteDirectory completion:^{
        XPPSFetchRemoteFileInfo(^(NSDictionary<NSString *, NSNumber *> *remoteInfo, NSString *errorMessage) {
            if (errorMessage.length > 0) {
                weakSelf.statusLabel.text =
                    [NSString stringWithFormat:@"讀取遠端清單失敗：%@", errorMessage];
                return;
            }
            NSMutableArray<NSString *> *pending = [NSMutableArray array];
            for (NSString *name in names) {
                NSNumber *remoteSize = remoteInfo[name];
                NSString *localPath = [XPPSImagesDirectory() stringByAppendingPathComponent:name];
                unsigned long long localSize =
                    [[[NSFileManager defaultManager] attributesOfItemAtPath:localPath error:NULL] fileSize];
                // 智慧增量：遠端不存在或大小不同才重傳
                if (remoteSize == nil || remoteSize.unsignedLongLongValue != localSize) {
                    [pending addObject:name];
                }
            }
            if (pending.count == 0) {
                weakSelf.statusLabel.text =
                    [NSString stringWithFormat:@"已是最新：%lu 張全部存在於遠端", (unsigned long)names.count];
                return;
            }
            weakSelf.statusLabel.text =
                [NSString stringWithFormat:@"增量上傳 %lu 張（略過 %lu 張已存在）…",
                                           (unsigned long)pending.count,
                                           (unsigned long)(names.count - pending.count)];
            [weakSelf uploadNames:pending index:0 failures:0 directory:remoteDirectory];
        });
    }];
}

- (void)ensureRemoteDirectory:(NSURL *)directory completion:(void (^)(void))completion {
    // 已存在時多數伺服器回 405，忽略即可
    NSMutableURLRequest *mkcol = XPPSRequest(directory, @"MKCOL");
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:mkcol
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            if (completion) {
                dispatch_async(dispatch_get_main_queue(), completion);
            }
        }];
    [task resume];
}

- (void)uploadNames:(NSArray<NSString *> *)names
              index:(NSUInteger)index
           failures:(NSUInteger)failures
          directory:(NSURL *)directory {
    if (index >= names.count) {
        self.statusLabel.text = [NSString stringWithFormat:@"上傳結束：成功 %lu／失敗 %lu",
                                 (unsigned long)(names.count - failures), (unsigned long)failures];
        return;
    }
    NSString *name = names[index];
    NSString *path = [XPPSImagesDirectory() stringByAppendingPathComponent:name];
    NSData *payload = [NSData dataWithContentsOfFile:path];
    if (payload.length == 0) {
        [self uploadNames:names index:index + 1 failures:failures + 1 directory:directory];
        return;
    }

    NSString *encodedName = [name stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]];
    NSString *base = directory.absoluteString;
    if (![base hasSuffix:@"/"]) {
        base = [base stringByAppendingString:@"/"];
    }
    NSURL *target = [NSURL URLWithString:[base stringByAppendingString:(encodedName ?: name)]];
    if (!target) {
        [self uploadNames:names index:index + 1 failures:failures + 1 directory:directory];
        return;
    }

    self.statusLabel.text = [NSString stringWithFormat:@"上傳中 %lu/%lu…",
                             (unsigned long)(index + 1), (unsigned long)names.count];
    NSMutableURLRequest *request = XPPSRequest(target, @"PUT");
    [request setValue:@"application/octet-stream" forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = payload;

    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]]
                ? ((NSHTTPURLResponse *)response).statusCode : 0;
            BOOL ok = (error == nil && status >= 200 && status < 300);
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf uploadNames:names
                                index:index + 1
                             failures:(ok ? failures : failures + 1)
                            directory:directory];
            });
        }];
    [task resume];
}

@end

#pragma mark - WebDAV 相簿

@interface XPPSRemoteAlbumViewController : UITableViewController
@property (nonatomic, copy) NSArray<NSString *> *entries;
@end

@implementation XPPSRemoteAlbumViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStylePlain];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"WebDAV 相簿";
    self.entries = @[];
    self.tableView.tableFooterView = [[UIView alloc] init];
    self.tableView.rowHeight = 48.0;
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                      target:self
                                                      action:@selector(reload)];
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(doneTapped)];
    [self reload];
}

- (void)doneTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)reload {
    NSURL *directory = XPPSRemoteDirectoryURL();
    if (!directory) {
        XPPSShowAlert(self, @"尚未設定 WebDAV", @"請先在「WebDAV 上傳備份設定」填寫伺服器並儲存。");
        return;
    }

    NSMutableURLRequest *request = XPPSRequest(directory, @"PROPFIND");
    [request setValue:@"1" forHTTPHeaderField:@"Depth"];
    [request setValue:@"application/xml; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
    NSString *body = @"<?xml version=\"1.0\" encoding=\"utf-8\"?>"
                      "<d:propfind xmlns:d=\"DAV:\"><d:prop>"
                      "<d:resourcetype/><d:getcontentlength/>"
                      "</d:prop></d:propfind>";
    request.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];

    NSURL *base = [NSURL URLWithString:XPPSDefaultsString(kXPPSServerKey, @"")];
    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]]
                ? ((NSHTTPURLResponse *)response).statusCode : 0;
            if (error || data.length == 0) {
                NSString *message = error.localizedDescription
                    ?: [NSString stringWithFormat:@"伺服器回應 %ld", (long)status];
                XPPSShowAlert(weakSelf, @"讀取失敗", message);
                return;
            }

            NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
            NSMutableArray<NSString *> *found = [NSMutableArray array];
            NSRegularExpression *regex =
                [NSRegularExpression regularExpressionWithPattern:@"<[A-Za-z0-9]*:?href>([^<]+)</[A-Za-z0-9]*:?href>"
                                                          options:0
                                                            error:NULL];
            [regex enumerateMatchesInString:text
                                    options:0
                                      range:NSMakeRange(0, text.length)
                                 usingBlock:^(NSTextCheckingResult *result, NSMatchingFlags flags, BOOL *stop) {
                if (result.numberOfRanges < 2) {
                    return;
                }
                NSString *href = [text substringWithRange:[result rangeAtIndex:1]];
                if ([href hasSuffix:@"/"]) {
                    return;
                }
                NSString *last = [href lastPathComponent];
                NSString *decoded = [last stringByRemovingPercentEncoding] ?: last;
                if (!XPPSIsImageName(decoded)) {
                    return;
                }
                NSURL *absolute = [NSURL URLWithString:href relativeToURL:base];
                if (absolute.absoluteString.length > 0) {
                    [found addObject:absolute.absoluteString];
                }
            }];

            dispatch_async(dispatch_get_main_queue(), ^{
                weakSelf.entries = found;
                [weakSelf.tableView reloadData];
            });
        }];
    [task resume];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.entries.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const identifier = @"XPPSRemoteCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:identifier];
    }
    NSString *urlString = self.entries[(NSUInteger)indexPath.row];
    NSString *name = [urlString lastPathComponent];
    cell.textLabel.font = [UIFont systemFontOfSize:13.0];
    cell.textLabel.text = [name stringByRemovingPercentEncoding] ?: name;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSURL *url = [NSURL URLWithString:self.entries[(NSUInteger)indexPath.row]];
    if (!url) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:XPPSRequest(url, @"GET")
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            UIImage *image = data.length > 0 ? [UIImage imageWithData:data] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!image) {
                    XPPSShowAlert(weakSelf, @"下載失敗", error.localizedDescription ?: @"無法解析為圖片");
                    return;
                }
                XPPSPreviewViewController *preview = [[XPPSPreviewViewController alloc] init];
                preview.image = image;
                preview.modalPresentationStyle = UIModalPresentationFullScreen;
                [weakSelf presentViewController:preview animated:YES completion:nil];
            });
        }];
    [task resume];
}

@end

#pragma mark - 選單入口

void XPPSPresentMenuFrom(UIViewController *presenter) {
    XPPSPresentMenuFromWithAll(presenter, nil, nil, nil);
}

void XPPSPresentMenuFromWithClear(UIViewController *presenter, void (^onClear)(void)) {
    XPPSPresentMenuFromWithAll(presenter, nil, nil, onClear);
}

void XPPSPresentMenuFromWithActions(UIViewController *presenter, void (^onUpload)(void), void (^onClear)(void)) {
    XPPSPresentMenuFromWithAll(presenter, onUpload, nil, onClear);
}

void XPPSPresentMenuFromWithAll(UIViewController *presenter, void (^onUpload)(void), void (^onDelete)(BOOL remote), void (^onClear)(void)) {
    XPPSPresentMenuFromWithSecurity(presenter, onUpload, onDelete, nil, onClear);
}

void XPPSPresentMenuFromWithSecurity(UIViewController *presenter, void (^onUpload)(void), void (^onDelete)(BOOL remote), void (^onSecurity)(void), void (^onClear)(void)) {
    if (!presenter) {
        return;
    }
    __weak UIViewController *weakPresenter = presenter;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"私密空間選單"
                                                                  message:nil
                                                           preferredStyle:UIAlertControllerStyleActionSheet];

    [sheet addAction:[UIAlertAction actionWithTitle:@"私密相簿"
                                             style:UIAlertActionStyleDefault
                                           handler:^(UIAlertAction *action) {
        XPPSAlbumViewController *album = [[XPPSAlbumViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:album];
        nav.modalPresentationStyle = UIModalPresentationFullScreen;
        [weakPresenter presentViewController:nav animated:YES completion:nil];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"WebDAV 上傳備份設定"
                                             style:UIAlertActionStyleDefault
                                           handler:^(UIAlertAction *action) {
        XPPSWebDAVSettingsViewController *settings = [[XPPSWebDAVSettingsViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:settings];
        nav.modalPresentationStyle = UIModalPresentationFullScreen;
        [weakPresenter presentViewController:nav animated:YES completion:nil];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"WebDAV 相簿"
                                             style:UIAlertActionStyleDefault
                                           handler:^(UIAlertAction *action) {
        XPPSRemoteGalleryViewController *album = [[XPPSRemoteGalleryViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:album];
        nav.modalPresentationStyle = UIModalPresentationFullScreen;
        [weakPresenter presentViewController:nav animated:YES completion:nil];
    }]];

    if (onSecurity) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"修改密碼／手勢"
                                                 style:UIAlertActionStyleDefault
                                               handler:^(UIAlertAction *action) {
            onSecurity();
        }]];
    }

    if (onUpload) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"增量上傳"
                                                 style:UIAlertActionStyleDefault
                                               handler:^(UIAlertAction *action) {
            onUpload();
        }]];
    }

    // 刪除入口已從選單移除；本機刪除仍可在「私密相簿」多選裡使用

    if (onClear) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"清除資料"
                                                 style:UIAlertActionStyleDestructive
                                               handler:^(UIAlertAction *action) {
            onClear();
        }]];
    }

    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];

    if (sheet.popoverPresentationController) {
        sheet.popoverPresentationController.sourceView = presenter.view;
        sheet.popoverPresentationController.sourceRect =
            CGRectMake(CGRectGetMidX(presenter.view.bounds), CGRectGetMidY(presenter.view.bounds), 1.0, 1.0);
        sheet.popoverPresentationController.permittedArrowDirections = 0;
    }

    [presenter presentViewController:sheet animated:YES completion:nil];
}

#pragma mark - 「上傳」動作：增量上傳本機圖片

static void XPPSUploadQueue(NSArray<NSString *> *names,
                            NSUInteger index,
                            NSUInteger success,
                            NSUInteger failure,
                            void (^completion)(NSString *summary)) {
    if (index >= names.count) {
        if (completion) {
            completion([NSString stringWithFormat:@"上傳完成：成功 %lu／失敗 %lu",
                        (unsigned long)success, (unsigned long)failure]);
        }
        return;
    }
    NSString *name = names[index];
    XPPSUploadFileToWebDAV(name, ^(BOOL ok, NSString *message) {
        XPPSUploadQueue(names, index + 1, success + (ok ? 1 : 0), failure + (ok ? 0 : 1), completion);
    });
}

void XPPSUploadAllLocalFilesToWebDAV(void (^completion)(NSString *summary)) {
    void (^finish)(NSString *) = ^(NSString *summary) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(summary);
            }
        });
    };

    if (!XPPSWebDAVConfigured()) {
        finish(@"尚未設定 WebDAV 伺服器");
        return;
    }
    NSArray<NSString *> *names = XPPSLocalImageNames();
    if (names.count == 0) {
        finish(@"本機沒有可上傳的圖片");
        return;
    }
    NSURL *directory = XPPSRemoteDirectoryURL();
    if (!directory) {
        finish(@"遠端目錄設定無效");
        return;
    }

    NSMutableURLRequest *mkcol = XPPSRequest(directory, @"MKCOL");
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:mkcol
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            XPPSFetchRemoteFileInfo(^(NSDictionary<NSString *, NSNumber *> *remoteInfo, NSString *errorMessage) {
                if (errorMessage.length > 0) {
                    finish([NSString stringWithFormat:@"讀取遠端清單失敗：%@", errorMessage]);
                    return;
                }
                NSMutableArray<NSString *> *pending = [NSMutableArray array];
                for (NSString *name in names) {
                    NSNumber *remoteSize = remoteInfo[name];
                    NSString *localPath = [XPPSImagesDirectory() stringByAppendingPathComponent:name];
                    unsigned long long localSize =
                        [[[NSFileManager defaultManager] attributesOfItemAtPath:localPath error:NULL] fileSize];
                    // 智慧增量：遠端不存在或大小不同才重傳
                    if (remoteSize == nil || remoteSize.unsignedLongLongValue != localSize) {
                        [pending addObject:name];
                    }
                }
                if (pending.count == 0) {
                    finish([NSString stringWithFormat:@"已是最新：%lu 張全部存在於遠端",
                            (unsigned long)names.count]);
                    return;
                }
                XPPSUploadQueue(pending, 0, 0, 0, completion);
            });
        }];
    [task resume];
}

void XPPSDeleteAllLocalFilesFrom(UIViewController *presenter,
                                 void (^progress)(NSUInteger done, NSUInteger total),
                                 void (^completion)(NSString *summary)) {
    NSArray<NSString *> *names = XPPSLocalImageNames();
    if (names.count == 0) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@"相簿內沒有檔案");
            });
        }
        return;
    }

    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"刪除本機"
                                           message:[NSString stringWithFormat:@"確定刪除 %lu 個檔案？此動作無法復原，雲端備份不受影響。",
                                                    (unsigned long)names.count]
                                    preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"刪除"
                                             style:UIAlertActionStyleDestructive
                                           handler:^(UIAlertAction *action) {
        NSString *directory = XPPSImagesDirectory();
        NSFileManager *manager = [NSFileManager defaultManager];
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
            NSUInteger removed = 0;
            NSUInteger index = 0;
            for (NSString *name in names) {
                NSString *path = [directory stringByAppendingPathComponent:name];
                if ([manager removeItemAtPath:path error:NULL]) {
                    removed += 1;
                }
                index += 1;
                if (progress) {
                    NSUInteger done = index;
                    NSUInteger total = names.count;
                    dispatch_async(dispatch_get_main_queue(), ^{
                        progress(done, total);
                    });
                }
            }
            // 記錄同步清除，避免之後同名檔案被誤判為已上傳
            XPPSUnmarkFilesUploaded(names);
            if (completion) {
                NSString *summary = [NSString stringWithFormat:@"已刪除 %lu 個檔案", (unsigned long)removed];
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(summary);
                });
            }
        });
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];

    dispatch_async(dispatch_get_main_queue(), ^{
        if (presenter) {
            [presenter presentViewController:alert animated:YES completion:nil];
        }
    });
}

static NSURL *XPPSRemoteFileURL(NSString *fileName) {
    NSURL *directory = XPPSRemoteDirectoryURL();
    if (!directory || fileName.length == 0) {
        return nil;
    }
    NSString *encoded = [fileName stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]] ?: fileName;
    NSString *base = directory.absoluteString;
    if (![base hasSuffix:@"/"]) {
        base = [base stringByAppendingString:@"/"];
    }
    return [NSURL URLWithString:[base stringByAppendingString:encoded]];
}

static void XPPSDeleteRemoteQueue(NSArray<NSString *> *names,
                                  NSUInteger index,
                                  NSUInteger success,
                                  NSUInteger failure,
                                  void (^progress)(NSUInteger done, NSUInteger total),
                                  void (^completion)(NSString *summary)) {
    if (index >= names.count) {
        if (completion) {
            completion([NSString stringWithFormat:@"雲端刪除完成：成功 %lu／失敗 %lu",
                        (unsigned long)success, (unsigned long)failure]);
        }
        return;
    }

    NSURL *url = XPPSRemoteFileURL(names[index]);
    if (!url) {
        XPPSDeleteRemoteQueue(names, index + 1, success, failure + 1, progress, completion);
        return;
    }

    NSMutableURLRequest *request = XPPSRequest(url, @"DELETE");
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSInteger code = [response isKindOfClass:[NSHTTPURLResponse class]]
                ? ((NSHTTPURLResponse *)response).statusCode : 0;
            BOOL ok = (error == nil && code >= 200 && code < 300);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (progress) {
                    progress(index + 1, names.count);
                }
                XPPSDeleteRemoteQueue(names, index + 1,
                                      success + (ok ? 1 : 0),
                                      failure + (ok ? 0 : 1),
                                      progress, completion);
            });
        }];
    [task resume];
}

NSURL *XPPSWebDAVDirectoryURL(void) {
    return XPPSRemoteDirectoryURL();
}

NSString *XPPSWebDAVAuthorizationHeader(void) {
    return XPPSAuthHeader();
}

void XPPSDeleteAllRemoteFilesFrom(UIViewController *presenter,
                                  void (^progress)(NSUInteger done, NSUInteger total),
                                  void (^completion)(NSString *summary)) {
    if (!XPPSWebDAVConfigured()) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@"尚未設定 WebDAV 伺服器");
            });
        }
        return;
    }

    XPPSFetchRemoteFileNames(^(NSSet<NSString *> *remoteNames, NSString *errorMessage) {
        if (errorMessage.length > 0) {
            if (completion) {
                completion([NSString stringWithFormat:@"讀取遠端清單失敗：%@", errorMessage]);
            }
            return;
        }
        NSArray<NSString *> *names = remoteNames.allObjects;
        if (names.count == 0) {
            if (completion) {
                completion(@"雲端沒有檔案");
            }
            return;
        }

        UIAlertController *alert =
            [UIAlertController alertControllerWithTitle:@"雲端移除"
                                               message:[NSString stringWithFormat:@"確定刪除遠端 %lu 個檔案？此動作無法復原。",
                                                        (unsigned long)names.count]
                                        preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"刪除"
                                                 style:UIAlertActionStyleDestructive
                                               handler:^(UIAlertAction *action) {
            XPPSDeleteRemoteQueue(names, 0, 0, 0, progress, completion);
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];

        if (presenter) {
            [presenter presentViewController:alert animated:YES completion:nil];
        }
    });
}

#pragma mark - 對外共用：WebDAV 狀態／遠端清單／單張上傳

BOOL XPPSWebDAVConfigured(void) {
    NSString *server = XPPSDefaultsString(kXPPSServerKey, @"");
    return server.length > 0;
}

void XPPSFetchRemoteFileInfo(void (^completion)(NSDictionary<NSString *, NSNumber *> *nameToSize,
                                               NSString *errorMessage)) {
    void (^finish)(NSDictionary *, NSString *) = ^(NSDictionary *map, NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(map ?: @{}, message);
            }
        });
    };

    NSURL *directory = XPPSRemoteDirectoryURL();
    if (!directory) {
        finish(@{}, @"尚未設定 WebDAV 伺服器");
        return;
    }

    NSMutableURLRequest *request = XPPSRequest(directory, @"PROPFIND");
    [request setValue:@"1" forHTTPHeaderField:@"Depth"];
    [request setValue:@"application/xml; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
    NSString *body = @"<?xml version=\"1.0\" encoding=\"utf-8\"?>"
                      "<d:propfind xmlns:d=\"DAV:\"><d:prop><d:getcontentlength/><d:resourcetype/></d:prop></d:propfind>";
    request.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];

    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]]
                ? ((NSHTTPURLResponse *)response).statusCode : 0;
            if (error) {
                finish(@{}, error.localizedDescription ?: @"連線失敗");
                return;
            }
            if (status == 401) {
                finish(@{}, @"認證失敗（401）");
                return;
            }
            if (status < 200 || status >= 300 || data.length == 0) {
                finish(@{}, [NSString stringWithFormat:@"伺服器回應 %ld", (long)status]);
                return;
            }

            NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
            NSMutableDictionary<NSString *, NSNumber *> *map = [NSMutableDictionary dictionary];
            NSRegularExpression *blockRegex = [NSRegularExpression
                regularExpressionWithPattern:@"<[A-Za-z0-9]*:?response[\\s\\S]*?</[A-Za-z0-9]*:?response>"
                                     options:0
                                       error:NULL];
            NSRegularExpression *hrefRegex = [NSRegularExpression
                regularExpressionWithPattern:@"<[A-Za-z0-9]*:?href>([^<]+)</[A-Za-z0-9]*:?href>"
                                     options:0
                                       error:NULL];
            NSRegularExpression *sizeRegex = [NSRegularExpression
                regularExpressionWithPattern:@"<[A-Za-z0-9]*:?getcontentlength>([0-9]+)</[A-Za-z0-9]*:?getcontentlength>"
                                     options:0
                                       error:NULL];

            [blockRegex enumerateMatchesInString:text
                                        options:0
                                          range:NSMakeRange(0, text.length)
                                     usingBlock:^(NSTextCheckingResult *result, NSMatchingFlags flags, BOOL *stop) {
                NSString *block = [text substringWithRange:result.range];
                NSTextCheckingResult *hrefMatch = [hrefRegex firstMatchInString:block
                                                                        options:0
                                                                          range:NSMakeRange(0, block.length)];
                if (!hrefMatch || hrefMatch.numberOfRanges < 2) {
                    return;
                }
                NSString *href = [block substringWithRange:[hrefMatch rangeAtIndex:1]];
                if ([href hasSuffix:@"/"]) {
                    return;
                }
                NSString *last = href.lastPathComponent;
                NSString *decoded = [last stringByRemovingPercentEncoding] ?: last;
                if (decoded.length == 0) {
                    return;
                }
                unsigned long long size = 0;
                NSTextCheckingResult *sizeMatch = [sizeRegex firstMatchInString:block
                                                                        options:0
                                                                          range:NSMakeRange(0, block.length)];
                if (sizeMatch && sizeMatch.numberOfRanges >= 2) {
                    size = [[block substringWithRange:[sizeMatch rangeAtIndex:1]] longLongValue];
                }
                map[decoded] = @(size);
            }];

            finish(map, nil);
        }];
    [task resume];
}

void XPPSFetchRemoteFileNames(void (^completion)(NSSet<NSString *> *names, NSString *errorMessage)) {
    if (!completion) {
        return;
    }
    NSURL *directory = XPPSRemoteDirectoryURL();
    if (!directory) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion([NSSet set], @"尚未設定 WebDAV 伺服器");
        });
        return;
    }

    NSMutableURLRequest *request = XPPSRequest(directory, @"PROPFIND");
    [request setValue:@"1" forHTTPHeaderField:@"Depth"];
    [request setValue:@"application/xml; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
    NSString *body = @"<?xml version=\"1.0\" encoding=\"utf-8\"?>"
                      "<d:propfind xmlns:d=\"DAV:\"><d:prop><d:resourcetype/></d:prop></d:propfind>";
    request.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];

    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSString *failure = nil;
            NSMutableSet<NSString *> *names = [NSMutableSet set];
            NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]]
                ? ((NSHTTPURLResponse *)response).statusCode : 0;
            if (error) {
                failure = error.localizedDescription ?: @"連線失敗";
            } else if (status == 401) {
                failure = @"認証失敗（401）";
            } else if (status < 200 || status >= 300) {
                failure = [NSString stringWithFormat:@"伺服器回應 %ld", (long)status];
            } else if (data.length == 0) {
                failure = @"回應為空";
            } else {
                NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
                NSRegularExpression *regex = [NSRegularExpression
                    regularExpressionWithPattern:@"<(?:[A-Za-z0-9]+:)?href>([^<]+)</(?:[A-Za-z0-9]+:)?href>"
                                         options:0
                                           error:NULL];
                [regex enumerateMatchesInString:text
                                        options:0
                                          range:NSMakeRange(0, text.length)
                                     usingBlock:^(NSTextCheckingResult *result,
                                                  NSMatchingFlags flags,
                                                  BOOL *stop) {
                    if (result.numberOfRanges < 2) {
                        return;
                    }
                    NSString *href = [text substringWithRange:[result rangeAtIndex:1]];
                    if ([href hasSuffix:@"/"]) {
                        return;
                    }
                    NSString *last = href.lastPathComponent;
                    NSString *decoded = [last stringByRemovingPercentEncoding] ?: last;
                    if (decoded.length > 0) {
                        [names addObject:decoded];
                    }
                }];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(names, failure);
            });
        }];
    [task resume];
}

void XPPSUploadFileToWebDAV(NSString *fileName, void (^completion)(BOOL success, NSString *message)) {
    void (^finish)(BOOL, NSString *) = ^(BOOL success, NSString *message) {
        if (success) {
            XPPSMarkFileUploaded(fileName);
            if ([XPPSSettings shared].deleteAfterUpload) {
                // 上傳成功後刪除本機檔（對齊參考實作的 deleteAfterUpload）
                NSString *storedPath = [XPPSImagesDirectory() stringByAppendingPathComponent:fileName];
                [[NSFileManager defaultManager] removeItemAtPath:storedPath error:NULL];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(success, message);
            }
        });
    };

    if (fileName.length == 0) {
        finish(NO, @"檔名為空");
        return;
    }
    NSURL *directory = XPPSRemoteDirectoryURL();
    if (!directory) {
        finish(NO, @"尚未設定 WebDAV");
        return;
    }
    NSString *path = [XPPSImagesDirectory() stringByAppendingPathComponent:fileName];
    NSData *payload = [NSData dataWithContentsOfFile:path];
    if (payload.length == 0) {
        finish(NO, @"讀取本機檔案失敗");
        return;
    }

    NSString *encoded = [fileName stringByAddingPercentEncodingWithAllowedCharacters:
                            [NSCharacterSet URLPathAllowedCharacterSet]] ?: fileName;
    NSString *base = directory.absoluteString;
    if (![base hasSuffix:@"/"]) {
        base = [base stringByAppendingString:@"/"];
    }
    NSURL *target = [NSURL URLWithString:[base stringByAppendingString:encoded]];
    if (!target) {
        finish(NO, @"遠端 URL 無效");
        return;
    }

    // 先確保目錄存在（已存在時多數伺服器回 405，忽略）
    NSMutableURLRequest *mkcol = XPPSRequest(directory, @"MKCOL");
    NSURLSessionDataTask *mkcolTask = [[NSURLSession sharedSession] dataTaskWithRequest:mkcol
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSMutableURLRequest *request = XPPSRequest(target, @"PUT");
            [request setValue:@"application/octet-stream" forHTTPHeaderField:@"Content-Type"];
            request.HTTPBody = payload;
            NSURLSessionDataTask *putTask = [[NSURLSession sharedSession] dataTaskWithRequest:request
                completionHandler:^(NSData *putData, NSURLResponse *putResponse, NSError *putError) {
                    NSInteger status = [putResponse isKindOfClass:[NSHTTPURLResponse class]]
                        ? ((NSHTTPURLResponse *)putResponse).statusCode : 0;
                    if (putError) {
                        finish(NO, putError.localizedDescription ?: @"上傳失敗");
                    } else if (status >= 200 && status < 300) {
                        finish(YES, nil);
                    } else {
                        finish(NO, [NSString stringWithFormat:@"伺服器回應 %ld", (long)status]);
                    }
                }];
            [putTask resume];
        }];
    [mkcolTask resume];
}
