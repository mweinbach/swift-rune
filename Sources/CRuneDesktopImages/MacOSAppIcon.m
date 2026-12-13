#if defined(__APPLE__)
#import <TargetConditionals.h>
#if TARGET_OS_OSX
#import <AppKit/AppKit.h>
#import "CRuneDesktopImages.h"

// Give each worker its own graphics context and bitmap. Rendering a large
// representation first avoids tiny, different artwork selected by IconServices.
static NSBitmapImageRep *rune_icon_bitmap(id image, uint32_t side) {
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:side pixelsHigh:side
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSDeviceRGBColorSpace bitmapFormat:0
        bytesPerRow:side * 4 bitsPerPixel:32];
#if !__has_feature(objc_arc)
    [bitmap autorelease];
#endif
    if (!bitmap) return nil;
    bitmap = [bitmap bitmapImageRepByRetaggingWithColorSpace:NSColorSpace.sRGBColorSpace] ?: bitmap;
    NSGraphicsContext *context = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
    if (!context) return nil;
    [NSGraphicsContext saveGraphicsState];
    @try {
        NSGraphicsContext.currentContext = context;
        context.imageInterpolation = NSImageInterpolationHigh;
        NSRect box = NSMakeRect(0, 0, side, side);
        if ([image isKindOfClass:NSImage.class]) {
            [(NSImage *)image drawInRect:box fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1.0];
        } else {
            [(NSBitmapImageRep *)image drawInRect:box fromRect:NSZeroRect
                operation:NSCompositingOperationCopy fraction:1.0 respectFlipped:NO hints:nil];
        }
        [context flushGraphics];
    } @finally {
        [NSGraphicsContext restoreGraphicsState];
    }
    return bitmap;
}

int rune_image_app_icon(const uint16_t *path, size_t length, uint32_t size,
                        RuneImageEmit emit, void *context) {
    if (!path || !length || !size || size > 1024 || !emit) return 0;
    @autoreleasepool {
        @try {
            NSString *file = [NSString stringWithCharacters:path length:length];
            NSImage *icon = [NSWorkspace.sharedWorkspace iconForFile:file];
            if (!icon) return -1;
            uint32_t large = MAX(256u, size);
            NSBitmapImageRep *bitmap = rune_icon_bitmap(icon, large);
            if (!bitmap) return 0;
            if (size != large) bitmap = rune_icon_bitmap(bitmap, size);
            unsigned char *pixels = bitmap.bitmapData;
            const NSInteger stride = bitmap.bytesPerRow;
            if (!pixels || stride < (NSInteger)size * 4) return 0;
            for (uint32_t y = 0; y < size; ++y) {
                unsigned char *row = pixels + y * stride;
                for (uint32_t x = 0; x < size; ++x) {
                    unsigned char *p = row + x * 4;
                    unsigned int a = p[3];
                    for (int i = 0; i < 3; ++i)
                        p[i] = a ? (unsigned char)MIN(255u, (p[i] * 255u + a / 2) / a) : 0;
                }
            }
            return emit(context, size, size, pixels, (size_t)stride, 0);
        } @catch (NSException *exception) {
            (void)exception;
            return 0;
        }
    }
}
#endif
#endif
