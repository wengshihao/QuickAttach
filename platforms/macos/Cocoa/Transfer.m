#import "Transfer.h"
// NSURLSession owns its temporary file only until didFinishDownloading
// returns. Consume it on the delegate queue, never on the AppKit thread.
@implementation Transfer {
  NSURLSession *_session;
  BOOL _delivered;
  NSInteger _last;
}
+ (BOOL)allowed:(NSURL *)url {
  return [url.scheme isEqual:@"https"] && !url.user && !url.password &&
         (!url.port || url.port.integerValue == 443) &&
         [@[ @"github.com", @"release-assets.githubusercontent.com", @"objects.githubusercontent.com" ]
             containsObject:url.host.lowercaseString];
}
- (void)fetch:(NSURL *)url {
  if (![Transfer allowed:url]) {
    _completion(nil, Network);
    return;
  }
  NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration;
  cfg.HTTPShouldSetCookies = NO;
  cfg.HTTPCookieStorage = nil;
  cfg.URLCache = nil;
  cfg.URLCredentialStorage = nil;
  cfg.timeoutIntervalForRequest = 20;
  cfg.timeoutIntervalForResource = 150;
  cfg.HTTPAdditionalHeaders = @{@"User-Agent" : @"QuickAttach"};
  _last = -1;
  _session = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:nil];
  [[_session downloadTaskWithURL:url] resume];
}
- (void)cancel {
  [_session invalidateAndCancel];
}
- (void)URLSession:(NSURLSession *)s
                          task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response
                    newRequest:(NSURLRequest *)request
             completionHandler:(void (^)(NSURLRequest *))done {
  done([Transfer allowed:request.URL] ? request : nil);
}
- (void)URLSession:(NSURLSession *)s
                 downloadTask:(NSURLSessionDownloadTask *)task
                 didWriteData:(int64_t)amount
            totalBytesWritten:(int64_t)total
    totalBytesExpectedToWrite:(int64_t)expected {
  if (expected > _limit || total > _limit || _limit <= 0) {
    [task cancel];
    return;
  }
  NSInteger percent = 100 * total / _limit;
  if (_progress && _last != percent) {
    _last = percent;
    _progress(percent);
  }
}
- (void)URLSession:(NSURLSession *)s
                 downloadTask:(NSURLSessionDownloadTask *)task
    didFinishDownloadingToURL:(NSURL *)url {
  _delivered = YES;
  NSHTTPURLResponse *r = (NSHTTPURLResponse *)task.response;
  if (![r isKindOfClass:NSHTTPURLResponse.class] || ![Transfer allowed:r.URL] ||
      task.countOfBytesReceived > _limit) {
    _completion(nil, Network);
    return;
  }
  if (r.statusCode != 200) {
    _completion(nil, r.statusCode == 404 ? Missing : Network);
    return;
  }
  _completion(url, 0);
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
  [s finishTasksAndInvalidate];
  if (!_delivered)
    _completion(nil, Network);
}
@end
void relaunch(NSURL *app, QAInstallation *stage, BOOL restore, void (^done)(BOOL)) {
  NSWorkspaceOpenConfiguration *cfg = NSWorkspaceOpenConfiguration.configuration;
  cfg.createsNewApplicationInstance = YES;
  cfg.activates = NO;
  cfg.arguments = restore ? @[ @"--updated", @"--previously-trusted" ] : @[ @"--updated" ];
  [NSWorkspace.sharedWorkspace
      openApplicationAtURL:app
             configuration:cfg
         completionHandler:^(NSRunningApplication *running, NSError *error) {
           dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
             BOOL ok =
                 !error && running && !running.terminated &&
                 running.processIdentifier != NSProcessInfo.processInfo.processIdentifier &&
                 [running.bundleURL.URLByStandardizingPath.path isEqual:app.URLByStandardizingPath.path];
             if (ok)
               qa_install_commit(stage);
             else
               qa_install_rollback(stage);
             qa_install_drop(stage);
             done(ok);
           });
         }];
}
