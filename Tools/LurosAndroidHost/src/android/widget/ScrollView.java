package android.widget;

import android.content.Context;
import android.view.MotionEvent;
import android.view.View;

public class ScrollView extends FrameLayout {
    private float lastY;
    private boolean dragging;

    public ScrollView(Context context) {
        super(context);
    }

    @Override
    protected void onMeasure(int widthMeasureSpec, int heightMeasureSpec) {
        int unlimitedH = MeasureSpec.makeMeasureSpec(100_000, MeasureSpec.AT_MOST);
        for (int i = 0; i < getChildCount(); i++) {
            View c = getChildAt(i);
            if (c.getVisibility() == GONE) continue;
            measureChildWithMargins(c, widthMeasureSpec, 0, unlimitedH, 0);
        }
        setMeasuredDimension(
            MeasureSpec.getDefaultSize(getMeasuredWidth(), widthMeasureSpec),
            MeasureSpec.getDefaultSize(getMeasuredHeight(), heightMeasureSpec)
        );
    }

    @Override
    public boolean dispatchTouchEvent(MotionEvent event) {
        int action = event.getActionMasked();
        if (action == MotionEvent.ACTION_DOWN) {
            lastY = event.getY();
            dragging = false;
        } else if (action == MotionEvent.ACTION_MOVE) {
            float dy = lastY - event.getY();
            if (Math.abs(dy) > 4f || dragging) {
                dragging = true;
                lastY = event.getY();
                int maxScroll = 0;
                if (getChildCount() > 0) {
                    maxScroll = Math.max(0, getChildAt(0).getMeasuredHeight() - getHeight() + paddingTop + paddingBottom);
                }
                int nextY = Math.max(0, Math.min(maxScroll, Math.round(scrollY + dy)));
                scrollTo(0, nextY);
                return true;
            }
        } else if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
            if (dragging) {
                dragging = false;
                return true;
            }
        }
        return super.dispatchTouchEvent(event);
    }
}
