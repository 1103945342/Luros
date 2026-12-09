package android.graphics;

import com.luros.runtime.LurosTextRenderer;
import java.util.ArrayDeque;
import java.util.Arrays;
import java.util.Deque;

/**
 * Pure-Java ARGB8888 software Canvas backed by a flat int[] framebuffer
 * and CoreText JNI text rendering (zero java.awt dependency).
 */
public class Canvas {
    private static final class State {
        final float tx, ty;
        final int cl, ct, cr, cb;
        State(float tx, float ty, int cl, int ct, int cr, int cb) {
            this.tx = tx; this.ty = ty;
            this.cl = cl; this.ct = ct; this.cr = cr; this.cb = cb;
        }
    }

    private final int[] pixels;
    private final int width;
    private final int height;
    private float tx = 0f;
    private float ty = 0f;
    private int clipL = 0;
    private int clipT = 0;
    private int clipR;
    private int clipB;
    private final Deque<State> stack = new ArrayDeque<>();

    public Canvas(int[] pixels, int width, int height) {
        this.pixels = pixels;
        this.width = width;
        this.height = height;
        this.clipR = width;
        this.clipB = height;
    }

    public Canvas(Bitmap bitmap) {
        this(bitmap.getPixelsArray(), bitmap.getWidth(), bitmap.getHeight());
    }

    public int getWidth() { return width; }
    public int getHeight() { return height; }

    public int save() {
        stack.push(new State(tx, ty, clipL, clipT, clipR, clipB));
        return stack.size();
    }

    public void restore() {
        if (!stack.isEmpty()) {
            State s = stack.pop();
            this.tx = s.tx; this.ty = s.ty;
            this.clipL = s.cl; this.clipT = s.ct;
            this.clipR = s.cr; this.clipB = s.cb;
        }
    }

    public void restoreToCount(int count) {
        while (stack.size() >= count && !stack.isEmpty()) {
            restore();
        }
    }

    public void translate(float dx, float dy) {
        this.tx += dx;
        this.ty += dy;
    }

    public void scale(float sx, float sy) {
        // Unscaled 1:1 device pixels on 540x1170 canvas.
    }

    public boolean clipRect(int left, int top, int right, int bottom) {
        int l = Math.round(left + tx);
        int t = Math.round(top + ty);
        int r = Math.round(right + tx);
        int b = Math.round(bottom + ty);
        this.clipL = Math.max(this.clipL, l);
        this.clipT = Math.max(this.clipT, t);
        this.clipR = Math.min(this.clipR, r);
        this.clipB = Math.min(this.clipB, b);
        return this.clipL < this.clipR && this.clipT < this.clipB;
    }

    public boolean clipRect(Rect rect) {
        return rect != null && clipRect(rect.left, rect.top, rect.right, rect.bottom);
    }

    private void blendPixel(int px, int py, int argb) {
        if (px < clipL || px >= clipR || py < clipT || py >= clipB) return;
        if (px < 0 || px >= width || py < 0 || py >= height) return;
        int a = (argb >>> 24) & 0xFF;
        if (a == 0) return;
        int idx = py * width + px;
        if (a == 255) {
            pixels[idx] = argb;
            return;
        }
        int dst = pixels[idx];
        int inv = 255 - a;
        int sr = (argb >>> 16) & 0xFF, sg = (argb >>> 8) & 0xFF, sb = argb & 0xFF;
        int dr = (dst >>> 16) & 0xFF, dg = (dst >>> 8) & 0xFF, db = dst & 0xFF;
        int or = (sr * a + dr * inv + 127) / 255;
        int og = (sg * a + dg * inv + 127) / 255;
        int ob = (sb * a + db * inv + 127) / 255;
        pixels[idx] = 0xFF000000 | (or << 16) | (og << 8) | ob;
    }

    public void drawColor(int color) {
        if (clipL == 0 && clipT == 0 && clipR == width && clipB == height && ((color >>> 24) == 255)) {
            Arrays.fill(pixels, color);
            return;
        }
        for (int y = Math.max(0, clipT); y < Math.min(height, clipB); y++) {
            for (int x = Math.max(0, clipL); x < Math.min(width, clipR); x++) {
                blendPixel(x, y, color);
            }
        }
    }

    public void drawRect(float left, float top, float right, float bottom, Paint paint) {
        if (paint == null) return;
        int color = paint.getColor();
        if ((color >>> 24) == 0) return;
        int l = Math.max(clipL, Math.max(0, Math.round(left + tx)));
        int t = Math.max(clipT, Math.max(0, Math.round(top + ty)));
        int r = Math.min(clipR, Math.min(width, Math.round(right + tx)));
        int b = Math.min(clipB, Math.min(height, Math.round(bottom + ty)));
        if (l >= r || t >= b) return;

        if (paint.getStyle() == Paint.Style.STROKE) {
            int sw = Math.max(1, Math.round(paint.getStrokeWidth()));
            for (int y = t; y < b; y++) {
                for (int x = l; x < r; x++) {
                    if (y < t + sw || y >= b - sw || x < l + sw || x >= r - sw) {
                        blendPixel(x, y, color);
                    }
                }
            }
            return;
        }
        if ((color >>> 24) == 255) {
            for (int y = t; y < b; y++) {
                int row = y * width;
                Arrays.fill(pixels, row + l, row + r, color);
            }
        } else {
            for (int y = t; y < b; y++) {
                for (int x = l; x < r; x++) blendPixel(x, y, color);
            }
        }
    }

    public void drawRect(Rect r, Paint paint) {
        if (r != null) drawRect(r.left, r.top, r.right, r.bottom, paint);
    }

    public void drawRoundRect(RectF rect, float rx, float ry, Paint paint) {
        if (paint == null || rect == null) return;
        float radius = Math.max(0f, Math.min(Math.min(rect.width(), rect.height()) / 2f, Math.max(rx, ry)));
        if (radius < 1f) {
            drawRect(rect.left, rect.top, rect.right, rect.bottom, paint);
            return;
        }
        float l = rect.left + tx, t = rect.top + ty, r = rect.right + tx, b = rect.bottom + ty;
        int il = Math.max(clipL, Math.max(0, (int) Math.floor(l)));
        int it = Math.max(clipT, Math.max(0, (int) Math.floor(t)));
        int ir = Math.min(clipR, Math.min(width, (int) Math.ceil(r)));
        int ib = Math.min(clipB, Math.min(height, (int) Math.ceil(b)));
        int color = paint.getColor();
        float r2 = radius * radius;
        for (int y = it; y < ib; y++) {
            float py = y + 0.5f;
            for (int x = il; x < ir; x++) {
                float px = x + 0.5f;
                float dx = Math.max(0f, Math.max((l + radius) - px, px - (r - radius)));
                float dy = Math.max(0f, Math.max((t + radius) - py, py - (b - radius)));
                if (dx * dx + dy * dy <= r2) {
                    blendPixel(x, y, color);
                }
            }
        }
    }

    public void drawCircle(float cx, float cy, float radius, Paint paint) {
        if (paint == null || radius <= 0) return;
        float acx = cx + tx, acy = cy + ty;
        int il = Math.max(clipL, Math.max(0, (int) Math.floor(acx - radius)));
        int it = Math.max(clipT, Math.max(0, (int) Math.floor(acy - radius)));
        int ir = Math.min(clipR, Math.min(width, (int) Math.ceil(acx + radius)));
        int ib = Math.min(clipB, Math.min(height, (int) Math.ceil(acy + radius)));
        float r2 = radius * radius;
        float innerR = Math.max(0f, radius - paint.getStrokeWidth());
        float ir2 = innerR * innerR;
        boolean strokeOnly = paint.getStyle() == Paint.Style.STROKE;
        int color = paint.getColor();
        for (int y = it; y < ib; y++) {
            float dy = (y + 0.5f) - acy;
            for (int x = il; x < ir; x++) {
                float dx = (x + 0.5f) - acx;
                float d2 = dx * dx + dy * dy;
                if (d2 <= r2 && (!strokeOnly || d2 >= ir2)) {
                    blendPixel(x, y, color);
                }
            }
        }
    }

    public void drawLine(float startX, float startY, float stopX, float stopY, Paint paint) {
        if (paint == null) return;
        float x0 = startX + tx, y0 = startY + ty;
        float x1 = stopX + tx, y1 = stopY + ty;
        int steps = Math.max(1, (int) Math.ceil(Math.hypot(x1 - x0, y1 - y0)));
        float hw = Math.max(0.5f, paint.getStrokeWidth() / 2f);
        int color = paint.getColor();
        for (int i = 0; i <= steps; i++) {
            float t = (float) i / steps;
            int px = Math.round(x0 + (x1 - x0) * t);
            int py = Math.round(y0 + (y1 - y0) * t);
            int r = (int) hw;
            for (int oy = -r; oy <= r; oy++) {
                for (int ox = -r; ox <= r; ox++) {
                    blendPixel(px + ox, py + oy, color);
                }
            }
        }
    }

    public void drawText(String text, float x, float y, Paint paint) {
        if (text == null || text.isEmpty() || paint == null) return;
        float drawX = x + tx;
        float drawY = y + ty;
        if (paint.getTextAlign() != Paint.Align.LEFT) {
            float[] m = LurosTextRenderer.measure(text, paint.getTextSize(), paint.isBoldText());
            float tw = m[0];
            if (paint.getTextAlign() == Paint.Align.CENTER) drawX -= tw / 2f;
            else if (paint.getTextAlign() == Paint.Align.RIGHT) drawX -= tw;
        }
        LurosTextRenderer.draw(
            pixels, width, height, text, drawX, drawY,
            paint.getTextSize(), paint.isBoldText(), paint.getColor(),
            clipL, clipT, clipR, clipB
        );
    }

    public void drawBitmap(Bitmap bitmap, float left, float top, Paint paint) {
        if (bitmap == null) return;
        int[] src = bitmap.getPixelsArray();
        int bw = bitmap.getWidth(), bh = bitmap.getHeight();
        int ox = Math.round(left + tx), oy = Math.round(top + ty);
        for (int y = 0; y < bh; y++) {
            int py = oy + y;
            if (py < clipT || py >= clipB) continue;
            for (int x = 0; x < bw; x++) {
                blendPixel(ox + x, py, src[y * bw + x]);
            }
        }
    }
}
