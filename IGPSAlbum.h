//
//  IGPSAlbum.h
//  私密相簿：縮圖格狀檢視（全部／JPG／影片 + 月份篩選 + 上傳狀態角標）
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

// 相簿主畫面
@interface IGPSAlbumViewController : UIViewController
@end

// 上傳成功後標記檔名，相簿據此顯示「已上傳」角標
FOUNDATION_EXPORT void IGPSMarkFileUploaded(NSString *fileName);

// 刪除檔案後同步清除已上傳記錄，避免同名檔案被誤判
FOUNDATION_EXPORT void IGPSUnmarkFilesUploaded(NSArray<NSString *> *fileNames);
