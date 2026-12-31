// tests/screens.m
// Μόνο για δοκιμές: φτιάχνει δύο εικονικές οθόνες, ώστε να δοκιμαστεί η εφαρμογή με τρεις.
#import <Cocoa/Cocoa.h>
@interface CGVirtualDisplayDescriptor : NSObject
@property(retain) dispatch_queue_t queue; @property(retain) NSString *name;
@property unsigned int maxPixelsWide, maxPixelsHigh, productID, vendorID, serialNum; @property CGSize sizeInMillimeters;
@property(copy) void (^terminationHandler)(id, id);
@end
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)w height:(unsigned int)h refreshRate:(double)r;
@end
@interface CGVirtualDisplaySettings : NSObject
@property(retain) NSArray *modes; @property unsigned int hiDPI;
@end
@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)d; - (BOOL)applySettings:(CGVirtualDisplaySettings *)s;
@property(readonly) unsigned int displayID;
@end
int main(void) { @autoreleasepool {
    NSMutableArray *keep = [NSMutableArray new];
    for (int i = 0; i < 2; i++) {
        CGVirtualDisplayDescriptor *d = [CGVirtualDisplayDescriptor new];
        d.queue = dispatch_get_main_queue(); d.name = [NSString stringWithFormat:@"Test %d", i + 2];
        d.maxPixelsWide = 1920; d.maxPixelsHigh = 1080; d.sizeInMillimeters = CGSizeMake(527, 296);
        d.productID = 0x1000 + i; d.vendorID = 0x4744; d.serialNum = 1 + i;
        CGVirtualDisplay *v = [[CGVirtualDisplay alloc] initWithDescriptor:d];
        CGVirtualDisplaySettings *s = [CGVirtualDisplaySettings new];
        s.modes = @[[[CGVirtualDisplayMode alloc] initWithWidth:1920 height:1080 refreshRate:60]];
        NSLog(@"οθόνη %d: %d id %u", i + 2, [v applySettings:s], v.displayID); [keep addObject:v];
    }
    [[NSRunLoop mainRunLoop] run];
} }
