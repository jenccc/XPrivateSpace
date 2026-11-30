// XPrivateSpace —— 私密空間容器，內嵌 X 網頁（臨時工作階段）
//
// 設計要點：
// 1) WKWebView 使用 nonPersistentDataStore：cookie／cache／localStorage 只存在記憶體，
//    關閉私密空間即失效，不與 Safari 或宿主 App 自身的 X 登入狀態共用。
// 2) 入口為「三指長按」，手勢設 cancelsTouchesInView=NO，盡量不吃掉宿主原有觸控。
//    不假設宿主是哪個 App：任何 bundle 注入都能開啟；無 UIKit 的進程自動跳過。
// 4) 私密空間內長按圖片 → JS 把圖片 URL 傳回原生下載，寫入本 App 容器的
//    Documents/XPPrivateSpace/Images，不寫入系統相簿。
// 3) 首次進入設定至少 4 位數字密碼，只存 SHA-256 摘要於宿主 App 的 NSUserDefaults。
//    限制：這是 UI 層門檻，不是加密保護；能讀取該 App 偏好檔的人仍可清除。

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import "XPPSMenu.h"
// 本機 SDK（16.4／26.0）既沒有 WebKit 標頭，也沒有 WebKit.tbd 存根，
// 無法在連結期引用 WKWebView 系列類別。這裡只宣告「角色協議」，真正的類別在
// 執行時以 NSClassFromString 取得；宿主程序若沒載入 WebKit，就退回顯示提示、不崩潰。
@protocol WKNavigationDelegate <NSObject>
@optional
- (void)webView:(id)webView didFinishNavigation:(id)navigation;
- (void)webViewWebContentProcessDidTerminate:(id)webView;
- (void)webView:(id)webView didFailProvisionalNavigation:(id)navigation withError:(NSError *)error;
@end

// target=_blank ／ window.open 會走 createWebView：WKWebView 預設不開新視窗，
// 若不實作，X 的「服務策略／隱私政策」這類連結會點擊無反應。
@protocol WKUIDelegate <NSObject>
@optional
- (id)webView:(id)webView createWebViewWithConfiguration:(id)configuration
    forNavigationAction:(id)navigationAction windowFeatures:(id)windowFeatures;
@end

@protocol XPPSNavigationAction <NSObject>
@property (nonatomic, readonly) NSURLRequest *request;
@end

@protocol XPPSDataStore <NSObject>
- (void)removeDataOfTypes:(NSSet *)dataTypes
            modifiedSince:(NSDate *)date
        completionHandler:(void (^)(void))completionHandler;
@end

@protocol WKScriptMessageHandler <NSObject>
- (void)userContentController:(id)userContentController didReceiveScriptMessage:(id)message;
@end

@protocol XPPSUserContentController <NSObject>
- (void)addUserScript:(id)userScript;
// 圖片下載 channel：JS 傳回圖片 URL，原生負責下載與落盤
- (void)addScriptMessageHandler:(id)handler name:(NSString *)name;
- (void)removeScriptMessageHandlerForName:(NSString *)name;
@end

@protocol XPPSConfiguration <NSObject>
- (instancetype)init;
@property (nonatomic, assign) id websiteDataStore;
@property (nonatomic, assign) id<XPPSUserContentController> userContentController;
@property (nonatomic, assign) BOOL allowsInlineMediaPlayback;
@property (nonatomic, assign) NSUInteger mediaTypesRequiringUserActionForPlayback;
@end

// WKWebView 的替身宣告：僅供型別檢查，物件在執行時由 NSClassFromString 建立，
// 因此不需要 WebKit 的連結期符號。
@interface XPPSWebViewStub : UIView
- (instancetype)initWithFrame:(CGRect)frame configuration:(id)configuration;
@property (nonatomic, assign) id<WKNavigationDelegate> navigationDelegate;
@property (nonatomic, assign) id<WKUIDelegate> UIDelegate;
@property (nonatomic, readonly) id<XPPSConfiguration> configuration;
@property (nonatomic, assign) BOOL allowsBackForwardNavigationGestures;
@property (nonatomic, assign) BOOL allowsLinkPreview;
@property (nonatomic, copy) NSString *customUserAgent;
@property (nonatomic, readonly) UIScrollView *scrollView;
@property (nonatomic, readonly) NSURL *URL;
@property (nonatomic, readonly) BOOL isLoading;
- (void)loadRequest:(NSURLRequest *)request;
- (void)stopLoading;
- (void)evaluateJavaScript:(NSString *)javaScriptString
         completionHandler:(void (^)(id result, NSError *error))completionHandler;
@end

@protocol XPPSAllocator <NSObject>
+ (instancetype)alloc;
@end

@protocol XPPSDataStoreClass <NSObject>
+ (id)nonPersistentDataStore;
+ (id)defaultDataStore;
+ (NSSet *)allWebsiteDataTypes;
@end

@protocol XPPSUserScript <NSObject>
- (instancetype)initWithSource:(NSString *)source
                 injectionTime:(NSInteger)injectionTime
             forMainFrameOnly:(BOOL)forMainFrameOnly;
@end

static id XPPSAllocate(NSString *className) {
    Class cls = NSClassFromString(className);
    if (!cls) {
        return nil;
    }
    return [(id<XPPSAllocator>)cls alloc];
}

static id<XPPSConfiguration> XPPSNewConfiguration(void) {
    id object = XPPSAllocate(@"WKWebViewConfiguration");
    if (!object) {
        return nil;
    }
    return [(id<XPPSConfiguration>)object init];
}

static XPPSWebViewStub *XPPSNewWebView(CGRect frame, id<XPPSConfiguration> configuration) {
    id object = XPPSAllocate(@"WKWebView");
    if (!object) {
        return nil;
    }
    return [(XPPSWebViewStub *)object initWithFrame:frame configuration:configuration];
}

static id<XPPSUserScript> XPPSNewUserScript(NSString *source) {
    id object = XPPSAllocate(@"WKUserScript");
    if (!object) {
        return nil;
    }
    // injectionTime = 1 即 WKUserScriptInjectionTimeAtDocumentEnd
    return [(id<XPPSUserScript>)object initWithSource:source injectionTime:1 forMainFrameOnly:YES];
}

static id<XPPSUserScript> XPPSNewUserScriptAtStart(NSString *source) {
    id object = XPPSAllocate(@"WKUserScript");
    if (!object) {
        return nil;
    }
    // injectionTime = 0 即 WKUserScriptInjectionTimeAtDocumentStart
    return [(id<XPPSUserScript>)object initWithSource:source injectionTime:0 forMainFrameOnly:NO];
}

static id<XPPSDataStore> XPPSNonPersistentDataStore(void) {
    Class cls = NSClassFromString(@"WKWebsiteDataStore");
    if (!cls) {
        return nil;
    }
    return [(id<XPPSDataStoreClass>)cls nonPersistentDataStore];
}

// 持久化資料儲存：cookie／登入狀態會寫入 App 容器，跨啟動保留
static id<XPPSDataStore> XPPersistentDataStore(void) {
    Class cls = NSClassFromString(@"WKWebsiteDataStore");
    if (!cls) {
        return nil;
    }
    id store = [(id<XPPSDataStoreClass>)cls defaultDataStore];
    if (store) {
        return store;
    }
    return [(id<XPPSDataStoreClass>)cls nonPersistentDataStore];
}

static NSSet *XPPSAllWebsiteDataTypes(void) {
    Class cls = NSClassFromString(@"WKWebsiteDataStore");
    if (!cls) {
        return nil;
    }
    return [(id<XPPSDataStoreClass>)cls allWebsiteDataTypes];
}
#import <CommonCrypto/CommonDigest.h>

#pragma mark - 常量與工具函式

static NSString *const kXPPSHashKey = @"XPPS.passcodeHash";
static NSString *const kXPPSPatternHashKey = @"XPPS.patternHash";
static NSString *const kXPPSUnlockModeKey = @"XPPS.unlockMode";
static NSString *const kXPPSTemporaryStoreKey = @"XPPS.temporaryStore";
static NSString *const kXPPSSalt = @"XPPrivateSpace::v1";
static NSString *const kXPPSHomeURL = @"https://x.com/";
static const NSUInteger kXPPSMinDigits = 4;

// 只注入到私密空間的 WebView，不影響系統其他網頁。
// 要改造 X 頁面時把邏輯寫在裡面；不要依賴隨機化的 class 名稱，優先用
// aria-label／role／data-testid／文字內容定位元素。
static NSString *const kXPPSUserScript =
    @"(function(){"
     "  if (window.__XPPS_ARMED) { return 'armed'; }"
     "  window.__XPPS_ARMED = true;"
     "  window.__XPPS_M3U8_URLS = window.__XPPS_M3U8_URLS || [];"
     "  (function(){"
     "    var _f = window.fetch;"
     "    if (_f) { window.fetch = function(){ try { var u = (arguments[0] && arguments[0].url) ? arguments[0].url : arguments[0]; if (typeof u === 'string' && u.indexOf('.m3u8') !== -1) { window.__XPPS_M3U8_URLS.push(u); } } catch (e) {} return _f.apply(this, arguments); }; }"
     "    var _o = XMLHttpRequest.prototype.open;"
     "    XMLHttpRequest.prototype.open = function(m, url){ try { if (typeof url === 'string' && url.indexOf('.m3u8') !== -1) { window.__XPPS_M3U8_URLS.push(url); } } catch (e) {} return _o.apply(this, arguments); };"
     "  })();"
     "  var s = document.createElement('style');"
     "  s.textContent = 'html{-webkit-touch-callout:none;}';"
     "  (document.head || document.documentElement).appendChild(s);"
     "  var LP = 600, TOL = 12, timer = null, sx = 0, sy = 0;"
     "  function clearLP(){ if (timer) { clearTimeout(timer); timer = null; } }"
     "  function candidate(node){"
     "    while (node) {"
     "      var t = node.tagName;"
     "      if (t === 'IMG' || t === 'VIDEO') { return node; }"
     "      node = node.parentElement;"
     "    }"
     "    return null;"
     "  }"
     "  function urlOf(el){"
     "    var isVideo = el.tagName === 'VIDEO';"
     "    if (el.currentSrc) {"
     "      if (isVideo && el.currentSrc.indexOf('blob:') === 0 && window.__XPPS_M3U8_URLS && window.__XPPS_M3U8_URLS.length) {"
     "        return window.__XPPS_M3U8_URLS[window.__XPPS_M3U8_URLS.length - 1];"
     "      }"
     "      return el.currentSrc;"
     "    }"
     "    var src = el.getAttribute('src');"
     "    if (src) {"
     "      if (isVideo && src.indexOf('blob:') === 0 && window.__XPPS_M3U8_URLS && window.__XPPS_M3U8_URLS.length) {"
     "        return window.__XPPS_M3U8_URLS[window.__XPPS_M3U8_URLS.length - 1];"
     "      }"
     "      return src;"
     "    }"
     "    var sources = el.querySelectorAll ? el.querySelectorAll('source') : null;"
     "    if (sources && sources.length) {"
     "      for (var i = 0; i < sources.length; i++) {"
     "        var s = sources[i].getAttribute('src');"
     "        if (s) { return s; }"
     "      }"
     "    }"
     "    var host = el.parentElement || el;"
     "    var style = window.getComputedStyle(host);"
     "    var bg = style ? style.backgroundImage : '';"
     "    if (!bg || bg.indexOf('url(') !== 0) { return ''; }"
     "    var inner = bg.slice(4, bg.lastIndexOf(')')).trim();"
     "    inner = inner.split(String.fromCharCode(34)).join('');"
     "    inner = inner.split(String.fromCharCode(39)).join('');"
     "    return inner;"
     "  }"
     "  function send(url, kind){"
     "    if (!url) { return; }"
     "    try { window.webkit.messageHandlers.xppsDownload.postMessage({ url: url, kind: kind || 'image' }); }"
     "    catch (err) { window.__XPPS_ERROR = String(err); }"
     "  }"
     "  function start(e){"
     "    clearLP();"
     "    if (!e.touches || e.touches.length !== 1) { return; }"
     "    var el = candidate(e.target);"
     "    if (!el) { return; }"
     "    var url = urlOf(el);"
     "    if (!url) { return; }"
     "    var kind = el.tagName === 'VIDEO' ? 'video' : 'image';"
     "    sx = e.touches[0].clientX;"
     "    sy = e.touches[0].clientY;"
     "    timer = setTimeout(function(){ timer = null; send(url, kind); }, LP);"
     "  }"
     "  function move(e){"
     "    if (!timer) { return; }"
     "    var t = e.touches && e.touches[0];"
     "    if (!t) { clearLP(); return; }"
     "    if (Math.abs(t.clientX - sx) > TOL || Math.abs(t.clientY - sy) > TOL) { clearLP(); }"
     "  }"
     "  var opts = { capture: true, passive: true };"
     "  window.addEventListener('touchstart', start, opts);"
     "  window.addEventListener('touchmove', move, opts);"
     "  window.addEventListener('touchend', clearLP, opts);"
     "  window.addEventListener('touchcancel', clearLP, opts);"
     "  document.addEventListener('contextmenu', function(e){"
     "    if (candidate(e.target)) { e.preventDefault(); }"
     "  }, true);"
     "  return 'armed';"
     "})();";

// 參考 WebViewPool 的 makeImageNoCalloutScript：提早用 CSS 壓掉圖片／影片的原生
// 長按藍框、選取與拖曳，避免 WebKit 自己的選單搶走手勢。
static NSString *const kXPPSMediaQuietScript =
    @"(function(){"
     "  window.__XPPS_JSErrors = window.__XPPS_JSErrors || [];"
     "  window.addEventListener('error', function(e){"
     "    var m = String((e&&e.message)||(e&&e.error)||'err').slice(0,200);"
     "    var f = (e&&e.filename) ? String(e.filename).slice(-110) : '?';"
     "    var ln = (e&&e.lineno) ? e.lineno : 0;"
     "    var cn = (e&&e.colno) ? e.colno : 0;"
     "    window.__XPPS_JSErrors.push(m + ' @' + f + ':' + ln + ':' + cn);"
     "  }, true);"
     "  window.addEventListener('unhandledrejection', function(e){ window.__XPPS_JSErrors.push('reject:'+String((e&&e.reason)||'?').slice(0,200)); }, true);"
     "  var style = document.createElement('style');"
     "  style.setAttribute('data-xpps-media', '1');"
     "  style.textContent = '*'"
     "  + '{-webkit-tap-highlight-color:transparent !important;}'"
     "  + 'img,video,picture,svg,a img{-webkit-touch-callout:none !important;'"
     "  + '-webkit-user-select:none !important;user-select:none !important;'"
     "  + '-webkit-user-drag:none !important;outline:none !important;}'"
     "  + 'body{-webkit-user-select:none !important;user-select:none !important;}'"
     "  + 'input,textarea,[contenteditable=\"true\"]{-webkit-user-select:text !important;user-select:text !important;}'"
     "  + '::selection{background:transparent !important;}';"
     "  (document.head || document.documentElement).appendChild(style);"
     "  function isMedia(t){ if(!t){ return false; } var tag=(t.tagName||'').toUpperCase();"
     "    return tag==='IMG'||tag==='VIDEO'||tag==='PICTURE'||tag==='SVG'; }"
     "  function isEditable(t){ if(!t){ return false; } var tag=(t.tagName||'').toUpperCase();"
     "    if (tag==='INPUT'||tag==='TEXTAREA'||tag==='SELECT'){ return true; }"
     "    return !!(t.isContentEditable); }"
     "  document.addEventListener('selectstart', function(e){ if (!isEditable(e.target)){ e.preventDefault(); } }, true);"
     "  document.addEventListener('contextmenu', function(e){ if (isMedia(e.target) || !isEditable(e.target)){ e.preventDefault(); } }, true);"
     "  document.addEventListener('touchstart', function(e){"
     "    var t = e.target;"
     "    if (!isMedia(t)) { return; }"
     "    var node = t;"
     "    for (var i = 0; node && i < 6; i++) {"
     "      node.style.setProperty('-webkit-user-select', 'none', 'important');"
     "      node.style.setProperty('-webkit-touch-callout', 'none', 'important');"
     "      node = node.parentElement;"
     "    }"
     "    setTimeout(function(){ var s = window.getSelection(); if (s) { s.removeAllRanges(); } }, 350);"
     "  }, { passive: true, capture: true });"
     "})();";

static NSString *XPPSHashText(NSString *text) {
    NSString *salted = [kXPPSSalt stringByAppendingString:(text ?: @"")];
    NSData *data = [salted dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

// 通用注入保護：若過濾器把本 dylib 載入 daemon／XPC 服務等非 UI 進程，
// 這些進程沒有 UIApplication，直接判定不支援，不註冊手勢也不碰視窗。
static BOOL XPPSCanHostPrivateSpace(void) {
    if (!NSClassFromString(@"UIApplication")) {
        return NO;
    }
    return [UIApplication sharedApplication] != nil;
}

static UIWindow *XPPSKeyWindow(void) {
    if (!XPPSCanHostPrivateSpace()) {
        return nil;
    }
    NSArray<UIWindow *> *windows = [UIApplication sharedApplication].windows;
    for (UIWindow *window in windows) {
        if (window.isKeyWindow) {
            return window;
        }
    }
    return windows.firstObject;
}

static UIViewController *XPPSTopVisibleController(void) {
    UIWindow *window = XPPSKeyWindow();
    UIViewController *controller = window.rootViewController;
    if (!controller) {
        return nil;
    }
    while (controller.presentedViewController && !controller.presentedViewController.isBeingDismissed) {
        controller = controller.presentedViewController;
    }
    return controller;
}

#pragma mark - 解鎖閘門

#pragma mark - 9 宮格手勢

@interface XPPSPatternLockView : UIView
@property (nonatomic, copy) void (^onComplete)(NSString *sequence);
- (void)resetPattern;
@end

@implementation XPPSPatternLockView {
    NSMutableArray<NSNumber *> *_picked;
    CAShapeLayer *_lineLayer;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        _picked = [NSMutableArray array];
        _lineLayer = [CAShapeLayer layer];
        _lineLayer.strokeColor = [UIColor colorWithRed:0.16 green:0.5 blue:0.96 alpha:0.9].CGColor;
        _lineLayer.fillColor = [UIColor clearColor].CGColor;
        _lineLayer.lineWidth = 4.0;
        _lineLayer.lineCap = kCALineCapRound;
        [self.layer addSublayer:_lineLayer];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _lineLayer.frame = self.bounds;
}

- (void)resetPattern {
    [_picked removeAllObjects];
    _lineLayer.path = nil;
    [self setNeedsDisplay];
}

- (CGPoint)centerForIndex:(NSInteger)index {
    CGFloat stepX = self.bounds.size.width / 3.0;
    CGFloat stepY = self.bounds.size.height / 3.0;
    return CGPointMake(stepX * ((index % 3) + 0.5), stepY * ((index / 3) + 0.5));
}

- (NSInteger)indexForPoint:(CGPoint)point {
    CGFloat hit = MIN(self.bounds.size.width, self.bounds.size.height) / 8.0;
    for (NSInteger i = 0; i < 9; i++) {
        CGPoint center = [self centerForIndex:i];
        CGFloat dx = point.x - center.x;
        CGFloat dy = point.y - center.y;
        if (sqrt(dx * dx + dy * dy) <= hit) {
            return i;
        }
    }
    return -1;
}

- (void)appendPoint:(CGPoint)point {
    NSInteger index = [self indexForPoint:point];
    if (index < 0 || [_picked containsObject:@(index)]) {
        return;
    }
    [_picked addObject:@(index)];
    UIBezierPath *path = [UIBezierPath bezierPath];
    for (NSUInteger i = 0; i < _picked.count; i++) {
        CGPoint center = [self centerForIndex:_picked[i].integerValue];
        if (i == 0) {
            [path moveToPoint:center];
        } else {
            [path addLineToPoint:center];
        }
    }
    _lineLayer.path = path.CGPath;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [_picked removeAllObjects];
    _lineLayer.path = nil;
    [self appendPoint:[[touches anyObject] locationInView:self]];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self appendPoint:[[touches anyObject] locationInView:self]];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSNumber *number in _picked) {
        [parts addObject:[number stringValue]];
    }
    NSString *sequence = [parts componentsJoinedByString:@"-"];
    if (self.onComplete) {
        self.onComplete(sequence);
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self resetPattern];
}

- (void)drawRect:(CGRect)rect {
    for (NSInteger i = 0; i < 9; i++) {
        CGPoint center = [self centerForIndex:i];
        BOOL active = [_picked containsObject:@(i)];
        CGFloat radius = active ? 14.0 : 10.0;
        UIBezierPath *dot = [UIBezierPath bezierPathWithArcCenter:center
                                                          radius:radius
                                                      startAngle:0
                                                        endAngle:M_PI * 2
                                                       clockwise:YES];
        [[UIColor colorWithWhite:(active ? 1.0 : 0.42) alpha:1.0] setFill];
        [dot fill];
    }
}

@end

@interface XPPSLockViewController : UIViewController <UITextFieldDelegate>
@property (nonatomic, copy) void (^onUnlock)(void);
@property (nonatomic, strong) UITextField *passField;
@property (nonatomic, strong) UILabel *tipLabel;
@property (nonatomic, strong) XPPSPatternLockView *patternView;
@property (nonatomic, strong) UILabel *patternHintLabel;
@property (nonatomic, strong) UIButton *enterButton;
@property (nonatomic, copy) NSString *pendingPattern;
@end

@implementation XPPSLockViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.06 alpha:1.0];

    // 鎖定頁不顯示標題，只保留輸入區

    UILabel *subtitle = [[UILabel alloc] init];
    subtitle.text = @"登入狀態（cookie）保存在本 App 容器內";
    subtitle.textColor = [UIColor colorWithWhite:0.55 alpha:1.0];
    subtitle.font = [UIFont systemFontOfSize:12.0];
    subtitle.textAlignment = NSTextAlignmentCenter;
    subtitle.numberOfLines = 0;
    subtitle.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:subtitle];

    UITextField *field = [[UITextField alloc] init];
    field.secureTextEntry = YES;
    field.keyboardType = UIKeyboardTypeNumberPad;
    field.textAlignment = NSTextAlignmentCenter;
    field.textColor = [UIColor whiteColor];
    field.backgroundColor = [UIColor colorWithWhite:0.16 alpha:1.0];
    field.layer.cornerRadius = 10.0;
    field.font = [UIFont monospacedDigitSystemFontOfSize:20.0 weight:UIFontWeightMedium];
    field.attributedPlaceholder = [[NSAttributedString alloc] initWithString:@"輸入數字密碼"
                                                                attributes:@{ NSForegroundColorAttributeName: [UIColor colorWithWhite:0.45 alpha:1.0] }];
    field.delegate = self;
    field.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:field];
    self.passField = field;

    UILabel *tip = [[UILabel alloc] init];
    tip.textColor = [UIColor colorWithRed:1.0 green:0.42 blue:0.42 alpha:1.0];
    tip.font = [UIFont systemFontOfSize:12.0];
    tip.textAlignment = NSTextAlignmentCenter;
    tip.numberOfLines = 0;
    tip.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:tip];
    self.tipLabel = tip;

    UIButton *enter = [UIButton buttonWithType:UIButtonTypeSystem];
    [enter setTitle:@"進入" forState:UIControlStateNormal];
    enter.titleLabel.font = [UIFont boldSystemFontOfSize:17.0];
    [enter setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    enter.backgroundColor = [UIColor colorWithRed:0.18 green:0.5 blue:0.95 alpha:1.0];
    enter.layer.cornerRadius = 10.0;
    [enter addTarget:self action:@selector(submitTapped) forControlEvents:UIControlEventTouchUpInside];
    enter.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:enter];
    self.enterButton = enter;

    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    [cancel setTitle:@"取消" forState:UIControlStateNormal];
    [cancel setTitleColor:[UIColor colorWithWhite:0.6 alpha:1.0] forState:UIControlStateNormal];
    [cancel addTarget:self action:@selector(cancelTapped) forControlEvents:UIControlEventTouchUpInside];
    cancel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:cancel];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [subtitle.topAnchor constraintEqualToAnchor:safe.topAnchor constant:32.0],
        [subtitle.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:32.0],
        [subtitle.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-32.0],

        // 密碼輸入區垂直置中
        [field.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor constant:-90.0],
        [field.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [field.widthAnchor constraintEqualToConstant:220.0],
        [field.heightAnchor constraintEqualToConstant:48.0],

        [tip.topAnchor constraintEqualToAnchor:field.bottomAnchor constant:10.0],
        [tip.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:32.0],
        [tip.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-32.0],

        [enter.topAnchor constraintEqualToAnchor:tip.bottomAnchor constant:24.0],
        [enter.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:40.0],
        [enter.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-40.0],
        [enter.heightAnchor constraintEqualToConstant:48.0],

        [cancel.topAnchor constraintEqualToAnchor:enter.bottomAnchor constant:12.0],
        [cancel.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [cancel.heightAnchor constraintEqualToConstant:36.0],
    ]];

    // 9 宮格手勢解鎖（與數字密碼並存）
    XPPSPatternLockView *pattern = [[XPPSPatternLockView alloc] initWithFrame:CGRectZero];
    pattern.translatesAutoresizingMaskIntoConstraints = NO;
    __weak typeof(self) weakSelf = self;
    pattern.onComplete = ^(NSString *sequence) {
        [weakSelf submitPattern:sequence];
    };
    [self.view addSubview:pattern];
    self.patternView = pattern;

    UILabel *patternHint = [[UILabel alloc] init];
    patternHint.text = @"或畫 9 宮格手勢解鎖";
    patternHint.textColor = [UIColor colorWithWhite:0.5 alpha:1.0];
    patternHint.font = [UIFont systemFontOfSize:12.0];
    patternHint.textAlignment = NSTextAlignmentCenter;
    patternHint.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:patternHint];
    self.patternHintLabel = patternHint;

    [NSLayoutConstraint activateConstraints:@[
        // 九宮格垂直置中，提示放在格子上方
        [pattern.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor constant:20.0],
        [pattern.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [pattern.widthAnchor constraintEqualToConstant:240.0],
        [pattern.heightAnchor constraintEqualToConstant:240.0],

        [patternHint.bottomAnchor constraintEqualToAnchor:pattern.topAnchor constant:-12.0],
        [patternHint.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:32.0],
        [patternHint.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-32.0],
    ]];

    [self applyUnlockMode];
}

- (void)applyUnlockMode {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSNumber *modeValue = [defaults objectForKey:kXPPSUnlockModeKey];
    BOOL hasPasscode = ([defaults stringForKey:kXPPSHashKey].length > 0);
    BOOL hasPattern = ([defaults stringForKey:kXPPSPatternHashKey].length > 0);
    NSInteger mode = modeValue.integerValue;
    BOOL modeKnown = (modeValue != nil);

    if (!modeKnown) {
        if (hasPattern && !hasPasscode) {
            mode = 1;
            modeKnown = YES;
        } else if (hasPasscode && !hasPattern) {
            mode = 0;
            modeKnown = YES;
        }
    }

    if (!modeKnown) {
        // 尚未設定任何解鎖方式：直接進入，由右上選單負責設定
        self.passField.hidden = YES;
        self.enterButton.hidden = YES;
        self.patternView.hidden = YES;
        self.patternHintLabel.hidden = NO;
        self.patternHintLabel.text = @"尚未設定解鎖方式，請用右上選單設定";
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self unlock];
        });
        return;
    }

    BOOL usePattern = (mode == 1);
    self.passField.hidden = usePattern;
    self.enterButton.hidden = usePattern;
    self.patternView.hidden = !usePattern;
    self.patternHintLabel.hidden = !usePattern;
    self.patternHintLabel.text = usePattern ? @"請畫出你的 9 宮格手勢" : nil;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!self.passField.hidden) {
        [self.passField becomeFirstResponder];
    }
}

- (void)submitTapped {
    NSString *text = self.passField.text ?: @"";
    if (text.length < kXPPSMinDigits) {
        self.tipLabel.text = [NSString stringWithFormat:@"請輸入至少 %lu 位數字", (unsigned long)kXPPSMinDigits];
        return;
    }

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *stored = [defaults stringForKey:kXPPSHashKey];
    if (stored.length == 0) {
        // 首次使用：設定密碼（二擇一：數字密碼）
        [defaults setObject:XPPSHashText(text) forKey:kXPPSHashKey];
        [defaults setObject:@(0) forKey:kXPPSUnlockModeKey];
        [defaults removeObjectForKey:kXPPSPatternHashKey];
        [defaults synchronize];
        self.tipLabel.text = @"";
        [self unlock];
        return;
    }

    if ([stored isEqualToString:XPPSHashText(text)]) {
        [defaults setObject:@(0) forKey:kXPPSUnlockModeKey];
        [defaults synchronize];
        self.tipLabel.text = @"";
        [self unlock];
        return;
    }

    self.passField.text = @"";
    self.tipLabel.text = @"密碼錯誤";
}

- (void)submitPattern:(NSString *)sequence {
    if (sequence.length == 0) {
        [self.patternView resetPattern];
        return;
    }
    NSArray<NSString *> *parts = [sequence componentsSeparatedByString:@"-"];
    if (parts.count < 3) {
        self.tipLabel.text = @"手勢至少連接 3 個點";
        [self.patternView resetPattern];
        return;
    }
    NSString *hashed = XPPSHashText([NSString stringWithFormat:@"pattern:%@", sequence]);
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *stored = [defaults stringForKey:kXPPSPatternHashKey];
    if (stored.length == 0) {
        // 首次設定：必須畫兩次相同手勢才儲存
        if (self.pendingPattern.length == 0) {
            self.pendingPattern = sequence;
            self.tipLabel.text = @"請再畫一次同樣的手勢確認";
            [self.patternView resetPattern];
            return;
        }
        if ([self.pendingPattern isEqualToString:sequence]) {
            [defaults setObject:hashed forKey:kXPPSPatternHashKey];
            [defaults setObject:@(1) forKey:kXPPSUnlockModeKey];
            [defaults removeObjectForKey:kXPPSHashKey];
            [defaults synchronize];
            self.pendingPattern = nil;
            self.tipLabel.text = @"";
            [self.patternView resetPattern];
            [self unlock];
            return;
        }
        self.pendingPattern = nil;
        self.tipLabel.text = @"兩次不一致，請重新設定手勢";
        [self.patternView resetPattern];
        return;
    }
    if ([stored isEqualToString:hashed]) {
        [defaults setObject:@(1) forKey:kXPPSUnlockModeKey];
        [defaults synchronize];
        self.tipLabel.text = @"";
        [self.patternView resetPattern];
        [self unlock];
        return;
    }
    self.tipLabel.text = @"手勢錯誤";
    [self.patternView resetPattern];
}

- (void)unlock {
    [self.passField resignFirstResponder];
    if (self.onUnlock) {
        self.onUnlock();
    }
}

- (void)cancelTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [self submitTapped];
    return YES;
}

@end

#pragma mark - 私密空間（X 網頁容器）

@interface XPPSWebViewController : UIViewController <WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, UIGestureRecognizerDelegate>
@property (nonatomic, strong) XPPSWebViewStub *webView;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UILabel *toastLabel;
@property (nonatomic, copy) NSString *userAgent;
@property (nonatomic, strong) UIWindow *privacyWindow;
@property (nonatomic, copy) NSString *lastURLString;
// 影片背景下載：背景任務斷言 + 進行中的數量
@property (nonatomic, assign) NSInteger videoDownloadCount;
@property (nonatomic, assign) UIBackgroundTaskIdentifier videoDownloadTask;
@property (nonatomic, assign) NSTimeInterval lastURLTime;
@property (nonatomic, copy) void (^onClose)(void);
@property (nonatomic, assign) NSUInteger loadRetryCount;
@property (nonatomic, assign) BOOL loadDidFinish;
@property (nonatomic, assign) NSUInteger blankRetryCount;
@property (nonatomic, copy) NSString *lastNavPhase;
@property (nonatomic, copy) NSString *lastNavError;
@end

@implementation XPPSWebViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];

    // 縮小／切到其他 App 時直接關閉私密空間（回前台需重新三指長按 + 密碼）
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self
               selector:@selector(handleAppDidEnterBackground)
                   name:UIApplicationDidEnterBackgroundNotification
                 object:nil];
    // 快照發生在進入背景之前，必須在 WillResignActive 就蓋上遮蔽層
    [center addObserver:self
               selector:@selector(handleAppWillResignActive)
                   name:UIApplicationWillResignActiveNotification
                 object:nil];
    [center addObserver:self
               selector:@selector(handleAppDidBecomeActive)
                   name:UIApplicationDidBecomeActiveNotification
                 object:nil];

    id<XPPSConfiguration> configuration = XPPSNewConfiguration();
    // WKWebView 會複製 configuration：建立之後再設 websiteDataStore、加 userScript、
    // 註冊 message handler 全部無效（這就是長按下載完全沒反應的原因），
    // 所以要先把 configuration 設定完，再叫 initWithFrame:configuration:。
    if (configuration) {
        // 關鍵：非持久化資料儲存 → cookie／cache／localStorage 只在記憶體
        // 預設持久保存；可在右上選單切換為臨時工作階段
        NSUserDefaults *storeDefaults = [NSUserDefaults standardUserDefaults];
        BOOL useTemporaryStore = [storeDefaults boolForKey:kXPPSTemporaryStoreKey];
        configuration.websiteDataStore = useTemporaryStore ? XPPSNonPersistentDataStore() : XPPersistentDataStore();
        configuration.allowsInlineMediaPlayback = YES;
        configuration.mediaTypesRequiringUserActionForPlayback = 0; // WKAudiovisualMediaTypeNone
        // 圖片長按：JS 透過 xppsDownload channel 把圖片 URL 交回原生
        [configuration.userContentController addScriptMessageHandler:self name:@"xppsDownload"];
        [configuration.userContentController addUserScript:XPPSNewUserScript(kXPPSUserScript)];
        // document-start：先壓掉 WebKit 的原生長按選單，長按才轉得到我們的手勢
        [configuration.userContentController addUserScript:XPPSNewUserScriptAtStart(kXPPSMediaQuietScript)];
    }
    XPPSWebViewStub *webView = configuration ? XPPSNewWebView(CGRectZero, configuration) : nil;
    if (!webView) {
        // 宿主程序沒有載入 WebKit：顯示提示而不是崩潰
        UILabel *fallback = [[UILabel alloc] init];
        fallback.text = @"此主程序未載入 WebKit，無法開啟私密空間";
        fallback.textColor = [UIColor colorWithWhite:0.7 alpha:1.0];
        fallback.font = [UIFont systemFontOfSize:14.0];
        fallback.numberOfLines = 0;
        fallback.textAlignment = NSTextAlignmentCenter;
        fallback.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:fallback];
        [NSLayoutConstraint activateConstraints:@[
            [fallback.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
            [fallback.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
            [fallback.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:32.0],
            [fallback.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-32.0],
        ]];
        return;
    }

    webView.translatesAutoresizingMaskIntoConstraints = NO;
    webView.navigationDelegate = self;
    webView.UIDelegate = self;
    webView.allowsBackForwardNavigationGestures = YES;
    [self.view addSubview:webView];
    self.webView = webView;

    // 原生長按備援：不依賴 JS 事件有沒有被 X 攔截
    UILongPressGestureRecognizer *imagePress =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleImageLongPress:)];
    imagePress.minimumPressDuration = 0.7;
    imagePress.numberOfTouchesRequired = 1;
    imagePress.cancelsTouchesInView = NO;
    imagePress.delaysTouchesBegan = NO;
    imagePress.requiresExclusiveTouchType = NO;
    // 關鍵：WKWebView 内部有自己的長按辨識器；不設 delegate 允許同時識別時，
    // 本手勢會在它辨識後被取消，handleImageLongPress: 根本不會被呼叫。
    imagePress.delegate = self;
    webView.allowsLinkPreview = NO;
    [webView addGestureRecognizer:imagePress];

    // 偵測／解析：兩指長按 → 顯示目前頁面內容診斷（空白頁定位用）
    UILongPressGestureRecognizer *diagPress =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleDiagnosticLongPress:)];
    diagPress.minimumPressDuration = 0.8;
    diagPress.numberOfTouchesRequired = 2;
    diagPress.cancelsTouchesInView = NO;
    diagPress.delaysTouchesBegan = NO;
    diagPress.delegate = self;
    [webView addGestureRecognizer:diagPress];

    // 選單按鈕改放在頂部列右側（不再是懸浮圓球）

    // 改用導航欄：標題置中、左側關閉、右側選單
    self.navigationItem.title = @"私密空間";
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"關閉"
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(closeTapped)];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"選單"
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(menuTapped)];

    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    spinner.color = [UIColor whiteColor];
    spinner.translatesAutoresizingMaskIntoConstraints = NO;
    [spinner startAnimating];
    [self.view addSubview:spinner];
    self.spinner = spinner;

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [webView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [webView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [webView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [webView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [spinner.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [spinner.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
    ]];

    // X 對非 Safari 的 UA 常回傳空白頁；設定成 iPhone Safari 的 UA 以降低被擋機率
    NSString *osVersion = [UIDevice currentDevice].systemVersion;
    NSString *osUnderscore = [osVersion stringByReplacingOccurrencesOfString:@"." withString:@"_"];
    webView.customUserAgent = [NSString stringWithFormat:
        @"Mozilla/5.0 (iPhone; CPU iPhone OS %@ like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/%@ Mobile/15E148 Safari/604.1",
        osUnderscore, osVersion];

    NSURL *url = [NSURL URLWithString:kXPPSHomeURL];
    if (url) {
        [webView loadRequest:[NSURLRequest requestWithURL:url]];
    }
}

- (void)handleAppWillResignActive {
    [self showPrivacyCover];
}

- (void)handleAppDidBecomeActive {
    [self hidePrivacyCover];
}

- (void)showPrivacyCover {
    if (self.privacyWindow) {
        return;
    }
    // 獨立 UIWindow：層級高於所有 modal，連相簿與 action sheet 都會被蓋住
    UIWindow *window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    window.windowScene = self.view.window.windowScene;
    window.windowLevel = UIWindowLevelAlert + 1;
    window.backgroundColor = [UIColor blackColor];

    UIViewController *root = [[UIViewController alloc] init];
    root.view.backgroundColor = [UIColor blackColor];
    window.rootViewController = root;

    window.hidden = NO;
    self.privacyWindow = window;
}

- (void)hidePrivacyCover {
    self.privacyWindow.hidden = YES;
    self.privacyWindow = nil;
}

- (void)handleAppDidEnterBackground {
    // 切到背景就直接關閉私密空間，不在前台顯示重鎖頁
    if (self.onClose) {
        self.onClose();
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)menuTapped {
    __weak typeof(self) weakSelf = self;
    XPPSPresentMenuFromWithSecurity(self, ^{
        [weakSelf flash:@"開始增量上傳…"];
        XPPSUploadAllLocalFilesToWebDAV(^(NSString *summary) {
            [weakSelf flash:summary];
        });
    }, ^(BOOL remote) {
        void (^progressBlock)(NSUInteger, NSUInteger) = ^(NSUInteger done, NSUInteger total) {
            [weakSelf flash:[NSString stringWithFormat:@"%@中 %lu/%lu",
                             (remote ? @"刪除雲端" : @"刪除本機"),
                             (unsigned long)done, (unsigned long)total]];
        };
        void (^doneBlock)(NSString *) = ^(NSString *summary) {
            [weakSelf flash:summary];
        };
        if (remote) {
            XPPSDeleteAllRemoteFilesFrom(weakSelf, progressBlock, doneBlock);
        } else {
            XPPSDeleteAllLocalFilesFrom(weakSelf, progressBlock, doneBlock);
        }
    }, ^{
        // 修改密碼／手勢（清除後下次進入重新設定）
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSNumber *modeValue = [defaults objectForKey:kXPPSUnlockModeKey];
        NSString *modeText = @"目前未設定解鎖方式";
        if (modeValue != nil) {
            modeText = (modeValue.integerValue == 1) ? @"目前使用：手勢" : @"目前使用：數字密碼";
        }
        UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"解鎖方式"
                                                                     message:modeText
                                                              preferredStyle:UIAlertControllerStyleActionSheet];
        [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"%@使用數字密碼", (modeValue != nil && modeValue.integerValue == 0) ? @"✓ " : @""] style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            UIAlertController *setup = [UIAlertController alertControllerWithTitle:@"設定數字密碼" message:@"至少 4 位數字" preferredStyle:UIAlertControllerStyleAlert];
            [setup addTextFieldWithConfigurationHandler:^(UITextField *field) {
                field.secureTextEntry = YES;
                field.keyboardType = UIKeyboardTypeNumberPad;
                field.placeholder = @"新密碼";
            }];
            [setup addTextFieldWithConfigurationHandler:^(UITextField *field) {
                field.secureTextEntry = YES;
                field.keyboardType = UIKeyboardTypeNumberPad;
                field.placeholder = @"再輸入一次";
            }];
            [setup addAction:[UIAlertAction actionWithTitle:@"儲存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *act) {
                NSString *first = setup.textFields.firstObject.text ?: @"";
                NSString *second = setup.textFields.lastObject.text ?: @"";
                if (first.length < kXPPSMinDigits) {
                    [weakSelf flash:@"密碼至少 4 位數字"];
                    return;
                }
                if (![first isEqualToString:second]) {
                    [weakSelf flash:@"兩次輸入不一致"];
                    return;
                }
                [defaults setObject:XPPSHashText(first) forKey:kXPPSHashKey];
                [defaults setObject:@(0) forKey:kXPPSUnlockModeKey];
                [defaults removeObjectForKey:kXPPSPatternHashKey];
                [defaults synchronize];
                [weakSelf flash:@"數字密碼已設定"];
            }]];
            [setup addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
            [weakSelf presentViewController:setup animated:YES completion:nil];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"%@啟用手勢", (modeValue != nil && modeValue.integerValue == 1) ? @"✓ " : @""] style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [defaults setObject:@(1) forKey:kXPPSUnlockModeKey];
            [defaults removeObjectForKey:kXPPSHashKey];
            [defaults removeObjectForKey:kXPPSPatternHashKey];
            [defaults synchronize];
            [weakSelf flash:@"下次進入私密空間時畫手勢兩次完成設定"];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"重設數字密碼" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            [defaults removeObjectForKey:kXPPSHashKey];
            [defaults synchronize];
            [weakSelf flash:@"數字密碼已清除，下次進入需重新設定"];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"重洗手勢" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            [defaults removeObjectForKey:kXPPSPatternHashKey];
            [defaults synchronize];
            [weakSelf flash:@"手勢已清除，下次進入需重新設定"];
        }]];
        BOOL temporaryStore = [defaults boolForKey:kXPPSTemporaryStoreKey];
        [sheet addAction:[UIAlertAction actionWithTitle:(temporaryStore ? @"✓ 臨時工作階段（關閉即失效）" : @"臨時工作階段（關閉即失效）") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [defaults setBool:!temporaryStore forKey:kXPPSTemporaryStoreKey];
            [defaults synchronize];
            [weakSelf flash:(!temporaryStore ? @"已切換為臨時工作階段，重開私密空間生效" : @"已切換為持久保存，重開私密空間生效")];
        }]];
        [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        if (sheet.popoverPresentationController) {
            sheet.popoverPresentationController.sourceView = weakSelf.view;
            sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(weakSelf.view.bounds), CGRectGetMidY(weakSelf.view.bounds), 1.0, 1.0);
        }
        [weakSelf presentViewController:sheet animated:YES completion:nil];
    }, ^{
        [weakSelf clearTapped];
    });
}

- (void)closeTapped {
    [self.webView stopLoading];
    // 解除 handler，避免 userContentController 強持有 self 造成保留循環
    [[self.webView.configuration userContentController] removeScriptMessageHandlerForName:@"xppsDownload"];
    if (self.onClose) {
        self.onClose();
    } else {
        [self dismissViewControllerAnimated:YES completion:nil];
    }
}

// （已移除站點切換）

- (void)clearTapped {
    id<XPPSDataStore> store = self.webView.configuration.websiteDataStore;
    NSSet *types = XPPSAllWebsiteDataTypes();
    NSDate *epoch = [NSDate dateWithTimeIntervalSince1970:0];
    __weak typeof(self) weakSelf = self;
    [store removeDataOfTypes:types modifiedSince:epoch completionHandler:^{
        dispatch_async(dispatch_get_main_queue(), ^{
            NSURL *url = [NSURL URLWithString:kXPPSHomeURL];
            if (url) {
                [weakSelf.webView loadRequest:[NSURLRequest requestWithURL:url]];
            }
        });
    }];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // 內容不延伸到導航欄底下：view 只佔導航欄與安全區域之間
    self.edgesForExtendedLayout = UIRectEdgeNone;
    self.extendedLayoutIncludesOpaqueBars = NO;
    UINavigationController *nav = self.navigationController;
    if (!nav) {
        return;
    }
    // 入口預設把導航欄藏起來（給解鎖頁用），這裡打開並改成深色樣式
    nav.navigationBarHidden = NO;
    nav.navigationBar.translucent = NO;
    nav.navigationBar.barStyle = UIBarStyleBlack;
    nav.navigationBar.tintColor = [UIColor whiteColor];
    nav.navigationBar.barTintColor = [UIColor colorWithWhite:0.12 alpha:1.0];
    nav.navigationBar.titleTextAttributes = @{ NSForegroundColorAttributeName: [UIColor whiteColor] };
}

#pragma mark WKUIDelegate

// target=_blank 的新窗口導航：不建立新 webView，改在目前 webView 內載入。
- (id)webView:(id)webView createWebViewWithConfiguration:(id)configuration
    forNavigationAction:(id)navigationAction windowFeatures:(id)windowFeatures {
    NSURLRequest *request = [(id<XPPSNavigationAction>)navigationAction request];
    NSURL *url = request.URL;
    if (url) {
        [self.webView loadRequest:[NSURLRequest requestWithURL:url]];
    }
    return nil;
}

#pragma mark WKNavigationDelegate

- (void)webView:(id)webView didFinishNavigation:(id)navigation {
    self.loadDidFinish = YES;
    self.loadRetryCount = 0;
    self.lastNavPhase = @"finish";
    NSLog(@"[XPrivateSpace] didFinishNavigation url=%@", self.webView.URL.absoluteString ?: @"(nil)");
    [self.spinner stopAnimating];
    if (self.userAgent.length == 0) {
        // 下載圖片時沿用本 WebView 的 UA，降低被 CDN 拒绝的機率
        __weak typeof(self) weakSelf = self;
        [self.webView evaluateJavaScript:@"navigator.userAgent" completionHandler:^(id result, NSError *error) {
            if ([result isKindOfClass:[NSString class]]) {
                weakSelf.userAgent = result;
            }
        }];
    }

    // 保險：每次載入完成再注入一次（configuration 的 userScript 若沒生效，這也能補上）
    __weak typeof(self) weakSelf = self;
    [self.webView evaluateJavaScript:kXPPSUserScript completionHandler:^(id result, NSError *error) {
        if (error) {
            [weakSelf flash:[NSString stringWithFormat:@"JS 注入失敗：%@", error.localizedDescription ?: @"未知錯誤"]];
        }
    }];

    // 空白偵測：載入完成後延遲 2 秒檢查是否停在空白頁（about:blank 或空 body）
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf checkBlankAndReloadIfNeeded];
    });
}

- (void)webView:(id)webView didStartProvisionalNavigation:(id)navigation {
    self.lastNavPhase = @"start";
    self.lastNavError = nil;
    NSLog(@"[XPrivateSpace] didStartProvisionalNavigation url=%@", self.webView.URL.absoluteString ?: @"(nil)");
}

- (void)webView:(id)webView didCommitNavigation:(id)navigation {
    self.lastNavPhase = @"commit";
    NSLog(@"[XPrivateSpace] didCommitNavigation url=%@", self.webView.URL.absoluteString ?: @"(nil)");
}

- (void)webViewWebContentProcessDidTerminate:(id)webView {
    [self.spinner stopAnimating];
    [self flash:@"網頁內容程序被終止（框架已中斷）"];
    // 重新載入目前站點；X 常見此情況
    self.loadRetryCount = 0;
    self.loadDidFinish = NO;
    NSURL *url = [NSURL URLWithString:kXPPSHomeURL];
    if (url) {
        [self.webView loadRequest:[NSURLRequest requestWithURL:url]];
    }
}

// 延遲重試：載入失敗（含 -999「頁框載入中斷」）時，若 1.5 秒內沒有成功載入就重載首頁，
// 最多 3 次；didFinishNavigation 成功後會重置計數並取消多餘的重試。
- (void)retryHomeLoad {
    if (self.loadRetryCount >= 3) {
        [self flash:@"已重試 3 次仍無法載入，請關閉後重新進入"];
        return;
    }
    self.loadRetryCount += 1;
    self.loadDidFinish = NO;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (weakSelf.loadDidFinish || weakSelf.webView.isLoading) {
            return;   // 已成功載入或仍在載入中，取消本次重試（避免打斷慢速載入造成迴圈）
        }
        NSURL *url = [NSURL URLWithString:kXPPSHomeURL];
        if (url) {
            [weakSelf.spinner startAnimating];
            [weakSelf.webView loadRequest:[NSURLRequest requestWithURL:url]];
        }
    });
}

- (void)webView:(id)webView didFailProvisionalNavigation:(id)navigation withError:(NSError *)error {
    [self.spinner stopAnimating];
    self.loadDidFinish = NO;
    self.lastNavPhase = @"failProvisional";
    self.lastNavError = [NSString stringWithFormat:@"%ld %@", (long)error.code, error.localizedDescription ?: @"未知"];
    NSLog(@"[XPrivateSpace] didFailProvisionalNavigation err=%@", self.lastNavError);
    if (error.code != NSURLErrorCancelled) {
        [self flash:[NSString stringWithFormat:@"載入失敗：%@", error.localizedDescription ?: @"未知錯誤"]];
    }
    [self retryHomeLoad];
}

- (void)webView:(id)webView didFailNavigation:(id)navigation withError:(NSError *)error {
    [self.spinner stopAnimating];
    self.loadDidFinish = NO;
    self.lastNavPhase = @"failNavigation";
    self.lastNavError = [NSString stringWithFormat:@"%ld %@", (long)error.code, error.localizedDescription ?: @"未知"];
    NSLog(@"[XPrivateSpace] didFailNavigation err=%@", self.lastNavError);
    if (error.code != NSURLErrorCancelled) {
        [self flash:[NSString stringWithFormat:@"載入失敗：%@", error.localizedDescription ?: @"未知錯誤"]];
    }
    [self retryHomeLoad];
}

#pragma mark UIGestureRecognizerDelegate

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return NO;
}

#pragma mark 空白偵測（兩指長按）

- (void)handleDiagnosticLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) {
        return;
    }
    [self runBlankDiagnostic];
}

// 收集目前頁面真實內容，用 alert 顯示，方便實機回報「空白頁」的成因。
- (void)runBlankDiagnostic {
    NSString *js =
        @"(function(){"
         "  var b = document.body;"
         "  var t = b ? (b.innerText || '') : '';"
         "  var root = document.getElementById('react-root');"
         "  return JSON.stringify({"
         "    url: location.href,"
         "    title: document.title,"
         "    ready: document.readyState,"
         "    bodyTextLen: t.length,"
         "    bodyHtmlLen: b ? b.innerHTML.length : -1,"
         "    bodyHead: t.slice(0, 200),"
         "    hasPassword: !!document.querySelector('input[type=password]'),"
         "    hasTextInput: !!document.querySelector('input[type=text], input[autocomplete=username], input[name=text]'),"
         "    reactChildren: root ? root.childElementCount : -1,"
         "    jsErrors: (window.__XPPS_JSErrors || []).slice(-5)"
         "  });"
         "})()";
    __weak typeof(self) weakSelf = self;
    [self.webView evaluateJavaScript:js completionHandler:^(id result, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *text;
            if (error) {
                text = [NSString stringWithFormat:@"JS 錯誤：%@", error.localizedDescription ?: @"未知"];
            } else if ([result isKindOfClass:[NSString class]]) {
                text = result;
            } else {
                text = @"無回傳（頁面可能未載入）";
            }
            text = [text stringByAppendingFormat:@" | 原生URL=%@ isLoading=%@ phase=%@ err=%@ finish=%@ retry=%lu blank=%lu",
                   weakSelf.webView.URL.absoluteString ?: @"(nil)",
                   weakSelf.webView.isLoading ? @"YES" : @"NO",
                   weakSelf.lastNavPhase ?: @"(無)",
                   weakSelf.lastNavError ?: @"(無)",
                   weakSelf.loadDidFinish ? @"YES" : @"NO",
                   (unsigned long)weakSelf.loadRetryCount,
                   (unsigned long)weakSelf.blankRetryCount];
            NSLog(@"[XPrivateSpace] 空白偵測：%@", text);
            UIAlertController *alert =
                [UIAlertController alertControllerWithTitle:@"空白偵測"
                                                    message:text
                                             preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"關閉" style:UIAlertActionStyleCancel handler:nil]];
            [weakSelf presentViewController:alert animated:YES completion:nil];
        });
    }];
}

// 自動空白偵測：didFinishNavigation 後延遲 2 秒檢查，若停在 about:blank 或 body 為空
// 就重載首頁（最多 3 次，避免死循環）。這是 retryHomeLoad 抓不到的情況——
// WebView 認為載入「成功」，但頁面其實是空白。
- (void)checkBlankAndReloadIfNeeded {
    if (self.webView.isLoading) {
        return;
    }
    NSString *js =
        @"(function(){"
         "  var b = document.body;"
         "  var t = b ? (b.innerText || '') : '';"
         "  var blank = (location.href === 'about:blank') || (t.length === 0 && (!b || b.innerHTML.length === 0));"
         "  return JSON.stringify({url: location.href, blank: blank});"
         "})()";
    __weak typeof(self) weakSelf = self;
    [self.webView evaluateJavaScript:js completionHandler:^(id result, NSError *error) {
        if (error || ![result isKindOfClass:[NSString class]]) {
            return;
        }
        NSData *data = [(NSString *)result dataUsingEncoding:NSUTF8StringEncoding];
        if (!data) {
            return;
        }
        NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![dict isKindOfClass:[NSDictionary class]] || ![dict[@"blank"] boolValue]) {
            weakSelf.blankRetryCount = 0;
            return;
        }
        if (weakSelf.blankRetryCount >= 3) {
            [weakSelf flash:@"頁面持續空白，已重試 3 次，請關閉後重新進入"];
            return;
        }
        weakSelf.blankRetryCount += 1;
        NSLog(@"[XPrivateSpace] 空白偵測觸發重載：%@", dict[@"url"]);
        [weakSelf flash:@"偵測到空白頁，自動重新載入…"];
        NSURL *url = [NSURL URLWithString:kXPPSHomeURL];
        if (url) {
            [weakSelf.webView loadRequest:[NSURLRequest requestWithURL:url]];
        }
    }];
}

#pragma mark 原生長按備援

- (void)handleImageLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) {
        return;
    }
    CGPoint point = [gesture locationInView:self.webView];
    // 命中元素常是蓋在圖片上的透明層，因此先往上找 IMG，找不到就改用幾何搜尋：
    // 在所有 img 中挑「rect 包含該點且面積最小」的那張。
    NSString *script = [NSString stringWithFormat:
        @"(function(){"
         "  function urlOf(el){"
         "    var isVideo = el.tagName === 'VIDEO';"
         "    if (el.currentSrc) {"
         "      if (isVideo && el.currentSrc.indexOf('blob:') === 0 && window.__XPPS_M3U8_URLS && window.__XPPS_M3U8_URLS.length) {"
         "        return window.__XPPS_M3U8_URLS[window.__XPPS_M3U8_URLS.length - 1];"
         "      }"
         "      return el.currentSrc;"
         "    }"
         "    var s = el.getAttribute('src');"
         "    if (s) {"
         "      if (isVideo && s.indexOf('blob:') === 0 && window.__XPPS_M3U8_URLS && window.__XPPS_M3U8_URLS.length) {"
         "        return window.__XPPS_M3U8_URLS[window.__XPPS_M3U8_URLS.length - 1];"
         "      }"
         "      return s;"
         "    }"
         "    var srcs = el.querySelectorAll ? el.querySelectorAll('source') : null;"
         "    if (srcs && srcs.length) {"
         "      for (var i = 0; i < srcs.length; i++) {"
         "        var ss = srcs[i].getAttribute('src');"
         "        if (ss) { return ss; }"
         "      }"
         "    }"
         "    return '';"
         "  }"
         "  var hit = document.elementFromPoint(%.1f, %.1f);"
         "  if (!hit) { return 'TAG:none|SRC:|MODE:none|TYPE:none'; }"
         "  var tag = (hit.tagName || 'none').toUpperCase();"
         "  var node = hit, el = null;"
         "  while (node) {"
         "    var t = node.tagName;"
         "    if (t === 'IMG' || t === 'VIDEO') { el = node; break; }"
         "    node = node.parentElement;"
         "  }"
         "  var mode = 'ancestor';"
         "  if (!el) {"
         "    mode = 'geometry';"
         "    var best = null, bestArea = 1e18;"
         "    var imgs = document.images ? document.images : [];"
         "    var vids = document.querySelectorAll('video');"
         "    var list = [];"
         "    for (var i = 0; i < imgs.length; i++) { list.push(imgs[i]); }"
         "    for (var j = 0; j < vids.length; j++) { list.push(vids[j]); }"
         "    for (var k = 0; k < list.length; k++) {"
         "      var r = list[k].getBoundingClientRect();"
         "      if (r.width < 20 || r.height < 20) { continue; }"
         "      if (%.1f < r.left || %.1f > r.right || %.1f < r.top || %.1f > r.bottom) { continue; }"
         "      var a = r.width * r.height;"
         "      if (a < bestArea) { bestArea = a; best = list[k]; }"
         "    }"
         "    el = best;"
         "  }"
         "  var type = el ? (el.tagName === 'VIDEO' ? 'video' : 'image') : 'none';"
         "  return 'TAG:' + tag + '|SRC:' + (el ? urlOf(el) : '') + '|MODE:' + mode + '|TYPE:' + type;"
         "})();",
        point.x, point.y, point.x, point.x, point.y, point.y];
    __weak typeof(self) weakSelf = self;
    [self.webView evaluateJavaScript:script completionHandler:^(id result, NSError *error) {
        if (error) {
            [weakSelf flash:[NSString stringWithFormat:@"取圖失敗：%@", error.localizedDescription ?: @"未知錯誤"]];
            return;
        }
        NSString *raw = [result isKindOfClass:[NSString class]] ? (NSString *)result : @"";
        NSArray<NSString *> *parts = [raw componentsSeparatedByString:@"|"];
        NSString *tagInfo = parts.count > 0
            ? [parts[0] stringByReplacingOccurrencesOfString:@"TAG:" withString:@""] : @"?";
        NSString *urlString = parts.count > 1
            ? [parts[1] stringByReplacingOccurrencesOfString:@"SRC:" withString:@""] : @"";
        NSString *mode = parts.count > 2
            ? [parts[2] stringByReplacingOccurrencesOfString:@"MODE:" withString:@""] : @"?";
        NSString *kind = parts.count > 3
            ? [parts[3] stringByReplacingOccurrencesOfString:@"TYPE:" withString:@""] : @"image";
        if (urlString.length == 0) {
            [weakSelf flash:[NSString stringWithFormat:@"找不到圖片或影片：命中 %@（%@）", tagInfo, mode]];
            return;
        }
        [weakSelf downloadImageFromURLString:urlString kind:kind];
    }];
}

#pragma mark 圖片長按下載

- (void)userContentController:(id)userContentController didReceiveScriptMessage:(id)message {
    NSString *name = [message valueForKey:@"name"];
    if (![name isKindOfClass:[NSString class]] || ![name isEqualToString:@"xppsDownload"]) {
        return;
    }
    id body = [message valueForKey:@"body"];
    if (![body isKindOfClass:[NSDictionary class]]) {
        return;
    }
    id urlString = [(NSDictionary *)body objectForKey:@"url"];
    if (![urlString isKindOfClass:[NSString class]] || [(NSString *)urlString length] == 0) {
        return;
    }
    id kind = [(NSDictionary *)body objectForKey:@"kind"];
    NSString *kindValue = [kind isKindOfClass:[NSString class]] ? (NSString *)kind : @"image";
    [self downloadImageFromURLString:(NSString *)urlString kind:kindValue];
}

#pragma mark 影片背景下載

// 影片下載（含 HLS 分片）用背景任務断言撐住：App 退到背景後系統還會給一段時間繼續下載
- (void)beginVideoBackgroundDownload {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.videoDownloadCount += 1;
        if (self.videoDownloadTask != UIBackgroundTaskInvalid) {
            return;
        }
        __weak typeof(self) weakSelf = self;
        self.videoDownloadTask =
            [[UIApplication sharedApplication] beginBackgroundTaskWithName:@"XPPSVideoDownload"
                                                         expirationHandler:^{
            dispatch_async(dispatch_get_main_queue(), ^{
                if (weakSelf.videoDownloadTask != UIBackgroundTaskInvalid) {
                    [[UIApplication sharedApplication] endBackgroundTask:weakSelf.videoDownloadTask];
                    weakSelf.videoDownloadTask = UIBackgroundTaskInvalid;
                }
                weakSelf.videoDownloadCount = 0;
            });
        }];
    });
}

- (void)endVideoBackgroundDownload {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.videoDownloadCount > 0) {
            self.videoDownloadCount -= 1;
        }
        if (self.videoDownloadCount > 0 || self.videoDownloadTask == UIBackgroundTaskInvalid) {
            return;
        }
        [[UIApplication sharedApplication] endBackgroundTask:self.videoDownloadTask];
        self.videoDownloadTask = UIBackgroundTaskInvalid;
    });
}

- (void)downloadImageFromURLString:(NSString *)urlString kind:(NSString *)kind {
    // JS 路徑與原生手勢都會觸發，3 秒內同一媒體只處理一次
    BOOL isVideo = [kind isEqualToString:@"video"];
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    if (urlString.length > 0 &&
        [urlString isEqualToString:self.lastURLString] &&
        (now - self.lastURLTime) < 3.0) {
        return;
    }
    self.lastURLString = urlString;
    self.lastURLTime = now;

    NSURL *url = [NSURL URLWithString:urlString];
    NSString *scheme = url.scheme.lowercaseString;
    NSString *extension = url.pathExtension.lowercaseString;
    if (isVideo && [extension isEqualToString:@"m3u8"]) {
        [self downloadHLSVideoFromURLString:urlString];
        return;
    }
    if (!url || !([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"])) {
        [self flash:(isVideo ? @"此影片不是 http(s) 直連，暫不支援下載" : @"只支援 http(s) 圖片連結")];
        return;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 30.0;
    // X 圖片 CDN 不強制 Referer；UA 沿用 WebView 的 navigator.userAgent
    [request setValue:@"https://x.com/" forHTTPHeaderField:@"Referer"];
    if (self.userAgent.length > 0) {
        [request setValue:self.userAgent forHTTPHeaderField:@"User-Agent"];
    }

    if (isVideo) {
        [self beginVideoBackgroundDownload];
    }
    [self flash:@"下載中…"];
    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            if (error || data.length == 0) {
                NSString *reason = error.localizedDescription ?: @"回應為空";
                if (isVideo) {
                    [weakSelf endVideoBackgroundDownload];
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    [weakSelf flash:[NSString stringWithFormat:@"下載失敗：%@", reason]];
                });
                return;
            }
            NSString *path = [weakSelf saveImageData:data url:url response:response kind:kind];
            if (path.length == 0) {
                if (isVideo) {
                    [weakSelf endVideoBackgroundDownload];
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    [weakSelf flash:@"下載完成但寫入檔案失敗"];
                });
                return;
            }
            NSString *fileName = path.lastPathComponent;
            XPPSSettings *settings = [XPPSSettings shared];
            BOOL autoUpload = XPPSWebDAVConfigured() && settings.autoUploadMode != 0 && settings.uploadOnNewFile;
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf flash:(autoUpload
                    ? [NSString stringWithFormat:@"已存到應用內 %@，正在自動上傳…", fileName]
                    : [NSString stringWithFormat:@"已存到應用內：%@", fileName])];
            });
            if (autoUpload) {
                // 下載後自動上傳：只送這一張，失敗不影響本機檔案
                XPPSUploadFileToWebDAV(fileName, ^(BOOL success, NSString *message) {
                    [weakSelf flash:(success
                        ? [NSString stringWithFormat:@"自動上傳完成：%@", fileName]
                        : [NSString stringWithFormat:@"自動上傳失敗：%@", message ?: @"未知錯誤"])];
                });
            }
            if (isVideo) {
                [weakSelf endVideoBackgroundDownload];
            }
        }];
    [task resume];
}

// HLS（m3u8）下載：先解析播放清單，再依序下載分片合併成單一 .ts
- (void)downloadHLSVideoFromURLString:(NSString *)urlString {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        [self flash:@"HLS 網址無效"];
        return;
    }
    [self beginVideoBackgroundDownload];
    [self flash:@"解析 HLS 串流…"];
    __weak typeof(self) weakSelf = self;
    [weakSelf fetchHLSManifestAtURL:url depth:0 completion:^(NSArray<NSURL *> *segments, NSError *error) {
        if (error || segments.count == 0) {
            [weakSelf endVideoBackgroundDownload];
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf flash:[NSString stringWithFormat:@"HLS 解析失敗：%@", error.localizedDescription ?: @"無可用分片"]];
            });
            return;
        }
        [weakSelf concatHLSSegments:segments];
    }];
}

- (void)fetchHLSManifestAtURL:(NSURL *)url depth:(NSUInteger)depth completion:(void (^)(NSArray<NSURL *> *, NSError *))completion {
    if (depth > 3) {
        completion(nil, [NSError errorWithDomain:@"XPPS" code:-1 userInfo:@{NSLocalizedDescriptionKey:@"HLS 巢狀過深"}]);
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 30.0;
    [request setValue:@"https://x.com/" forHTTPHeaderField:@"Referer"];
    if (self.userAgent.length > 0) {
        [request setValue:self.userAgent forHTTPHeaderField:@"User-Agent"];
    }
    __weak typeof(self) weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error || data.length == 0) {
            completion(nil, error ?: [NSError errorWithDomain:@"XPPS" code:-2 userInfo:@{NSLocalizedDescriptionKey:@"播放清單為空"}]);
            return;
        }
        if ([response isKindOfClass:[NSHTTPURLResponse class]] && [(NSHTTPURLResponse *)response statusCode] != 200) {
            NSInteger httpStatus = [(NSHTTPURLResponse *)response statusCode];
            completion(nil, [NSError errorWithDomain:@"XPPS" code:httpStatus userInfo:@{NSLocalizedDescriptionKey:[NSString stringWithFormat:@"m3u8 HTTP %ld", (long)httpStatus]}]);
            return;
        }
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (!text) {
            completion(nil, [NSError errorWithDomain:@"XPPS" code:-3 userInfo:@{NSLocalizedDescriptionKey:@"播放清單編碼錯誤"}]);
            return;
        }
        NSArray<NSString *> *lines = [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
        // master playlist：選最高 BANDWIDTH 的 variant
        NSString *variantURI = nil;
        NSInteger bestBandwidth = -1;
        for (NSUInteger i = 0; i < lines.count; i++) {
            NSString *line = [lines[i] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([line hasPrefix:@"#EXT-X-STREAM-INF"]) {
                NSInteger bw = [weakSelf bandwidthFromStreamInfo:line];
                if (bw > bestBandwidth) {
                    bestBandwidth = bw;
                    variantURI = (i + 1 < lines.count) ? [lines[i + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : nil;
                }
            }
        }
        if (variantURI.length > 0) {
            NSURL *variantURL = [NSURL URLWithString:variantURI relativeToURL:url];
            if (variantURL) {
                [weakSelf fetchHLSManifestAtURL:variantURL depth:depth + 1 completion:completion];
                return;
            }
        }
        // media playlist：收集分片（fMP4 的 #EXT-X-MAP init segment 插到最前）
        NSMutableArray<NSURL *> *segments = [NSMutableArray array];
        NSURL *initSegmentURL = nil;
        for (NSString *raw in lines) {
            NSString *line = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (line.length == 0) {
                continue;
            }
            if ([line hasPrefix:@"#EXT-X-MAP"]) {
                NSArray<NSString *> *mapParts = [line componentsSeparatedByString:@"\""];
                if (mapParts.count >= 2 && mapParts[1].length > 0) {
                    initSegmentURL = [NSURL URLWithString:mapParts[1] relativeToURL:url];
                }
                continue;
            }
            if ([line hasPrefix:@"#"]) {
                continue;
            }
            NSURL *segmentURL = [NSURL URLWithString:line relativeToURL:url];
            if (segmentURL) {
                [segments addObject:segmentURL];
            }
        }
        if (initSegmentURL) {
            [segments insertObject:initSegmentURL atIndex:0];
        }
        completion(segments, nil);
    }] resume];
}

- (NSInteger)bandwidthFromStreamInfo:(NSString *)line {
    NSRange range = [line rangeOfString:@"BANDWIDTH="];
    if (range.location == NSNotFound) {
        return -1;
    }
    NSUInteger start = range.location + range.length;
    NSUInteger end = start;
    while (end < line.length) {
        unichar c = [line characterAtIndex:end];
        if (c < '0' || c > '9') {
            break;
        }
        end++;
    }
    if (end == start) {
        return -1;
    }
    return [[line substringWithRange:NSMakeRange(start, end - start)] integerValue];
}

- (void)concatHLSSegments:(NSArray<NSURL *> *)segments {
    [self flash:@"下載影片分片中…"];
    NSMutableData *buffer = [NSMutableData data];
    __weak typeof(self) weakSelf = self;
    [weakSelf appendHLSSegmentAtIndex:0 segments:segments buffer:buffer completion:^(NSError *error) {
        if (error) {
            [weakSelf endVideoBackgroundDownload];
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf flash:[NSString stringWithFormat:@"影片下載失敗：%@", error.localizedDescription ?: @"未知錯誤"]];
            });
            return;
        }
        NSString *extension = segments.firstObject.pathExtension.lowercaseString;
        NSString *directory = XPPSImagesDirectory();
        if (directory.length == 0) {
            [weakSelf endVideoBackgroundDownload];
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf flash:@"寫入目錄不可用"];
            });
            return;
        }
        [weakSelf finalizeHLSToMP4:buffer directory:directory sourceExtension:(extension.length ? extension : @"ts")];
    }];
}

// 合併完成後：寫臨時檔 → AVAssetExportSession 重封裝成 .mp4；失敗則退回原始格式
- (void)finalizeHLSToMP4:(NSData *)buffer directory:(NSString *)directory sourceExtension:(NSString *)sourceExtension {
    // 分片已全部到齊：後面只是本機寫檔與重封裝，可以收掉背景任務斷言
    [self endVideoBackgroundDownload];
    __weak typeof(self) weakSelf = self;
    NSString *baseName = [NSString stringWithFormat:@"%.0f-%08x",
                          [[NSDate date] timeIntervalSince1970], arc4random()];
    // .ts 用 .ts；fMP4 合併內容以 .mp4 最接近（init 段 + moof 分片）
    NSString *tmpExt = [sourceExtension isEqualToString:@"ts"] ? @"ts" : @"mp4";
    NSString *tmpName = [NSString stringWithFormat:@"xpps-%@.%@", baseName, tmpExt];
    NSString *tmpPath = [NSTemporaryDirectory() stringByAppendingPathComponent:tmpName];
    if (![buffer writeToFile:tmpPath atomically:YES]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf flash:@"影片下載完成但寫入檔案失敗"];
        });
        return;
    }
    NSString *mp4Name = [baseName stringByAppendingString:@".mp4"];
    NSString *mp4Path = [directory stringByAppendingPathComponent:mp4Name];
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf exportTSAtPath:tmpPath toMP4AtPath:mp4Path completion:^(BOOL success, NSString *errorMessage) {
            [[NSFileManager defaultManager] removeItemAtPath:tmpPath error:nil];
            if (success) {
                [weakSelf finishMediaSavedWithName:mp4Name];
            } else {
                NSString *fallbackName = [baseName stringByAppendingPathExtension:tmpExt];
                NSString *fallbackPath = [directory stringByAppendingPathComponent:fallbackName];
                if ([buffer writeToFile:fallbackPath atomically:YES]) {
                    [weakSelf finishMediaSavedWithName:fallbackName];
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [weakSelf flash:[NSString stringWithFormat:@"mp4 轉換失敗（%@），已改存 .%@", errorMessage ?: @"未知", tmpExt]];
                    });
                } else {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [weakSelf flash:@"影片下載完成但寫入檔案失敗"];
                    });
                }
            }
        }];
    });
}

- (void)exportTSAtPath:(NSString *)tsPath toMP4AtPath:(NSString *)mp4Path completion:(void (^)(BOOL, NSString *))completion {
    NSURL *tsURL = [NSURL fileURLWithPath:tsPath];
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:tsURL options:nil];
    __weak typeof(self) weakSelf = self;
    // TS 是串流容器、MP4 是索引容器，無法 passthrough 轉封裝；
    // 直接用 HighestQuality 重新編碼，避免 AVFCore 因 outputFileType=nil 拋異常。
    [weakSelf runExportWithAsset:asset presetName:AVAssetExportPresetHighestQuality outputPath:mp4Path completion:completion];
}

- (void)runExportWithAsset:(AVURLAsset *)asset presetName:(NSString *)presetName outputPath:(NSString *)outputPath completion:(void (^)(BOOL, NSString *))completion {
    @try {
        AVAssetExportSession *exportSession = [AVAssetExportSession exportSessionWithAsset:asset presetName:presetName];
        if (!exportSession) {
            completion(NO, @"無法建立匯出器");
            return;
        }
        [[NSFileManager defaultManager] removeItemAtPath:outputPath error:nil];
        exportSession.outputURL = [NSURL fileURLWithPath:outputPath];
        exportSession.outputFileType = AVFileTypeMPEG4;
        exportSession.shouldOptimizeForNetworkUse = NO;
        [exportSession exportAsynchronouslyWithCompletionHandler:^{
            if (exportSession.status == AVAssetExportSessionStatusCompleted) {
                completion(YES, nil);
            } else {
                completion(NO, exportSession.error.localizedDescription ?: [NSString stringWithFormat:@"status %ld", (long)exportSession.status]);
            }
        }];
    } @catch (NSException *exception) {
        completion(NO, [NSString stringWithFormat:@"匯出異常：%@", exception.reason ?: exception.name]);
    }
}

// 存檔成功的統一處理：toast + 需要時自動上傳
- (void)finishMediaSavedWithName:(NSString *)name {
    __weak typeof(self) weakSelf = self;
    XPPSSettings *settings = [XPPSSettings shared];
    BOOL autoUpload = XPPSWebDAVConfigured() && settings.autoUploadMode != 0 && settings.uploadOnNewFile;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf flash:(autoUpload
            ? [NSString stringWithFormat:@"已存到應用內 %@，正在自動上傳…", name]
            : [NSString stringWithFormat:@"已存到應用內：%@", name])];
    });
    if (autoUpload) {
        XPPSUploadFileToWebDAV(name, ^(BOOL success, NSString *message) {
            [weakSelf flash:(success
                ? [NSString stringWithFormat:@"自動上傳完成：%@", name]
                : [NSString stringWithFormat:@"自動上傳失敗：%@", message ?: @"未知錯誤"])];
        });
    }
}

- (void)appendHLSSegmentAtIndex:(NSUInteger)index segments:(NSArray<NSURL *> *)segments buffer:(NSMutableData *)buffer completion:(void (^)(NSError *))completion {
    if (index >= segments.count) {
        completion(nil);
        return;
    }
    NSURL *segmentURL = segments[index];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:segmentURL];
    request.timeoutInterval = 30.0;
    [request setValue:@"https://x.com/" forHTTPHeaderField:@"Referer"];
    if (self.userAgent.length > 0) {
        [request setValue:self.userAgent forHTTPHeaderField:@"User-Agent"];
    }
    __weak typeof(self) weakSelf = self;
    [[[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error || data.length == 0) {
            completion(error ?: [NSError errorWithDomain:@"XPPS" code:-4 userInfo:@{NSLocalizedDescriptionKey:@"分片為空"}]);
            return;
        }
        if ([response isKindOfClass:[NSHTTPURLResponse class]] && [(NSHTTPURLResponse *)response statusCode] != 200) {
            NSInteger httpStatus = [(NSHTTPURLResponse *)response statusCode];
            completion([NSError errorWithDomain:@"XPPS" code:httpStatus userInfo:@{NSLocalizedDescriptionKey:[NSString stringWithFormat:@"分段 %lu HTTP %ld", (unsigned long)index, (long)httpStatus]}]);
            return;
        }
        [buffer appendData:data];
        [weakSelf appendHLSSegmentAtIndex:index + 1 segments:segments buffer:buffer completion:completion];
    }] resume];
}

- (NSString *)saveImageData:(NSData *)data url:(NSURL *)url response:(NSURLResponse *)response kind:(NSString *)kind {
    NSString *directory = XPPSImagesDirectory();
    if (directory.length == 0) {
        return nil;
    }

    BOOL isVideo = [kind isEqualToString:@"video"];
    NSString *extension = url.pathExtension.lowercaseString;
    if (extension.length == 0 || extension.length > 5) {
        NSString *mime = response.MIMEType ?: @"";
        if ([mime containsString:@"video/mp4"]) {
            extension = @"mp4";
        } else if ([mime containsString:@"video/quicktime"]) {
            extension = @"mov";
        } else if ([mime containsString:@"video/webm"]) {
            extension = @"webm";
        } else if ([mime containsString:@"png"]) {
            extension = @"png";
        } else if ([mime containsString:@"webp"]) {
            extension = @"webp";
        } else if ([mime containsString:@"gif"]) {
            extension = @"gif";
        } else {
            extension = isVideo ? @"mp4" : @"jpg";
        }
    }

    NSString *name = [NSString stringWithFormat:@"%.0f-%08x.%@",
                      [[NSDate date] timeIntervalSince1970], arc4random(), extension];
    NSString *path = [directory stringByAppendingPathComponent:name];
    return [data writeToFile:path atomically:YES] ? path : nil;
}

- (void)flash:(NSString *)text {
    if (text.length == 0) {
        return;
    }
    // 下載／上傳／匯出回調可能在背景執行緒，UIKit 與 Auto Layout 只能在主執行緒操作；
    // 不在主執行緒就切回主執行緒再執行，避免 CoreAutoLayout 線程斷言造成崩潰。
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self flash:text];
        });
        return;
    }
    if (!self.toastLabel) {
        UILabel *toast = [[UILabel alloc] init];
        toast.numberOfLines = 0;
        toast.font = [UIFont systemFontOfSize:12.0];
        toast.textColor = [UIColor whiteColor];
        toast.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.72];
        toast.textAlignment = NSTextAlignmentCenter;
        toast.layer.cornerRadius = 8.0;
        toast.clipsToBounds = YES;
        toast.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:toast];
        [NSLayoutConstraint activateConstraints:@[
            [toast.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
            // 提示改顯示在導航欄下方（原本貼底部）
            [toast.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:16.0],
            [toast.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.view.leadingAnchor constant:16.0],
            [toast.trailingAnchor constraintLessThanOrEqualToAnchor:self.view.trailingAnchor constant:-16.0],
        ]];
        self.toastLabel = toast;
    }
    self.toastLabel.text = text;
    self.toastLabel.alpha = 1.0;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideToast) object:nil];
    [self performSelector:@selector(hideToast) withObject:nil afterDelay:2.5];
}

- (void)hideToast {
    [UIView animateWithDuration:0.3 animations:^{
        self.toastLabel.alpha = 0.0;
    }];
}

@end

#pragma mark - 入口（三指長按）

@interface XPPSEntry : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
- (void)installWithRetries:(NSInteger)retries;
- (void)closeSpace;
@end

@implementation XPPSEntry {
    UILongPressGestureRecognizer *_gesture;
    __weak UINavigationController *_presentedNav;
}

+ (instancetype)shared {
    static XPPSEntry *entry = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        entry = [[XPPSEntry alloc] init];
    });
    return entry;
}

- (void)installWithRetries:(NSInteger)retries {
    if (_gesture) {
        return;
    }
    // 通用：任何 bundle 注入都可用；宿主不支援（沒有 UIKit／UIApplication）就不裝入口
    if (!XPPSCanHostPrivateSpace()) {
        return;
    }

    UIWindow *window = XPPSKeyWindow();
    if (window) {
        UILongPressGestureRecognizer *gesture =
            [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
        gesture.minimumPressDuration = 1.0;
        gesture.numberOfTouchesRequired = 3;
        // 不吞掉宿主原有觸控，避免影響滾動與點擊
        gesture.cancelsTouchesInView = NO;
        gesture.delaysTouchesBegan = NO;
        gesture.delaysTouchesEnded = NO;
        gesture.delegate = self;
        [window addGestureRecognizer:gesture];
        _gesture = gesture;
        return;
    }

    if (retries <= 0) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf installWithRetries:retries - 1];
    });
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) {
        return;
    }
    if (_presentedNav) {
        return;
    }

    UIViewController *root = XPPSTopVisibleController();
    if (!root) {
        return;
    }

    XPPSLockViewController *lock = [[XPPSLockViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:lock];
    nav.navigationBarHidden = YES;
    nav.modalPresentationStyle = UIModalPresentationFullScreen;

    __weak typeof(self) weakSelf = self;
    __weak UINavigationController *weakNav = nav;
    lock.onUnlock = ^{
        UINavigationController *strongNav = weakNav;
        if (!strongNav) {
            return;
        }
        XPPSWebViewController *web = [[XPPSWebViewController alloc] init];
        web.onClose = ^{
            [weakSelf closeSpace];
        };
        strongNav.viewControllers = @[ web ];
    };

    _presentedNav = nav;
    [root presentViewController:nav animated:YES completion:nil];
}

- (void)closeSpace {
    UINavigationController *nav = _presentedNav;
    _presentedNav = nil;
    if (nav) {
        [nav dismissViewControllerAnimated:YES completion:nil];
    }
}

@end

#pragma mark - 初始化

%ctor {
    // 本檔沒有 %hook／%group，只安裝入口手勢。
    // 以延遲重試等宿主 App 建立 key window，避免在初始化早期搶不到視窗。
    // 同時把舊版偏好設定（IGPS.*）一次性搬到 XPPS.*
    XPPSMigrateLegacyDefaults();
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        [[XPPSEntry shared] installWithRetries:40];
    }];
    [[XPPSEntry shared] installWithRetries:40];
}
