//
//  XPPSAlbum.m
//  私密相簿：縮圖格狀檢視
//  對照 GalleryManager.swift / GalleryView 的設計：
//  ・3 欄縮圖格、新到舊排序
//  ・全部 / JPG / 影片 三段篩選
//  ・月份 chips（從相對路徑的 yyyy-MM 取出）
//  ・每格左上角顯示上傳狀態角標
//  ・點擊看大圖、長按刪除
//  影片只標示播放圖示，不做縮圖（避免引入 AVFoundation 依賴）
//

#import "XPPSAlbum.h"
#import "XPPSMenu.h"
#import "XPPSWrapPager.h"
#import "XPPSAlbumPager.h"

static NSString *const kXPPSAlbumCellID = @"XPPSAlbumCell";
static NSString *const kXPPSAlbumUploadedKey = @"XPPS.uploaded.files";

#pragma mark - 資料模型

@interface XPPSAlbumItem : NSObject
@property (nonatomic, copy) NSString *fileName;
@property (nonatomic, copy) NSString *relativePath;
@property (nonatomic, copy) NSString *fullPath;
@property (nonatomic, copy) NSString *monthKey;
@property (nonatomic, assign) BOOL isVideo;
@end

@implementation XPPSAlbumItem
@end

#pragma mark - 工具

void XPPSMarkFileUploaded(NSString *fileName) {
    if (fileName.length == 0) {
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSArray *current = [defaults arrayForKey:kXPPSAlbumUploadedKey];
    NSMutableArray *list = current ? [current mutableCopy] : [NSMutableArray array];
    if (![list containsObject:fileName]) {
        [list addObject:fileName];
        [defaults setObject:list forKey:kXPPSAlbumUploadedKey];
    }
}

void XPPSUnmarkFilesUploaded(NSArray<NSString *> *fileNames) {
    if (fileNames.count == 0) {
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSArray *current = [defaults arrayForKey:kXPPSAlbumUploadedKey];
    if (current.count == 0) {
        return;
    }
    NSMutableArray *list = [current mutableCopy];
    [list removeObjectsInArray:fileNames];
    [defaults setObject:list forKey:kXPPSAlbumUploadedKey];
}

static BOOL XPPSAlbumIsUploaded(NSString *fileName) {
    NSArray *list = [[NSUserDefaults standardUserDefaults] arrayForKey:kXPPSAlbumUploadedKey];
    return [list containsObject:fileName];
}

static NSArray<NSString *> *XPPSAlbumImageExtensions(void) {
    static NSArray<NSString *> *list = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        list = @[@"jpg", @"jpeg", @"png", @"webp", @"gif", @"heic", @"heif", @"bmp", @"tiff"];
    });
    return list;
}

static NSArray<NSString *> *XPPSAlbumVideoExtensions(void) {
    static NSArray<NSString *> *list = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        list = @[@"mp4", @"mov", @"m4v", @"avi", @"mkv", @"webm", @"ts"];
    });
    return list;
}

static NSRegularExpression *XPPSAlbumMonthRegex(void) {
    static NSRegularExpression *regex = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"^\\d{4}-\\d{2}$" options:0 error:NULL];
    });
    return regex;
}

static NSString *XPPSAlbumMonthKey(NSString *relativePath) {
    for (NSString *component in [relativePath componentsSeparatedByString:@"/"]) {
        if (component.length == 0) {
            continue;
        }
        NSRegularExpression *regex = XPPSAlbumMonthRegex();
        if ([regex firstMatchInString:component options:0 range:NSMakeRange(0, component.length)]) {
            return component;
        }
    }
    return nil;
}

// 縮圖：先讀完整圖再重繪（不引入 ImageIO，避免額外框架依賴）
static UIImage *XPPSAlbumThumbnail(NSString *path, CGFloat maxSide) {
    UIImage *source = [UIImage imageWithContentsOfFile:path];
    if (!source) {
        return nil;
    }
    CGSize size = source.size;
    if (size.width <= 0 || size.height <= 0) {
        return source;
    }
    CGFloat scale = MAX(maxSide / size.width, maxSide / size.height);
    CGSize target = CGSizeMake(MAX(size.width * scale, 1.0), MAX(size.height * scale, 1.0));
    UIGraphicsBeginImageContextWithOptions(target, NO, 1.0);
    [source drawInRect:CGRectMake(0, 0, target.width, target.height)];
    UIImage *result = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return result ?: source;
}

// 一次性把舊版落盤目錄（Documents/XPPrivateSpace/Images）搬到目前的資料夾設定，
// 避免相簿搬家後看不到舊圖。同名檔案會自動加 _1、_2 後綴。
static void XPPSAlbumMigrateLegacyFolder(void) {
    static BOOL migrated = NO;
    if (migrated) {
        return;
    }
    migrated = YES;

    NSArray<NSString *> *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    if (documents.count == 0) {
        return;
    }
    NSString *documentsRoot = documents.firstObject;
    NSString *legacyRoot = [documentsRoot stringByAppendingPathComponent:@"XPPrivateSpace"];
    NSString *legacy = [legacyRoot stringByAppendingPathComponent:@"Images"];

    NSFileManager *manager = [NSFileManager defaultManager];
    BOOL isDirectory = NO;
    if (![manager fileExistsAtPath:legacy isDirectory:&isDirectory] || !isDirectory) {
        return;
    }
    NSString *target = XPPSImagesDirectory();
    if (target.length == 0) {
        return;
    }

    for (NSString *name in [manager contentsOfDirectoryAtPath:legacy error:NULL]) {
        if ([name hasPrefix:@"."]) {
            continue;
        }
        NSString *source = [legacy stringByAppendingPathComponent:name];
        NSString *destination = [target stringByAppendingPathComponent:name];
        NSInteger counter = 1;
        while ([manager fileExistsAtPath:destination]) {
            NSString *ext = name.pathExtension;
            NSString *stem = [name stringByDeletingPathExtension];
            NSString *newName = ext.length > 0
                ? [NSString stringWithFormat:@"%@_%ld.%@", stem, (long)counter, ext]
                : [NSString stringWithFormat:@"%@_%ld", stem, (long)counter];
            destination = [target stringByAppendingPathComponent:newName];
            counter += 1;
        }
        [manager moveItemAtPath:source toPath:destination error:NULL];
    }

    if ([manager contentsOfDirectoryAtPath:legacy error:NULL].count == 0) {
        [manager removeItemAtPath:legacy error:NULL];
    }
    if ([manager contentsOfDirectoryAtPath:legacyRoot error:NULL].count == 0) {
        [manager removeItemAtPath:legacyRoot error:NULL];
    }
}

// 舊版預設下載資料夾（改名前的預設值）一次性搬到目前的資料夾設定；子資料夾（yyyy-MM）連內容一起搬
static void XPPSMigrateLegacyDownloadFolder(void) {
    static BOOL migrated = NO;
    if (migrated) {
        return;
    }
    migrated = YES;

    // 改名前的預設資料夾名；只供一次性搬移，不再作為新預設
    NSString *legacyName = @"IG下載";

    NSArray<NSString *> *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    if (documents.count == 0) {
        return;
    }
    NSFileManager *manager = [NSFileManager defaultManager];
    NSString *legacyDirectory = [[documents firstObject] stringByAppendingPathComponent:legacyName];

    BOOL isDirectory = NO;
    if (![manager fileExistsAtPath:legacyDirectory isDirectory:&isDirectory] || !isDirectory) {
        return;
    }
    // 使用者自己把資料夾名設成舊名，就不動它
    if ([[XPPSSettings shared].folderName isEqualToString:legacyName]) {
        return;
    }
    NSString *target = XPPSImagesDirectory();
    if (target.length == 0 || [target isEqualToString:legacyDirectory]) {
        return;
    }

    for (NSString *name in [manager contentsOfDirectoryAtPath:legacyDirectory error:NULL]) {
        if ([name hasPrefix:@"."]) {
            continue;
        }
        NSString *source = [legacyDirectory stringByAppendingPathComponent:name];
        NSString *destination = [target stringByAppendingPathComponent:name];
        NSInteger counter = 1;
        while ([manager fileExistsAtPath:destination]) {
            NSString *ext = name.pathExtension;
            NSString *stem = [name stringByDeletingPathExtension];
            NSString *newName = ext.length > 0
                ? [NSString stringWithFormat:@"%@_%ld.%@", stem, (long)counter, ext]
                : [NSString stringWithFormat:@"%@_%ld", stem, (long)counter];
            destination = [target stringByAppendingPathComponent:newName];
            counter += 1;
        }
        [manager moveItemAtPath:source toPath:destination error:NULL];
    }

    if ([manager contentsOfDirectoryAtPath:legacyDirectory error:NULL].count == 0) {
        [manager removeItemAtPath:legacyDirectory error:NULL];
    }
}

static NSArray<XPPSAlbumItem *> *XPPSAlbumScanItems(void) {
    XPPSAlbumMigrateLegacyFolder();
    XPPSMigrateLegacyDownloadFolder();
    NSString *root = XPPSImagesDirectory();
    if (root.length == 0) {
        return @[];
    }
    // scanAllFolders：改用 Documents 根目錄，涵蓋舊資料夾與自訂資料夾
    if ([XPPSSettings shared].scanAllFolders) {
        NSArray<NSString *> *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        if (documents.count > 0) {
            root = documents.firstObject;
        }
    }
    NSFileManager *manager = [NSFileManager defaultManager];
    NSMutableArray<XPPSAlbumItem *> *items = [NSMutableArray array];

    for (NSString *relative in [manager enumeratorAtPath:root]) {
        if ([relative.lastPathComponent hasPrefix:@"."]) {
            continue;
        }
        NSString *extension = relative.pathExtension.lowercaseString;
        BOOL isVideo = [XPPSAlbumVideoExtensions() containsObject:extension];
        if (!isVideo && ![XPPSAlbumImageExtensions() containsObject:extension]) {
            continue;
        }
        XPPSAlbumItem *item = [[XPPSAlbumItem alloc] init];
        item.fileName = relative.lastPathComponent;
        item.relativePath = relative;
        item.fullPath = [root stringByAppendingPathComponent:relative];
        item.monthKey = XPPSAlbumMonthKey(relative);
        item.isVideo = isVideo;
        [items addObject:item];
    }

    [items sortUsingComparator:^NSComparisonResult(XPPSAlbumItem *lhs, XPPSAlbumItem *rhs) {
        NSDictionary *leftAttrs = [manager attributesOfItemAtPath:lhs.fullPath error:NULL];
        NSDictionary *rightAttrs = [manager attributesOfItemAtPath:rhs.fullPath error:NULL];
        NSDate *leftDate = [leftAttrs objectForKey:NSFileModificationDate] ?: [NSDate distantPast];
        NSDate *rightDate = [rightAttrs objectForKey:NSFileModificationDate] ?: [NSDate distantPast];
        return [rightDate compare:leftDate];
    }];

    return items;
}

#pragma mark - 格狀單元

@interface XPPSAlbumCell : UICollectionViewCell
@property (nonatomic, strong) UIImageView *thumbView;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UILabel *videoLabel;
@property (nonatomic, copy) NSString *representedPath;
@end

@implementation XPPSAlbumCell

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.contentView.backgroundColor = [UIColor colorWithWhite:0.14 alpha:1.0];
        self.contentView.clipsToBounds = YES;

        _thumbView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _thumbView.contentMode = UIViewContentModeScaleAspectFill;
        _thumbView.clipsToBounds = YES;
        [self.contentView addSubview:_thumbView];

        _statusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _statusLabel.text = @"✓";
        _statusLabel.textAlignment = NSTextAlignmentCenter;
        _statusLabel.font = [UIFont boldSystemFontOfSize:11.0];
        _statusLabel.textColor = [UIColor whiteColor];
        _statusLabel.backgroundColor = [UIColor colorWithRed:0.16 green:0.62 blue:0.30 alpha:0.92];
        _statusLabel.layer.cornerRadius = 9.0;
        _statusLabel.clipsToBounds = YES;
        _statusLabel.hidden = YES;
        [self.contentView addSubview:_statusLabel];

        _videoLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _videoLabel.text = @"▶";
        _videoLabel.textAlignment = NSTextAlignmentCenter;
        _videoLabel.font = [UIFont boldSystemFontOfSize:11.0];
        _videoLabel.textColor = [UIColor whiteColor];
        _videoLabel.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.6];
        _videoLabel.layer.cornerRadius = 9.0;
        _videoLabel.clipsToBounds = YES;
        _videoLabel.hidden = YES;
        [self.contentView addSubview:_videoLabel];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.thumbView.frame = self.contentView.bounds;
    self.statusLabel.frame = CGRectMake(4.0, 4.0, 18.0, 18.0);
    self.videoLabel.frame = CGRectMake(CGRectGetMaxX(self.contentView.bounds) - 22.0,
                                       CGRectGetMaxY(self.contentView.bounds) - 22.0,
                                       18.0, 18.0);
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.thumbView.image = nil;
    self.representedPath = nil;
    self.statusLabel.hidden = YES;
    self.videoLabel.hidden = YES;
}

@end

#pragma mark - 大圖預覽

@interface XPPSAlbumPreviewController : UIViewController
@property (nonatomic, copy) NSString *path;
@end

@implementation XPPSAlbumPreviewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];

    UIImageView *imageView = [[UIImageView alloc] init];
    imageView.contentMode = UIViewContentModeScaleAspectFit;
    imageView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:imageView];

    UIActivityIndicatorView *spinner =
        [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    spinner.color = [UIColor whiteColor];
    spinner.translatesAutoresizingMaskIntoConstraints = NO;
    spinner.hidesWhenStopped = YES;
    [self.view addSubview:spinner];
    [spinner startAnimating];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [imageView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [imageView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [imageView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [imageView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [spinner.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [spinner.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
    ]];

    NSString *path = self.path;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        UIImage *image = [UIImage imageWithContentsOfFile:path];
        dispatch_async(dispatch_get_main_queue(), ^{
            [spinner stopAnimating];
            imageView.image = image;
        });
    });

    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissSelf)];
    [self.view addGestureRecognizer:tap];
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

#pragma mark - 相簿主畫面

@interface XPPSAlbumViewController () <UICollectionViewDataSource, UICollectionViewDelegate>

@property (nonatomic, strong) UICollectionView *collectionView;
@property (nonatomic, strong) UISegmentedControl *kindControl;
@property (nonatomic, strong) UIScrollView *monthScroll;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) NSArray<XPPSAlbumItem *> *allItems;
@property (nonatomic, strong) NSArray<XPPSAlbumItem *> *visibleItems;
@property (nonatomic, strong) NSArray *monthKeys;
@property (nonatomic, copy) NSString *selectedMonth;
@property (nonatomic, assign) NSInteger kindIndex;
@property (nonatomic, strong) NSCache<NSString *, UIImage *> *thumbCache;
@property (nonatomic, assign) BOOL selectionMode;
@property (nonatomic, strong) NSMutableSet<NSString *> *selectedPaths;
@property (nonatomic, strong) UIView *selectionBar;

@end

@implementation XPPSAlbumViewController

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // 相簿頁有自己的頂部列，隱藏外層導航欄避免上方多一條空白
    self.navigationController.navigationBarHidden = YES;
    // 深色背景要配淺色狀態列文字，否則頂部時間會看不見
    [self setNeedsStatusBarAppearanceUpdate];
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

- (BOOL)prefersStatusBarHidden {
    return NO;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.06 alpha:1.0];
    self.thumbCache = [[NSCache alloc] init];
    self.thumbCache.countLimit = 120;

    UIView *bar = [[UIView alloc] init];
    bar.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:bar];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"關閉" forState:UIControlStateNormal];
    [close addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    close.translatesAutoresizingMaskIntoConstraints = NO;
    [bar addSubview:close];

    UILabel *title = [[UILabel alloc] init];
    title.text = @"私密相簿";
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont boldSystemFontOfSize:15.0];
    title.textAlignment = NSTextAlignmentCenter;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    [bar addSubview:title];
    self.titleLabel = title;

    UISegmentedControl *kind = [[UISegmentedControl alloc] initWithItems:@[@"全部", @"JPG", @"影片"]];
    kind.selectedSegmentIndex = 0;
    [kind addTarget:self action:@selector(kindChanged:) forControlEvents:UIControlEventValueChanged];
    kind.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:kind];
    self.kindControl = kind;

    UIScrollView *monthScroll = [[UIScrollView alloc] init];
    monthScroll.showsHorizontalScrollIndicator = NO;
    monthScroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:monthScroll];
    self.monthScroll = monthScroll;

    UICollectionViewFlowLayout *layout = [[UICollectionViewFlowLayout alloc] init];
    CGFloat side = 2.0;
    CGFloat width = floor((UIScreen.mainScreen.bounds.size.width - side * 4.0) / 3.0);
    layout.itemSize = CGSizeMake(width, width);
    layout.minimumInteritemSpacing = side;
    layout.minimumLineSpacing = side;

    UICollectionView *collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero
                                                          collectionViewLayout:layout];
    collectionView.backgroundColor = [UIColor clearColor];
    collectionView.dataSource = self;
    collectionView.delegate = self;
    collectionView.translatesAutoresizingMaskIntoConstraints = NO;
    [collectionView registerClass:[XPPSAlbumCell class] forCellWithReuseIdentifier:kXPPSAlbumCellID];
    [self.view addSubview:collectionView];
    self.collectionView = collectionView;

    UILongPressGestureRecognizer *longPress =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
    longPress.minimumPressDuration = 0.6;
    [collectionView addGestureRecognizer:longPress];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [bar.topAnchor constraintEqualToAnchor:safe.topAnchor],
        // 即使安全區上邊距報告為 0，也至少給狀態列/時間欄留出 20pt
        [bar.topAnchor constraintGreaterThanOrEqualToAnchor:self.view.topAnchor constant:20.0],
        [bar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [bar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [bar.heightAnchor constraintEqualToConstant:44.0],

        [close.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:12.0],
        [close.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
        [close.widthAnchor constraintEqualToConstant:64.0],

        [title.centerXAnchor constraintEqualToAnchor:bar.centerXAnchor],
        [title.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],

        [kind.topAnchor constraintEqualToAnchor:bar.bottomAnchor constant:8.0],
        [kind.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12.0],
        [kind.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12.0],
        [kind.heightAnchor constraintEqualToConstant:32.0],

        [monthScroll.topAnchor constraintEqualToAnchor:kind.bottomAnchor constant:8.0],
        [monthScroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [monthScroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [monthScroll.heightAnchor constraintEqualToConstant:38.0],

        [collectionView.topAnchor constraintEqualToAnchor:monthScroll.bottomAnchor],
        [collectionView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [collectionView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [collectionView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    [self reloadItems];
}

- (void)reloadItems {
    self.allItems = XPPSAlbumScanItems();
    self.selectedMonth = nil;
    [self rebuildMonthChips];
    [self applyFilters];
}

#pragma mark - 篩選

- (NSArray<XPPSAlbumItem *> *)kindFilteredItems {
    if (self.kindIndex == 1) {
        NSMutableArray *result = [NSMutableArray array];
        for (XPPSAlbumItem *item in self.allItems) {
            if (!item.isVideo) {
                [result addObject:item];
            }
        }
        return result;
    }
    if (self.kindIndex == 2) {
        NSMutableArray *result = [NSMutableArray array];
        for (XPPSAlbumItem *item in self.allItems) {
            if (item.isVideo) {
                [result addObject:item];
            }
        }
        return result;
    }
    return self.allItems ?: @[];
}

- (void)applyFilters {
    NSArray<XPPSAlbumItem *> *base = [self kindFilteredItems];
    if (self.selectedMonth.length == 0) {
        self.visibleItems = base;
    } else {
        NSMutableArray *result = [NSMutableArray array];
        for (XPPSAlbumItem *item in base) {
            if ([item.monthKey isEqualToString:self.selectedMonth]) {
                [result addObject:item];
            }
        }
        self.visibleItems = result;
    }
    self.titleLabel.text = [NSString stringWithFormat:@"私密相簿 %lu",
                            (unsigned long)self.visibleItems.count];
    [self.collectionView reloadData];
    [self rebuildMonthChips];
}

- (void)rebuildMonthChips {
    for (UIView *subview in [self.monthScroll.subviews copy]) {
        [subview removeFromSuperview];
    }

    NSMutableArray<NSString *> *months = [NSMutableArray array];
    for (XPPSAlbumItem *item in [self kindFilteredItems]) {
        if (item.monthKey.length > 0 && ![months containsObject:item.monthKey]) {
            [months addObject:item.monthKey];
        }
    }
    [months sortUsingComparator:^NSComparisonResult(NSString *lhs, NSString *rhs) {
        return [rhs compare:lhs];
    }];

    NSMutableArray *keys = [NSMutableArray array];
    [keys addObject:[NSNull null]];
    [keys addObjectsFromArray:months];
    self.monthKeys = keys;

    CGFloat x = 12.0;
    for (NSUInteger index = 0; index < keys.count; index++) {
        id key = keys[index];
        BOOL isMonth = [key isKindOfClass:[NSString class]];
        NSString *text = isMonth ? [self displayMonth:(NSString *)key] : @"全部";

        BOOL selected = (index == 0 && self.selectedMonth.length == 0)
            || (isMonth && [(NSString *)key isEqualToString:self.selectedMonth]);

        UIButton *chip = [UIButton buttonWithType:UIButtonTypeSystem];
        [chip setTitle:text forState:UIControlStateNormal];
        chip.titleLabel.font = [UIFont systemFontOfSize:12.0];
        chip.tag = (NSInteger)index;
        [chip setTitleColor:(selected ? [UIColor whiteColor] : [UIColor colorWithWhite:0.66 alpha:1.0])
                   forState:UIControlStateNormal];
        chip.backgroundColor = selected
            ? [UIColor colorWithRed:0.15 green:0.45 blue:0.90 alpha:1.0]
            : [UIColor colorWithWhite:0.18 alpha:1.0];
        chip.layer.cornerRadius = 12.0;
        chip.clipsToBounds = YES;
        CGSize fitted = [chip sizeThatFits:CGSizeMake(240.0, 26.0)];
        CGFloat width = MAX(fitted.width + 24.0, 54.0);
        chip.frame = CGRectMake(x, 6.0, width, 26.0);
        [chip addTarget:self action:@selector(monthChipTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.monthScroll addSubview:chip];
        x += width + 8.0;
    }
    self.monthScroll.contentSize = CGSizeMake(x, 38.0);
}

- (NSString *)displayMonth:(NSString *)raw {
    NSArray<NSString *> *parts = [raw componentsSeparatedByString:@"-"];
    if (parts.count != 2) {
        return raw;
    }
    return [NSString stringWithFormat:@"%@年%ld月", parts[0], (long)[parts[1] integerValue]];
}

- (void)kindChanged:(UISegmentedControl *)sender {
    self.kindIndex = sender.selectedSegmentIndex;
    self.selectedMonth = nil;
    [self applyFilters];
}

- (void)monthChipTapped:(UIButton *)sender {
    NSInteger index = sender.tag;
    if (index <= 0 || (NSUInteger)index >= self.monthKeys.count) {
        self.selectedMonth = nil;
    } else {
        id key = self.monthKeys[(NSUInteger)index];
        self.selectedMonth = [key isKindOfClass:[NSString class]] ? key : nil;
    }
    [self applyFilters];
}

#pragma mark - UICollectionView

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    return (NSInteger)self.visibleItems.count;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView
                  cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    XPPSAlbumCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:kXPPSAlbumCellID
                                                                   forIndexPath:indexPath];
    if ((NSUInteger)indexPath.item >= self.visibleItems.count) {
        return cell;
    }
    XPPSAlbumItem *item = self.visibleItems[(NSUInteger)indexPath.item];
    cell.representedPath = item.fullPath;
    cell.statusLabel.hidden = !XPPSAlbumIsUploaded(item.fileName);
    cell.videoLabel.hidden = !item.isVideo;

    // 多選模式視覺：邊框 + 勾選角標（用 tag，不改 cell 類別）
    BOOL selected = [self.selectedPaths containsObject:item.fullPath];
    cell.contentView.layer.borderWidth = self.selectionMode ? 3.0 : 0.0;
    cell.contentView.layer.borderColor = selected
        ? [UIColor colorWithRed:0.16 green:0.5 blue:0.96 alpha:1.0].CGColor
        : [UIColor clearColor].CGColor;
    UILabel *check = (UILabel *)[cell.contentView viewWithTag:9001];
    if (self.selectionMode) {
        if (!check) {
            check = [[UILabel alloc] initWithFrame:CGRectMake(4.0, 4.0, 22.0, 22.0)];
            check.tag = 9001;
            check.text = @"✓";
            check.textAlignment = NSTextAlignmentCenter;
            check.font = [UIFont boldSystemFontOfSize:13.0];
            check.textColor = [UIColor whiteColor];
            check.layer.cornerRadius = 11.0;
            check.clipsToBounds = YES;
            [cell.contentView addSubview:check];
        }
        check.hidden = NO;
        check.backgroundColor = selected
            ? [UIColor colorWithRed:0.16 green:0.5 blue:0.96 alpha:1.0]
            : [UIColor colorWithWhite:0.0 alpha:0.55];
    } else if (check) {
        check.hidden = YES;
    }

    UIImage *cached = [self.thumbCache objectForKey:item.fullPath];
    cell.thumbView.image = cached;
    if (cached) {
        return cell;
    }

    __weak typeof(self) weakSelf = self;
    __weak XPPSAlbumCell *weakCell = cell;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
        UIImage *thumb = item.isVideo ? XPPSVideoThumbnailAtPath(item.fullPath) : XPPSAlbumThumbnail(item.fullPath, 320.0);
        if (!thumb) {
            return;
        }
        [weakSelf.thumbCache setObject:thumb forKey:item.fullPath];
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([weakCell.representedPath isEqualToString:item.fullPath]) {
                weakCell.thumbView.image = thumb;
            }
        });
    });
    return cell;
}

- (void)collectionView:(UICollectionView *)collectionView
        didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [collectionView deselectItemAtIndexPath:indexPath animated:YES];
    if ((NSUInteger)indexPath.item >= self.visibleItems.count) {
        return;
    }
    XPPSAlbumItem *item = self.visibleItems[(NSUInteger)indexPath.item];
    if (self.selectionMode) {
        [self toggleSelectionForItem:item];
        return;
    }
    [self openPagerFromIndex:(NSInteger)indexPath.item];
}

#pragma mark - 刪除

- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) {
        return;
    }
    CGPoint point = [gesture locationInView:self.collectionView];
    NSIndexPath *indexPath = [self.collectionView indexPathForItemAtPoint:point];
    if (!indexPath || (NSUInteger)indexPath.item >= self.visibleItems.count) {
        return;
    }
    // 長按進入多選（對齊 GalleryView 的互動），單檔刪除改由批次刪除承擔
    XPPSAlbumItem *item = self.visibleItems[(NSUInteger)indexPath.item];
    [self enterSelectionMode];
    [self toggleSelectionForItem:item];
}

#pragma mark - 多選與批次刪除

- (void)enterSelectionMode {
    if (!self.selectedPaths) {
        self.selectedPaths = [NSMutableSet set];
    }
    if (self.selectionMode) {
        return;
    }
    self.selectionMode = YES;
    [self rebuildSelectionBar];
    [self.collectionView reloadData];
}

- (void)exitSelectionMode {
    self.selectionMode = NO;
    [self.selectedPaths removeAllObjects];
    [self.selectionBar removeFromSuperview];
    self.selectionBar = nil;
    [self.collectionView reloadData];
}

- (void)toggleSelectionForItem:(XPPSAlbumItem *)item {
    if (!self.selectedPaths) {
        self.selectedPaths = [NSMutableSet set];
    }
    if ([self.selectedPaths containsObject:item.fullPath]) {
        [self.selectedPaths removeObject:item.fullPath];
    } else {
        [self.selectedPaths addObject:item.fullPath];
    }
    [self rebuildSelectionBar];
    [self.collectionView reloadData];
}

- (void)rebuildSelectionBar {
    if (!self.selectionBar) {
        UIView *bar = [[UIView alloc] initWithFrame:CGRectZero];
        bar.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
        bar.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:bar];
        UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
        [NSLayoutConstraint activateConstraints:@[
            [bar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
            [bar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
            [bar.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
            [bar.heightAnchor constraintEqualToConstant:52.0],
        ]];
        self.selectionBar = bar;

        UIButton *selectAll = [UIButton buttonWithType:UIButtonTypeSystem];
        [selectAll setTitle:@"全選" forState:UIControlStateNormal];
        [selectAll addTarget:self action:@selector(selectAllTapped) forControlEvents:UIControlEventTouchUpInside];
        selectAll.translatesAutoresizingMaskIntoConstraints = NO;
        [bar addSubview:selectAll];

        UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
        [cancel setTitle:@"取消" forState:UIControlStateNormal];
        [cancel addTarget:self action:@selector(exitSelectionMode) forControlEvents:UIControlEventTouchUpInside];
        cancel.translatesAutoresizingMaskIntoConstraints = NO;
        [bar addSubview:cancel];

        UIButton *delete = [UIButton buttonWithType:UIButtonTypeSystem];
        [delete setTitleColor:[UIColor colorWithRed:1.0 green:0.32 blue:0.32 alpha:1.0] forState:UIControlStateNormal];
        [delete addTarget:self action:@selector(deleteSelectedTapped) forControlEvents:UIControlEventTouchUpInside];
        delete.tag = 9101;
        delete.translatesAutoresizingMaskIntoConstraints = NO;
        [bar addSubview:delete];

        [NSLayoutConstraint activateConstraints:@[
            [selectAll.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:20.0],
            [selectAll.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
            [selectAll.widthAnchor constraintEqualToConstant:70.0],

            [cancel.centerXAnchor constraintEqualToAnchor:bar.centerXAnchor],
            [cancel.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
            [cancel.widthAnchor constraintEqualToConstant:70.0],

            [delete.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor constant:-20.0],
            [delete.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
            [delete.widthAnchor constraintEqualToConstant:100.0],
        ]];
    }

    UIButton *deleteButton = (UIButton *)[self.selectionBar viewWithTag:9101];
    if ([deleteButton isKindOfClass:[UIButton class]]) {
        [deleteButton setTitle:[NSString stringWithFormat:@"刪除 %lu", (unsigned long)self.selectedPaths.count]
                      forState:UIControlStateNormal];
        deleteButton.enabled = (self.selectedPaths.count > 0);
    }

    UIEdgeInsets inset = self.selectionMode
        ? UIEdgeInsetsMake(0.0, 0.0, 52.0, 0.0)
        : UIEdgeInsetsZero;
    self.collectionView.contentInset = inset;
    self.collectionView.scrollIndicatorInsets = inset;
}

- (void)selectAllTapped {
    if (!self.selectedPaths) {
        self.selectedPaths = [NSMutableSet set];
    }
    BOOL allSelected = (self.visibleItems.count > 0 && self.selectedPaths.count == self.visibleItems.count);
    [self.selectedPaths removeAllObjects];
    if (!allSelected) {
        for (XPPSAlbumItem *item in self.visibleItems) {
            [self.selectedPaths addObject:item.fullPath];
        }
    }
    [self rebuildSelectionBar];
    [self.collectionView reloadData];
}

- (void)deleteSelectedTapped {
    if (self.selectedPaths.count == 0) {
        return;
    }
    NSUInteger count = self.selectedPaths.count;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"批次刪除"
                                                                  message:[NSString stringWithFormat:@"確定刪除 %lu 個檔案？此動作無法復原。", (unsigned long)count]
                                                           preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"刪除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        NSFileManager *manager = [NSFileManager defaultManager];
        for (NSString *path in [weakSelf.selectedPaths allObjects]) {
            [manager removeItemAtPath:path error:NULL];
            [weakSelf.thumbCache removeObjectForKey:path];
        }
        [weakSelf exitSelectionMode];
        [weakSelf reloadItems];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)openPagerFromIndex:(NSInteger)index {
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (XPPSAlbumItem *item in self.visibleItems) {
        [paths addObject:item.fullPath];
    }
    if (paths.count == 0) {
        return;
    }
    XPPSAlbumPagerViewController *pager =
        [[XPPSAlbumPagerViewController alloc] initWithPaths:paths startIndex:index];
    pager.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:pager animated:YES completion:nil];
}

#pragma mark - 其他

- (void)showAlert:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                  message:message
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end
