package android.widget;

import android.content.Context;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;

public class FrameLayout extends ViewGroup {
    public static class LayoutParams extends ViewGroup.MarginLayoutParams {
        public int gravity = -1;

        public LayoutParams(int width, int height) {
            super(width, height);
        }

        public LayoutParams(int width, int height, int gravity) {
            super(width, height);
            this.gravity = gravity;
        }

        public LayoutParams(ViewGroup.LayoutParams source) {
            super(source);
            if (source instanceof LayoutParams) {
                this.gravity = ((LayoutParams) source).gravity;
            }
        }
    }

    public FrameLayout(Context context) {
        super(context);
    }

    @Override protected ViewGroup.LayoutParams generateDefaultLayoutParams() {
        return new LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT);
    }
    @Override protected ViewGroup.LayoutParams generateLayoutParams(ViewGroup.LayoutParams p) {
        return new LayoutParams(p);
    }
    @Override protected boolean checkLayoutParams(ViewGroup.LayoutParams p) {
        return p instanceof LayoutParams;
    }

    @Override
    protected void onMeasure(int widthMeasureSpec, int heightMeasureSpec) {
        int maxW = 0;
        int maxH = 0;
        for (int i = 0; i < getChildCount(); i++) {
            View child = getChildAt(i);
            if (child.getVisibility() == GONE) continue;
            measureChildWithMargins(child, widthMeasureSpec, 0, heightMeasureSpec, 0);
            LayoutParams lp = (LayoutParams) child.getLayoutParams();
            maxW = Math.max(maxW, child.getMeasuredWidth() + lp.leftMargin + lp.rightMargin);
            maxH = Math.max(maxH, child.getMeasuredHeight() + lp.topMargin + lp.bottomMargin);
        }
        maxW += paddingLeft + paddingRight;
        maxH += paddingTop + paddingBottom;
        setMeasuredDimension(
            MeasureSpec.getDefaultSize(maxW, widthMeasureSpec),
            MeasureSpec.getDefaultSize(maxH, heightMeasureSpec)
        );
    }

    @Override
    protected void onLayout(boolean changed, int left, int top, int right, int bottom) {
        int parentLeft = paddingLeft;
        int parentRight = (right - left) - paddingRight;
        int parentTop = paddingTop;
        int parentBottom = (bottom - top) - paddingBottom;

        for (int i = 0; i < getChildCount(); i++) {
            View child = getChildAt(i);
            if (child.getVisibility() == GONE) continue;
            LayoutParams lp = (LayoutParams) child.getLayoutParams();
            int cw = child.getMeasuredWidth();
            int ch = child.getMeasuredHeight();
            int g = lp.gravity == -1 ? (Gravity.TOP | Gravity.LEFT) : lp.gravity;

            int cl;
            int hg = g & Gravity.HORIZONTAL_GRAVITY_MASK;
            if (hg == Gravity.CENTER_HORIZONTAL) {
                cl = parentLeft + (parentRight - parentLeft - cw) / 2 + lp.leftMargin - lp.rightMargin;
            } else if (hg == Gravity.RIGHT) {
                cl = parentRight - cw - lp.rightMargin;
            } else {
                cl = parentLeft + lp.leftMargin;
            }

            int ct;
            int vg = g & Gravity.VERTICAL_GRAVITY_MASK;
            if (vg == Gravity.CENTER_VERTICAL) {
                ct = parentTop + (parentBottom - parentTop - ch) / 2 + lp.topMargin - lp.bottomMargin;
            } else if (vg == Gravity.BOTTOM) {
                ct = parentBottom - ch - lp.bottomMargin;
            } else {
                ct = parentTop + lp.topMargin;
            }

            child.layout(cl, ct, cl + cw, ct + ch);
        }
    }
}
