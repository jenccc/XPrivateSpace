//
//  IGPSWrapPager.h
//  三頁輪替分頁器：左右滑動無縫環繞（最後一張往左接第一張）
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@interface IGPSWrapPagerViewController : UIViewController
- (instancetype)initWithPaths:(NSArray<NSString *> *)paths startIndex:(NSInteger)index;
@end
