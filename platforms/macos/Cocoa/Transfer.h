#pragma once
#import <Cocoa/Cocoa.h>
#import "Bindings.h"
enum UpdateError { Busy = 0, Unverified, Location, Installation, Network, Missing, Incompatible };
@interface Transfer : NSObject <NSURLSessionDownloadDelegate>
@property(nonatomic) int64_t limit;
@property(nonatomic, copy) void (^progress)(NSInteger);
@property(nonatomic, copy) void (^completion)(NSURL *, NSInteger);
+ (BOOL)allowed:(NSURL *)url;
- (void)fetch:(NSURL *)url;
- (void)cancel;
@end
void relaunch(NSURL *app, QAInstallation *stage, BOOL restore, void (^done)(BOOL));
