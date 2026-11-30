//
//  XPPSAlbumPager.h
//  相簿分頁檢視 + 幻燈片 + 影片播放（AVFoundation）
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

// 影片縮圖；取不到回 nil（請在背景佇列呼叫）
FOUNDATION_EXPORT UIImage *XPPSVideoThumbnailAtPath(NSString *path);

// 全螢幕分頁檢視：paths 為檔案完整路徑，可混合圖片與影片
@interface XPPSAlbumPagerViewController : UIViewController
- (instancetype)initWithPaths:(NSArray<NSString *> *)paths startIndex:(NSInteger)index;
@end
