package android.widget;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.view.Gravity;

public class Button extends TextView {
    private final Paint bgPaint = new Paint(Paint.ANTI_ALIAS_FLAG);

    public Button(Context context) {
        super(context);
        setClickable(true);
        setGravity(Gravity.CENTER);
        setTypeface(Typeface.DEFAULT_BOLD);
        setTextColor(0xFF0B1020);
        setPadding(28, 16, 28, 16);
        setMinimumHeight(64);
    }

    @Override
    public void draw(Canvas canvas) {
        if (visibility != VISIBLE) return;
        if (background == null) {
            bgPaint.setStyle(Paint.Style.FILL);
            bgPaint.setColor(pressed ? 0xFF0EA5E9 : 0xFF38BDF8);
            canvas.drawRoundRect(new RectF(2, 2, getWidth() - 2, getHeight() - 2), 14f, 14f, bgPaint);
        }
        super.draw(canvas);
    }
}
