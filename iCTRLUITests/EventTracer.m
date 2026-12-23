//  EventTracer.m — wraps the private XCTest calls that build and send
//  synthesized events, and notes their arguments. The wrapped originals are
//  always called with the same arguments; tracing never changes an event.

#import "EventTracer.h"
#import <CoreGraphics/CoreGraphics.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSMutableArray<NSString *> *ICTRLTraceLines = nil;

static void ICTRLTrace(NSString *line) {
    @synchronized ([EventTracer class]) {
        if (!ICTRLTraceLines) { ICTRLTraceLines = [NSMutableArray array]; }
        if (ICTRLTraceLines.count > 200) { [ICTRLTraceLines removeObjectAtIndex:0]; }
        [ICTRLTraceLines addObject:line];
    }
}

static NSString *ICTRLDescribe(id obj) {
    @try {
        NSMutableArray *parts = [NSMutableArray array];
        for (NSString *k in @[@"name", @"displayID", @"interfaceOrientation", @"targetProcessID"]) {
            @try {
                id v = [obj valueForKey:k];
                if (v) { [parts addObject:[NSString stringWithFormat:@"%@=%@", k, v]]; }
            } @catch (__unused NSException *e) {}
        }
        @try {
            id paths = [obj valueForKey:@"eventPaths"];
            if ([paths isKindOfClass:[NSArray class]]) {
                [parts addObject:[NSString stringWithFormat:@"paths=%lu", (unsigned long)[paths count]]];
            }
        } @catch (__unused NSException *e) {}
        return [parts componentsJoinedByString:@" "];
    } @catch (__unused NSException *e) { return @"?"; }
}

static void ICTRLHookInit3(Class cls) {
    SEL sel = NSSelectorFromString(@"initWithName:displayID:interfaceOrientation:");
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) { return; }
    typedef id (*Fn)(id, SEL, id, unsigned long long, long long);
    Fn orig = (Fn)method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^id(id me, id name, unsigned long long display, long long orientation) {
        ICTRLTrace([NSString stringWithFormat:@"record '%@' display %llu orientation %lld", name, display, orientation]);
        return orig(me, sel, name, display, orientation);
    }));
}

static void ICTRLHookInit2(Class cls) {
    SEL sel = NSSelectorFromString(@"initWithName:interfaceOrientation:");
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) { return; }
    typedef id (*Fn)(id, SEL, id, long long);
    Fn orig = (Fn)method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^id(id me, id name, long long orientation) {
        ICTRLTrace([NSString stringWithFormat:@"record '%@' (no display) orientation %lld", name, orientation]);
        return orig(me, sel, name, orientation);
    }));
}

static void ICTRLHookTouch(Class cls) {
    SEL sel = NSSelectorFromString(@"initForTouchAtPoint:offset:");
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) { return; }
    typedef id (*Fn)(id, SEL, CGPoint, double);
    Fn orig = (Fn)method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^id(id me, CGPoint p, double offset) {
        ICTRLTrace([NSString stringWithFormat:@"  touch at (%.1f, %.1f) +%.2fs", p.x, p.y, offset]);
        return orig(me, sel, p, offset);
    }));
}

static void ICTRLHookMove(Class cls) {
    SEL sel = NSSelectorFromString(@"moveToPoint:atOffset:");
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) { return; }
    typedef void (*Fn)(id, SEL, CGPoint, double);
    Fn orig = (Fn)method_getImplementation(m);
    __block int n = 0;
    method_setImplementation(m, imp_implementationWithBlock(^void(id me, CGPoint p, double offset) {
        // Paths can carry hundreds of samples; note the first few of each burst.
        if (n++ % 50 < 2) { ICTRLTrace([NSString stringWithFormat:@"  move to (%.1f, %.1f) +%.2fs", p.x, p.y, offset]); }
        orig(me, sel, p, offset);
    }));
}

/// The sender: -[<eventSynthesizer> synthesizeEvent:completion:], what
/// XCTest's element taps go through, and the record's own synthesizeWithError:.
static void ICTRLHookSend(Class cls, NSString *selName) {
    SEL sel = NSSelectorFromString(selName);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) { return; }
    if ([selName hasSuffix:@"completion:"]) {
        // It returns an object XCTest later sends -invalidate to. Dropping it
        // made every XCTest tap fail ("-[XCTRunnerDaemonSession invalidate]").
        char type[8] = {0};
        method_getReturnType(m, type, sizeof(type));
        if (type[0] == 'v') {
            typedef void (*Fn)(id, SEL, id, id);
            Fn orig = (Fn)method_getImplementation(m);
            method_setImplementation(m, imp_implementationWithBlock(^void(id me, id record, id completion) {
                ICTRLTrace([NSString stringWithFormat:@"send via %@: %@", NSStringFromClass([me class]), ICTRLDescribe(record)]);
                orig(me, sel, record, completion);
            }));
        } else if (type[0] == '@') {
            typedef id (*Fn)(id, SEL, id, id);
            Fn orig = (Fn)method_getImplementation(m);
            method_setImplementation(m, imp_implementationWithBlock(^id(id me, id record, id completion) {
                ICTRLTrace([NSString stringWithFormat:@"send via %@: %@", NSStringFromClass([me class]), ICTRLDescribe(record)]);
                return orig(me, sel, record, completion);
            }));
        } else {
            ICTRLTrace([NSString stringWithFormat:@"sends not traced: return type %s", type]);
        }
    } else {
        typedef BOOL (*Fn)(id, SEL, NSError **);
        Fn orig = (Fn)method_getImplementation(m);
        method_setImplementation(m, imp_implementationWithBlock(^BOOL(id me, NSError **err) {
            ICTRLTrace([NSString stringWithFormat:@"send via synthesizeWithError: %@", ICTRLDescribe(me)]);
            return orig(me, sel, err);
        }));
    }
}

@implementation EventTracer

+ (void)install {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        @try {
            Class record = NSClassFromString(@"XCSynthesizedEventRecord");
            Class path = NSClassFromString(@"XCPointerEventPath");
            if (record) {
                ICTRLHookInit3(record);
                ICTRLHookInit2(record);
                ICTRLHookSend(record, @"synthesizeWithError:");
            }
            if (path) {
                ICTRLHookTouch(path);
                ICTRLHookMove(path);
            }
            Class device = NSClassFromString(@"XCUIDevice");
            id shared = [device respondsToSelector:NSSelectorFromString(@"sharedDevice")]
                ? [device performSelector:NSSelectorFromString(@"sharedDevice")] : nil;
            id synth = nil;
            @try { synth = [shared valueForKey:@"eventSynthesizer"]; } @catch (__unused NSException *e) {}
            if (synth) {
                ICTRLHookSend([synth class], @"synthesizeEvent:completion:");
                ICTRLTrace([NSString stringWithFormat:@"tracing sends through %@", NSStringFromClass([synth class])]);
            }
        } @catch (NSException *e) {
            ICTRLTrace([NSString stringWithFormat:@"tracer not installed: %@", e.reason]);
        }
    });
}

+ (NSArray<NSString *> *)drainLines {
    @synchronized ([EventTracer class]) {
        NSArray *out = [ICTRLTraceLines copy] ?: @[];
        [ICTRLTraceLines removeAllObjects];
        return out;
    }
}

@end
