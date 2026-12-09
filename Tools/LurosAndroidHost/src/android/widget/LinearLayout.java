package android.widget;

import android.content.Context;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;

public class LinearLayout extends ViewGroup {
    public static final int HORIZONTAL = 0;
    public static final int VERTICAL = 1;

    public static class LayoutParams extends ViewGroup.MarginLayoutParams {
        public float weight = 0f;
        public int gravity = -1;

        public LayoutParams(int width, int height) {
            super(width, height);
        }

        public LayoutParams(int width, int height, float weight) {
            super(width, height);
            this.weight = weight;
        }

        public LayoutParams(ViewGroup.LayoutParams source) {
            super(source);
            if (source instanceof LayoutParams) {
                LayoutParams l = (LayoutParams) source;
                this.weight = l.weight;
                this.gravity = l.gravity;
            }
        }
    }

    private int orientation = HORIZONTAL;
    private int gravity = Gravity.TOP | Gravity.LEFT;
    private int totalLength = 0;

    public LinearLayout(Context context) {
        super(context);
    }

    public void setOrientation(int orientation) {
        if (this.orientation != orientation) {
            this.orientation = orientation;
            requestLayout();
        }
    }
    public int getOrientation() { return orientation; }

    public void setGravity(int gravity) {
        if (this.gravity != gravity) {
            this.gravity = gravity;
            requestLayout();
        }
    }
    public int getGravity() { return gravity; }

    @Override protected ViewGroup.LayoutParams generateDefaultLayoutParams() {
        return orientation == HORIZONTAL
            ? new LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT)
            : new LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT);
    }
    @Override protected ViewGroup.LayoutParams generateLayoutParams(ViewGroup.LayoutParams p) {
        return new LayoutParams(p);
    }
    @Override protected boolean checkLayoutParams(ViewGroup.LayoutParams p) {
        return p instanceof LayoutParams;
    }

    @Override
    protected void onMeasure(int widthMeasureSpec, int heightMeasureSpec) {
        if (orientation == VERTICAL) {
            measureVertical(widthMeasureSpec, heightMeasureSpec);
        } else {
            measureHorizontal(widthMeasureSpec, heightMeasureSpec);
        }
    }

    private void measureVertical(int widthMeasureSpec, int heightMeasureSpec) {
        totalLength = 0;
        int maxW = 0;
        float totalWeight = 0f;

        for (int i = 0; i < getChildCount(); i++) {
            View c = getChildAt(i);
            if (c.getVisibility() == GONE) continue;
            LayoutParams lp = (LayoutParams) c.getLayoutParams();
            totalWeight += lp.weight;
            measureChildWithMargins(c, widthMeasureSpec, 0, heightMeasureSpec, totalLength);
            totalLength += c.getMeasuredHeight() + lp.topMargin + lp.bottomMargin;
            maxW = Math.max(maxW, c.getMeasuredWidth() + lp.leftMargin + lp.rightMargin);
        }
        totalLength += paddingTop + paddingBottom;
        int heightSize = MeasureSpec.getDefaultSize(totalLength, heightMeasureSpec);
        int extra = heightSize - totalLength;
        if (extra > 0 && totalWeight > 0f) {
            totalLength = paddingTop + paddingBottom;
            for (int i = 0; i < getChildCount(); i++) {
                View c = getChildAt(i);
                if (c.getVisibility() == GONE) continue;
                LayoutParams lp = (LayoutParams) c.getLayoutParams();
                if (lp.weight > 0f) {
                    int share = Math.round(extra * (lp.weight / totalWeight));
                    int cw = getChildMeasureSpec(widthMeasureSpec, paddingLeft + paddingRight + lp.leftMargin + lp.rightMargin, lp.width);
                    int ch = MeasureSpec.makeMeasureSpec(Math.max(0, c.getMeasuredHeight() + share), MeasureSpec.EXACTLY);
                    c.measure(cw, ch);
                }
                totalLength += c.getMeasuredHeight() + lp.topMargin + lp.bottomMargin;
                maxW = Math.max(maxW, c.getMeasuredWidth() + lp.leftMargin + lp.rightMargin);
            }
        }
        setMeasuredDimension(
            MeasureSpec.getDefaultSize(maxW + paddingLeft + paddingRight, widthMeasureSpec),
            heightSize
        );
    }

    private void measureHorizontal(int widthMeasureSpec, int heightMeasureSpec) {
        totalLength = 0;
        int maxH = 0;
        float totalWeight = 0f;

        for (int i = 0; i < getChildCount(); i++) {
            View c = getChildAt(i);
            if (c.getVisibility() == GONE) continue;
            LayoutParams lp = (LayoutParams) c.getLayoutParams();
            totalWeight += lp.weight;
            measureChildWithMargins(c, widthMeasureSpec, totalLength, heightMeasureSpec, 0);
            totalLength += c.getMeasuredWidth() + lp.leftMargin + lp.rightMargin;
            maxH = Math.max(maxH, c.getMeasuredHeight() + lp.topMargin + lp.bottomMargin);
        }
        totalLength += paddingLeft + paddingRight;
        int widthSize = MeasureSpec.getDefaultSize(totalLength, widthMeasureSpec);
        int extra = widthSize - totalLength;
        if (extra > 0 && totalWeight > 0f) {
            totalLength = paddingLeft + paddingRight;
            for (int i = 0; i < getChildCount(); i++) {
                View c = getChildAt(i);
                if (c.getVisibility() == GONE) continue;
                LayoutParams lp = (LayoutParams) c.getLayoutParams();
                if (lp.weight > 0f) {
                    int share = Math.round(extra * (lp.weight / totalWeight));
                    int cw = MeasureSpec.makeMeasureSpec(Math.max(0, c.getMeasuredWidth() + share), MeasureSpec.EXACTLY);
                    int ch = getChildMeasureSpec(heightMeasureSpec, paddingTop + paddingBottom + lp.topMargin + lp.bottomMargin, lp.height);
                    c.measure(cw, ch);
                }
                totalLength += c.getMeasuredWidth() + lp.leftMargin + lp.rightMargin;
                maxH = Math.max(maxH, c.getMeasuredHeight() + lp.topMargin + lp.bottomMargin);
            }
        }
        setMeasuredDimension(
            widthSize,
            MeasureSpec.getDefaultSize(maxH + paddingTop + paddingBottom, heightMeasureSpec)
        );
    }

    @Override
    protected void onLayout(boolean changed, int l, int t, int r, int b) {
        if (orientation == VERTICAL) {
            layoutVertical(l, t, r, b);
        } else {
            layoutHorizontal(l, t, r, b);
        }
    }

    private void layoutVertical(int l, int t, int r, int b) {
        int width = r - l;
        int height = b - t;
        int childTop;
        int vg = gravity & Gravity.VERTICAL_GRAVITY_MASK;
        if (vg == Gravity.BOTTOM) {
            childTop = paddingTop + (height - totalLength);
        } else if (vg == Gravity.CENTER_VERTICAL) {
            childTop = paddingTop + (height - totalLength) / 2;
        } else {
            childTop = paddingTop;
        }

        int minorG = gravity & Gravity.HORIZONTAL_GRAVITY_MASK;
        int availW = width - paddingLeft - paddingRight;
        for (int i = 0; i < getChildCount(); i++) {
            View c = getChildAt(i);
            if (c.getVisibility() == GONE) continue;
            LayoutParams lp = (LayoutParams) c.getLayoutParams();
            int cw = c.getMeasuredWidth();
            int ch = c.getMeasuredHeight();
            int g = lp.gravity != -1 ? (lp.gravity & Gravity.HORIZONTAL_GRAVITY_MASK) : minorG;
            int childLeft;
            if (g == Gravity.CENTER_HORIZONTAL) {
                childLeft = paddingLeft + (availW - cw) / 2 + lp.leftMargin - lp.rightMargin;
            } else if (g == Gravity.RIGHT) {
                childLeft = width - paddingRight - cw - lp.rightMargin;
            } else {
                childLeft = paddingLeft + lp.leftMargin;
            }
            childTop += lp.topMargin;
            c.layout(childLeft, childTop, childLeft + cw, childTop + ch);
            childTop += ch + lp.bottomMargin;
        }
    }

    private void layoutHorizontal(int l, int t, int r, int b) {
        int width = r - l;
        int height = b - t;
        int childLeft;
        int hg = gravity & Gravity.HORIZONTAL_GRAVITY_MASK;
        if (hg == Gravity.RIGHT) {
            childLeft = paddingLeft + (width - totalLength);
        } else if (hg == Gravity.CENTER_HORIZONTAL) {
            childLeft = paddingLeft + (width - totalLength) / 2;
        } else {
            childLeft = paddingLeft;
        }

        int minorG = gravity & Gravity.VERTICAL_GRAVITY_MASK;
        int availH = height - paddingTop - paddingBottom;
        for (int i = 0; i < getChildCount(); i++) {
            View c = getChildAt(i);
            if (c.getVisibility() == GONE) continue;
            LayoutParams lp = (LayoutParams) c.getLayoutParams();
            int cw = c.getMeasuredWidth();
            int ch = c.getMeasuredHeight();
            int g = lp.gravity != -1 ? (lp.gravity & Gravity.VERTICAL_GRAVITY_MASK) : minorG;
            int childTop;
            if (g == Gravity.CENTER_VERTICAL) {
                childTop = paddingTop + (availH - ch) / 2 + lp.topMargin - lp.bottomMargin;
            } else if (g == Gravity.BOTTOM) {
                childTop = height - paddingBottom - ch - lp.bottomMargin;
            } else {
                childTop = paddingTop + lp.topMargin;
            }
            childLeft += lp.leftMargin;
            c.layout(childLeft, childTop, childLeft + cw, childTop + ch);
            childLeft += cw + lp.rightMargin;
        }
    }
}
