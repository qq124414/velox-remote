#ifndef VIRTUAL_DISPLAY_BRIDGE_H
#define VIRTUAL_DISPLAY_BRIDGE_H

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

@interface VxVirtualDisplayManager : NSObject

@property (nonatomic, readonly) CGDirectDisplayID activeDisplayID;
@property (nonatomic, readonly) BOOL isSupported;
@property (nonatomic, readonly) BOOL isPrivacyDimmed;

+ (instancetype)sharedManager;

/// Creates or updates a headless CGVirtualDisplay with exact resolution and refresh rate (e.g. 2560x1440@170Hz or 3840x2160@120Hz).
/// Returns the created CGDirectDisplayID, or 0 on failure.
- (CGDirectDisplayID)ensureVirtualDisplayWithName:(NSString *)name
                                            width:(uint32_t)width
                                           height:(uint32_t)height
                                      refreshRate:(double)refreshRate
                                            hiDPI:(BOOL)hiDPI;

/// Destroys any active virtual display created by this manager.
- (void)destroyVirtualDisplay;

/// Dims or restores physical display backlight brightness using DisplayServices SPI if available,
/// excluding `excludeDisplayID` (typically the virtual display).
- (void)setPhysicalDisplayDimmingEnabled:(BOOL)enabled excludeDisplayID:(CGDirectDisplayID)excludeDisplayID;

@end

/// Queries CoreGraphics `CGCursorIsVisible()` dynamically so macOS 14+ Swift builds
/// avoid unavailable-API diagnostics while accurately detecting FPS/game cursor capture.
FOUNDATION_EXTERN BOOL VxIsSystemCursorVisible(void);

NS_ASSUME_NONNULL_END

#endif
