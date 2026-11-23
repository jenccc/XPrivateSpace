//
//  IGPSMenu.m
//  私密空間左下懸浮選單：私密相簿 / WebDAV 上傳備份設定 / WebDAV 相簿
//
//  注意：本機編譯環境沒有 WebDAV 類的第三方庫，全部用 Foundation 的
//  NSURLSession + 自備 Basic Auth 實作，只用 PUT / MKCOL / PROPFIND 三個方法。
//

#import "IGPSMenu.h"
#import "IGPSAlbum.h"
#import "IGPSRemoteAlbum.h"

#pragma mark - 偏好設定鍵

static NSString *const kIGPSServerKey = @"IGPS.webdav.server";
static NSString *const kIGPSUserKey = @"IGPS.webdav.user";
static NSString *const kIGPSPasswordKey = @"IGPS.webdav.password";
static NSString *const kIGPSDirectoryKey = @"IGPS.webdav.directory";
static NSString *const kIGPSFolderNameKey = @"IGPS.local.folderName";
static NSString *const kIGPSAutoMonthKey = @"IGPS.local.autoMonthFolder";
static NSString *const kIGPSScanAllKey = @"IGPS.local.scanAllFolders";
static NSString *const kIGPSAutoUploadModeKey = @"IGPS.autoUpload.mode";
static NSString *const kIGPSUploadOnNewKey = @"IGPS.autoUpload.onNewFile";
static NSString *const kIGPSDeleteAfterKey = @"IGPS.autoUpload.deleteAfter";
static NSString *const kIGPSRemotePathKey = @"IGPS.webdav.remotePath";
static NSString *const kIGPSShowDownloadOKKey = @"IGPS.toast.downloadSuccess";
static NSString *const kIGPSShowDownloadFailKey = @"IGPS.toast.downloadFailure";
static NSString *const kIGPSShowAutoUploadKey = @"IGPS.toast.autoUpload";

static NSString *IGPSDefaultsString(NSString *key, NSString *fallback) {
    NSString *value = [[NSUserDefaults standardUserDefaults] stringForKey:key];
    return value.length > 0 ? value : fallback;
}

#pragma mark - 行為設定（對齊 InstagramView 的設定模型）

@implementation IGPSSettings

+ (instancetype)shared {
    static IGPSSettings *settings = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        settings = [[IGPSSettings alloc] init];
    });
    return settings;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        _folderName = IGPSDefaultsString(kIGPSFolderNameKey, @"IG下載");
        _autoMonthFolder = [defaults boolForKey:kIGPSAutoMonthKey];
        _scanAllFolders = [defaults boolForKey:kIGPSScanAllKey];
        _autoUploadMode = [defaults objectForKey:kIGPSAutoUploadModeKey] != nil
            ? [defaults integerForKey:kIGPSAutoUploadModeKey] : 1;
        _uploadOnNewFile = [defaults objectForKey:kIGPSUploadOnNewKey] != nil
            ? [defaults boolForKey:kIGPSUploadOnNewKey] : YES;
        _deleteAfterUpload = [defaults boolForKey:kIGPSDeleteAfterKey];
        _remotePath = IGPSDefaultsString(kIGPSRemotePathKey, @"");
        _showDownloadSuccess = [defaults boolForKey:kIGPSShowDownloadOKKey];
        _showDownloadFailure = [defaults objectForKey:kIGPSShowDownloadFailKey] != nil
            ? [defaults boolForKey:kIGPSShowDownloadFailKey] : YES;
        _showAutoUpload = [defaults objectForKey:kIGPSShowAutoUploadKey] != nil
            ? [defaults boolForKey:kIGPSShowAutoUploadKey] : YES;
    }
    return self;
}

- (void)setFolderName:(NSString *)folderName {
    _folderName = [folderName copy] ?: @"";
    [[NSUserDefaults standardUserDefaults] setObject:_folderName forKey:kIGPSFolderNameKey];
}

- (void)setAutoMonthFolder:(BOOL)autoMonthFolder {
    _autoMonthFolder = autoMonthFolder;
    [[NSUserDefaults standardUserDefaults] setBool:autoMonthFolder forKey:kIGPSAutoMonthKey];
}

- (void)setScanAllFolders:(BOOL)scanAllFolders {
    _scanAllFolders = scanAllFolders;
    [[NSUserDefaults standardUserDefaults] setBool:scanAllFolders forKey:kIGPSScanAllKey];
}

- (void)setAutoUploadMode:(NSInteger)autoUploadMode {
    _autoUploadMode = autoUploadMode;
    [[NSUserDefaults standardUserDefaults] setInteger:autoUploadMode forKey:kIGPSAutoUploadModeKey];
}

- (void)setUploadOnNewFile:(BOOL)uploadOnNewFile {
    _uploadOnNewFile = uploadOnNewFile;
    [[NSUserDefaults standardUserDefaults] setBool:uploadOnNewFile forKey:kIGPSUploadOnNewKey];
}

- (void)setDeleteAfterUpload:(BOOL)deleteAfterUpload {
    _deleteAfterUpload = deleteAfterUpload;
    [[NSUserDefaults standardUserDefaults] setBool:deleteAfterUpload forKey:kIGPSDeleteAfterKey];
}

- (void)setRemotePath:(NSString *)remotePath {
    _remotePath = [remotePath copy] ?: @"";
    [[NSUserDefaults standardUserDefaults] setObject:_remotePath forKey:kIGPSRemotePathKey];
}

- (void)setShowDownloadSuccess:(BOOL)showDownloadSuccess {
    _showDownloadSuccess = showDownloadSuccess;
    [[NSUserDefaults standardUserDefaults] setBool:showDownloadSuccess forKey:kIGPSShowDownloadOKKey];
}

- (void)setShowDownloadFailure:(BOOL)showDownloadFailure {
    _showDownloadFailure = showDownloadFailure;
    [[NSUserDefaults standardUserDefaults] setBool:showDownloadFailure forKey:kIGPSShowDownloadFailKey];
}

- (void)setShowAutoUpload:(BOOL)showAutoUpload {
    _showAutoUpload = showAutoUpload;
    [[NSUserDefaults standardUserDefaults] setBool:showAutoUpload forKey:kIGPSShowAutoUploadKey];
}

- (NSString *)currentMonthFolderName {
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyy-MM";
    return [formatter stringFromDate:[NSDate date]];
}

@end

NSString *IGPSImagesDirectory(void) {
    NSArray<NSString *> *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    if (documents.count == 0) {
        return nil;
    }
    IGPSSettings *settings = [IGPSSettings shared];
    NSString *folder = settings.folderName.length > 0 ? settings.folderName : @"IG下載";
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

static NSArray<NSString *> *IGPSLocalImageNames(void) {
    NSString *directory = IGPSImagesDirectory();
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

static BOOL IGPSIsImageName(NSString *name) {
    static NSSet<NSString *> *allowed = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        allowed = [NSSet setWithObjects:@"jpg", @"jpeg", @"png", @"webp", @"gif", @"heic", @"heif", nil];
    });
    return [allowed containsObject:name.pathExtension.lowercaseString];
}

static NSString *IGPSAuthHeader(void) {
    NSString *user = IGPSDefaultsString(kIGPSUserKey, @"");
    if (user.length == 0) {
        return nil;
    }
    NSString *pair = [NSString stringWithFormat:@"%@:%@", user, IGPSDefaultsString(kIGPSPasswordKey, @"")];
    NSData *raw = [pair dataUsingEncoding:NSUTF8StringEncoding];
    return [@"Basic " stringByAppendingString:[raw base64EncodedStringWithOptions:0]];
}

static NSURL *IGPSRemoteDirectoryURL(void) {
    NSString *server = IGPSDefaultsString(kIGPSServerKey, @"");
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
    NSString *pathOverride = [IGPSSettings shared].remotePath;
    NSString *directory = pathOverride.length > 0
        ? pathOverride
        : IGPSDefaultsString(kIGPSDirectoryKey, @"/IGPrivateSpace");
    if (![directory hasPrefix:@"/"]) {
        directory = [@"/" stringByAppendingString:directory];
    }
    return [NSURL URLWithString:[base stringByAppendingString:directory]];
}

static NSMutableURLRequest *IGPSRequest(NSURL *url, NSString *method) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 30.0;
    request.HTTPMethod = method;
    NSString *auth = IGPSAuthHeader();
    if (auth) {
        [request setValue:auth forHTTPHeaderField:@"Authorization"];
    }
    return request;
}

static void IGPSShowAlert(UIViewController *presenter, NSString *title, NSString *message) {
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

static UITextField *IGPSMakeField(NSString *placeholder, BOOL secure) {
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

@interface IGPSPreviewViewController : UIViewController
@property (nonatomic, strong) UIImage *image;
@end

@implementation IGPSPreviewViewController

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

@interface IGPSLocalAlbumViewController : UITableViewController
@property (nonatomic, copy) NSArray<NSString *> *names;
@end

@implementation IGPSLocalAlbumViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStylePlain];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"私密相簿";
    self.names = IGPSLocalImageNames();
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
    return [IGPSImagesDirectory() stringByAppendingPathComponent:self.names[(NSUInteger)row]];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.names.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const identifier = @"IGPSLocalCell";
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
        IGPSShowAlert(self, @"無法開啟", @"檔案不存在或不是可顯示的圖片格式（例如 webp）");
        return;
    }
    IGPSPreviewViewController *preview = [[IGPSPreviewViewController alloc] init];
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
            strongSelf.names = IGPSLocalImageNames();
            [strongSelf.tableView reloadData];
            completion(YES);
        }];
    return [UISwipeActionsConfiguration configurationWithActions:@[ deleteAction ]];
}

@end

#pragma mark - WebDAV 上傳備份設定

@interface IGPSWebDAVSettingsViewController : UIViewController
@property (nonatomic, strong) UITextField *serverField;
@property (nonatomic, strong) UITextField *userField;
@property (nonatomic, strong) UITextField *passwordField;
@property (nonatomic, strong) UITextField *directoryField;
@property (nonatomic, strong) UILabel *statusLabel;
@end

@implementation IGPSWebDAVSettingsViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"WebDAV 備份設定";
    self.view.backgroundColor = [UIColor colorWithWhite:0.10 alpha:1.0];

    self.serverField = IGPSMakeField(@"https://example.com/dav", NO);
    self.userField = IGPSMakeField(@"帳號", NO);
    self.passwordField = IGPSMakeField(@"密碼", YES);
    self.directoryField = IGPSMakeField(@"/IGPrivateSpace", NO);

    self.serverField.text = IGPSDefaultsString(kIGPSServerKey, @"");
    self.userField.text = IGPSDefaultsString(kIGPSUserKey, @"");
    self.passwordField.text = IGPSDefaultsString(kIGPSPasswordKey, @"");
    self.directoryField.text = IGPSDefaultsString(kIGPSDirectoryKey, @"/IGPrivateSpace");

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
    [defaults setObject:(self.serverField.text ?: @"") forKey:kIGPSServerKey];
    [defaults setObject:(self.userField.text ?: @"") forKey:kIGPSUserKey];
    [defaults setObject:(self.passwordField.text ?: @"") forKey:kIGPSPasswordKey];
    [defaults setObject:(self.directoryField.text ?: @"") forKey:kIGPSDirectoryKey];
    [defaults synchronize];
    [self.view endEditing:YES];
    self.statusLabel.text = @"已儲存。";
}

- (void)uploadAllTapped {
    NSURL *directory = IGPSRemoteDirectoryURL();
    if (!directory) {
        self.statusLabel.text = @"請先填伺服器位址並按「儲存設定」。";
        return;
    }
    NSArray<NSString *> *names = IGPSLocalImageNames();
    if (names.count == 0) {
        self.statusLabel.text = @"本機沒有可上傳的圖片。";
        return;
    }
    self.statusLabel.text = [NSString stringWithFormat:@"檢查遠端已有檔案（本機 %lu 張）…", (unsigned long)names.count];
    __weak typeof(self) weakSelf = self;
    NSURL *remoteDirectory = directory;
    // 增量上傳：先列出遠端檔名，只送缺少的
    [self ensureRemoteDirectory:remoteDirectory completion:^{
        IGPSFetchRemoteFileInfo(^(NSDictionary<NSString *, NSNumber *> *remoteInfo, NSString *errorMessage) {
            if (errorMessage.length > 0) {
                weakSelf.statusLabel.text =
                    [NSString stringWithFormat:@"讀取遠端清單失敗：%@", errorMessage];
                return;
            }
            NSMutableArray<NSString *> *pending = [NSMutableArray array];
            for (NSString *name in names) {
                NSNumber *remoteSize = remoteInfo[name];
                NSString *localPath = [IGPSImagesDirectory() stringByAppendingPathComponent:name];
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
    NSMutableURLRequest *mkcol = IGPSRequest(directory, @"MKCOL");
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
    NSString *path = [IGPSImagesDirectory() stringByAppendingPathComponent:name];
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
    NSMutableURLRequest *request = IGPSRequest(target, @"PUT");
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

@interface IGPSRemoteAlbumViewController : UITableViewController
@property (nonatomic, copy) NSArray<NSString *> *entries;
@end

@implementation IGPSRemoteAlbumViewController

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
    NSURL *directory = IGPSRemoteDirectoryURL();
    if (!directory) {
        IGPSShowAlert(self, @"尚未設定 WebDAV", @"請先在「WebDAV 上傳備份設定」填寫伺服器並儲存。");
        return;
    }

    NSMutableURLRequest *request = IGPSRequest(directory, @"PROPFIND");
    [request setValue:@"1" forHTTPHeaderField:@"Depth"];
    [request setValue:@"application/xml; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
    NSString *body = @"<?xml version=\"1.0\" encoding=\"utf-8\"?>"
                      "<d:propfind xmlns:d=\"DAV:\"><d:prop>"
                      "<d:resourcetype/><d:getcontentlength/>"
                      "</d:prop></d:propfind>";
    request.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];

    NSURL *base = [NSURL URLWithString:IGPSDefaultsString(kIGPSServerKey, @"")];
    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]]
                ? ((NSHTTPURLResponse *)response).statusCode : 0;
            if (error || data.length == 0) {
                NSString *message = error.localizedDescription
                    ?: [NSString stringWithFormat:@"伺服器回應 %ld", (long)status];
                IGPSShowAlert(weakSelf, @"讀取失敗", message);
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
                if (!IGPSIsImageName(decoded)) {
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
    static NSString *const identifier = @"IGPSRemoteCell";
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
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:IGPSRequest(url, @"GET")
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            UIImage *image = data.length > 0 ? [UIImage imageWithData:data] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!image) {
                    IGPSShowAlert(weakSelf, @"下載失敗", error.localizedDescription ?: @"無法解析為圖片");
                    return;
                }
                IGPSPreviewViewController *preview = [[IGPSPreviewViewController alloc] init];
                preview.image = image;
                preview.modalPresentationStyle = UIModalPresentationFullScreen;
                [weakSelf presentViewController:preview animated:YES completion:nil];
            });
        }];
    [task resume];
}

@end

#pragma mark - 選單入口

void IGPSPresentMenuFrom(UIViewController *presenter) {
    IGPSPresentMenuFromWithAll(presenter, nil, nil, nil);
}

void IGPSPresentMenuFromWithClear(UIViewController *presenter, void (^onClear)(void)) {
    IGPSPresentMenuFromWithAll(presenter, nil, nil, onClear);
}

void IGPSPresentMenuFromWithActions(UIViewController *presenter, void (^onUpload)(void), void (^onClear)(void)) {
    IGPSPresentMenuFromWithAll(presenter, onUpload, nil, onClear);
}

void IGPSPresentMenuFromWithAll(UIViewController *presenter, void (^onUpload)(void), void (^onDelete)(BOOL remote), void (^onClear)(void)) {
    IGPSPresentMenuFromWithSecurity(presenter, onUpload, onDelete, nil, onClear);
}

void IGPSPresentMenuFromWithSecurity(UIViewController *presenter, void (^onUpload)(void), void (^onDelete)(BOOL remote), void (^onSecurity)(void), void (^onClear)(void)) {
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
        IGPSAlbumViewController *album = [[IGPSAlbumViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:album];
        nav.modalPresentationStyle = UIModalPresentationFullScreen;
        [weakPresenter presentViewController:nav animated:YES completion:nil];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"WebDAV 上傳備份設定"
                                             style:UIAlertActionStyleDefault
                                           handler:^(UIAlertAction *action) {
        IGPSWebDAVSettingsViewController *settings = [[IGPSWebDAVSettingsViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:settings];
        nav.modalPresentationStyle = UIModalPresentationFullScreen;
        [weakPresenter presentViewController:nav animated:YES completion:nil];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"WebDAV 相簿"
                                             style:UIAlertActionStyleDefault
                                           handler:^(UIAlertAction *action) {
        IGPSRemoteGalleryViewController *album = [[IGPSRemoteGalleryViewController alloc] init];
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

static void IGPSUploadQueue(NSArray<NSString *> *names,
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
    IGPSUploadFileToWebDAV(name, ^(BOOL ok, NSString *message) {
        IGPSUploadQueue(names, index + 1, success + (ok ? 1 : 0), failure + (ok ? 0 : 1), completion);
    });
}

void IGPSUploadAllLocalFilesToWebDAV(void (^completion)(NSString *summary)) {
    void (^finish)(NSString *) = ^(NSString *summary) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(summary);
            }
        });
    };

    if (!IGPSWebDAVConfigured()) {
        finish(@"尚未設定 WebDAV 伺服器");
        return;
    }
    NSArray<NSString *> *names = IGPSLocalImageNames();
    if (names.count == 0) {
        finish(@"本機沒有可上傳的圖片");
        return;
    }
    NSURL *directory = IGPSRemoteDirectoryURL();
    if (!directory) {
        finish(@"遠端目錄設定無效");
        return;
    }

    NSMutableURLRequest *mkcol = IGPSRequest(directory, @"MKCOL");
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:mkcol
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            IGPSFetchRemoteFileInfo(^(NSDictionary<NSString *, NSNumber *> *remoteInfo, NSString *errorMessage) {
                if (errorMessage.length > 0) {
                    finish([NSString stringWithFormat:@"讀取遠端清單失敗：%@", errorMessage]);
                    return;
                }
                NSMutableArray<NSString *> *pending = [NSMutableArray array];
                for (NSString *name in names) {
                    NSNumber *remoteSize = remoteInfo[name];
                    NSString *localPath = [IGPSImagesDirectory() stringByAppendingPathComponent:name];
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
                IGPSUploadQueue(pending, 0, 0, 0, completion);
            });
        }];
    [task resume];
}

void IGPSDeleteAllLocalFilesFrom(UIViewController *presenter,
                                 void (^progress)(NSUInteger done, NSUInteger total),
                                 void (^completion)(NSString *summary)) {
    NSArray<NSString *> *names = IGPSLocalImageNames();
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
        NSString *directory = IGPSImagesDirectory();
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
            IGPSUnmarkFilesUploaded(names);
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

static NSURL *IGPSRemoteFileURL(NSString *fileName) {
    NSURL *directory = IGPSRemoteDirectoryURL();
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

static void IGPSDeleteRemoteQueue(NSArray<NSString *> *names,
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

    NSURL *url = IGPSRemoteFileURL(names[index]);
    if (!url) {
        IGPSDeleteRemoteQueue(names, index + 1, success, failure + 1, progress, completion);
        return;
    }

    NSMutableURLRequest *request = IGPSRequest(url, @"DELETE");
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSInteger code = [response isKindOfClass:[NSHTTPURLResponse class]]
                ? ((NSHTTPURLResponse *)response).statusCode : 0;
            BOOL ok = (error == nil && code >= 200 && code < 300);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (progress) {
                    progress(index + 1, names.count);
                }
                IGPSDeleteRemoteQueue(names, index + 1,
                                      success + (ok ? 1 : 0),
                                      failure + (ok ? 0 : 1),
                                      progress, completion);
            });
        }];
    [task resume];
}

NSURL *IGPSWebDAVDirectoryURL(void) {
    return IGPSRemoteDirectoryURL();
}

NSString *IGPSWebDAVAuthorizationHeader(void) {
    return IGPSAuthHeader();
}

void IGPSDeleteAllRemoteFilesFrom(UIViewController *presenter,
                                  void (^progress)(NSUInteger done, NSUInteger total),
                                  void (^completion)(NSString *summary)) {
    if (!IGPSWebDAVConfigured()) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@"尚未設定 WebDAV 伺服器");
            });
        }
        return;
    }

    IGPSFetchRemoteFileNames(^(NSSet<NSString *> *remoteNames, NSString *errorMessage) {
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
            IGPSDeleteRemoteQueue(names, 0, 0, 0, progress, completion);
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];

        if (presenter) {
            [presenter presentViewController:alert animated:YES completion:nil];
        }
    });
}

#pragma mark - 對外共用：WebDAV 狀態／遠端清單／單張上傳

BOOL IGPSWebDAVConfigured(void) {
    NSString *server = IGPSDefaultsString(kIGPSServerKey, @"");
    return server.length > 0;
}

void IGPSFetchRemoteFileInfo(void (^completion)(NSDictionary<NSString *, NSNumber *> *nameToSize,
                                               NSString *errorMessage)) {
    void (^finish)(NSDictionary *, NSString *) = ^(NSDictionary *map, NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(map ?: @{}, message);
            }
        });
    };

    NSURL *directory = IGPSRemoteDirectoryURL();
    if (!directory) {
        finish(@{}, @"尚未設定 WebDAV 伺服器");
        return;
    }

    NSMutableURLRequest *request = IGPSRequest(directory, @"PROPFIND");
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

void IGPSFetchRemoteFileNames(void (^completion)(NSSet<NSString *> *names, NSString *errorMessage)) {
    if (!completion) {
        return;
    }
    NSURL *directory = IGPSRemoteDirectoryURL();
    if (!directory) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion([NSSet set], @"尚未設定 WebDAV 伺服器");
        });
        return;
    }

    NSMutableURLRequest *request = IGPSRequest(directory, @"PROPFIND");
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

void IGPSUploadFileToWebDAV(NSString *fileName, void (^completion)(BOOL success, NSString *message)) {
    void (^finish)(BOOL, NSString *) = ^(BOOL success, NSString *message) {
        if (success) {
            IGPSMarkFileUploaded(fileName);
            if ([IGPSSettings shared].deleteAfterUpload) {
                // 上傳成功後刪除本機檔（對齊參考實作的 deleteAfterUpload）
                NSString *storedPath = [IGPSImagesDirectory() stringByAppendingPathComponent:fileName];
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
    NSURL *directory = IGPSRemoteDirectoryURL();
    if (!directory) {
        finish(NO, @"尚未設定 WebDAV");
        return;
    }
    NSString *path = [IGPSImagesDirectory() stringByAppendingPathComponent:fileName];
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
    NSMutableURLRequest *mkcol = IGPSRequest(directory, @"MKCOL");
    NSURLSessionDataTask *mkcolTask = [[NSURLSession sharedSession] dataTaskWithRequest:mkcol
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSMutableURLRequest *request = IGPSRequest(target, @"PUT");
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
