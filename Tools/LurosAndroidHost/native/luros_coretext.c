#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <CoreText/CoreText.h>
#include <jni.h>
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

static CTFontRef luros_create_ct_font(float size_px, jboolean bold) {
    if (size_px < 1.0f) size_px = 1.0f;
    CFStringRef name = bold
        ? CFSTR("PingFangSC-Semibold")
        : CFSTR("PingFangSC-Regular");
    CTFontRef font = CTFontCreateWithName(name, (CGFloat)size_px, NULL);
    if (font) return font;
    font = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, (CGFloat)size_px, NULL);
    if (font && bold) {
        CTFontRef bfont = CTFontCreateCopyWithSymbolicTraits(
            font, (CGFloat)size_px, NULL, kCTFontTraitBold, kCTFontTraitBold);
        if (bfont) {
            CFRelease(font);
            return bfont;
        }
    }
    return font;
}

static CTLineRef luros_create_ct_line(JNIEnv *env, jstring jtext, CTFontRef font) {
    if (!jtext || !font) return NULL;
    jsize len = (*env)->GetStringLength(env, jtext);
    const jchar *chars = (*env)->GetStringChars(env, jtext, NULL);
    if (!chars) return NULL;

    CFStringRef cfstr = CFStringCreateWithCharacters(kCFAllocatorDefault, (const UniChar *)chars, (CFIndex)len);
    (*env)->ReleaseStringChars(env, jtext, chars);
    if (!cfstr) return NULL;

    const void *keys[1] = { kCTFontAttributeName };
    const void *vals[1] = { font };
    CFDictionaryRef attrs = CFDictionaryCreate(
        kCFAllocatorDefault, keys, vals, 1,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFAttributedStringRef attrStr = CFAttributedStringCreate(kCFAllocatorDefault, cfstr, attrs);
    CTLineRef line = attrStr ? CTLineCreateWithAttributedString(attrStr) : NULL;

    if (attrStr) CFRelease(attrStr);
    if (attrs) CFRelease(attrs);
    CFRelease(cfstr);
    return line;
}

JNIEXPORT jfloatArray JNICALL Java_com_luros_runtime_LurosTextRenderer_nativeMeasureText(
    JNIEnv *env, jclass cls, jstring jtext, jfloat size_px, jboolean bold)
{
    (void)cls;
    jfloat result[4] = { 0.0f, size_px * 0.8f, size_px * 0.2f, size_px * 1.2f };
    CTFontRef font = luros_create_ct_font(size_px, bold);
    CTLineRef line = luros_create_ct_line(env, jtext, font);
    if (line) {
        CGFloat ascent = 0.0, descent = 0.0, leading = 0.0;
        double width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading);
        result[0] = (jfloat)(width > 0.0 ? width : 0.0);
        result[1] = (jfloat)(ascent > 0.0 ? ascent : (double)size_px * 0.8);
        result[2] = (jfloat)(descent >= 0.0 ? descent : (double)size_px * 0.2);
        CGFloat lineH = ascent + descent + (leading > 0.0 ? leading : (double)size_px * 0.15);
        result[3] = (jfloat)(lineH > 1.0 ? lineH : (double)size_px * 1.2);
        CFRelease(line);
    }
    if (font) CFRelease(font);

    jfloatArray arr = (*env)->NewFloatArray(env, 4);
    if (arr) {
        (*env)->SetFloatArrayRegion(env, arr, 0, 4, result);
    }
    return arr;
}

JNIEXPORT void JNICALL Java_com_luros_runtime_LurosTextRenderer_nativeDrawText(
    JNIEnv *env, jclass cls, jintArray jpixels, jint fb_w, jint fb_h,
    jstring jtext, jfloat x, jfloat baseline_y, jfloat size_px, jboolean bold,
    jint argb, jint clip_l, jint clip_t, jint clip_r, jint clip_b)
{
    (void)cls;
    if (!jpixels || !jtext || fb_w <= 0 || fb_h <= 0) return;

    CTFontRef font = luros_create_ct_font(size_px, bold);
    CTLineRef line = luros_create_ct_line(env, jtext, font);
    if (!line) {
        if (font) CFRelease(font);
        return;
    }

    CGFloat ascent = 0.0, descent = 0.0, leading = 0.0;
    double width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading);
    int mask_w = (int)ceil(width) + 6;
    int mask_h = (int)ceil(ascent + descent) + 6;
    if (mask_w < 1) mask_w = 1;
    if (mask_h < 1) mask_h = 1;
    if (mask_w > fb_w * 2) mask_w = fb_w * 2;
    if (mask_h > fb_h) mask_h = fb_h;

    uint8_t *mask = (uint8_t *)calloc((size_t)mask_w * (size_t)mask_h, 1);
    if (!mask) {
        CFRelease(line);
        if (font) CFRelease(font);
        return;
    }

    CGContextRef ctx = CGBitmapContextCreate(
        mask, (size_t)mask_w, (size_t)mask_h, 8, (size_t)mask_w, NULL, kCGImageAlphaOnly);
    if (ctx) {
        CGContextSetAllowsAntialiasing(ctx, true);
        CGContextSetShouldAntialias(ctx, true);
        CGContextSetAllowsFontSmoothing(ctx, true);
        CGContextSetShouldSmoothFonts(ctx, false);
        CGContextSetAlpha(ctx, 1.0);
        CGFloat text_x = 2.0;
        CGFloat text_y = descent + 3.0;
        CGContextSetTextPosition(ctx, text_x, text_y);
        CTLineDraw(line, ctx);
        CGContextRelease(ctx);

        jint *pixels = (*env)->GetIntArrayElements(env, jpixels, NULL);
        if (pixels) {
            int dst_x0 = (int)lroundf(x - (float)text_x);
            int dst_y0 = (int)lroundf(baseline_y - (float)(mask_h - text_y));

            int cl = clip_l < 0 ? 0 : clip_l;
            int ct = clip_t < 0 ? 0 : clip_t;
            int cr = clip_r > fb_w ? fb_w : clip_r;
            int cb = clip_b > fb_h ? fb_h : clip_b;

            uint32_t src_a = ((uint32_t)argb >> 24) & 0xFFu;
            uint32_t src_r = ((uint32_t)argb >> 16) & 0xFFu;
            uint32_t src_g = ((uint32_t)argb >> 8) & 0xFFu;
            uint32_t src_b = (uint32_t)argb & 0xFFu;

            for (int my = 0; my < mask_h; my++) {
                int py = dst_y0 + my;
                if (py < ct || py >= cb) continue;
                const uint8_t *mrow = mask + (size_t)my * (size_t)mask_w;
                jint *prow = pixels + (size_t)py * (size_t)fb_w;
                for (int mx = 0; mx < mask_w; mx++) {
                    uint32_t ma = mrow[mx];
                    if (ma == 0) continue;
                    int px = dst_x0 + mx;
                    if (px < cl || px >= cr) continue;

                    uint32_t a = (src_a * ma + 127u) / 255u;
                    if (a == 0) continue;
                    if (a >= 255u) {
                        prow[px] = (jint)(0xFF000000u | (src_r << 16) | (src_g << 8) | src_b);
                    } else {
                        uint32_t inv = 255u - a;
                        uint32_t dst = (uint32_t)prow[px];
                        uint32_t dr = (dst >> 16) & 0xFFu;
                        uint32_t dg = (dst >> 8) & 0xFFu;
                        uint32_t db = dst & 0xFFu;
                        uint32_t or_ = (src_r * a + dr * inv + 127u) / 255u;
                        uint32_t og_ = (src_g * a + dg * inv + 127u) / 255u;
                        uint32_t ob_ = (src_b * a + db * inv + 127u) / 255u;
                        prow[px] = (jint)(0xFF000000u | (or_ << 16) | (og_ << 8) | ob_);
                    }
                }
            }
            (*env)->ReleaseIntArrayElements(env, jpixels, pixels, 0);
        }
    }

    free(mask);
    CFRelease(line);
    if (font) CFRelease(font);
}
