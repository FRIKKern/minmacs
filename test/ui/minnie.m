// Inspect the Core Graphics images directly. No application, view, clock or window server.
#import "UI/MMMinnieView.h"
#include <stdio.h>

static unsigned failures;
#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "minnie.m:%d: %s\n", __LINE__, #expr); failures++; } } while (0)

// One RGBA value per stitch. Check every pixel in the run, including transparent margins.
typedef struct { uint32_t cell[24][24]; unsigned pink; } Face;

static Face ReadFace(id frame, NSUInteger points) {
    Face face = {0};
    CGImageRef image = (__bridge CGImageRef)frame;
    if (!image || CGImageGetWidth(image) != points || CGImageGetHeight(image) != points ||
        CGImageGetBitsPerPixel(image) != 32) {
        CHECK(0);
        return face;
    }
    CFDataRef data = CGDataProviderCopyData(CGImageGetDataProvider(image));
    const UInt8 *bytes = CFDataGetBytePtr(data);
    size_t stride = CGImageGetBytesPerRow(image), size = points == 240 ? 10 : 2;
    for (size_t y = 0; y < points; y++) {
        for (size_t x = 0; x < points; x++) {
            const UInt8 *p = bytes + y * stride + x * 4;
            uint32_t rgba = (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | p[2] << 8 | p[3];
            uint32_t *cell = &face.cell[y / size][x / size];
            if (x % size == 0 && y % size == 0) {
                *cell = rgba;
                if (rgba == 0xE5577AFF) face.pink++;
            } else CHECK(rgba == *cell);
        }
    }
    CFRelease(data);
    return face;
}

static void CheckFaces(NSUInteger points) {
    BOOL small = points == 36;
    const uint32_t ink = 0x261F20FF;
    unsigned eyeX = small ? 5 : 7, eyeY = small ? 7 : 11;
    MMMinnieMood rest = MMMinnieMoodFor(MMHUDAges(16, 0, NO), YES, NO);
    MMMinnieMood alert = MMMinnieMoodFor(MMHUDAges(15, 0, NO), YES, NO);
    MMMinnieMood joy = MMMinnieMoodFor(MMHUDAges(0, 0, NO), NO, YES);
    NSArray *wake = MMMinnieFaceFrames(points, rest, alert, NO);
    NSArray *still = MMMinnieFaceFrames(points, rest, alert, YES);
    NSArray *sleep = MMMinnieFaceFrames(points, alert, rest, NO);
    NSArray *receipt = MMMinnieFaceFrames(points, alert, joy, NO);
    CHECK(wake.count == 3 && still.count == 1 && sleep.count == 1 && receipt.count == 1);
    if (wake.count != 3) return;
    Face closed = ReadFace(sleep.lastObject, points);
    Face drowsy = ReadFace(wake[0], points);
    Face peek = ReadFace(wake[1], points);
    Face awake = ReadFace(wake.lastObject, points);
    Face reduced = ReadFace(still.lastObject, points);
    Face perk = ReadFace(receipt.lastObject, points);
    CHECK(memcmp(awake.cell, reduced.cell, sizeof awake.cell) == 0);
    CHECK(!closed.pink && !drowsy.pink && !peek.pink && !awake.pink);
    CHECK(closed.cell[eyeY + 1][eyeX] == 0xE3B880FF);
    CHECK(drowsy.cell[eyeY + 1][eyeX] == ink && drowsy.cell[eyeY][eyeX] != ink);
    CHECK(peek.cell[eyeY][eyeX] == ink);
    CHECK(awake.cell[eyeY][eyeX] == 0xFFFFFFFF && awake.cell[eyeY][eyeX + (small ? 7 : 9)] == 0xFFFFFFFF);
    CHECK(awake.cell[0][0] == 0 && awake.cell[small ? 1 : 3][eyeX] == ink);
    CHECK(awake.cell[small ? 0 : 2][small ? 1 : 2] == 0);
    CHECK(perk.cell[small ? 0 : 2][small ? 1 : 2] == ink);
    CHECK(perk.pink == 4 && perk.cell[small ? 13 : 17][small ? 8 : 11] == 0xE5577AFF);
    CHECK(MMMinnieFaceFrames(points, rest, rest, NO).count == 1);
    CHECK(MMMinnieFaceFrames(points, alert, alert, NO).count == 1);
    CHECK(MMMinnieFaceFrames(points, joy, rest, NO).count == 1);
    NSArray *quietJoy = MMMinnieFaceFrames(points, rest, joy, YES);
    CHECK(quietJoy.count == 1);
    Face quietPerk = ReadFace(quietJoy.lastObject, points);
    CHECK(memcmp(perk.cell, quietPerk.cell, sizeof perk.cell) == 0);
}

int main(void) { @autoreleasepool {
    CheckFaces(36);
    CheckFaces(48);
    CheckFaces(240);
    CHECK(MMMinnieFaceFrames(40, MMMinnieResting, MMMinnieHungry, NO).count == 0);
    return failures ? 1 : 0;
} }
