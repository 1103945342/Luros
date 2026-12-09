package com.luros.runtime;

import java.io.File;

/**
 * Pure-JNI CoreText text measurer & anti-aliased rasterizer (zero java.awt dependency).
 */
public final class LurosTextRenderer {
    private static volatile boolean nativeLoaded = false;

    static {
        try {
            String prop = System.getProperty("luros.coretext.lib");
            if (prop != null && !prop.isEmpty() && new File(prop).isFile()) {
                System.load(prop);
                nativeLoaded = true;
            } else {
                String cp = System.getProperty("java.class.path", "");
                for (String entry : cp.split(File.pathSeparator)) {
                    File f = new File(entry);
                    if (f.isFile() && f.getParentFile() != null) {
                        File sibling = new File(f.getParentFile(), "libluros_coretext.dylib");
                        if (sibling.isFile()) {
                            System.load(sibling.getAbsolutePath());
                            nativeLoaded = true;
                            break;
                        }
                    }
                }
            }
        } catch (Throwable t) {
            System.err.println("[LurosTextRenderer] CoreText JNI fallback: " + t.getMessage());
        }
    }

    private LurosTextRenderer() {}

    private static native float[] nativeMeasureText(String text, float sizePx, boolean bold);

    private static native void nativeDrawText(
        int[] pixels, int fbW, int fbH, String text,
        float x, float baselineY, float sizePx, boolean bold,
        int argb, int clipL, int clipT, int clipR, int clipB
    );

    public static boolean isNativeAvailable() {
        return nativeLoaded;
    }

    public static float[] measure(String text, float sizePx, boolean bold) {
        if (text == null || text.isEmpty()) {
            return new float[] { 0f, sizePx * 0.8f, sizePx * 0.2f, sizePx * 1.25f };
        }
        if (nativeLoaded) {
            return nativeMeasureText(text, sizePx, bold);
        }
        float w = 0f;
        for (int i = 0; i < text.length(); i++) {
            char ch = text.charAt(i);
            w += (ch > 0x2E80) ? sizePx * 0.98f : sizePx * 0.56f;
        }
        return new float[] { w, sizePx * 0.8f, sizePx * 0.22f, sizePx * 1.25f };
    }

    public static void draw(
        int[] pixels, int fbW, int fbH, String text,
        float x, float baselineY, float sizePx, boolean bold,
        int argb, int clipL, int clipT, int clipR, int clipB
    ) {
        if (text == null || text.isEmpty() || pixels == null) return;
        if (nativeLoaded) {
            nativeDrawText(pixels, fbW, fbH, text, x, baselineY, sizePx, bold, argb, clipL, clipT, clipR, clipB);
            return;
        }
        int cx = Math.round(x);
        int top = Math.round(baselineY - sizePx * 0.72f);
        int gw = Math.max(4, Math.round(sizePx * 0.45f));
        int gh = Math.max(6, Math.round(sizePx * 0.72f));
        for (int i = 0; i < text.length(); i++) {
            char ch = text.charAt(i);
            int step = (ch > 0x2E80) ? Math.round(sizePx * 0.98f) : Math.round(sizePx * 0.56f);
            if (!Character.isWhitespace(ch)) {
                int w = (ch > 0x2E80) ? Math.max(gw, step - 3) : Math.max(4, step - 3);
                for (int py = Math.max(clipT, top); py < Math.min(clipB, top + gh); py++) {
                    if (py < 0 || py >= fbH) continue;
                    for (int px = Math.max(clipL, cx); px < Math.min(clipR, cx + w); px++) {
                        if (px < 0 || px >= fbW) continue;
                        pixels[py * fbW + px] = argb | 0xFF000000;
                    }
                }
            }
            cx += step;
        }
    }
}
