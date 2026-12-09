package android.graphics.drawable;

import android.graphics.Canvas;
import android.graphics.Paint;

public class ColorDrawable extends Drawable {
    private int color;
    private final Paint paint = new Paint();

    public ColorDrawable() { this(0); }
    public ColorDrawable(int color) { this.color = color; }

    public int getColor() { return color; }
    public void setColor(int color) { this.color = color; }

    @Override
    public void draw(Canvas canvas) {
        if ((color >>> 24) == 0) return;
        paint.setColor(color);
        canvas.drawRect(bounds, paint);
    }
}
