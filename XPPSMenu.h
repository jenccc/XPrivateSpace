//
//  XPPSMenu.h
//  私密空間的左下懸浮選單：私密相簿、WebDAV 上傳備份設定、WebDAV 相簿
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

// 私密空間圖片的落盤目錄（Tweak.xm 存檔與相簿共用同一路徑）
FOUNDATION_EXPORT NSString *XPPSImagesDirectory(void);

// 一次性把舊版偏好設定（IGPS.*）搬到新版（XPPS.*）；可重複呼叫，只生效一次
FOUNDATION_EXPORT void XPPSMigrateLegacyDefaults(void);

// 從指定控制器叫出懸浮按鈕的選單
FOUNDATION_EXPORT void XPPSPresentMenuFrom(UIViewController *presenter);

// 同上，但額外提供「清除資料」動作（放在選單內）
FOUNDATION_EXPORT void XPPSPresentMenuFromWithClear(UIViewController *presenter,
                                                    void (^onClear)(void));

// 同上，同時提供「上傳」與「清除資料」動作
FOUNDATION_EXPORT void XPPSPresentMenuFromWithActions(UIViewController *presenter,
                                                      void (^onUpload)(void),
                                                      void (^onClear)(void));

// 同上，額外提供「刪除」動作（onDelete 收到 remote=YES 代表刪雲端）
FOUNDATION_EXPORT void XPPSPresentMenuFromWithAll(UIViewController *presenter,
                                                  void (^onUpload)(void),
                                                  void (^onDelete)(BOOL remote),
                                                  void (^onClear)(void));

// 同上，再加「修改密碼／手勢」入口
FOUNDATION_EXPORT void XPPSPresentMenuFromWithSecurity(UIViewController *presenter,
                                                       void (^onUpload)(void),
                                                       void (^onDelete)(BOOL remote),
                                                       void (^onSecurity)(void),
                                                       void (^onClear)(void));

// 刪除本機相簿內所有檔案（先確認，背景執行，逐檔回報進度）
FOUNDATION_EXPORT void XPPSDeleteAllLocalFilesFrom(UIViewController *presenter,
                                                   void (^progress)(NSUInteger done, NSUInteger total),
                                                   void (^completion)(NSString *summary));

// 刪除 WebDAV 遠端目錄下的檔案（先確認）
FOUNDATION_EXPORT void XPPSDeleteAllRemoteFilesFrom(UIViewController *presenter,
                                                    void (^progress)(NSUInteger done, NSUInteger total),
                                                    void (^completion)(NSString *summary));

// 把本機圖片增量上傳到 WebDAV（只送遠端不存在的檔名）
FOUNDATION_EXPORT void XPPSUploadAllLocalFilesToWebDAV(void (^completion)(NSString *summary));

// WebDAV 目錄 URL 與 Basic 認證 header（供其他模組重用）
FOUNDATION_EXPORT NSURL *XPPSWebDAVDirectoryURL(void);
FOUNDATION_EXPORT NSString *XPPSWebDAVAuthorizationHeader(void);

// WebDAV 是否已設定（伺服器位址非空）
FOUNDATION_EXPORT BOOL XPPSWebDAVConfigured(void);

// 單張上傳（自己建立遠端目錄）；completion 在主執行緒回呼
FOUNDATION_EXPORT void XPPSUploadFileToWebDAV(NSString *fileName,
                                              void (^completion)(BOOL success, NSString *message));

// 取遠端目錄現有檔名集合（PROPFIND）；completion 在主執行緒回呼
FOUNDATION_EXPORT void XPPSFetchRemoteFileNames(void (^completion)(NSSet<NSString *> *names,
                                                                  NSString *errorMessage));

// 取遠端檔名與檔案大小（智慧增量比對用）
FOUNDATION_EXPORT void XPPSFetchRemoteFileInfo(void (^completion)(NSDictionary<NSString *, NSNumber *> *nameToSize,
                                                                 NSString *errorMessage));

// 本地存儲／自動上傳／提示的行為設定（對齊參考 App 的設定模型）
@interface XPPSSettings : NSObject
+ (instancetype)shared;

@property (nonatomic, assign) BOOL scanAllFolders;       // 掃描 Documents 下所有資料夾

@property (nonatomic, copy) NSString *folderName;        // 本地存儲資料夾名稱，預設 XP下載
@property (nonatomic, assign) BOOL autoMonthFolder;      // 依月份自動建立子資料夾
@property (nonatomic, assign) NSInteger autoUploadMode;  // 0 關閉、1 增量、2 完整
@property (nonatomic, assign) BOOL uploadOnNewFile;      // 下載後自動上傳
@property (nonatomic, assign) BOOL deleteAfterUpload;    // 上傳成功後刪除本機檔
@property (nonatomic, copy) NSString *remotePath;        // 覆寫 WebDAV 遠端目錄（空字串＝沿用設定）
@property (nonatomic, assign) BOOL showDownloadSuccess;
@property (nonatomic, assign) BOOL showDownloadFailure;
@property (nonatomic, assign) BOOL showAutoUpload;

- (NSString *)currentMonthFolderName;   // yyyy-MM
@end
