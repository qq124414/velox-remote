#import "VirtualDisplayBridge.h"
#import <dlfcn.h>
#import <math.h>

@protocol VxCGVirtualDisplayDescriptor <NSObject>
@property (nonatomic, copy) NSString *name;
@property (nonatomic) uint32_t maxPixelsWide;
@property (nonatomic) uint32_t maxPixelsHigh;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) uint32_t productID;
@property (nonatomic) uint32_t vendorID;
@property (nonatomic) uint32_t serialNum;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, copy) void (^terminationHandler)(id, id);
@end

@protocol VxCGVirtualDisplayMode <NSObject>
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(double)refreshRate;
@end

@protocol VxCGVirtualDisplaySettings <NSObject>
@property (nonatomic) uint32_t hiDPI;
@property (nonatomic, copy) NSArray *modes;
@end

@protocol VxCGVirtualDisplay <NSObject>
@property (nonatomic, readonly) CGDirectDisplayID displayID;
- (instancetype)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
@end

typedef int (*DisplayServicesGetBrightnessFn)(CGDirectDisplayID display, float *brightness);
typedef int (*DisplayServicesSetBrightnessFn)(CGDirectDisplayID display, float brightness);

@interface VxVirtualDisplayManager ()
@property (nonatomic, strong, nullable) id<VxCGVirtualDisplay> virtualDisplay;
@property (nonatomic, strong, nullable) dispatch_queue_t displayQueue;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSNumber *> *savedBrightness;
@property (nonatomic, readwrite) CGDirectDisplayID activeDisplayID;
@property (nonatomic, readwrite) BOOL isPrivacyDimmed;
@property (nonatomic) uint32_t currentMaxWidth;
@property (nonatomic) uint32_t currentMaxHeight;
@property (nonatomic) double currentHz;
@end

@implementation VxVirtualDisplayManager

+ (instancetype)sharedManager {
    static VxVirtualDisplayManager *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[VxVirtualDisplayManager alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _displayQueue = dispatch_queue_create("com.veloxremote.virtualdisplay", DISPATCH_QUEUE_SERIAL);
        _savedBrightness = [NSMutableDictionary dictionary];
        _activeDisplayID = 0;
    }
    return self;
}

- (BOOL)isSupported {
    return NSClassFromString(@"CGVirtualDisplay") != nil &&
           NSClassFromString(@"CGVirtualDisplayDescriptor") != nil &&
           NSClassFromString(@"CGVirtualDisplayMode") != nil &&
           NSClassFromString(@"CGVirtualDisplaySettings") != nil;
}

- (CGDirectDisplayID)ensureVirtualDisplayWithName:(NSString *)name
                                            width:(uint32_t)width
                                           height:(uint32_t)height
                                      refreshRate:(double)refreshRate
                                            hiDPI:(BOOL)hiDPI {
    @synchronized(self) {
        if (!self.isSupported) {
            return 0;
        }

        uint32_t clampedWidth = MAX(640u, width);
        uint32_t clampedHeight = MAX(480u, height);
        double clampedHz = MAX(30.0, MIN(240.0, refreshRate));

        // Reuse active virtual display if max dimensions cover the requested mode.
        if (self.virtualDisplay &&
            self.currentMaxWidth >= clampedWidth &&
            self.currentMaxHeight >= clampedHeight) {
            if ([self applyModeWidth:clampedWidth height:clampedHeight refreshRate:clampedHz hiDPI:hiDPI]) {
                self.currentHz = clampedHz;
                return self.activeDisplayID;
            }
        }

        [self destroyVirtualDisplayLocked];

        Class descClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
        Class displayClass = NSClassFromString(@"CGVirtualDisplay");
        if (!descClass || !displayClass) {
            return 0;
        }

        id<VxCGVirtualDisplayDescriptor> descriptor = (id<VxCGVirtualDisplayDescriptor>)[[descClass alloc] init];
        if (!descriptor) {
            return 0;
        }

        uint32_t maxW = MAX(clampedWidth, 3840u);
        uint32_t maxH = MAX(clampedHeight, 2160u);
        descriptor.name = name.length > 0 ? name : @"Velox Virtual Display";
        descriptor.maxPixelsWide = maxW;
        descriptor.maxPixelsHigh = maxH;
        // 27-inch physical dimensions (~600 x 338 mm) for crisp HiDPI scaling
        descriptor.sizeInMillimeters = CGSizeMake(600.0, 338.0);
        descriptor.productID = 0x5658;
        descriptor.vendorID = 0x16C0;
        descriptor.serialNum = 0x20260001;
        descriptor.queue = self.displayQueue;
        __weak typeof(self) weakSelf = self;
        descriptor.terminationHandler = ^(id disp, id error) {
            (void)error;
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            @synchronized(strongSelf) {
                if (strongSelf.virtualDisplay == disp) {
                    strongSelf.virtualDisplay = nil;
                    strongSelf.activeDisplayID = 0;
                    strongSelf.currentMaxWidth = 0;
                    strongSelf.currentMaxHeight = 0;
                    strongSelf.currentHz = 0;
                }
            }
        };

        id<VxCGVirtualDisplay> display = (id<VxCGVirtualDisplay>)[[displayClass alloc] initWithDescriptor:descriptor];
        if (!display) {
            return 0;
        }

        self.virtualDisplay = display;
        self.currentMaxWidth = maxW;
        self.currentMaxHeight = maxH;
        self.currentHz = clampedHz;

        if (![self applyModeWidth:clampedWidth height:clampedHeight refreshRate:clampedHz hiDPI:hiDPI]) {
            [self destroyVirtualDisplayLocked];
            return 0;
        }

        self.activeDisplayID = display.displayID;
        return self.activeDisplayID;
    }
}

- (BOOL)applyModeWidth:(uint32_t)width
                height:(uint32_t)height
           refreshRate:(double)refreshRate
                 hiDPI:(BOOL)hiDPI {
    if (!self.virtualDisplay) {
        return NO;
    }

    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
    Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
    if (!modeClass || !settingsClass) {
        return NO;
    }

    NSMutableArray *modes = [NSMutableArray array];
    id<VxCGVirtualDisplayMode> primaryMode =
        (id<VxCGVirtualDisplayMode>)[[modeClass alloc] initWithWidth:width
                                                              height:height
                                                         refreshRate:refreshRate];
    if (primaryMode) {
        [modes addObject:primaryMode];
    }

    // Standard high-refresh presets: 4K@120Hz, 2K@170Hz, 1080P@60Hz
    if (width != 3840 || height != 2160 || fabs(refreshRate - 120.0) > 0.5) {
        id mode4k = [[modeClass alloc] initWithWidth:3840 height:2160 refreshRate:120.0];
        if (mode4k) [modes addObject:mode4k];
    }
    if (width != 2560 || height != 1440 || fabs(refreshRate - 170.0) > 0.5) {
        id mode2k = [[modeClass alloc] initWithWidth:2560 height:1440 refreshRate:170.0];
        if (mode2k) [modes addObject:mode2k];
    }
    if (width != 1920 || height != 1080 || fabs(refreshRate - 60.0) > 0.5) {
        id mode1080 = [[modeClass alloc] initWithWidth:1920 height:1080 refreshRate:60.0];
        if (mode1080) [modes addObject:mode1080];
    }

    id<VxCGVirtualDisplaySettings> settings =
        (id<VxCGVirtualDisplaySettings>)[[settingsClass alloc] init];
    if (!settings) {
        return NO;
    }

    settings.hiDPI = hiDPI ? 1 : 0;
    settings.modes = modes;

    return [self.virtualDisplay applySettings:settings];
}

- (void)destroyVirtualDisplayLocked {
    self.virtualDisplay = nil;
    self.activeDisplayID = 0;
    self.currentMaxWidth = 0;
    self.currentMaxHeight = 0;
    self.currentHz = 0;
}

- (void)destroyVirtualDisplay {
    @synchronized(self) {
        [self destroyVirtualDisplayLocked];
    }
}

- (void)setPhysicalDisplayDimmingEnabled:(BOOL)enabled excludeDisplayID:(CGDirectDisplayID)excludeDisplayID {
    static void *dsHandle = NULL;
    static DisplayServicesGetBrightnessFn getFn = NULL;
    static DisplayServicesSetBrightnessFn setFn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dsHandle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY);
        if (dsHandle) {
            getFn = (DisplayServicesGetBrightnessFn)dlsym(dsHandle, "DisplayServicesGetBrightness");
            setFn = (DisplayServicesSetBrightnessFn)dlsym(dsHandle, "DisplayServicesSetBrightness");
        }
    });

    @synchronized(self) {
        if (!getFn || !setFn) {
            self.isPrivacyDimmed = enabled;
            return;
        }

        uint32_t maxDisplays = 16;
        CGDirectDisplayID displays[16];
        uint32_t displayCount = 0;
        if (CGGetActiveDisplayList(maxDisplays, displays, &displayCount) != kCGErrorSuccess) {
            return;
        }

        if (enabled) {
            for (uint32_t i = 0; i < displayCount; i++) {
                CGDirectDisplayID did = displays[i];
                if (did == excludeDisplayID || did == self.activeDisplayID) {
                    continue;
                }
                NSNumber *key = @(did);
                if (!self.savedBrightness[key]) {
                    float current = 1.0f;
                    if (getFn(did, &current) == 0) {
                        self.savedBrightness[key] = @(current);
                    }
                }
                setFn(did, 0.0f);
            }
            self.isPrivacyDimmed = YES;
        } else {
            for (NSNumber *key in [self.savedBrightness allKeys]) {
                CGDirectDisplayID did = (CGDirectDisplayID)[key unsignedIntValue];
                float saved = [self.savedBrightness[key] floatValue];
                setFn(did, MAX(0.05f, saved));
            }
            [self.savedBrightness removeAllObjects];
            self.isPrivacyDimmed = NO;
        }
    }
}

- (void)dealloc {
    [self setPhysicalDisplayDimmingEnabled:NO excludeDisplayID:0];
    [self destroyVirtualDisplay];
}

@end

typedef boolean_t (*VxCGCursorIsVisibleFn)(void);

BOOL VxIsSystemCursorVisible(void) {
    static VxCGCursorIsVisibleFn cursorVisibleFn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cursorVisibleFn = (VxCGCursorIsVisibleFn)dlsym(RTLD_DEFAULT, "CGCursorIsVisible");
    });
    if (!cursorVisibleFn) {
        return YES;
    }
    return cursorVisibleFn() ? YES : NO;
}
