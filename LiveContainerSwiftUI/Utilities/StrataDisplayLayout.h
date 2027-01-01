#import <CoreGraphics/CoreGraphics.h>
#include <math.h>

/// How an external display is laid out: in points and pixels per point, so that points × scale are the display's own
/// pixels and nothing has to be stretched. Shared by Strata and by the apps it opens (TweakLoader).
typedef struct { CGSize size; CGFloat scale; } StrataDisplayLayout;

/// zoom: 0 larger, 1 standard, 2 more space. lines: how many lines to draw, 0 for all of them (see StrataLinesFor). Fewer
/// lines only change the pixels, never the size in points.
static inline StrataDisplayLayout StrataLayoutForDisplay(CGSize pixels, bool tablet, int zoom, CGFloat lines) {
    CGFloat all = fmin(pixels.width, pixels.height), columns = fmax(pixels.width, pixels.height);
    if (all < 1) return (StrataDisplayLayout){CGSizeZero, 1};
    CGFloat height = zoom == 0 ? (tablet ? 540 : 432) : zoom == 2 ? (tablet ? 1080 : 720) : (tablet ? 720 : 540);
    height = fmin(height, all);
    CGFloat drawn = lines > 0 ? fmin(all, lines) : all;
    // Whole points, and the display's own pixels on any display: take the nearest height whose width comes out whole too,
    // less than half a pixel off.
    CGFloat wanted = height, width = ceil(height * columns / all - 1e-6), least = width - height * columns / all;
    for (int i = 1; i <= 40 && least * all / height > 0.45; i++) {
        CGFloat near = wanted + (i % 2 ? (i + 1) / 2 : -i / 2), across = near * columns / all, up = ceil(across - 1e-6);
        if (near <= all && up - across < least) { height = near; width = up; least = up - across; }
    }
    CGFloat scale = drawn / height;
    // iOS places views on whole pixels and games cut off decimals, so find a scale that loses no pixel that way.
    for (int i = 0; i < 64; i++) {
        CGFloat test = drawn / height * (1 + i * 1e-13), across = round(width * test), down = round(height * test);
        if (across / test * test >= across && down / test * test >= down) { scale = test; break; }
    }
    return (StrataDisplayLayout){CGSizeMake(width, height), scale};
}
