#import <AppKit/AppKit.h>

static int MSFail(NSString *message) {
    fprintf(stderr, "%s\n", message.UTF8String);
    return 1;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 3) {
            return MSFail(@"用法：render-icon <输入.svg> <输出.png>");
        }

        NSString *inputPath = [NSString stringWithUTF8String:argv[1]];
        NSString *outputPath = [NSString stringWithUTF8String:argv[2]];
        NSImage *source = [[NSImage alloc] initWithContentsOfFile:inputPath];
        if (!source) {
            return MSFail([NSString stringWithFormat:@"无法读取图标：%@", inputPath]);
        }

        const NSInteger pixels = 1024;
        NSBitmapImageRep *bitmap =
            [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                   pixelsWide:pixels
                                                   pixelsHigh:pixels
                                                bitsPerSample:8
                                              samplesPerPixel:4
                                                     hasAlpha:YES
                                                     isPlanar:NO
                                               colorSpaceName:NSDeviceRGBColorSpace
                                                  bytesPerRow:0
                                                 bitsPerPixel:0];
        if (!bitmap) {
            return MSFail(@"无法创建透明图标画布");
        }

        NSGraphicsContext *context =
            [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
        [NSGraphicsContext saveGraphicsState];
        [NSGraphicsContext setCurrentContext:context];
        CGContextClearRect(context.CGContext, CGRectMake(0, 0, pixels, pixels));
        context.imageInterpolation = NSImageInterpolationHigh;
        [source drawInRect:NSMakeRect(0, 0, pixels, pixels)
                  fromRect:NSMakeRect(0, 0, source.size.width, source.size.height)
                 operation:NSCompositingOperationSourceOver
                  fraction:1.0
            respectFlipped:NO
                     hints:nil];
        [context flushGraphics];
        [NSGraphicsContext restoreGraphicsState];

        NSData *png = [bitmap representationUsingType:NSBitmapImageFileTypePNG
                                           properties:@{}];
        if (![png writeToFile:outputPath atomically:YES]) {
            return MSFail([NSString stringWithFormat:@"无法写入图标：%@", outputPath]);
        }
    }
    return 0;
}
