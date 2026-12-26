#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// Safe runtime bridge to macOS CoreGraphics CGVirtualDisplay for plugged-in Clamshell keep-awake.
/// Dynamically checks class availability so it degrades gracefully if unavailable on future OS versions.
@interface TMVirtualDisplayBridge : NSObject

@property (nonatomic, readonly) BOOL isActive;
@property (nonatomic, readonly) CGDirectDisplayID displayID;

/// Creates a lightweight virtual display (e.g. 1920x1200) if not already active.
/// Returns YES if a virtual display is active.
- (BOOL)activateWithWidth:(uint32_t)width height:(uint32_t)height;

/// Destroys the temporary virtual display immediately so macOS can resume normal lid-closed sleep.
- (void)deactivate;

@end

NS_ASSUME_NONNULL_END
