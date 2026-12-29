#import <CoreGraphics/CoreGraphics.h>
#include <math.h>

/// How an external display is laid out: in points and pixels per point, so that points × scale are the display's own
/// pixels and nothing has to be stretched. Shared by Strata and by the apps it opens (TweakLoader).
typedef struct { CGSize size; CGFloat scale; } StrataDisplayLayout;

/// zoom: 0 larger, 1 standard, 2 more space. most: the most lines to draw, 0 for all of them (see StrataLinesFor).
static inline StrataDisplayLayout StrataLayoutForDisplay(CGSize pixels, bool tablet, int zoom, CGFloat most) {
    CGFloat lines = fmin(pixels.width, pixels.height), columns = fmax(pixels.width, pixels.height);
    if (lines < 1) return (StrataDisplayLayout){CGSizeZero, 1};
    CGFloat height = zoom == 0 ? (tablet ? 540 : 432) : zoom == 2 ? (tablet ? 1080 : 720) : (tablet ? 720 : 540);
    CGFloat drawn = most > 0 ? fmin(lines, most) : lines;
    height = fmin(height, drawn);   // never less than one pixel per point
    return (StrataDisplayLayout){CGSizeMake(floor(height * columns / lines + 0.01), height), drawn / height};
}
