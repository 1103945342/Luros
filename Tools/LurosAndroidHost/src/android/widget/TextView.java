package android.widget;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Typeface;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import com.luros.runtime.LurosTextRenderer;
import java.util.ArrayList;
import java.util.List;

public class TextView extends View {
    protected String text = "";
    protected final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    protected int gravity = Gravity.TOP | Gravity.LEFT;
    protected int maxLines = Integer.MAX_VALUE;
    protected boolean allCaps = false;

    public TextView(Context context) {
        super(context);
        paint.setColor(Color.WHITE);
        float px = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 14f, getResources().getDisplayMetrics());
        paint.setTextSize(px);
    }

    public void setText(CharSequence text) {
        String s = text != null ? text.toString() : "";
        if (!s.equals(this.text)) {
            this.text = s;
            requestLayout();
        }
    }

    public void setText(int resId) {
        setText(getContext().getString(resId));
    }

    public CharSequence getText() { return text; }

    public void setTextSize(float spSize) {
        setTextSize(TypedValue.COMPLEX_UNIT_SP, spSize);
    }

    public void setTextSize(int unit, float size) {
        float px = TypedValue.applyDimension(unit, size, getResources().getDisplayMetrics());
        paint.setTextSize(px);
        requestLayout();
    }

    public float getTextSize() { return paint.getTextSize(); }

    public void setTextColor(int color) {
        paint.setColor(color);
        invalidate();
    }

    public int getCurrentTextColor() { return paint.getColor(); }

    public void setTypeface(Typeface tf) {
        paint.setTypeface(tf);
        requestLayout();
    }

    public void setTypeface(Typeface tf, int style) {
        paint.setTypeface(Typeface.create(tf, style));
        requestLayout();
    }

    public Typeface getTypeface() { return paint.getTypeface(); }

    public void setGravity(int gravity) {
        this.gravity = gravity;
        invalidate();
    }
    public int getGravity() { return gravity; }

    public void setSingleLine(boolean singleLine) {
        this.maxLines = singleLine ? 1 : Integer.MAX_VALUE;
        requestLayout();
    }

    public void setMaxLines(int maxLines) {
        this.maxLines = Math.max(1, maxLines);
        requestLayout();
    }

    public void setAllCaps(boolean allCaps) {
        this.allCaps = allCaps;
        requestLayout();
    }

    private String effectiveText() {
        return allCaps ? text.toUpperCase() : text;
    }

    private float measureWidth(String s) {
        if (s == null || s.isEmpty()) return 0f;
        return LurosTextRenderer.measure(s, paint.getTextSize(), paint.isBoldText())[0];
    }

    private List<String> layoutLines(int maxWidthPx) {
        List<String> lines = new ArrayList<>();
        String content = effectiveText();
        if (content.isEmpty()) return lines;

        int wrapW = maxWidthPx > 0 ? maxWidthPx : Integer.MAX_VALUE;
        for (String rawLine : content.split("\n", -1)) {
            if (rawLine.isEmpty()) {
                lines.add("");
                continue;
            }
            if (measureWidth(rawLine) <= wrapW) {
                lines.add(rawLine);
            } else {
                StringBuilder cur = new StringBuilder();
                for (int i = 0; i < rawLine.length(); i++) {
                    char ch = rawLine.charAt(i);
                    cur.append(ch);
                    if (measureWidth(cur.toString()) > wrapW && cur.length() > 1) {
                        cur.deleteCharAt(cur.length() - 1);
                        lines.add(cur.toString());
                        cur.setLength(0);
                        cur.append(ch);
                    }
                }
                if (cur.length() > 0) lines.add(cur.toString());
            }
            if (lines.size() >= maxLines) break;
        }
        if (lines.size() > maxLines) {
            return new ArrayList<>(lines.subList(0, maxLines));
        }
        return lines;
    }

    @Override
    protected void onMeasure(int widthMeasureSpec, int heightMeasureSpec) {
        int widthMode = MeasureSpec.getMode(widthMeasureSpec);
        int widthSize = MeasureSpec.getSize(widthMeasureSpec);
        int availW = (widthMode == MeasureSpec.UNSPECIFIED) ? 0 : Math.max(1, widthSize - paddingLeft - paddingRight);

        float[] metrics = LurosTextRenderer.measure("Ag中", paint.getTextSize(), paint.isBoldText());
        int lineHeight = Math.max(1, Math.round(metrics[3]));

        List<String> lines = layoutLines(availW);
        int maxLineW = 0;
        for (String l : lines) {
            maxLineW = Math.max(maxLineW, Math.round(measureWidth(l)));
        }
        int desiredW = maxLineW + paddingLeft + paddingRight;
        int desiredH = Math.max(lineHeight, lines.size() * lineHeight) + paddingTop + paddingBottom;

        int finalW = widthMode == MeasureSpec.EXACTLY ? widthSize
            : (widthMode == MeasureSpec.AT_MOST ? Math.min(desiredW, widthSize) : desiredW);
        int heightMode = MeasureSpec.getMode(heightMeasureSpec);
        int heightSize = MeasureSpec.getSize(heightMeasureSpec);
        int finalH = heightMode == MeasureSpec.EXACTLY ? heightSize
            : (heightMode == MeasureSpec.AT_MOST ? Math.min(desiredH, heightSize) : desiredH);

        setMeasuredDimension(finalW, finalH);
    }

    @Override
    protected void onDraw(Canvas canvas) {
        int availW = Math.max(1, getWidth() - paddingLeft - paddingRight);
        int availH = Math.max(1, getHeight() - paddingTop - paddingBottom);
        List<String> lines = layoutLines(availW);
        if (lines.isEmpty()) return;

        float[] metrics = LurosTextRenderer.measure("Ag中", paint.getTextSize(), paint.isBoldText());
        float ascent = metrics[1];
        int lineH = Math.max(1, Math.round(metrics[3]));
        int totalH = lines.size() * lineH;

        int vg = gravity & Gravity.VERTICAL_GRAVITY_MASK;
        float startY;
        if (vg == Gravity.CENTER_VERTICAL) {
            startY = paddingTop + (availH - totalH) / 2f + ascent;
        } else if (vg == Gravity.BOTTOM) {
            startY = getHeight() - paddingBottom - totalH + ascent;
        } else {
            startY = paddingTop + ascent;
        }

        int hg = gravity & Gravity.HORIZONTAL_GRAVITY_MASK;
        Paint drawPaint = new Paint(paint);
        if (hg == Gravity.CENTER_HORIZONTAL) {
            drawPaint.setTextAlign(Paint.Align.CENTER);
        } else if (hg == Gravity.RIGHT) {
            drawPaint.setTextAlign(Paint.Align.RIGHT);
        } else {
            drawPaint.setTextAlign(Paint.Align.LEFT);
        }

        float x = hg == Gravity.CENTER_HORIZONTAL
            ? paddingLeft + availW / 2f
            : (hg == Gravity.RIGHT ? getWidth() - paddingRight : paddingLeft);

        for (int i = 0; i < lines.size(); i++) {
            canvas.drawText(lines.get(i), x, startY + i * lineH, drawPaint);
        }
    }
}
