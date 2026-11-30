//
//  XPPSAlbumPager.m
//  相簿分頁檢視 + 幻燈片 + 影片播放（AVFoundation）
//

#import "XPPSAlbumPager.h"

#import <AVFoundation/AVFoundation.h>

static NSArray<NSString *> *XPPSPagerVideoExtensions(void) {
    static NSArray<NSString *> *list = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        list = @[@"mp4", @"mov", @"m4v", @"avi", @"mkv", @"webm", @"ts"];
    });
    return list;
}

static BOOL XPPSPagerIsVideoPath(NSString *path) {
    return [XPPSPagerVideoExtensions() containsObject:path.pathExtension.lowercaseString];
}

static NSString *XPPSPagerTimeString(double seconds) {
    if (!isfinite(seconds) || seconds < 0.0) {
        return @"--:--";
    }
    NSInteger total = (NSInteger)llround(seconds);
    return [NSString stringWithFormat:@"%ld:%02ld", (long)(total / 60), (long)(total % 60)];
}

UIImage *XPPSVideoThumbnailAtPath(NSString *path) {
    if (path.length == 0) {
        return nil;
    }
    @autoreleasepool {
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:nil];
        AVAssetImageGenerator *generator = [[AVAssetImageGenerator alloc] initWithAsset:asset];
        generator.appliesPreferredTrackTransform = YES;
        generator.maximumSize = CGSizeMake(400.0, 400.0);
        generator.requestedTimeToleranceBefore = kCMTimePositiveInfinity;
        generator.requestedTimeToleranceAfter = kCMTimePositiveInfinity;

        NSError *error = nil;
        CGImageRef image = [generator copyCGImageAtTime:CMTimeMakeWithSeconds(1.0, 600)
                                             actualTime:NULL
                                                  error:&error];
        if (!image) {
            image = [generator copyCGImageAtTime:kCMTimeZero actualTime:NULL error:&error];
        }
        if (!image) {
            return nil;
        }
        UIImage *result = [UIImage imageWithCGImage:image];
        CGImageRelease(image);
        return result;
    }
}

#pragma mark - 分頁檢視

@interface XPPSAlbumPagerViewController () <UIScrollViewDelegate, UIGestureRecognizerDelegate>

@property (nonatomic, copy) NSArray<NSString *> *paths;
@property (nonatomic, copy) NSArray<NSString *> *originalPaths;
@property (nonatomic, assign) NSInteger currentIndex;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UILabel *indexLabel;
@property (nonatomic, strong) UIButton *slideshowButton;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, UIView *> *pageCache;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, AVPlayer *> *playerCache;
@property (nonatomic, strong) NSTimer *slideshowTimer;
@property (nonatomic, assign) BOOL slideshowActive;
@property (nonatomic, assign) NSInteger pendingWrapTarget;
@property (nonatomic, strong) UIButton *intervalButton;
@property (nonatomic, strong) UIButton *orderButton;
// 幻燈片／間隔／順序的懸浮膠囊
@property (nonatomic, strong) UIView *slideDock;
// 索引數字固定在右上（圖片與影片頁一致）
@property (nonatomic, strong) NSLayoutConstraint *indexTrailingConstraint;
@property (nonatomic, strong) NSLayoutConstraint *indexTopConstraint;
@property (nonatomic, assign) NSTimeInterval slideshowInterval;
@property (nonatomic, assign) BOOL randomOrder;
@property (nonatomic, strong) NSMutableSet<NSNumber *> *playedIndexes;

// 影片播放控制列（僅在目前頁為影片時顯示）
@property (nonatomic, strong) UIView *videoBar;
@property (nonatomic, strong) UIButton *playPauseButton;
@property (nonatomic, strong) UISlider *videoSlider;
@property (nonatomic, strong) UILabel *videoTimeLabel;
@property (nonatomic, strong) UIButton *speedButton;
@property (nonatomic, strong) UIButton *muteButton;
@property (nonatomic, weak) AVPlayer *controlsPlayer;
@property (nonatomic, assign) NSInteger controlsIndex;
@property (nonatomic, assign) BOOL scrubbing;
@property (nonatomic, assign) float playbackRate;
@property (nonatomic, strong) id timeObserverToken;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, assign) BOOL chromeHidden;

@end

@implementation XPPSAlbumPagerViewController

@synthesize chromeHidden = _chromeHidden;

- (instancetype)initWithPaths:(NSArray<NSString *> *)paths startIndex:(NSInteger)index {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _paths = [paths copy] ?: @[];
        NSInteger maxIndex = (NSInteger)_paths.count - 1;
        if (maxIndex < 0) {
            maxIndex = 0;
        }
        _currentIndex = MIN(MAX(index, 0), maxIndex);
        _pageCache = [NSMutableDictionary dictionary];
        _playerCache = [NSMutableDictionary dictionary];
        _originalPaths = _paths;
        _slideshowInterval = 3.0;
        _pendingWrapTarget = -1;
        _playbackRate = 1.0;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];

    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:CGRectZero];
    scroll.pagingEnabled = YES;
    scroll.showsHorizontalScrollIndicator = NO;
    scroll.backgroundColor = [UIColor blackColor];
    scroll.delegate = self;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];
    self.scrollView = scroll;

    UILabel *indexLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    indexLabel.textColor = [UIColor whiteColor];
    indexLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightMedium];
    indexLabel.textAlignment = NSTextAlignmentCenter;
    indexLabel.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    indexLabel.layer.cornerRadius = 11.0;
    indexLabel.clipsToBounds = YES;
    indexLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:indexLabel];
    self.indexLabel = indexLabel;

    UIButton *slideshow = [UIButton buttonWithType:UIButtonTypeSystem];
    [slideshow setImage:[UIImage systemImageNamed:@"play.rectangle.fill"] forState:UIControlStateNormal];
    slideshow.tintColor = [UIColor whiteColor];
    slideshow.accessibilityLabel = @"幻燈片";
    slideshow.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    slideshow.layer.cornerRadius = 16.0;
    [slideshow addTarget:self action:@selector(slideshowTapped) forControlEvents:UIControlEventTouchUpInside];
    slideshow.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:slideshow];
    self.slideshowButton = slideshow;

    UIButton *intervalButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [intervalButton setTitle:[NSString stringWithFormat:@"%.1f秒", self.slideshowInterval]
                   forState:UIControlStateNormal];
    [intervalButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    intervalButton.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightMedium];
    intervalButton.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    intervalButton.layer.cornerRadius = 16.0;
    [intervalButton addTarget:self action:@selector(intervalTapped) forControlEvents:UIControlEventTouchUpInside];
    intervalButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:intervalButton];
    self.intervalButton = intervalButton;

    UIButton *orderButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [orderButton setImage:[UIImage systemImageNamed:@"arrow.triangle.2.circlepath"] forState:UIControlStateNormal];
    orderButton.tintColor = [UIColor whiteColor];
    orderButton.accessibilityLabel = @"順序播放";
    orderButton.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    orderButton.layer.cornerRadius = 16.0;
    [orderButton addTarget:self action:@selector(orderTapped) forControlEvents:UIControlEventTouchUpInside];
    orderButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:orderButton];
    self.orderButton = orderButton;

    // 三顆按鈕收進同一個懸浮膠囊，不再各自貼在畫面底線
    UIView *dock = [[UIView alloc] initWithFrame:CGRectZero];
    dock.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    dock.layer.cornerRadius = 17.0;
    dock.layer.shadowColor = [UIColor blackColor].CGColor;
    dock.layer.shadowOpacity = 0.35;
    dock.layer.shadowRadius = 8.0;
    dock.layer.shadowOffset = CGSizeMake(0.0, 3.0);
    dock.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:dock];
    self.slideDock = dock;

    for (UIButton *chip in @[slideshow, intervalButton, orderButton]) {
        [dock addSubview:chip];
        chip.backgroundColor = [UIColor clearColor];
        chip.layer.cornerRadius = 0.0;
    }

    // 三顆按鈕之間的分隔細線
    UIView *sepA = [[UIView alloc] initWithFrame:CGRectZero];
    sepA.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.18];
    sepA.translatesAutoresizingMaskIntoConstraints = NO;
    [dock addSubview:sepA];

    UIView *sepB = [[UIView alloc] initWithFrame:CGRectZero];
    sepB.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.18];
    sepB.translatesAutoresizingMaskIntoConstraints = NO;
    [dock addSubview:sepB];

    [self buildVideoControls];

    // 兩側點擊切換：掛在容器上（掛 scrollView 會被「停止慣性」吞掉第一下）
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
    tap.numberOfTapsRequired = 1;
    tap.cancelsTouchesInView = NO;
    tap.delaysTouchesBegan = NO;
    tap.delaysTouchesEnded = NO;
    tap.delegate = self;
    [self.view addGestureRecognizer:tap];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"關閉" forState:UIControlStateNormal];
    [close setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    [close addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    close.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:close];
    self.closeButton = close;

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;

    // 影片控制列改成懸浮膠囊：寬度以 320 為目標，螢幕太窄時讓安全區邊界取勝
    NSLayoutConstraint *videoBarWidth = [self.videoBar.widthAnchor constraintEqualToConstant:320.0];
    videoBarWidth.priority = UILayoutPriorityDefaultHigh;
    videoBarWidth.active = YES;

    // 索引數字固定在右上（圖片與影片頁一致）
    self.indexTrailingConstraint = [indexLabel.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16.0];
    self.indexTopConstraint = [indexLabel.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12.0];

    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [close.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16.0],
        [close.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8.0],
        // 即使安全區上邊距報告為 0，也至少給狀態列/時間欄留出 20pt
        [close.topAnchor constraintGreaterThanOrEqualToAnchor:self.view.topAnchor constant:20.0],

        self.indexTrailingConstraint,
        self.indexTopConstraint,
        [indexLabel.topAnchor constraintGreaterThanOrEqualToAnchor:self.view.topAnchor constant:20.0],
        [indexLabel.widthAnchor constraintEqualToConstant:76.0],
        [indexLabel.heightAnchor constraintEqualToConstant:24.0],

        [dock.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16.0],
        [dock.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-25.0],
        [dock.heightAnchor constraintEqualToConstant:34.0],

        [slideshow.leadingAnchor constraintEqualToAnchor:dock.leadingAnchor constant:8.0],
        [slideshow.centerYAnchor constraintEqualToAnchor:dock.centerYAnchor],
        [slideshow.widthAnchor constraintEqualToConstant:60.0],
        [slideshow.heightAnchor constraintEqualToConstant:34.0],

        [intervalButton.leadingAnchor constraintEqualToAnchor:slideshow.trailingAnchor],
        [intervalButton.centerYAnchor constraintEqualToAnchor:dock.centerYAnchor],
        [intervalButton.widthAnchor constraintEqualToConstant:56.0],
        [intervalButton.heightAnchor constraintEqualToConstant:34.0],

        [orderButton.leadingAnchor constraintEqualToAnchor:intervalButton.trailingAnchor],
        [orderButton.trailingAnchor constraintEqualToAnchor:dock.trailingAnchor constant:-8.0],
        [orderButton.centerYAnchor constraintEqualToAnchor:dock.centerYAnchor],
        [orderButton.widthAnchor constraintEqualToConstant:52.0],
        [orderButton.heightAnchor constraintEqualToConstant:34.0],

        [sepA.leadingAnchor constraintEqualToAnchor:slideshow.trailingAnchor],
        [sepA.centerYAnchor constraintEqualToAnchor:dock.centerYAnchor],
        [sepA.widthAnchor constraintEqualToConstant:1.0],
        [sepA.heightAnchor constraintEqualToConstant:16.0],

        [sepB.leadingAnchor constraintEqualToAnchor:intervalButton.trailingAnchor],
        [sepB.centerYAnchor constraintEqualToAnchor:dock.centerYAnchor],
        [sepB.widthAnchor constraintEqualToConstant:1.0],
        [sepB.heightAnchor constraintEqualToConstant:16.0],

        [self.videoBar.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.videoBar.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:12.0],
        [self.videoBar.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-12.0],
        [self.videoBar.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-68.0],
        [self.videoBar.heightAnchor constraintEqualToConstant:44.0],

        [self.playPauseButton.leadingAnchor constraintEqualToAnchor:self.videoBar.leadingAnchor constant:6.0],
        [self.playPauseButton.centerYAnchor constraintEqualToAnchor:self.videoBar.centerYAnchor],
        [self.playPauseButton.widthAnchor constraintEqualToConstant:32.0],
        [self.playPauseButton.heightAnchor constraintEqualToConstant:32.0],

        [self.videoSlider.leadingAnchor constraintEqualToAnchor:self.playPauseButton.trailingAnchor constant:4.0],
        [self.videoSlider.centerYAnchor constraintEqualToAnchor:self.videoBar.centerYAnchor],

        [self.videoTimeLabel.leadingAnchor constraintEqualToAnchor:self.videoSlider.trailingAnchor constant:8.0],
        [self.videoTimeLabel.centerYAnchor constraintEqualToAnchor:self.videoBar.centerYAnchor],
        [self.videoTimeLabel.widthAnchor constraintEqualToConstant:78.0],

        [self.speedButton.leadingAnchor constraintEqualToAnchor:self.videoTimeLabel.trailingAnchor constant:4.0],
        [self.speedButton.centerYAnchor constraintEqualToAnchor:self.videoBar.centerYAnchor],
        [self.speedButton.widthAnchor constraintEqualToConstant:44.0],
        [self.speedButton.heightAnchor constraintEqualToConstant:30.0],

        [self.muteButton.leadingAnchor constraintEqualToAnchor:self.speedButton.trailingAnchor constant:4.0],
        [self.muteButton.trailingAnchor constraintEqualToAnchor:self.videoBar.trailingAnchor constant:-6.0],
        [self.muteButton.centerYAnchor constraintEqualToAnchor:self.videoBar.centerYAnchor],
        [self.muteButton.widthAnchor constraintEqualToConstant:44.0],
        [self.muteButton.heightAnchor constraintEqualToConstant:30.0],
    ]];

    [self updateIndexLabel];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];

    CGSize size = self.view.bounds.size;
    if (size.width <= 0.0 || size.height <= 0.0) {
        return;
    }
    self.scrollView.contentSize = CGSizeMake(size.width * (CGFloat)self.paths.count, size.height);

    for (NSNumber *key in self.pageCache) {
        UIView *page = self.pageCache[key];
        NSInteger index = key.integerValue;
        page.frame = CGRectMake(size.width * (CGFloat)index, 0.0, size.width, size.height);
        for (CALayer *layer in page.layer.sublayers) {
            if ([layer isKindOfClass:[AVPlayerLayer class]]) {
                layer.frame = page.bounds;
            }
        }
    }

    CGPoint offset = CGPointMake(size.width * (CGFloat)self.currentIndex, 0.0);
    if (!CGPointEqualToPoint(self.scrollView.contentOffset, offset)) {
        [self.scrollView setContentOffset:offset animated:NO];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self ensurePageAt:self.currentIndex];
}

// 夑色背景配淺色狀態列文字，否則頂部時間會看不見
- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

- (BOOL)prefersStatusBarHidden {
    // 點中間隱藏組件時進入全螢幕，狀態列一起收起
    return self.chromeHidden;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    return self.chromeHidden;
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self stopSlideshow];
    for (AVPlayer *player in self.playerCache.allValues) {
        [player pause];
    }
}

- (void)dealloc {
    [_slideshowTimer invalidate];
    _slideshowTimer = nil;
    [self detachVideoObservers];
}

#pragma mark 分頁

- (void)ensurePageAt:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.paths.count) {
        return;
    }
    NSNumber *key = @(index);
    if (self.pageCache[key]) {
        if (XPPSPagerIsVideoPath(self.paths[(NSUInteger)index])) {
            AVPlayer *cachedPlayer = self.playerCache[key];
            if (cachedPlayer) {
                cachedPlayer.rate = self.playbackRate;
            }
        }
        [self syncVideoControlsForIndex:index];
        return;
    }

    CGSize size = self.view.bounds.size;
    NSString *path = self.paths[(NSUInteger)index];
    UIView *page = [[UIView alloc] initWithFrame:CGRectMake(size.width * (CGFloat)index, 0.0, size.width, size.height)];
    page.backgroundColor = [UIColor blackColor];

    if (XPPSPagerIsVideoPath(path)) {
        AVPlayer *player = [AVPlayer playerWithURL:[NSURL fileURLWithPath:path]];
        AVPlayerLayer *layer = [AVPlayerLayer playerLayerWithPlayer:player];
        layer.videoGravity = AVLayerVideoGravityResizeAspect;
        layer.frame = page.bounds;
        [page.layer addSublayer:layer];
        self.playerCache[key] = player;
        player.rate = self.playbackRate;
    } else {
        UIImageView *imageView = [[UIImageView alloc] initWithFrame:page.bounds];
        imageView.contentMode = UIViewContentModeScaleAspectFit;
        imageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [page addSubview:imageView];
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
            UIImage *image = [UIImage imageWithContentsOfFile:path];
            if (!image) {
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                imageView.image = image;
            });
        });
    }

    [self.scrollView addSubview:page];
    self.pageCache[key] = page;
    [self syncVideoControlsForIndex:index];
}

- (void)updateIndexLabel {
    if (self.paths.count == 0) {
        self.indexLabel.text = @"0 / 0";
        return;
    }
    self.indexLabel.text = [NSString stringWithFormat:@"%ld / %lu",
                            (long)(self.currentIndex + 1),
                            (unsigned long)self.paths.count];
}

- (void)scrollViewWillEndDragging:(UIScrollView *)scrollView
                     withVelocity:(CGPoint)velocity
              targetContentOffset:(inout CGPoint *)targetContentOffset {
    // 已取消循環：邊界滑動維持原本停住的行為
    CGFloat width = scrollView.bounds.size.width;
    NSInteger total = (NSInteger)self.paths.count;
    if (width <= 0.0 || total < 2) {
        return;
    }
    NSInteger lastIndex = total - 1;
    // 循環：最後一張再往下一張滑 → 接第一張；第一張往回滑 → 接最後一張
    if (velocity.x > 0.30 && self.currentIndex >= lastIndex) {
        self.pendingWrapTarget = 0;
    } else if (velocity.x < -0.30 && self.currentIndex <= 0) {
        self.pendingWrapTarget = lastIndex;
    }
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    if (!decelerate) {
        [self applyPendingWrapIfNeeded];
    }
}

- (void)applyPendingWrapIfNeeded {
    if (self.pendingWrapTarget < 0) {
        return;
    }
    NSInteger target = self.pendingWrapTarget;
    self.pendingWrapTarget = -1;
    [self goToIndex:target animated:NO];
    CGFloat width = self.view.bounds.size.width;
    [self.scrollView setContentOffset:CGPointMake(width * (CGFloat)target, 0.0) animated:NO];
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if (self.pendingWrapTarget >= 0) {
        [self applyPendingWrapIfNeeded];
        return;
    }
    [self commitScrollPosition];
}

- (void)scrollViewDidEndScrollingAnimation:(UIScrollView *)scrollView {
    [self commitScrollPosition];
}

- (void)commitScrollPosition {
    CGFloat width = self.view.bounds.size.width;
    if (width <= 0.0) {
        return;
    }
    NSInteger index = (NSInteger)floor((self.scrollView.contentOffset.x + width * 0.5) / width);
    NSInteger maxIndex = MAX((NSInteger)self.paths.count - 1, 0);
    index = MIN(MAX(index, 0), maxIndex);
    if (index == self.currentIndex) {
        return;
    }
    NSNumber *previous = @(self.currentIndex);
    if (self.playerCache[previous]) {
        [self.playerCache[previous] pause];
    }
    self.currentIndex = index;
    [self ensurePageAt:index];
    [self updateIndexLabel];
}

- (void)goToIndex:(NSInteger)index animated:(BOOL)animated {
    NSInteger maxIndex = (NSInteger)self.paths.count - 1;
    if (index < 0 || index > maxIndex) {
        return;
    }
    CGFloat width = self.view.bounds.size.width;
    [self.scrollView setContentOffset:CGPointMake(width * (CGFloat)index, 0.0) animated:animated];
    NSNumber *previous = @(self.currentIndex);
    if (self.playerCache[previous]) {
        [self.playerCache[previous] pause];
    }
    self.currentIndex = index;
    [self ensurePageAt:index];
    [self updateIndexLabel];
}

#pragma mark 幻燈片

- (void)slideshowTapped {
    if (self.slideshowActive) {
        [self stopSlideshow];
    } else {
        [self startSlideshow];
    }
}

- (void)startSlideshow {
    if (self.paths.count < 2) {
        return;
    }
    [self stopSlideshow];
    self.slideshowActive = YES;
    [self.slideshowButton setImage:[UIImage systemImageNamed:@"stop.fill"] forState:UIControlStateNormal];
    self.slideshowButton.tintColor = [UIColor colorWithRed:1.0 green:0.62 blue:0.2 alpha:1.0];
    self.slideshowButton.accessibilityLabel = @"停止幻燈片";
    [self scheduleNextSlide];
}

- (void)stopSlideshow {
    self.slideshowActive = NO;
    [self.slideshowTimer invalidate];
    self.slideshowTimer = nil;
    [self.slideshowButton setImage:[UIImage systemImageNamed:@"play.rectangle.fill"] forState:UIControlStateNormal];
    self.slideshowButton.tintColor = [UIColor whiteColor];
    self.slideshowButton.accessibilityLabel = @"幻燈片";
}

- (void)scheduleNextSlide {
    [self.slideshowTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.slideshowTimer = [NSTimer scheduledTimerWithTimeInterval:self.slideshowInterval
                                                          repeats:NO
                                                            block:^(NSTimer *timer) {
        XPPSAlbumPagerViewController *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.slideshowActive) {
            return;
        }
        NSInteger next = [strongSelf nextSlideshowIndex];
        if (next < 0 || next >= (NSInteger)strongSelf.paths.count) {
            [strongSelf stopSlideshow];
            return;
        }
        // 繞回前面的圖片時直接跳，避免整段往回捲動
        [strongSelf goToIndex:next animated:(next > strongSelf.currentIndex)];
        [strongSelf scheduleNextSlide];
    }];
}

- (BOOL)pagerPathAtIndexIsImage:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.paths.count) {
        return NO;
    }
    return !XPPSPagerIsVideoPath(self.paths[(NSUInteger)index]);
}

// 幻灯只服務圖片：影片一律跳過，沒有下一張圖片就結束幻灯
- (NSInteger)nextSlideshowIndex {
    if (self.randomOrder) {
        return [self nextRandomIndex];
    }
    NSInteger total = (NSInteger)self.paths.count;
    for (NSInteger i = self.currentIndex + 1; i < total; i++) {
        if ([self pagerPathAtIndexIsImage:i]) {
            return i;
        }
    }
    // 循環：到尾端繞回第一張圖片（只有一張圖片時仍停住）
    for (NSInteger i = 0; i < self.currentIndex; i++) {
        if ([self pagerPathAtIndexIsImage:i]) {
            return i;
        }
    }
    return -1;
}

#pragma mark 兩側點擊與按鈕

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    // 底部按鈕等 UIControl 不吃翻頁手勢；浮動膠囊本身也不翻頁
    UIView *node = touch.view;
    while (node) {
        if ([node isKindOfClass:[UIControl class]]) {
            return NO;
        }
        if (node == self.videoBar || node == self.slideDock) {
            return NO;
        }
        node = node.superview;
    }
    return YES;
}

- (void)handleTap:(UITapGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateEnded) {
        return;
    }
    CGFloat width = self.view.bounds.size.width;
    if (width <= 0.0) {
        return;
    }
    CGPoint point = [gesture locationInView:self.view];
    // 組件已隱藏：任一處點擊先叫回來
    if (self.chromeHidden) {
        [self setChromeHidden:NO];
        return;
    }
    if (point.y < 70.0) {
        return;
    }
    // 以目前可見頁為基準：動畫途中 currentIndex 可能已超前，會造成「要點兩下」
    NSInteger total = (NSInteger)self.paths.count;
    NSInteger base = (NSInteger)((self.scrollView.contentOffset.x / width) + 0.5);
    if (base < 0 || base >= total) {
        base = self.currentIndex;
    }
    if (point.x <= width * 0.33) {
        [self goToIndex:base - 1 animated:YES];
    } else if (point.x >= width * 0.67) {
        [self goToIndex:base + 1 animated:YES];
    } else {
        // 中間三分之一：點一下隱藏浮動組件
        [self setChromeHidden:YES];
    }
}

- (void)intervalTapped {
    NSArray<NSNumber *> *options = @[@0.5, @1.0, @1.5, @2.0, @2.5, @3.0, @4.0, @5.0, @6.0, @8.0, @10.0];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"幻燈片間隔"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    for (NSNumber *option in options) {
        NSString *title = [NSString stringWithFormat:@"%.1f 秒", option.doubleValue];
        [sheet addAction:[UIAlertAction actionWithTitle:title
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            weakSelf.slideshowInterval = option.doubleValue;
            [weakSelf.intervalButton setTitle:title forState:UIControlStateNormal];
            if (weakSelf.slideshowActive) {
                [weakSelf scheduleNextSlide];
            }
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    if (sheet.popoverPresentationController) {
        sheet.popoverPresentationController.sourceView = self.intervalButton;
        sheet.popoverPresentationController.sourceRect = self.intervalButton.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)orderTapped {
    self.randomOrder = !self.randomOrder;
    if (!self.playedIndexes) {
        self.playedIndexes = [NSMutableSet set];
    }
    [self.playedIndexes removeAllObjects];
    [self.orderButton setImage:[UIImage systemImageNamed:@"arrow.triangle.2.circlepath"]
                      forState:UIControlStateNormal];
    self.orderButton.tintColor = self.randomOrder ? [UIColor colorWithRed:1.0 green:0.62 blue:0.2 alpha:1.0]
                                                 : [UIColor whiteColor];
    self.orderButton.accessibilityLabel = self.randomOrder ? @"隨機順序" : @"順序播放";

    // 打亂瀏覽順序：整份重新洗牌（不再把目前這張釘在最前面，否則畫面看起來沒變）
    NSString *currentPath = nil;
    if (self.currentIndex >= 0 && self.currentIndex < (NSInteger)self.paths.count) {
        currentPath = self.paths[(NSUInteger)self.currentIndex];
    }

    if (self.randomOrder) {
        NSArray<NSString *> *previous = self.paths;
        NSMutableArray<NSString *> *result = nil;
        NSInteger attempt = 0;
        do {
            result = [self.paths mutableCopy];
            for (NSInteger i = (NSInteger)result.count - 1; i > 0; i--) {
                uint32_t j = arc4random_uniform((uint32_t)(i + 1));
                [result exchangeObjectAtIndex:(NSUInteger)i withObjectAtIndex:j];
            }
            attempt += 1;
        } while (attempt < 6 && previous.count > 1 && [result isEqualToArray:previous]);

        // 連續撞到完全相同：直接輪轉一位，保證排列一定不同
        if (previous.count > 1 && [result isEqualToArray:previous]) {
            NSString *first = result.firstObject;
            [result removeObjectAtIndex:0];
            [result addObject:first];
        }

        self.paths = result;
        // 從洗牌後的第一張開始，按下後的效果立刻看得見
        [self rebuildPagesKeepingIndex:0];
    } else {
        NSArray<NSString *> *origin = self.originalPaths ?: self.paths;
        NSInteger index = 0;
        if (currentPath) {
            NSUInteger found = [origin indexOfObject:currentPath];
            if (found != NSNotFound) {
                index = (NSInteger)found;
            }
        }
        self.paths = origin;
        [self rebuildPagesKeepingIndex:index];
    }

    [self.playedIndexes addObject:@(self.currentIndex)];

    if (self.slideshowActive) {
        [self scheduleNextSlide];
    }
}

- (void)rebuildPagesKeepingIndex:(NSInteger)index {
    for (UIView *page in self.pageCache.allValues) {
        [page removeFromSuperview];
    }
    [self.pageCache removeAllObjects];
    [self detachVideoObservers];
    for (AVPlayer *player in self.playerCache.allValues) {
        [player pause];
    }
    [self.playerCache removeAllObjects];

    NSInteger total = (NSInteger)self.paths.count;
    NSInteger target = index;
    if (target < 0) {
        target = 0;
    }
    if (total > 0 && target > total - 1) {
        target = total - 1;
    }
    self.currentIndex = target;
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
    [self ensurePageAt:self.currentIndex];
    [self updateIndexLabel];
    CGFloat width = self.view.bounds.size.width;
    [self.scrollView setContentOffset:CGPointMake(width * (CGFloat)self.currentIndex, 0.0) animated:NO];
}

- (NSInteger)nextRandomIndex {
    NSInteger total = (NSInteger)self.paths.count;
    if (total <= 1) {
        return -1;
    }
    if (!self.playedIndexes) {
        self.playedIndexes = [NSMutableSet set];
    }
    [self.playedIndexes addObject:@(self.currentIndex)];

    NSMutableArray<NSNumber *> *candidates = [NSMutableArray array];
    for (NSInteger i = 0; i < total; i++) {
        if (![self.playedIndexes containsObject:@(i)] && [self pagerPathAtIndexIsImage:i]) {
            [candidates addObject:@(i)];
        }
    }
    if (candidates.count == 0) {
        [self.playedIndexes removeAllObjects];
        [self.playedIndexes addObject:@(self.currentIndex)];
        for (NSInteger i = 0; i < total; i++) {
            if (i != self.currentIndex && [self pagerPathAtIndexIsImage:i]) {
                [candidates addObject:@(i)];
            }
        }
    }
    if (candidates.count == 0) {
        return -1;
    }
    uint32_t pick = arc4random_uniform((uint32_t)candidates.count);
    return candidates[pick].integerValue;
}

#pragma mark 影片播放控制列

- (UIButton *)buildPagerControlButton:(NSString *)title action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumScaleFactor = 0.7;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)buildVideoControls {
    if (self.videoBar) {
        return;
    }

    UIView *bar = [[UIView alloc] initWithFrame:CGRectZero];
    bar.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    bar.layer.cornerRadius = 16.0;
    bar.layer.shadowColor = [UIColor blackColor].CGColor;
    bar.layer.shadowOpacity = 0.35;
    bar.layer.shadowRadius = 8.0;
    bar.layer.shadowOffset = CGSizeMake(0.0, 3.0);
    bar.hidden = YES;
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:bar];
    self.videoBar = bar;

    UIButton *playPause = [UIButton buttonWithType:UIButtonTypeSystem];
    playPause.backgroundColor = [UIColor colorWithRed:1.0 green:0.62 blue:0.2 alpha:0.95];
    playPause.tintColor = [UIColor whiteColor];
    playPause.layer.cornerRadius = 16.0;
    [playPause setImage:[UIImage systemImageNamed:@"play.fill"] forState:UIControlStateNormal];
    [playPause addTarget:self action:@selector(playPauseTapped) forControlEvents:UIControlEventTouchUpInside];
    playPause.accessibilityLabel = @"播放";
    playPause.translatesAutoresizingMaskIntoConstraints = NO;
    [bar addSubview:playPause];
    self.playPauseButton = playPause;

    UISlider *slider = [[UISlider alloc] initWithFrame:CGRectZero];
    slider.minimumValue = 0.0;
    slider.maximumValue = 1.0;
    slider.continuous = YES;
    slider.minimumTrackTintColor = [UIColor colorWithRed:1.0 green:0.62 blue:0.2 alpha:1.0];
    slider.maximumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.35];
    [slider addTarget:self action:@selector(videoSliderTouchDown) forControlEvents:UIControlEventTouchDown];
    [slider addTarget:self action:@selector(videoSliderChanged) forControlEvents:UIControlEventValueChanged];
    [slider addTarget:self action:@selector(videoSliderTouchUp)
     forControlEvents:(UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel)];
    slider.translatesAutoresizingMaskIntoConstraints = NO;
    [bar addSubview:slider];
    self.videoSlider = slider;

    UILabel *timeLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    timeLabel.textColor = [UIColor whiteColor];
    timeLabel.font = [UIFont monospacedDigitSystemFontOfSize:11.0 weight:UIFontWeightRegular];
    timeLabel.textAlignment = NSTextAlignmentCenter;
    timeLabel.text = @"0:00/--:--";
    timeLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [bar addSubview:timeLabel];
    self.videoTimeLabel = timeLabel;

    UIButton *speed = [self buildPagerControlButton:@"1.0x" action:@selector(speedTapped)];
    speed.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.16];
    speed.layer.cornerRadius = 11.0;
    [bar addSubview:speed];
    self.speedButton = speed;

    UIButton *mute = [UIButton buttonWithType:UIButtonTypeSystem];
    mute.tintColor = [UIColor whiteColor];
    mute.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.16];
    mute.layer.cornerRadius = 11.0;
    [mute setImage:[UIImage systemImageNamed:@"speaker.wave.2.fill"] forState:UIControlStateNormal];
    [mute addTarget:self action:@selector(muteTapped) forControlEvents:UIControlEventTouchUpInside];
    mute.accessibilityLabel = @"靜音";
    mute.translatesAutoresizingMaskIntoConstraints = NO;
    [bar addSubview:mute];
    self.muteButton = mute;
}

- (void)setVideoControlsVisible:(BOOL)visible {
    if (!self.videoBar || self.videoBar.hidden == !visible) {
        return;
    }
    self.videoBar.hidden = !visible;
}

- (void)syncVideoControlsForIndex:(NSInteger)index {
    BOOL isVideo = (index >= 0 && index < (NSInteger)self.paths.count &&
                    XPPSPagerIsVideoPath(self.paths[(NSUInteger)index]));
    // 影片頁不顯示幻灯類／排序按鈕（間隔只服務於幻灯，一併隱藏）
    self.slideshowButton.hidden = isVideo;
    self.intervalButton.hidden = isVideo;
    self.orderButton.hidden = isVideo;
    self.slideDock.hidden = isVideo;
    // 索引數字固定在右上，切頁不需要換位置
    if (isVideo && self.slideshowActive) {
        [self stopSlideshow];
    }
    if (!self.videoBar) {
        return;
    }
    AVPlayer *player = isVideo ? self.playerCache[@(index)] : nil;
    if (!player) {
        [self setVideoControlsVisible:NO];
        [self detachVideoObservers];
        return;
    }
    if (self.controlsPlayer != player || self.controlsIndex != index) {
        [self attachVideoObserversToPlayer:player index:index];
    }
    [self setVideoControlsVisible:YES];
    [self refreshVideoButtons];
    [self refreshVideoProgress];
}

- (void)attachVideoObserversToPlayer:(AVPlayer *)player index:(NSInteger)index {
    [self detachVideoObservers];
    self.controlsPlayer = player;
    self.controlsIndex = index;
    __weak typeof(self) weakSelf = self;
    self.timeObserverToken = [player addPeriodicTimeObserverForInterval:CMTimeMake(1, 4)
                                                                 queue:dispatch_get_main_queue()
                                                            usingBlock:^(CMTime time) {
        (void)time;
        [weakSelf refreshVideoProgress];
    }];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(videoDidPlayToEnd:)
                                                 name:AVPlayerItemDidPlayToEndTimeNotification
                                               object:player.currentItem];
}

- (void)detachVideoObservers {
    if (self.controlsPlayer && self.timeObserverToken) {
        [self.controlsPlayer removeTimeObserver:self.timeObserverToken];
    }
    self.timeObserverToken = nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self
                                                    name:AVPlayerItemDidPlayToEndTimeNotification
                                                  object:nil];
    self.controlsPlayer = nil;
    self.scrubbing = NO;
}

- (void)refreshVideoProgress {
    AVPlayer *player = self.controlsPlayer;
    if (!player || !self.videoSlider) {
        return;
    }
    double current = CMTimeGetSeconds(player.currentTime);
    if (!isfinite(current) || current < 0.0) {
        current = 0.0;
    }
    AVPlayerItem *item = player.currentItem;
    double duration = item ? CMTimeGetSeconds(item.duration) : NAN;
    BOOL hasDuration = isfinite(duration) && duration > 0.0;

    self.videoSlider.enabled = hasDuration;
    if (hasDuration) {
        self.videoSlider.maximumValue = (float)duration;
    }
    if (!self.scrubbing) {
        self.videoSlider.value = (float)(hasDuration ? MIN(current, duration) : 0.0);
    }
    self.videoTimeLabel.text = [NSString stringWithFormat:@"%@/%@",
                                XPPSPagerTimeString(current),
                                XPPSPagerTimeString(hasDuration ? duration : NAN)];
    [self refreshPlayPauseTitle];
}

- (void)refreshVideoButtons {
    [self.speedButton setTitle:[NSString stringWithFormat:@"%.1fx", self.playbackRate]
                      forState:UIControlStateNormal];
    BOOL muted = self.controlsPlayer.muted;
    [self.muteButton setImage:[UIImage systemImageNamed:(muted ? @"speaker.slash.fill" : @"speaker.wave.2.fill")]
                     forState:UIControlStateNormal];
    self.muteButton.tintColor = muted ? [UIColor colorWithRed:1.0 green:0.62 blue:0.2 alpha:1.0]
                                      : [UIColor whiteColor];
    self.muteButton.accessibilityLabel = muted ? @"取消靜音" : @"靜音";
}

- (void)refreshPlayPauseTitle {
    AVPlayer *player = self.controlsPlayer;
    if (!player) {
        return;
    }
    BOOL playing = player.rate > 0.0;
    BOOL ended = NO;
    if (!playing && player.currentItem) {
        double duration = CMTimeGetSeconds(player.currentItem.duration);
        double current = CMTimeGetSeconds(player.currentTime);
        ended = isfinite(duration) && duration > 0.0 && isfinite(current) && current >= duration - 0.05;
    }
    NSString *symbol = playing ? @"pause.fill" : (ended ? @"arrow.counterclockwise" : @"play.fill");
    [self.playPauseButton setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
    self.playPauseButton.accessibilityLabel = playing ? @"暫停" : (ended ? @"重播" : @"播放");
}

- (void)playPauseTapped {
    AVPlayer *player = self.controlsPlayer;
    if (!player) {
        return;
    }
    if (player.rate > 0.0) {
        [player pause];
        [self refreshPlayPauseTitle];
        return;
    }
    double duration = CMTimeGetSeconds(player.currentItem.duration);
    double current = CMTimeGetSeconds(player.currentTime);
    if (isfinite(duration) && duration > 0.0 && isfinite(current) && current >= duration - 0.05) {
        [player seekToTime:kCMTimeZero toleranceBefore:CMTimeMake(1, 10) toleranceAfter:CMTimeMake(1, 10)];
    }
    player.rate = self.playbackRate;
    [self refreshPlayPauseTitle];
    [self refreshVideoProgress];
}

- (void)speedTapped {
    NSArray<NSNumber *> *options = @[@1.0, @1.5, @2.0];
    NSUInteger next = 0;
    for (NSUInteger i = 0; i < options.count; i++) {
        if (fabs(options[i].doubleValue - (double)self.playbackRate) < 0.01) {
            next = (i + 1) % options.count;
            break;
        }
    }
    self.playbackRate = (float)options[next].doubleValue;
    if (self.controlsPlayer.rate > 0.0) {
        self.controlsPlayer.rate = self.playbackRate;
    }
    [self refreshVideoButtons];
}

- (void)muteTapped {
    AVPlayer *player = self.controlsPlayer;
    if (!player) {
        return;
    }
    player.muted = !player.muted;
    [self refreshVideoButtons];
}

- (void)videoSliderTouchDown {
    self.scrubbing = YES;
}

- (void)videoSliderChanged {
    double duration = self.controlsPlayer ? CMTimeGetSeconds(self.controlsPlayer.currentItem.duration) : NAN;
    self.videoTimeLabel.text = [NSString stringWithFormat:@"%@/%@",
                                XPPSPagerTimeString((double)self.videoSlider.value),
                                XPPSPagerTimeString(duration)];
}

- (void)videoSliderTouchUp {
    self.scrubbing = NO;
    AVPlayer *player = self.controlsPlayer;
    if (!player) {
        return;
    }
    CMTime target = CMTimeMakeWithSeconds((double)self.videoSlider.value, 600);
    [player seekToTime:target toleranceBefore:CMTimeMake(1, 10) toleranceAfter:CMTimeMake(1, 10)];
}

- (void)videoDidPlayToEnd:(NSNotification *)notification {
    if (!self.controlsPlayer || notification.object != self.controlsPlayer.currentItem) {
        return;
    }
    [self refreshVideoProgress];
}

- (void)setChromeHidden:(BOOL)hidden {
    if (self.chromeHidden == hidden) {
        return;
    }
    _chromeHidden = hidden;
    CGFloat alpha = hidden ? 0.0 : 1.0;
    [UIView animateWithDuration:0.2
                          delay:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.closeButton.alpha = alpha;
        self.indexLabel.alpha = alpha;
        self.slideDock.alpha = alpha;
        self.videoBar.alpha = alpha;
        // 狀態列與 Home Indicator 跟著全螢幕一起進出
        [self setNeedsStatusBarAppearanceUpdate];
        [self setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
                     completion:nil];
}

- (void)closeTapped {
    [self detachVideoObservers];
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end
