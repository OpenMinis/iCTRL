#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Records what every synthesized touch event actually carries — the record's
/// name, display ID and interface orientation, each touch path's points — for
/// XCTest's own element taps as much as for the runner's. Comparing the two is
/// how a touch the system drops (iPhone Duo) is told apart from one that works.
@interface EventTracer : NSObject

/// Installs the hooks once. Safe to call repeatedly.
+ (void)install;

/// Trace lines since the last call, oldest first.
+ (NSArray<NSString *> *)drainLines;

@end

NS_ASSUME_NONNULL_END
