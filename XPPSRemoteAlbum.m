//
//  XPPSRemoteAlbum.m
//  WebDAV 相簿：縮圖格狀檢視（參考私密相簿的版面與互動）
//  ・3 欄縮圖格、全部／JPG／影片篩選、月份 chips
//  ・長按進入多選，可批次 DELETE 遠端檔案
//  ・點擊下載後全螢幕預覽
//

#import "XPPSRemoteAlbum.h"
#import "XPPSMenu.h"
#import "XPPSWrapPager.h"
#import "XPPSAlbumPager.h"

#pragma mark - 縮圖與暫存路徑

static NSString *XPPSRemoteThumbDirectory(void) {
    NSArray<NSString *> *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
    if (caches.count == 0) {
        return nil;
    }
    NSString *dir = [[caches firstObject] stringByAppendingPathComponent:@"XPPSRemoteThumbs"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    return dir;
}

static NSString *XPPSRemoteThumbPath(NSString *name) {
    NSString *dir = XPPSRemoteThumbDirectory();
    if (dir.length == 0 || name.length == 0) {
        return nil;
    }
    NSString *safe = [name stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    return [dir stringByAppendingPathComponent:safe];
}

static NSData *XPPSRemoteThumbDataForName(NSString *name) {
    NSString *path = XPPSRemoteThumbPath(name);
    if (path.length == 0) {
        return nil;
    }
    return [NSData dataWithContentsOfFile:path];
}

static void XPPSRemoteCacheThumbData(NSData *data, NSString *name) {
    NSString *path = XPPSRemoteThumbPath(name);
    if (path.length == 0 || data.length == 0) {
        return;
    }
    [data writeToFile:path atomically:YES];
}

static NSString *XPPSRemotePlaybackDirectory(void) {
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"XPPSRemotePlayback"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    return dir;
}

static NSString *XPPSRemotePlaybackPath(NSString *name) {
    if (name.length == 0) {
        return nil;
    }
    NSString *safe = [name stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    return [XPPSRemotePlaybackDirectory() stringByAppendingPathComponent:safe];
}

static NSString *const kXPPSRemoteCellID = @"XPPSRemoteCell";

#pragma mark - 工具

static NSArray<NSString *> *XPPSRemoteImageExtensions(void) {
    static NSArray<NSString *> *list = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        list = @[@"jpg", @"jpeg", @"png", @"webp", @"gif", @"heic", @"heif", @"bmp", @"tiff"];
    });
    return list;
}

static NSArray<NSString *> *XPPSRemoteVideoExtensions(void) {
    static NSArray<NSString *> *list = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        list = @[@"mp4", @"mov", @"m4v", @"avi", @"mkv", @"webm", @"ts"];
    });
    return list;
}

static NSURL *XPPSRemoteFileURLForName(NSString *name) {
    NSURL *directory = XPPSWebDAVDirectoryURL();
    if (!directory || name.length == 0) {
        return nil;
    }
    NSString *encoded = [name stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]] ?: name;
    NSString *base = directory.absoluteString;
    if (![base hasSuffix:@"/"]) {
        base = [base stringByAppendingString:@"/"];
    }
    return [NSURL URLWithString:[base stringByAppendingString:encoded]];
}

// 本插件產生的檔名形如 1795170000-1a2b3c4d.jpg，用 epoch 推出月份
static NSString *XPPSRemoteMonthFromName(NSString *name) {
    NSArray<NSString *> *parts = [name componentsSeparatedByString:@"-"];
    if (parts.count == 0) {
        return nil;
    }
    NSString *epoch = parts.firstObject;
    if (epoch.length < 9) {
        return nil;
    }
    NSTimeInterval seconds = epoch.doubleValue;
    if (seconds < 1000000000.0 || seconds > 4102444800.0) {
        return nil;
    }
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyy-MM";
    return [formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:seconds]];
}

#pragma mark - 模型

@interface XPPSRemoteItem : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *monthKey;
@property (nonatomic, assign) BOOL isVideo;
@end

@implementation XPPSRemoteItem
@end

#pragma mark - 預覽

@interface XPPSRemotePreviewController : UIViewController
@property (nonatomic, strong) UIImage *image;
@end

@implementation XPPSRemotePreviewController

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

#pragma mark - 儲存格

@interface XPPSRemoteCell : UICollectionViewCell
@property (nonatomic, strong) UIImageView *thumbView;
@property (nonatomic, strong) UILabel *videoLabel;
@property (nonatomic, strong) UILabel *checkLabel;
@property (nonatomic, copy) NSString *representedName;
@end

@implementation XPPSRemoteCell

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.contentView.backgroundColor = [UIColor colorWithWhite:0.14 alpha:1.0];
        self.contentView.clipsToBounds = YES;

        _thumbView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _thumbView.contentMode = UIViewContentModeScaleAspectFill;
        _thumbView.clipsToBounds = YES;
        [self.contentView addSubview:_thumbView];

        _videoLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _videoLabel.text = @"▶";
        _videoLabel.textColor = [UIColor whiteColor];
        _videoLabel.font = [UIFont boldSystemFontOfSize:11.0];
        _videoLabel.textAlignment = NSTextAlignmentCenter;
        _videoLabel.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.6];
        _videoLabel.layer.cornerRadius = 8.0;
        _videoLabel.clipsToBounds = YES;
        [self.contentView addSubview:_videoLabel];

        _checkLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _checkLabel.text = @"✓";
        _checkLabel.textAlignment = NSTextAlignmentCenter;
        _checkLabel.font = [UIFont boldSystemFontOfSize:13.0];
        _checkLabel.textColor = [UIColor whiteColor];
        _checkLabel.layer.cornerRadius = 11.0;
        _checkLabel.clipsToBounds = YES;
        _checkLabel.hidden = YES;
        [self.contentView addSubview:_checkLabel];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.thumbView.frame = self.contentView.bounds;
    self.videoLabel.frame = CGRectMake(CGRectGetMaxX(self.contentView.bounds) - 24.0,
                                       CGRectGetMaxY(self.contentView.bounds) - 24.0,
                                       18.0, 18.0);
    self.checkLabel.frame = CGRectMake(4.0, 4.0, 22.0, 22.0);
}

@end

#pragma mark - 主畫面

@interface XPPSRemoteGalleryViewController () <UICollectionViewDataSource, UICollectionViewDelegate>

@property (nonatomic, strong) UICollectionView *collectionView;
@property (nonatomic, strong) UISegmentedControl *kindControl;
@property (nonatomic, strong) UIScrollView *monthScroll;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIView *selectionBar;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;

@property (nonatomic, strong) NSArray<XPPSRemoteItem *> *allItems;
@property (nonatomic, strong) NSArray<XPPSRemoteItem *> *visibleItems;
@property (nonatomic, strong) NSArray *monthKeys;
@property (nonatomic, copy) NSString *selectedMonth;
@property (nonatomic, assign) NSInteger kindIndex;

@property (nonatomic, strong) NSCache<NSString *, UIImage *> *thumbCache;
@property (nonatomic, assign) BOOL selectionMode;
@property (nonatomic, strong) NSMutableSet<NSString *> *selectedNames;

@end

@implementation XPPSRemoteGalleryViewController

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // 相簿頁有自己的頂部列，隱藏外層導航欄避免上方多一條空白
    self.navigationController.navigationBarHidden = YES;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.06 alpha:1.0];
    self.thumbCache = [[NSCache alloc] init];
    self.thumbCache.countLimit = 80;
    self.selectedNames = [NSMutableSet set];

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
    title.text = @"WebDAV 相簿";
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

    UICollectionView *collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:layout];
    collectionView.backgroundColor = [UIColor clearColor];
    collectionView.dataSource = self;
    collectionView.delegate = self;
    collectionView.translatesAutoresizingMaskIntoConstraints = NO;
    [collectionView registerClass:[XPPSRemoteCell class] forCellWithReuseIdentifier:kXPPSRemoteCellID];
    [self.view addSubview:collectionView];
    self.collectionView = collectionView;

    UILongPressGestureRecognizer *longPress =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
    longPress.minimumPressDuration = 0.5;
    longPress.cancelsTouchesInView = NO;
    [collectionView addGestureRecognizer:longPress];

    UIActivityIndicatorView *spinner =
        [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    spinner.color = [UIColor whiteColor];
    spinner.hidesWhenStopped = YES;
    spinner.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:spinner];
    self.spinner = spinner;

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [bar.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [bar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [bar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [bar.heightAnchor constraintEqualToConstant:44.0],

        [close.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:12.0],
        [close.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
        [close.widthAnchor constraintEqualToConstant:56.0],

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

        [spinner.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [spinner.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
    ]];

    [self reloadRemote];
}

#pragma mark 載入

- (void)reloadRemote {
    if (!XPPSWebDAVConfigured()) {
        [self showAlert:@"尚未設定 WebDAV" message:@"請先在「WebDAV 上傳備份設定」填寫伺服器資訊。"];
        return;
    }
    NSURL *directory = XPPSWebDAVDirectoryURL();
    if (!directory) {
        [self showAlert:@"遠端目錄無效" message:@"請檢查 WebDAV 目錄設定。"];
        return;
    }

    [self.spinner startAnimating];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:directory];
    request.timeoutInterval = 30.0;
    request.HTTPMethod = @"PROPFIND";
    [request setValue:@"1" forHTTPHeaderField:@"Depth"];
    [request setValue:@"application/xml; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
    NSString *auth = XPPSWebDAVAuthorizationHeader();
    if (auth.length > 0) {
        [request setValue:auth forHTTPHeaderField:@"Authorization"];
    }
    NSString *body = @"<?xml version=\"1.0\" encoding=\"utf-8\"?>"
                      "<d:propfind xmlns:d=\"DAV:\"><d:prop><d:resourcetype/></d:prop></d:propfind>";
    request.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];

    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSMutableArray<XPPSRemoteItem *> *items = [NSMutableArray array];
            NSString *failure = nil;
            NSInteger code = [response isKindOfClass:[NSHTTPURLResponse class]]
                ? ((NSHTTPURLResponse *)response).statusCode : 0;

            if (error) {
                failure = error.localizedDescription ?: @"連線失敗";
            } else if (code == 401) {
                failure = @"認證失敗（401）";
            } else if (code < 200 || code >= 300) {
                failure = [NSString stringWithFormat:@"伺服器回應 %ld", (long)code];
            } else if (data.length > 0) {
                NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
                NSRegularExpression *regex = [NSRegularExpression
                    regularExpressionWithPattern:@"<(?:[A-Za-z0-9]+:)?href>([^<]+)</(?:[A-Za-z0-9]+:)?href>"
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
                    NSString *last = href.lastPathComponent;
                    NSString *name = [last stringByRemovingPercentEncoding] ?: last;
                    if (name.length == 0) {
                        return;
                    }
                    NSString *ext = name.pathExtension.lowercaseString;
                    BOOL isVideo = [XPPSRemoteVideoExtensions() containsObject:ext];
                    if (!isVideo && ![XPPSRemoteImageExtensions() containsObject:ext]) {
                        return;
                    }
                    XPPSRemoteItem *item = [[XPPSRemoteItem alloc] init];
                    item.name = name;
                    item.isVideo = isVideo;
                    item.monthKey = XPPSRemoteMonthFromName(name);
                    [items addObject:item];
                }];
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf.spinner stopAnimating];
                if (failure.length > 0) {
                    [weakSelf showAlert:@"讀取雲端失敗" message:failure];
                    return;
                }
                [items sortUsingComparator:^NSComparisonResult(XPPSRemoteItem *lhs, XPPSRemoteItem *rhs) {
                    return [rhs.name compare:lhs.name];
                }];
                weakSelf.allItems = items;
                [weakSelf rebuildMonthChips];
                [weakSelf applyFilters];
            });
        }];
    [task resume];
}

- (void)kindChanged:(UISegmentedControl *)control {
    self.kindIndex = control.selectedSegmentIndex;
    [self rebuildMonthChips];
    [self applyFilters];
}

- (NSArray<XPPSRemoteItem *> * _Nonnull)kindFilteredItems {
    NSMutableArray<XPPSRemoteItem *> *result = [NSMutableArray array];
    for (XPPSRemoteItem *item in self.allItems) {
        if (self.kindIndex == 1 && item.isVideo) {
            continue;
        }
        if (self.kindIndex == 2 && !item.isVideo) {
            continue;
        }
        [result addObject:item];
    }
    return result;
}

- (void)applyFilters {
    NSArray<XPPSRemoteItem *> *base = [self kindFilteredItems];
    NSMutableArray<XPPSRemoteItem *> *result = [NSMutableArray array];
    for (XPPSRemoteItem *item in base) {
        if (self.selectedMonth.length > 0 && ![item.monthKey isEqualToString:self.selectedMonth]) {
            continue;
        }
        [result addObject:item];
    }
    self.visibleItems = result;
    self.titleLabel.text = [NSString stringWithFormat:@"WebDAV 相簿 (%lu)", (unsigned long)result.count];
    [self.collectionView reloadData];
}

- (void)rebuildMonthChips {
    for (UIView *subview in [self.monthScroll.subviews copy]) {
        [subview removeFromSuperview];
    }

    NSMutableArray<NSString *> *months = [NSMutableArray array];
    for (XPPSRemoteItem *item in [self kindFilteredItems]) {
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
        NSString *text = [key isKindOfClass:[NSString class]] ? (NSString *)key : @"全部";
        BOOL selected = (index == 0 && self.selectedMonth.length == 0)
            || ([key isKindOfClass:[NSString class]] && [key isEqualToString:self.selectedMonth]);

        UIButton *chip = [UIButton buttonWithType:UIButtonTypeSystem];
        [chip setTitle:text forState:UIControlStateNormal];
        chip.titleLabel.font = [UIFont systemFontOfSize:12.0];
        chip.tag = (NSInteger)index;
        [chip setTitleColor:(selected ? [UIColor whiteColor] : [UIColor colorWithWhite:0.65 alpha:1.0])
                   forState:UIControlStateNormal];
        chip.backgroundColor = selected
            ? [UIColor colorWithRed:0.15 green:0.45 blue:0.9 alpha:1.0]
            : [UIColor colorWithWhite:0.18 alpha:1.0];
        chip.layer.cornerRadius = 12.0;
        CGFloat width = MAX([chip sizeThatFits:CGSizeMake(220.0, 26.0)].width + 24.0, 56.0);
        chip.frame = CGRectMake(x, 6.0, width, 26.0);
        [chip addTarget:self action:@selector(monthChipTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.monthScroll addSubview:chip];
        x += width + 8.0;
    }
    self.monthScroll.contentSize = CGSizeMake(x, 38.0);
}

- (void)monthChipTapped:(UIButton *)sender {
    if (sender.tag >= 0 && (NSUInteger)sender.tag < self.monthKeys.count) {
        id key = self.monthKeys[(NSUInteger)sender.tag];
        self.selectedMonth = [key isKindOfClass:[NSString class]] ? key : nil;
    } else {
        self.selectedMonth = nil;
    }
    [self rebuildMonthChips];
    [self applyFilters];
}

#pragma mark CollectionView

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    return (NSInteger)self.visibleItems.count;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView
                  cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    XPPSRemoteCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:kXPPSRemoteCellID
                                                                    forIndexPath:indexPath];
    if ((NSUInteger)indexPath.item >= self.visibleItems.count) {
        return cell;
    }
    XPPSRemoteItem *item = self.visibleItems[(NSUInteger)indexPath.item];
    cell.representedName = item.name;
    cell.videoLabel.hidden = !item.isVideo;

    BOOL selected = [self.selectedNames containsObject:item.name];
    cell.contentView.layer.borderWidth = self.selectionMode ? 3.0 : 0.0;
    cell.contentView.layer.borderColor = selected
        ? [UIColor colorWithRed:0.16 green:0.5 blue:0.96 alpha:1.0].CGColor
        : [UIColor clearColor].CGColor;
    cell.checkLabel.hidden = !self.selectionMode;
    cell.checkLabel.backgroundColor = selected
        ? [UIColor colorWithRed:0.16 green:0.5 blue:0.96 alpha:1.0]
        : [UIColor colorWithWhite:0.0 alpha:0.55];

    UIImage *cached = [self.thumbCache objectForKey:item.name];
    if (cached) {
        cell.thumbView.image = cached;
        return cell;
    }
    if (item.isVideo) {
        return cell;
    }

    // 磁碟快取優先，避免每次進頁重抓
    NSData *diskData = XPPSRemoteThumbDataForName(item.name);
    if (diskData.length > 0) {
        UIImage *diskImage = [UIImage imageWithData:diskData];
        if (diskImage) {
            [self.thumbCache setObject:diskImage forKey:item.name];
            cell.thumbView.image = diskImage;
            return cell;
        }
    }

    __weak typeof(self) weakSelf = self;
    __weak XPPSRemoteCell *weakCell = cell;
    [self requestImageDataForName:item.name completion:^(NSData *data) {
        UIImage *image = data.length > 0 ? [UIImage imageWithData:data] : nil;
        if (!image) {
            return;
        }
        XPPSRemoteCacheThumbData(data, item.name);
        [weakSelf.thumbCache setObject:image forKey:item.name];
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([weakCell.representedName isEqualToString:item.name]) {
                weakCell.thumbView.image = image;
            }
        });
    }];
    return cell;
}

- (void)requestImageDataForName:(NSString *)name completion:(void (^)(NSData *data))completion {
    NSURL *url = XPPSRemoteFileURLForName(name);
    if (!url) {
        if (completion) {
            completion(nil);
        }
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 30.0;
    NSString *auth = XPPSWebDAVAuthorizationHeader();
    if (auth.length > 0) {
        [request setValue:auth forHTTPHeaderField:@"Authorization"];
    }
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            if (completion) {
                completion(error ? nil : data);
            }
        }];
    [task resume];
}

- (void)collectionView:(UICollectionView *)collectionView
        didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    [collectionView deselectItemAtIndexPath:indexPath animated:YES];
    if ((NSUInteger)indexPath.item >= self.visibleItems.count) {
        return;
    }
    XPPSRemoteItem *item = self.visibleItems[(NSUInteger)indexPath.item];
    if (self.selectionMode) {
        [self toggleSelectionForName:item.name];
        return;
    }
    // 分頁／幻燈片：先把遠端檔案下載到暫存，再交給 XPPSAlbumPagerViewController
    [self openPagerAtItemIndex:indexPath.item];
}

#pragma mark 分頁與幻燈片

- (void)openPagerAtItemIndex:(NSInteger)itemIndex {
    if (self.visibleItems.count == 0) {
        return;
    }
    NSMutableArray<NSString *> *missing = [NSMutableArray array];
    for (XPPSRemoteItem *item in self.visibleItems) {
        if (![[NSFileManager defaultManager] fileExistsAtPath:XPPSRemotePlaybackPath(item.name)]) {
            [missing addObject:item.name];
        }
    }
    if (missing.count == 0) {
        [self presentPagerAtIndex:itemIndex];
        return;
    }
    [self prefetchNames:missing index:0 total:missing.count itemIndex:itemIndex];
}

- (void)prefetchNames:(NSArray<NSString *> *)names
                index:(NSUInteger)index
                total:(NSUInteger)total
            itemIndex:(NSInteger)itemIndex {
    if (index >= names.count) {
        [self presentPagerAtIndex:itemIndex];
        return;
    }
    NSString *name = names[index];
    __weak typeof(self) weakSelf = self;
    [self requestImageDataForName:name completion:^(NSData *data) {
        if (data.length > 0) {
            [data writeToFile:XPPSRemotePlaybackPath(name) atomically:YES];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            weakSelf.title = [NSString stringWithFormat:@"下載中 %lu/%lu",
                              (unsigned long)(index + 1), (unsigned long)total];
            [weakSelf prefetchNames:names index:index + 1 total:total itemIndex:itemIndex];
        });
    }];
}

- (void)presentPagerAtIndex:(NSInteger)itemIndex {
    self.title = @"WebDAV 相簿";
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    NSInteger adjustedIndex = 0;
    for (NSInteger i = 0; i < (NSInteger)self.visibleItems.count; i++) {
        XPPSRemoteItem *item = self.visibleItems[(NSUInteger)i];
        NSString *path = XPPSRemotePlaybackPath(item.name);
        if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
            continue;
        }
        if (i < itemIndex) {
            adjustedIndex += 1;
        }
        [paths addObject:path];
    }
    if (paths.count == 0) {
        [self showAlert:@"無法開啟" message:@"檔案下載失敗"];
        return;
    }
    XPPSAlbumPagerViewController *pager =
        [[XPPSAlbumPagerViewController alloc] initWithPaths:paths startIndex:adjustedIndex];
    pager.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:pager animated:YES completion:nil];
}

#pragma mark 多選與批次刪除

- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) {
        return;
    }
    CGPoint point = [gesture locationInView:self.collectionView];
    NSIndexPath *indexPath = [self.collectionView indexPathForItemAtPoint:point];
    if (!indexPath || (NSUInteger)indexPath.item >= self.visibleItems.count) {
        return;
    }
    XPPSRemoteItem *item = self.visibleItems[(NSUInteger)indexPath.item];
    [self enterSelectionMode];
    [self toggleSelectionForName:item.name];
}

- (void)enterSelectionMode {
    if (self.selectionMode) {
        return;
    }
    self.selectionMode = YES;
    [self rebuildSelectionBar];
    [self.collectionView reloadData];
}

- (void)exitSelectionMode {
    self.selectionMode = NO;
    [self.selectedNames removeAllObjects];
    [self.selectionBar removeFromSuperview];
    self.selectionBar = nil;
    self.collectionView.contentInset = UIEdgeInsetsZero;
    [self.collectionView reloadData];
}

- (void)toggleSelectionForName:(NSString *)name {
    if ([self.selectedNames containsObject:name]) {
        [self.selectedNames removeObject:name];
    } else {
        [self.selectedNames addObject:name];
    }
    [self rebuildSelectionBar];
    [self.collectionView reloadData];
}

- (void)rebuildSelectionBar {
    if (!self.selectionBar) {
        UIView *bar = [[UIView alloc] init];
        bar.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
        bar.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:bar];
        self.selectionBar = bar;

        UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
        [NSLayoutConstraint activateConstraints:@[
            [bar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
            [bar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
            [bar.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
            [bar.heightAnchor constraintEqualToConstant:52.0],
        ]];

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
        [delete setTitle:@"刪除" forState:UIControlStateNormal];
        [delete setTitleColor:[UIColor colorWithRed:1.0 green:0.32 blue:0.32 alpha:1.0] forState:UIControlStateNormal];
        [delete addTarget:self action:@selector(deleteSelectedTapped) forControlEvents:UIControlEventTouchUpInside];
        delete.tag = 9201;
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

        UIEdgeInsets inset = UIEdgeInsetsMake(0.0, 0.0, 52.0, 0.0);
        self.collectionView.contentInset = inset;
        self.collectionView.scrollIndicatorInsets = inset;
    }

    UIButton *deleteButton = (UIButton *)[self.selectionBar viewWithTag:9201];
    if ([deleteButton isKindOfClass:[UIButton class]]) {
        [deleteButton setTitle:[NSString stringWithFormat:@"刪除(%lu)", (unsigned long)self.selectedNames.count]
                      forState:UIControlStateNormal];
        deleteButton.enabled = (self.selectedNames.count > 0);
    }
}

- (void)selectAllTapped {
    BOOL allSelected = (self.selectedNames.count == self.visibleItems.count) && self.visibleItems.count > 0;
    [self.selectedNames removeAllObjects];
    if (!allSelected) {
        for (XPPSRemoteItem *item in self.visibleItems) {
            [self.selectedNames addObject:item.name];
        }
    }
    [self rebuildSelectionBar];
    [self.collectionView reloadData];
}

- (void)deleteSelectedTapped {
    if (self.selectedNames.count == 0) {
        return;
    }
    NSUInteger count = self.selectedNames.count;
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"雲端移除"
                                           message:[NSString stringWithFormat:@"確定刪除遠端 %lu 個檔案？此動作無法復原。", (unsigned long)count]
                                    preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"刪除"
                                             style:UIAlertActionStyleDestructive
                                           handler:^(UIAlertAction *action) {
        NSArray<NSString *> *names = self.selectedNames.allObjects;
        [self exitSelectionMode];
        [self deleteRemoteNames:names index:0 success:0 failure:0];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)deleteRemoteNames:(NSArray<NSString *> *)names
                    index:(NSUInteger)index
                  success:(NSUInteger)success
                  failure:(NSUInteger)failure {
    if (index >= names.count) {
        self.titleLabel.text = [NSString stringWithFormat:@"刪除完成：成功 %lu／失敗 %lu",
                                (unsigned long)success, (unsigned long)failure];
        [self reloadRemote];
        return;
    }
    NSString *name = names[index];
    NSURL *url = XPPSRemoteFileURLForName(name);
    if (!url) {
        [self deleteRemoteNames:names index:index + 1 success:success failure:failure + 1];
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"DELETE";
    request.timeoutInterval = 30.0;
    NSString *auth = XPPSWebDAVAuthorizationHeader();
    if (auth.length > 0) {
        [request setValue:auth forHTTPHeaderField:@"Authorization"];
    }
    self.titleLabel.text = [NSString stringWithFormat:@"刪除中 %lu/%lu",
                            (unsigned long)(index + 1), (unsigned long)names.count];

    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSInteger code = [response isKindOfClass:[NSHTTPURLResponse class]]
                ? ((NSHTTPURLResponse *)response).statusCode : 0;
            BOOL ok = (error == nil && code >= 200 && code < 300);
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf deleteRemoteNames:names
                                      index:index + 1
                                    success:success + (ok ? 1 : 0)
                                    failure:failure + (ok ? 0 : 1)];
            });
        }];
    [task resume];
}

#pragma mark 其他

- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)showAlert:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                  message:message
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
