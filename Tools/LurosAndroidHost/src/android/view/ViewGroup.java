package android.view;

import android.content.Context;
import android.graphics.Canvas;
import java.util.ArrayList;
import java.util.List;

public abstract class ViewGroup extends View implements ViewParent {
    public static class LayoutParams {
        public static final int MATCH_PARENT = -1;
        public static final int FILL_PARENT = -1;
        public static final int WRAP_CONTENT = -2;

        public int width;
        public int height;

        public LayoutParams(int width, int height) {
            this.width = width;
            this.height = height;
        }

        public LayoutParams(LayoutParams source) {
            if (source != null) {
                this.width = source.width;
                this.height = source.height;
            } else {
                this.width = WRAP_CONTENT;
                this.height = WRAP_CONTENT;
            }
        }
    }

    public static class MarginLayoutParams extends LayoutParams {
        public int leftMargin;
        public int topMargin;
        public int rightMargin;
        public int bottomMargin;

        public MarginLayoutParams(int width, int height) {
            super(width, height);
        }

        public MarginLayoutParams(LayoutParams source) {
            super(source);
            if (source instanceof MarginLayoutParams) {
                MarginLayoutParams m = (MarginLayoutParams) source;
                this.leftMargin = m.leftMargin;
                this.topMargin = m.topMargin;
                this.rightMargin = m.rightMargin;
                this.bottomMargin = m.bottomMargin;
            }
        }

        public void setMargins(int left, int top, int right, int bottom) {
            this.leftMargin = left;
            this.topMargin = top;
            this.rightMargin = right;
            this.bottomMargin = bottom;
        }
    }

    protected final List<View> children = new ArrayList<>();
    private View touchTarget;

    public ViewGroup(Context context) {
        super(context);
    }

    public void addView(View child) {
        addView(child, -1);
    }

    public void addView(View child, int index) {
        if (child == null) return;
        LayoutParams lp = child.getLayoutParams();
        if (lp == null) {
            lp = generateDefaultLayoutParams();
        } else if (!checkLayoutParams(lp)) {
            lp = generateLayoutParams(lp);
        }
        addView(child, index, lp);
    }

    public void addView(View child, LayoutParams params) {
        addView(child, -1, params);
    }

    public void addView(View child, int width, int height) {
        LayoutParams params = generateDefaultLayoutParams();
        params.width = width;
        params.height = height;
        addView(child, -1, params);
    }

    public void addView(View child, int index, LayoutParams params) {
        if (child == null) return;
        if (!checkLayoutParams(params)) {
            params = generateLayoutParams(params);
        }
        child.setLayoutParams(params);
        child.setParent(this);
        if (index < 0 || index >= children.size()) {
            children.add(child);
        } else {
            children.add(index, child);
        }
        requestLayout();
    }

    public void removeView(View child) {
        if (children.remove(child)) {
            child.setParent(null);
            requestLayout();
        }
    }

    public void removeAllViews() {
        for (View c : children) c.setParent(null);
        children.clear();
        touchTarget = null;
        requestLayout();
    }

    public int getChildCount() { return children.size(); }
    public View getChildAt(int index) {
        return (index >= 0 && index < children.size()) ? children.get(index) : null;
    }

    protected LayoutParams generateDefaultLayoutParams() {
        return new LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT);
    }

    protected LayoutParams generateLayoutParams(LayoutParams p) {
        return new LayoutParams(p);
    }

    protected boolean checkLayoutParams(LayoutParams p) {
        return p != null;
    }

    public static int getChildMeasureSpec(int spec, int padding, int childDimension) {
        int specMode = MeasureSpec.getMode(spec);
        int specSize = MeasureSpec.getSize(spec);
        int size = Math.max(0, specSize - padding);

        int resultSize = 0;
        int resultMode = 0;
        if (childDimension >= 0) {
            resultSize = childDimension;
            resultMode = MeasureSpec.EXACTLY;
        } else if (childDimension == LayoutParams.MATCH_PARENT) {
            if (specMode == MeasureSpec.EXACTLY || specMode == MeasureSpec.AT_MOST) {
                resultSize = size;
                resultMode = specMode;
            } else {
                resultSize = 0;
                resultMode = MeasureSpec.UNSPECIFIED;
            }
        } else { // WRAP_CONTENT
            if (specMode == MeasureSpec.EXACTLY || specMode == MeasureSpec.AT_MOST) {
                resultSize = size;
                resultMode = MeasureSpec.AT_MOST;
            } else {
                resultSize = 0;
                resultMode = MeasureSpec.UNSPECIFIED;
            }
        }
        return MeasureSpec.makeMeasureSpec(resultSize, resultMode);
    }

    protected void measureChildWithMargins(View child, int parentWidthMeasureSpec, int widthUsed,
                                         int parentHeightMeasureSpec, int heightUsed) {
        MarginLayoutParams lp = (child.getLayoutParams() instanceof MarginLayoutParams)
            ? (MarginLayoutParams) child.getLayoutParams()
            : new MarginLayoutParams(child.getLayoutParams());
        int cw = getChildMeasureSpec(parentWidthMeasureSpec,
            paddingLeft + paddingRight + lp.leftMargin + lp.rightMargin + widthUsed, lp.width);
        int ch = getChildMeasureSpec(parentHeightMeasureSpec,
            paddingTop + paddingBottom + lp.topMargin + lp.bottomMargin + heightUsed, lp.height);
        child.measure(cw, ch);
    }

    @Override
    protected void dispatchDraw(Canvas canvas) {
        for (int i = 0; i < children.size(); i++) {
            View c = children.get(i);
            if (c.getVisibility() != VISIBLE) continue;
            int sc = canvas.save();
            canvas.translate(c.getLeft() - scrollX, c.getTop() - scrollY);
            canvas.clipRect(0, 0, c.getWidth(), c.getHeight());
            c.draw(canvas);
            canvas.restoreToCount(sc);
        }
    }

    @Override
    public boolean dispatchTouchEvent(MotionEvent event) {
        if (visibility != VISIBLE || !enabled) return false;
        if (onTouchListener != null && onTouchListener.onTouch(this, event)) {
            return true;
        }
        int action = event.getActionMasked();
        float lx = event.getX() + scrollX;
        float ly = event.getY() + scrollY;

        if (action == MotionEvent.ACTION_DOWN) {
            touchTarget = null;
            for (int i = children.size() - 1; i >= 0; i--) {
                View c = children.get(i);
                if (c.getVisibility() != VISIBLE) continue;
                if (lx >= c.getLeft() && lx < c.getRight() && ly >= c.getTop() && ly < c.getBottom()) {
                    MotionEvent childEv = new MotionEvent(action, lx - c.getLeft(), ly - c.getTop(), event.getEventTime());
                    if (c.dispatchTouchEvent(childEv)) {
                        touchTarget = c;
                        return true;
                    }
                }
            }
            return onTouchEvent(event);
        }

        if (touchTarget != null) {
            MotionEvent childEv = new MotionEvent(action, lx - touchTarget.getLeft(), ly - touchTarget.getTop(), event.getEventTime());
            boolean handled = touchTarget.dispatchTouchEvent(childEv);
            if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
                touchTarget = null;
            }
            if (handled) return true;
        }
        return onTouchEvent(event);
    }

    @Override
    public <T extends View> T findViewById(int id) {
        T self = super.findViewById(id);
        if (self != null) return self;
        for (View c : children) {
            T found = c.findViewById(id);
            if (found != null) return found;
        }
        return null;
    }
}
