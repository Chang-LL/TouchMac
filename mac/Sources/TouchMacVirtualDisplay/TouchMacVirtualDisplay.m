#import "TouchMacVirtualDisplay.h"

// Minimal runtime-checked private CoreGraphics virtual display declarations (macOS 12+)
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property (nonatomic) unsigned int hiDPI;
@property (nonatomic, copy) NSArray<CGVirtualDisplayMode *> *modes;
@end

@interface CGVirtualDisplayDescriptor : NSObject
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, copy) NSString *name;
@property (nonatomic) unsigned int maxPixelsWide;
@property (nonatomic) unsigned int maxPixelsHigh;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) unsigned int productID;
@property (nonatomic) unsigned int vendorID;
@property (nonatomic) unsigned int serialNum;
@property (nonatomic, copy, nullable) void (^terminationHandler)(id, id);
@end

@interface CGVirtualDisplay : NSObject
@property (nonatomic, readonly) CGDirectDisplayID displayID;
- (nullable instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

@interface TMVirtualDisplayBridge ()
@property (nonatomic, strong, nullable) id activeDisplay;
@property (nonatomic, strong) dispatch_queue_t displayQueue;
@end

@implementation TMVirtualDisplayBridge

- (instancetype)init {
    self = [super init];
    if (self) {
        _displayQueue = dispatch_queue_create("com.touchmac.virtualdisplay", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (BOOL)isActive {
    return self.activeDisplay != nil;
}

- (CGDirectDisplayID)displayID {
    if (!self.activeDisplay) { return kCGNullDirectDisplay; }
    return [(CGVirtualDisplay *)self.activeDisplay displayID];
}

- (BOOL)activateWithWidth:(uint32_t)width height:(uint32_t)height {
    if (self.activeDisplay != nil) {
        return YES;
    }

    Class descClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class displayClass = NSClassFromString(@"CGVirtualDisplay");
    Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
    if (!descClass || !displayClass || !settingsClass || !modeClass) {
        return NO;
    }

    CGVirtualDisplayDescriptor *desc = [[descClass alloc] init];
    desc.queue = self.displayQueue;
    desc.name = @"TouchMac Clamshell Display";
    desc.maxPixelsWide = width;
    desc.maxPixelsHigh = height;
    desc.sizeInMillimeters = CGSizeMake(300.0, 200.0);
    desc.productID = 0x544D;
    desc.vendorID = 0x1337;
    desc.serialNum = 0x0001;

    CGVirtualDisplay *display = [[displayClass alloc] initWithDescriptor:desc];
    if (!display) {
        return NO;
    }

    CGVirtualDisplayMode *mode = [[modeClass alloc] initWithWidth:width height:height refreshRate:60.0];
    CGVirtualDisplaySettings *settings = [[settingsClass alloc] init];
    settings.hiDPI = 0;
    settings.modes = @[mode];

    if (![display applySettings:settings]) {
        return NO;
    }

    self.activeDisplay = display;
    return YES;
}

- (void)deactivate {
    self.activeDisplay = nil;
}

- (void)dealloc {
    _activeDisplay = nil;
}

@end
