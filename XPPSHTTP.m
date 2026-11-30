//
//  XPPSHTTP.m
//  見 XPPSHTTP.h：https 走 NSURLSession，http 走 BSD socket 自建 HTTP/1.1。
//

#import "XPPSHTTP.h"

#import <errno.h>
#import <fcntl.h>
#import <netdb.h>
#import <netinet/in.h>
#import <string.h>
#import <sys/select.h>
#import <sys/socket.h>
#import <sys/time.h>
#import <unistd.h>

// 單次回應上限（WebDAV 清單很小，圖片下載也遠低於此）
static const NSUInteger kXPPSHTTPMaxResponseBytes = 64u * 1024u * 1024u;

static NSError *XPPSHTTPMakeError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:NSURLErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: (message ?: @"連線失敗")}];
}

#pragma mark - 連線

static int XPPSHTTPConnect(NSString *host, NSInteger port, NSTimeInterval timeout, NSError **outError) {
    if (host.length == 0) {
        if (outError) {
            *outError = XPPSHTTPMakeError(NSURLErrorBadURL, @"位址缺少主機名稱");
        }
        return -1;
    }

    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_protocol = IPPROTO_TCP;

    NSString *service = [NSString stringWithFormat:@"%ld", (long)port];
    struct addrinfo *resolved = NULL;
    int lookup = getaddrinfo(host.UTF8String, service.UTF8String, &hints, &resolved);
    if (lookup != 0 || resolved == NULL) {
        if (outError) {
            *outError = XPPSHTTPMakeError(NSURLErrorCannotFindHost,
                                          [NSString stringWithFormat:@"無法解析主機 %@", host]);
        }
        return -1;
    }

    int connected = -1;
    NSError *lastError = nil;
    for (struct addrinfo *entry = resolved; entry != NULL; entry = entry->ai_next) {
        int fd = socket(entry->ai_family, entry->ai_socktype, entry->ai_protocol);
        if (fd < 0) {
            continue;
        }
        int on = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));

        int flags = fcntl(fd, F_GETFL, 0);
        fcntl(fd, F_SETFL, flags | O_NONBLOCK);

        int result = connect(fd, entry->ai_addr, entry->ai_addrlen);
        if (result != 0 && errno == EINPROGRESS) {
            fd_set writable;
            FD_ZERO(&writable);
            FD_SET(fd, &writable);
            struct timeval wait;
            wait.tv_sec = (time_t)MAX(1.0, timeout);
            wait.tv_usec = 0;
            result = select(fd + 1, NULL, &writable, NULL, &wait);
            if (result <= 0) {
                lastError = XPPSHTTPMakeError(NSURLErrorTimedOut,
                    [NSString stringWithFormat:@"連線 %@:%ld 逾時", host, (long)port]);
                close(fd);
                continue;
            }
            int socketError = 0;
            socklen_t socketErrorLength = sizeof(socketError);
            if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &socketErrorLength) != 0
                || socketError != 0) {
                lastError = XPPSHTTPMakeError(NSURLErrorCannotConnectToHost,
                    [NSString stringWithFormat:@"無法連線到 %@:%ld", host, (long)port]);
                close(fd);
                continue;
            }
        } else if (result != 0) {
            lastError = XPPSHTTPMakeError(NSURLErrorCannotConnectToHost,
                [NSString stringWithFormat:@"無法連線到 %@:%ld", host, (long)port]);
            close(fd);
            continue;
        }

        fcntl(fd, F_SETFL, flags);
        struct timeval ioTimeout;
        ioTimeout.tv_sec = (time_t)MAX(1.0, timeout);
        ioTimeout.tv_usec = 0;
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &ioTimeout, sizeof(ioTimeout));
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &ioTimeout, sizeof(ioTimeout));

        connected = fd;
        break;
    }

    freeaddrinfo(resolved);

    if (connected < 0 && outError) {
        *outError = lastError ?: XPPSHTTPMakeError(NSURLErrorCannotConnectToHost, @"無法建立連線");
    }
    return connected;
}

static BOOL XPPSHTTPSendAll(int fd, NSData *data, NSError **outError) {
    const uint8_t *bytes = data.bytes;
    NSUInteger total = data.length;
    NSUInteger sent = 0;
    while (sent < total) {
        ssize_t written = send(fd, bytes + sent, total - sent, 0);
        if (written > 0) {
            sent += (NSUInteger)written;
            continue;
        }
        if (written < 0 && errno == EINTR) {
            continue;
        }
        if (outError) {
            *outError = XPPSHTTPMakeError(NSURLErrorNetworkConnectionLost, @"傳送請求失敗");
        }
        return NO;
    }
    return YES;
}

#pragma mark - 解析

// 取請求行要用的 path?query（保留原本百分比編碼；這個 SDK 的 NSURL 標頭沒有
// percentEncodedPath / percentEncodedQuery，所以直接從 absoluteString 切）
static NSString *XPPSHTTPRequestTarget(NSURL *url) {
    NSString *absolute = url.absoluteString ?: @"";
    NSRange schemeSeparator = [absolute rangeOfString:@"://"];
    NSUInteger searchStart = (schemeSeparator.location == NSNotFound)
        ? 0
        : NSMaxRange(schemeSeparator);
    if (searchStart >= absolute.length) {
        return @"/";
    }
    NSRange pathStart = [absolute rangeOfString:@"/"
                                        options:0
                                          range:NSMakeRange(searchStart, absolute.length - searchStart)];
    NSString *target = (pathStart.location == NSNotFound)
        ? @"/"
        : [absolute substringFromIndex:pathStart.location];
    NSRange fragment = [target rangeOfString:@"#"];
    if (fragment.location != NSNotFound) {
        target = [target substringToIndex:fragment.location];
    }
    if (target.length == 0) {
        target = @"/";
    }
    return target;
}

static NSInteger XPPSHTTPHeaderEnd(NSData *buffer) {
    if (buffer.length < 4) {
        return -1;
    }
    NSData *separator = [@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding];
    NSRange found = [buffer rangeOfData:separator options:0 range:NSMakeRange(0, buffer.length)];
    if (found.location == NSNotFound) {
        return -1;
    }
    return (NSInteger)found.location;
}

static NSDictionary<NSString *, NSString *> *XPPSHTTPParseHead(NSData *head, NSInteger *outStatus) {
    NSString *text = [[NSString alloc] initWithData:head encoding:NSASCIIStringEncoding];
    if (text.length == 0) {
        text = [[NSString alloc] initWithData:head encoding:NSUTF8StringEncoding];
    }
    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionary];
    if (text.length == 0) {
        return headers;
    }
    NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\r\n"];
    if (lines.count > 0 && outStatus) {
        NSArray<NSString *> *tokens = [lines.firstObject componentsSeparatedByString:@" "];
        if (tokens.count >= 2) {
            *outStatus = [tokens[1] integerValue];
        }
    }
    for (NSUInteger index = 1; index < lines.count; index++) {
        NSString *line = lines[index];
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound) {
            continue;
        }
        NSString *key = [[line substringToIndex:colon.location] lowercaseString];
        NSString *value = [[line substringFromIndex:colon.location + 1]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (key.length > 0) {
            headers[key] = value;
        }
    }
    return headers;
}

static NSData *XPPSHTTPDechunk(NSData *raw) {
    if (raw.length == 0) {
        return raw;
    }
    const uint8_t *bytes = raw.bytes;
    NSUInteger length = raw.length;
    NSUInteger cursor = 0;
    NSMutableData *out = [NSMutableData data];
    while (cursor < length) {
        NSUInteger lineEnd = cursor;
        while (lineEnd + 1 < length && !(bytes[lineEnd] == '\r' && bytes[lineEnd + 1] == '\n')) {
            lineEnd += 1;
        }
        if (lineEnd + 1 >= length) {
            break;
        }
        NSString *line = [[NSString alloc] initWithBytes:(bytes + cursor)
                                                   length:(lineEnd - cursor)
                                                 encoding:NSUTF8StringEncoding];
        NSRange semicolon = [line rangeOfString:@";"];
        if (semicolon.location != NSNotFound) {
            line = [line substringToIndex:semicolon.location];
        }
        NSScanner *scanner = [NSScanner scannerWithString:
            [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]];
        unsigned long long chunkSize = 0;
        if (![scanner scanHexLongLong:&chunkSize]) {
            break;
        }
        if (chunkSize == 0) {
            break;
        }
        NSUInteger dataStart = lineEnd + 2;
        NSUInteger available = length > dataStart ? length - dataStart : 0;
        NSUInteger take = (NSUInteger)MIN(chunkSize, (unsigned long long)available);
        if (take > 0) {
            [out appendBytes:(bytes + dataStart) length:take];
        }
        cursor = dataStart + take;
        if (take < (NSUInteger)chunkSize) {
            break;
        }
        if (cursor + 1 < length && bytes[cursor] == '\r' && bytes[cursor + 1] == '\n') {
            cursor += 2;
        }
    }
    return out;
}

static BOOL XPPSHTTPChunkedFinished(NSData *buffer) {
    NSData *terminator = [@"0\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding];
    if (buffer.length < terminator.length) {
        return NO;
    }
    NSRange tail = NSMakeRange(buffer.length - terminator.length, terminator.length);
    return [[buffer subdataWithRange:tail] isEqualToData:terminator];
}

#pragma mark - Socket 請求

static NSData *XPPSHTTPPerformSocket(NSURLRequest *request,
                                     NSTimeInterval timeout,
                                     NSHTTPURLResponse **outResponse,
                                     NSError **outError,
                                     NSInteger depth) {
    NSURL *url = request.URL;
    if (url == nil) {
        if (outError) {
            *outError = XPPSHTTPMakeError(NSURLErrorBadURL, @"請求位址無效");
        }
        return nil;
    }
    NSString *host = url.host;
    NSInteger port = url.port.integerValue;
    if (port <= 0) {
        port = 80;
    }
    NSString *method = request.HTTPMethod.length > 0 ? request.HTTPMethod : @"GET";

    NSString *path = XPPSHTTPRequestTarget(url);

    NSMutableString *head = [NSMutableString stringWithFormat:@"%@ %@ HTTP/1.1\r\n", method, path];
    BOOL ipv6Literal = [host rangeOfString:@":"].location != NSNotFound;
    NSString *hostField = ipv6Literal ? [NSString stringWithFormat:@"[%@]", host] : host;
    if (port != 80) {
        hostField = [NSString stringWithFormat:@"%@:%ld", hostField, (long)port];
    }
    [head appendFormat:@"Host: %@\r\n", hostField];

    NSDictionary<NSString *, NSString *> *sourceHeaders = request.allHTTPHeaderFields;
    for (NSString *key in sourceHeaders) {
        NSString *lower = key.lowercaseString;
        if ([lower isEqualToString:@"host"] || [lower isEqualToString:@"connection"]
            || [lower isEqualToString:@"content-length"] || [lower isEqualToString:@"accept-encoding"]
            || [lower isEqualToString:@"user-agent"] || [lower isEqualToString:@"keep-alive"]
            || [lower isEqualToString:@"transfer-encoding"]) {
            continue;
        }
        [head appendFormat:@"%@: %@\r\n", key, sourceHeaders[key]];
    }

    NSData *body = request.HTTPBody;
    BOOL needsLength = body.length > 0 || [method isEqualToString:@"PUT"]
        || [method isEqualToString:@"POST"] || [method isEqualToString:@"PROPFIND"];
    [head appendString:@"Accept-Encoding: identity\r\n"];
    [head appendString:@"Connection: close\r\n"];
    [head appendString:@"User-Agent: XPrivateSpace/1.0\r\n"];
    if (needsLength) {
        [head appendFormat:@"Content-Length: %lu\r\n", (unsigned long)body.length];
    }
    [head appendString:@"\r\n"];

    NSMutableData *payload = [[head dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    if (body.length > 0) {
        [payload appendData:body];
    }

    NSError *socketError = nil;
    int fd = XPPSHTTPConnect(host, port, timeout, &socketError);
    if (fd < 0) {
        if (outError) {
            *outError = socketError;
        }
        return nil;
    }

    if (!XPPSHTTPSendAll(fd, payload, &socketError)) {
        close(fd);
        if (outError) {
            *outError = socketError;
        }
        return nil;
    }

    NSMutableData *buffer = [NSMutableData data];
    NSInteger headEnd = -1;
    NSInteger status = 0;
    NSDictionary<NSString *, NSString *> *headers = nil;
    long long expectedBody = -1;
    BOOL chunked = NO;
    uint8_t chunk[32768];

    while (YES) {
        if (headEnd < 0) {
            headEnd = XPPSHTTPHeaderEnd(buffer);
            if (headEnd >= 0) {
                NSData *headData = [buffer subdataWithRange:NSMakeRange(0, (NSUInteger)headEnd)];
                headers = XPPSHTTPParseHead(headData, &status);
                NSString *transferEncoding = headers[@"transfer-encoding"];
                chunked = (transferEncoding.length > 0
                    && [transferEncoding rangeOfString:@"chunked"
                                               options:NSCaseInsensitiveSearch].location != NSNotFound);
                NSString *contentLength = headers[@"content-length"];
                if (!chunked) {
                    expectedBody = contentLength.length > 0 ? [contentLength longLongValue] : -1;
                }
            }
        }
        if (headEnd >= 0) {
            NSUInteger bodyStart = (NSUInteger)headEnd + 4;
            NSUInteger available = buffer.length > bodyStart ? buffer.length - bodyStart : 0;
            if (!chunked && expectedBody >= 0 && (long long)available >= expectedBody) {
                break;
            }
            if (chunked && XPPSHTTPChunkedFinished(buffer)) {
                break;
            }
        }

        ssize_t received = recv(fd, chunk, sizeof(chunk), 0);
        if (received > 0) {
            [buffer appendBytes:chunk length:(NSUInteger)received];
            if (buffer.length > kXPPSHTTPMaxResponseBytes) {
                close(fd);
                if (outError) {
                    *outError = XPPSHTTPMakeError(NSURLErrorDataLengthExceedsMaximum,
                                                  @"伺服器回應過大");
                }
                return nil;
            }
            continue;
        }
        if (received == 0) {
            break;
        }
        if (errno == EINTR) {
            continue;
        }
        break;
    }
    close(fd);

    if (headEnd < 0) {
        if (outError) {
            *outError = (errno == EAGAIN || errno == EWOULDBLOCK)
                ? XPPSHTTPMakeError(NSURLErrorTimedOut, @"伺服器回應逾時")
                : XPPSHTTPMakeError(NSURLErrorBadServerResponse, @"伺服器回應格式不正確");
        }
        return nil;
    }

    NSData *responseBody = [NSData data];
    NSUInteger bodyStart = (NSUInteger)headEnd + 4;
    if (buffer.length > bodyStart) {
        responseBody = [buffer subdataWithRange:NSMakeRange(bodyStart, buffer.length - bodyStart)];
    }
    if (chunked) {
        responseBody = XPPSHTTPDechunk(responseBody);
    } else if (expectedBody >= 0 && (long long)responseBody.length > expectedBody) {
        responseBody = [responseBody subdataWithRange:NSMakeRange(0, (NSUInteger)expectedBody)];
    }

    // 跟上一次重新導向（多半是補結尾斜線或 http→https）
    NSString *location = headers[@"location"];
    if ((status == 301 || status == 302 || status == 303 || status == 307 || status == 308)
        && location.length > 0 && depth < 3) {
        NSURL *target = [NSURL URLWithString:location relativeToURL:url];
        if (target.scheme.length > 0) {
            if (![target.scheme.lowercaseString isEqualToString:@"http"]) {
                if (outError) {
                    *outError = XPPSHTTPMakeError(NSURLErrorAppTransportSecurityRequiresSecureConnection,
                        [NSString stringWithFormat:@"伺服器導向到 %@，請把伺服器位址改成該 https 位址",
                                                   target.absoluteString]);
                }
                return nil;
            }
            NSMutableURLRequest *redirected = [request mutableCopy];
            redirected.URL = target;
            NSString *redirectMethod = (status == 303) ? @"GET" : method;
            redirected.HTTPMethod = redirectMethod;
            if ([redirectMethod isEqualToString:@"GET"]) {
                redirected.HTTPBody = nil;
            }
            return XPPSHTTPPerformSocket(redirected, timeout, outResponse, outError, depth + 1);
        }
    }

    if (outResponse) {
        *outResponse = [[NSHTTPURLResponse alloc] initWithURL:url
                                                  statusCode:status
                                                 HTTPVersion:@"HTTP/1.1"
                                                headerFields:headers];
    }
    return responseBody;
}

#pragma mark - Task

@interface XPPSHTTPTask ()
@property (nonatomic, strong) NSURLRequest *request;
@property (nonatomic, copy) XPPSHTTPCompletion handler;
@property (nonatomic, strong) NSURLSessionDataTask *sessionTask;
@property (atomic, assign) BOOL cancelled;
@end

@implementation XPPSHTTPTask

+ (instancetype)taskWithRequest:(NSURLRequest *)request
              completionHandler:(XPPSHTTPCompletion)handler {
    XPPSHTTPTask *task = [[XPPSHTTPTask alloc] init];
    task.request = request;
    task.handler = handler;
    return task;
}

- (void)resume {
    NSURLRequest *request = self.request;
    NSURL *url = request.URL;
    if (request == nil || url == nil) {
        [self deliver:nil
             response:nil
                error:XPPSHTTPMakeError(NSURLErrorBadURL, @"請求位址無效")];
        return;
    }

    NSString *scheme = url.scheme.lowercaseString;
    NSTimeInterval timeout = request.timeoutInterval > 0 ? request.timeoutInterval : 20.0;

    if ([scheme isEqualToString:@"http"]) {
        // 保留 self 直到完成（呼叫端 resume 後就放掉區域變數）
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            NSError *error = nil;
            NSHTTPURLResponse *response = nil;
            NSData *data = XPPSHTTPPerformSocket(request, timeout, &response, &error, 0);
            [self deliver:data response:response error:error];
        });
        return;
    }

    NSURLSessionDataTask *task = [[NSURLSession sharedSession]
        dataTaskWithRequest:request
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error.code == NSURLErrorAppTransportSecurityRequiresSecureConnection) {
            [self deliver:nil
                 response:response
                    error:XPPSHTTPMakeError(NSURLErrorAppTransportSecurityRequiresSecureConnection,
                        @"伺服器需要安全連線（ATS）：請把位址改成 https:// 或 http://")];
            return;
        }
        [self deliver:data response:response error:error];
    }];
    self.sessionTask = task;
    [task resume];
}

- (void)deliver:(NSData *)data response:(NSURLResponse *)response error:(NSError *)error {
    if (self.cancelled) {
        return;
    }
    XPPSHTTPCompletion handler = self.handler;
    if (handler) {
        handler(data, response, error);
    }
}

- (void)cancel {
    self.cancelled = YES;
    [self.sessionTask cancel];
}

@end
