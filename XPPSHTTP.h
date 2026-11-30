//
//  XPPSHTTP.h
//  WebDAV 傳輸層（ATS 相容）
//  ・https：交給 NSURLSession（維持原本行為）
//  ・http ：以 BSD socket 自行組 HTTP/1.1 請求
//            主 App 的 ATS 只約束 URL Loading System（NSURLSession/NSURLConnection/WebView），
//            明文 http 在 NSURLSession 會被擋成 -1022
//            「App Transport Security policy requires the use of a secure connection」，
//            socket 不經 ATS，因此自架／內網 http WebDAV 可正常收發。
//
//  用法與 NSURLSessionDataTask 相容：
//    XPPSHTTPTask *task = [XPPSHTTPTask taskWithRequest:request
//                                    completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) { ... }];
//    [task resume];
//

#import <Foundation/Foundation.h>

typedef void (^XPPSHTTPCompletion)(NSData *data, NSURLResponse *response, NSError *error);

@interface XPPSHTTPTask : NSObject

+ (instancetype)taskWithRequest:(NSURLRequest *)request
              completionHandler:(XPPSHTTPCompletion)handler;

- (void)resume;
- (void)cancel;

@end
