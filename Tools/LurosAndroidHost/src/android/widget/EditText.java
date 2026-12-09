package android.widget;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RectF;

public class EditText extends TextView {
    private String hint = "";
    private final Paint borderPaint = new Paint(Paint.ANTI_ALIAS_FLAG);

    public EditText(Context context) {
        super(context);
        setPadding(16, 12, 16, 12);
        setMinimumHeight(58);
    }

    public void setHint(CharSequence hint) {
        this.hint = hint != null ? hint.toString() : "";
        invalidate();
    }

    @Override
    public void draw(Canvas canvas) {
        if (visibility != VISIBLE) return;
        if (background == null) {
            borderPaint.setStyle(Paint.Style.FILL);
            borderPaint.setColor(0x22FFFFFF);
            canvas.drawRoundRect(new RectF(0, 0, getWidth(), getHeight()), 10f, 10f, borderPaint);
        }
        super.draw(canvas);
    }
}
