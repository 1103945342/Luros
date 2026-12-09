package android.graphics.drawable;

import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RectF;

public class GradientDrawable extends Drawable {
    private int fillColor;
    private int strokeColor;
    private float strokeWidth;
    private float cornerRadius;
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);

    public void setColor(int argb) { this.fillColor = argb; }
    public void setCornerRadius(float radius) { this.cornerRadius = radius; }
    public void setStroke(int width, int color) {
        this.strokeWidth = width;
        this.strokeColor = color;
    }

    @Override
    public void draw(Canvas canvas) {
        RectF r = new RectF(bounds);
        if ((fillColor >>> 24) != 0) {
            paint.setStyle(Paint.Style.FILL);
            paint.setColor(fillColor);
            canvas.drawRoundRect(r, cornerRadius, cornerRadius, paint);
        }
        if (strokeWidth > 0 && (strokeColor >>> 24) != 0) {
            paint.setStyle(Paint.Style.STROKE);
            paint.setStrokeWidth(strokeWidth);
            paint.setColor(strokeColor);
            canvas.drawRoundRect(r, cornerRadius, cornerRadius, paint);
        }
    }
}
