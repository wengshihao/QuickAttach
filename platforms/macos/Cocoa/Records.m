#import "Desktop.h"

@implementation Subscription
- (void)dealloc {
  qa_index_stop(_handle);
}
- (void)setVisible:(BOOL)visible {
  _visible = visible;
  [self signal:visible ? QA_VISIBLE : QA_HIDDEN];
}
- (void)signal:(uint8_t)mode {
  if (_handle)
    qa_index_signal(_handle, mode);
}
- (void)connect:(QAWindows *)app clear:(BOOL)clear {
  qa_index_stop(_handle);
  _handle = NULL;
  if (clear)
    return;
  __weak QAWindows *owner = app;
  NSInteger epoch = app.epoch;
  if (!_session)
    _session = uuid();
  _handle = qa_index_start(app.grants, _session.UTF8String, _visible,
                           ^(NSArray *rows, NSArray *errors, NSString *origin, uint8_t explicit) {
                             mainAsync(^{
                               QAWindows *current = owner;
                               if (current && current.epoch == epoch)
                                 [current receive:rows
                                           errors:[NSSet setWithArray:errors]
                                           origin:origin
                                         explicit:explicit];
                             });
                           });
  if (!_handle)
    [app receive:@[] errors:[NSSet setWithObject:@"core"] origin:_session explicit:NO];
}
@end
