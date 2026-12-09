package android.widget;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RectF;
import android.view.View;

public class ProgressBar extends View {
    private int progress = 0;
    private int max = 100;
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);

    public ProgressBar(Context context) {
        super(context);
        setMinimumHeight(14);
        setMinimumWidth(160);
    }

    public void setMax(int max) { this.max = Math.max(1, max); invalidate(); }
    public void setProgress(int progress) { this.progress = Math.max(0, Math.min(max, progress)); invalidate(); }

    @Override
    protected void onDraw(Canvas canvas) {
        paint.setColor(0x33FFFFFF);
        canvas.drawRoundRect(new RectF(0, 0, getWidth(), getHeight()), 6f, 6f, paint);
        float frac = (float) progress / (float) max;
        paint.setColor(0xFF38BDF8);
        canvas.drawRoundRect(new RectF(0, 0, getWidth() * frac, getHeight()), 6f, 6f, paint);
    }
}
