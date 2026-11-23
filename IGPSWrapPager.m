//
//  IGPSWrapPager.m
//  三頁輪替分頁器：左右滑動無縫環繞
//

#import "IGPSWrapPager.h"

#import <AVFoundation/AVFoundation.h>

static NSArray<NSString *> *IGPSWrapVideoExtensions(void) {
    static NSArray<NSString *> *list = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        list = @[@"mp4", @"mov", @"m4v", @"avi", @"mkv", @"webm", @"ts"];
    });
    return list;
}

static BOOL IGPSWrapIsVideo(NSString *path) {
    return [IGPSWrapVideoExtensions() containsObject:path.pathExtension.lowercaseString];
}

#pragma mark - 單頁內容

@interface IGPSWrapPageView : UIView
@property (nonatomic, strong) UIImageView *imageView;
@property (nonatomic, strong) AVPlayer *player;
@property (nonatomic, strong) AVPlayerLayer *playerLayer;
@property (nonatomic, copy) NSString *currentPath;
- (void)configureWithPath:(NSString *)path;
- (void)pausePlayback;
@end

@implementation IGPSWrapPageView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor blackColor];
        _imageView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _imageView.contentMode = UIViewContentModeScaleAspectFit;
        _imageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:_imageView];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.imageView.frame = self.bounds;
    self.playerLayer.frame = self.bounds;
}

- (void)pausePlayback {
    [self.player pause];
}

- (void)configureWithPath:(NSString *)path {
    [self pausePlayback];
    self.player = nil;
    self.playerLayer.hidden = YES;
    self.imageView.image = nil;
    self.currentPath = path;

    if (path.length == 0) {
        return;
    }

    if (IGPSWrapIsVideo(path)) {
        AVPlayer *player = [AVPlayer playerWithURL:[NSURL fileURLWithPath:path]];
        self.player = player;
        if (!self.playerLayer) {
            self.playerLayer = [AVPlayerLayer playerLayerWithPlayer:player];
            self.playerLayer.videoGravity = AVLayerVideoGravityResizeAspect;
            [self.layer addSublayer:self.playerLayer];
        } else {
            self.playerLayer.player = player;
        }
        self.playerLayer.hidden = NO;
        self.playerLayer.frame = self.bounds;
        [player play];
        return;
    }

    NSString *pathCopy = path;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
        UIImage *image = [UIImage imageWithContentsOfFile:pathCopy];
        if (!image) {
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([weakSelf.currentPath isEqualToString:pathCopy]) {
                weakSelf.imageView.image = image;
            }
        });
    });
}

@end

#pragma mark - 分頁器

@interface IGPSWrapPagerViewController () <UIScrollViewDelegate>

@property (nonatomic, copy) NSArray<NSString *> *paths;
@property (nonatomic, assign) NSInteger currentIndex;
@property (nonatomic, assign) BOOL recentering;
@property (nonatomic, assign) BOOL didInitialLayout;

@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) IGPSWrapPageView *leftPage;
@property (nonatomic, strong) IGPSWrapPageView *centerPage;
@property (nonatomic, strong) IGPSWrapPageView *rightPage;

@property (nonatomic, strong) UILabel *indexLabel;
@property (nonatomic, strong) UIButton *slideshowButton;
@property (nonatomic, strong) UIButton *intervalButton;
@property (nonatomic, strong) UIButton *orderButton;

@property (nonatomic, assign) NSTimeInterval slideshowInterval;
@property (nonatomic, assign) BOOL randomOrder;
@property (nonatomic, strong) NSMutableSet<NSNumber *> *playedIndexes;
@property (nonatomic, strong) NSTimer *slideshowTimer;
@property (nonatomic, assign) BOOL slideshowActive;

@end

@implementation IGPSWrapPagerViewController

- (instancetype)initWithPaths:(NSArray<NSString *> *)paths startIndex:(NSInteger)index {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _paths = [paths copy] ?: @[];
        NSInteger maxIndex = (NSInteger)_paths.count - 1;
        if (maxIndex < 0) {
            maxIndex = 0;
        }
        _currentIndex = MIN(MAX(index, 0), maxIndex);
        _slideshowInterval = 3.0;
        _playedIndexes = [NSMutableSet set];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];

    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:CGRectZero];
    scroll.pagingEnabled = YES;
    scroll.showsHorizontalScrollIndicator = NO;
    scroll.bounces = YES;
    scroll.delegate = self;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];
    self.scrollView = scroll;

    self.leftPage = [[IGPSWrapPageView alloc] initWithFrame:CGRectZero];
    self.centerPage = [[IGPSWrapPageView alloc] initWithFrame:CGRectZero];
    self.rightPage = [[IGPSWrapPageView alloc] initWithFrame:CGRectZero];
    [scroll addSubview:self.leftPage];
    [scroll addSubview:self.centerPage];
    [scroll addSubview:self.rightPage];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
    tap.cancelsTouchesInView = NO;
    [scroll addGestureRecognizer:tap];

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

    self.intervalButton = [self makeBarButtonWithTitle:
                            [NSString stringWithFormat:@"%.1f秒", self.slideshowInterval]
                                                 action:@selector(intervalTapped)];
    self.orderButton = [self makeBarButtonWithTitle:@"順序" action:@selector(orderTapped)];
    self.slideshowButton = [self makeBarButtonWithTitle:@"幻燈片" action:@selector(slideshowTapped)];
    [self.view addSubview:self.intervalButton];
    [self.view addSubview:self.orderButton];
    [self.view addSubview:self.slideshowButton];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"關閉" forState:UIControlStateNormal];
    [close setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    [close addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    close.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:close];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [close.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16.0],
        [close.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8.0],

        [indexLabel.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16.0],
        [indexLabel.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-24.0],
        [indexLabel.widthAnchor constraintEqualToConstant:76.0],
        [indexLabel.heightAnchor constraintEqualToConstant:22.0],

        [self.orderButton.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16.0],
        [self.orderButton.centerYAnchor constraintEqualToAnchor:indexLabel.centerYAnchor],
        [self.orderButton.widthAnchor constraintEqualToConstant:56.0],
        [self.orderButton.heightAnchor constraintEqualToConstant:32.0],

        [self.intervalButton.trailingAnchor constraintEqualToAnchor:self.orderButton.leadingAnchor constant:-8.0],
        [self.intervalButton.centerYAnchor constraintEqualToAnchor:indexLabel.centerYAnchor],
        [self.intervalButton.widthAnchor constraintEqualToConstant:64.0],
        [self.intervalButton.heightAnchor constraintEqualToConstant:32.0],

        [self.slideshowButton.trailingAnchor constraintEqualToAnchor:self.intervalButton.leadingAnchor constant:-8.0],
        [self.slideshowButton.centerYAnchor constraintEqualToAnchor:indexLabel.centerYAnchor],
        [self.slideshowButton.widthAnchor constraintEqualToConstant:64.0],
        [self.slideshowButton.heightAnchor constraintEqualToConstant:32.0],
    ]];
}

- (UIButton *)makeBarButtonWithTitle:(NSString *)title action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
    button.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    button.layer.cornerRadius = 16.0;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    return button;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];

    CGSize size = self.view.bounds.size;
    if (size.width <= 0.0 || size.height <= 0.0) {
        return;
    }
    self.leftPage.frame = CGRectMake(0.0, 0.0, size.width, size.height);
    self.centerPage.frame = CGRectMake(size.width, 0.0, size.width, size.height);
    self.rightPage.frame = CGRectMake(size.width * 2.0, 0.0, size.width, size.height);
    self.scrollView.contentSize = CGSizeMake(size.width * 3.0, size.height);

    if (!self.didInitialLayout) {
        self.didInitialLayout = YES;
        self.scrollView.contentOffset = CGPointMake(size.width, 0.0);
        [self renderSlots];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self renderSlots];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self stopSlideshow];
    [self.leftPage pausePlayback];
    [self.centerPage pausePlayback];
    [self.rightPage pausePlayback];
}

- (void)dealloc {
    [_slideshowTimer invalidate];
    _slideshowTimer = nil;
}

#pragma mark 槽位渲染

- (NSString *)pathAtIndex:(NSInteger)index {
    NSInteger total = (NSInteger)self.paths.count;
    if (total <= 0) {
        return nil;
    }
    while (index < 0) {
        index += total;
    }
    index = index % total;
    return self.paths[(NSUInteger)index];
}

- (void)renderSlots {
    NSInteger total = (NSInteger)self.paths.count;
    if (total == 0) {
        [self.leftPage configureWithPath:nil];
        [self.centerPage configureWithPath:nil];
        [self.rightPage configureWithPath:nil];
        [self updateIndexLabel];
        return;
    }
    [self.leftPage configureWithPath:[self pathAtIndex:self.currentIndex - 1]];
    [self.centerPage configureWithPath:[self pathAtIndex:self.currentIndex]];
    [self.rightPage configureWithPath:[self pathAtIndex:self.currentIndex + 1]];
    [self updateIndexLabel];
}

- (void)updateIndexLabel {
    NSInteger total = (NSInteger)self.paths.count;
    if (total == 0) {
        self.indexLabel.text = @"0 / 0";
        return;
    }
    self.indexLabel.text = [NSString stringWithFormat:@"%ld / %ld",
                            (long)(self.currentIndex + 1), (long)total];
}

- (void)recenterSilently {
    CGFloat width = self.view.bounds.size.width;
    if (width <= 0.0) {
        return;
    }
    self.recentering = YES;
    self.scrollView.contentOffset = CGPointMake(width, 0.0);
    self.recentering = NO;
}

#pragma mark UIScrollViewDelegate

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if (self.recentering) {
        return;
    }
    [self settleOnCurrentSlot];
}

- (void)scrollViewDidEndScrollingAnimation:(UIScrollView *)scrollView {
    if (self.recentering) {
        return;
    }
    [self settleOnCurrentSlot];
}

- (void)settleOnCurrentSlot {
    CGFloat width = self.view.bounds.size.width;
    if (width <= 0.0) {
        return;
    }
    NSInteger total = (NSInteger)self.paths.count;
    if (total == 0) {
        return;
    }
    NSInteger slot = (NSInteger)floor((self.scrollView.contentOffset.x + width * 0.5) / width);
    if (slot <= 0) {
        self.currentIndex = [self wrappedIndex:self.currentIndex - 1];
    } else if (slot >= 2) {
        self.currentIndex = [self wrappedIndex:self.currentIndex + 1];
    }
    [self renderSlots];
    [self recenterSilently];
}

- (NSInteger)wrappedIndex:(NSInteger)index {
    NSInteger total = (NSInteger)self.paths.count;
    if (total <= 0) {
        return 0;
    }
    while (index < 0) {
        index += total;
    }
    return index % total;
}

#pragma mark 切換

- (void)goToIndex:(NSInteger)index animated:(BOOL)animated {
    NSInteger total = (NSInteger)self.paths.count;
    if (total == 0) {
        return;
    }
    NSInteger target = [self wrappedIndex:index];
    if (target == self.currentIndex) {
        return;
    }
    CGFloat width = self.view.bounds.size.width;
    BOOL neighbor = (target == [self wrappedIndex:self.currentIndex + 1]);
    BOOL previous = (target == [self wrappedIndex:self.currentIndex - 1]);

    if (animated && width > 0.0 && (neighbor || previous)) {
        CGFloat x = width * (neighbor ? 2.0 : 0.0);
        [self.scrollView setContentOffset:CGPointMake(x, 0.0) animated:YES];
        self.currentIndex = target;
        return;
    }

    self.currentIndex = target;
    [self renderSlots];
    [self recenterSilently];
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
    if (point.y < 70.0) {
        return;
    }
    if (point.x <= width * 0.33) {
        [self goToIndex:self.currentIndex - 1 animated:YES];
    } else if (point.x >= width * 0.67) {
        [self goToIndex:self.currentIndex + 1 animated:YES];
    }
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
    [self.slideshowButton setTitle:@"停止" forState:UIControlStateNormal];
    [self.playedIndexes removeAllObjects];
    [self.playedIndexes addObject:@(self.currentIndex)];
    [self scheduleNextSlide];
}

- (void)stopSlideshow {
    self.slideshowActive = NO;
    [self.slideshowTimer invalidate];
    self.slideshowTimer = nil;
    [self.slideshowButton setTitle:@"幻燈片" forState:UIControlStateNormal];
}

- (void)scheduleNextSlide {
    [self.slideshowTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.slideshowTimer = [NSTimer scheduledTimerWithTimeInterval:self.slideshowInterval
                                                          repeats:NO
                                                            block:^(NSTimer *timer) {
        IGPSWrapPagerViewController *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.slideshowActive) {
            return;
        }
        NSInteger next = strongSelf.randomOrder ? [strongSelf nextRandomIndex] : strongSelf.currentIndex + 1;
        if (strongSelf.paths.count == 0) {
            [strongSelf stopSlideshow];
            return;
        }
        if (next < 0) {
            [strongSelf stopSlideshow];
            return;
        }
        [strongSelf goToIndex:next animated:YES];
        [strongSelf scheduleNextSlide];
    }];
}

- (NSInteger)nextRandomIndex {
    NSInteger total = (NSInteger)self.paths.count;
    if (total <= 1) {
        return -1;
    }
    [self.playedIndexes addObject:@(self.currentIndex)];
    NSMutableArray<NSNumber *> *candidates = [NSMutableArray array];
    for (NSInteger i = 0; i < total; i++) {
        if (![self.playedIndexes containsObject:@(i)]) {
            [candidates addObject:@(i)];
        }
    }
    if (candidates.count == 0) {
        [self.playedIndexes removeAllObjects];
        [self.playedIndexes addObject:@(self.currentIndex)];
        for (NSInteger i = 0; i < total; i++) {
            if (i != self.currentIndex) {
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

#pragma mark 按鈕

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
    [self.playedIndexes removeAllObjects];
    [self.playedIndexes addObject:@(self.currentIndex)];
    [self.orderButton setTitle:(self.randomOrder ? @"隨機" : @"順序") forState:UIControlStateNormal];
    [self.orderButton setTitleColor:(self.randomOrder ? [UIColor colorWithRed:1.0 green:0.62 blue:0.2 alpha:1.0]
                                                      : [UIColor whiteColor])
                           forState:UIControlStateNormal];
    if (self.slideshowActive) {
        [self scheduleNextSlide];
    }
}

- (void)closeTapped {
    [self stopSlideshow];
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end
