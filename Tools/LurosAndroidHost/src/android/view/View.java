package android.view;

import android.content.Context;
import android.content.res.Resources;
import android.graphics.Canvas;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.Drawable;
import android.os.Handler;
import android.os.Looper;

public class View {
    public static final int VISIBLE = 0x00000000;
    public static final int INVISIBLE = 0x00000004;
    public static final int GONE = 0x00000008;
    public static final int NO_ID = -1;

    public static class MeasureSpec {
        private static final int MODE_SHIFT = 30;
        private static final int MODE_MASK = 0x3 << MODE_SHIFT;
        public static final int UNSPECIFIED = 0 << MODE_SHIFT;
        public static final int EXACTLY = 1 << MODE_SHIFT;
        public static final int AT_MOST = 2 << MODE_SHIFT;

        public static int makeMeasureSpec(int size, int mode) {
            return (size & ~MODE_MASK) | (mode & MODE_MASK);
        }
        public static int getMode(int measureSpec) { return measureSpec & MODE_MASK; }
        public static int getSize(int measureSpec) { return measureSpec & ~MODE_MASK; }

        public static int getDefaultSize(int size, int measureSpec) {
            int mode = getMode(measureSpec);
            int specSize = getSize(measureSpec);
            if (mode == AT_MOST || mode == EXACTLY) return specSize;
            return size;
        }
    }

    public interface OnClickListener {
        void onClick(View v);
    }

    public interface OnTouchListener {
        boolean onTouch(View v, MotionEvent event);
    }

    protected final Context context;
    protected ViewParent parent;
    protected int id = NO_ID;
    protected Object tag;
    protected int visibility = VISIBLE;
    protected int left, top, right, bottom;
    protected int measuredWidth, measuredHeight;
    protected int paddingLeft, paddingTop, paddingRight, paddingBottom;
    protected int minWidth, minHeight;
    protected float alpha = 1.0f;
    protected float scrollX, scrollY;
    protected boolean clickable = false;
    protected boolean enabled = true;
    protected boolean pressed = false;
    protected Drawable background;
    protected ViewGroup.LayoutParams layoutParams;
    protected OnClickListener onClickListener;
    protected OnTouchListener onTouchListener;

    public View(Context context) {
        this.context = context;
    }

    public Context getContext() { return context; }
    public Resources getResources() { return context.getResources(); }

    public void setParent(ViewParent parent) { this.parent = parent; }
    public ViewParent getParent() { return parent; }

    public void setId(int id) { this.id = id; }
    public int getId() { return id; }

    public void setTag(Object tag) { this.tag = tag; }
    public Object getTag() { return tag; }

    public void setVisibility(int visibility) {
        if (this.visibility != visibility) {
            this.visibility = visibility;
            requestLayout();
        }
    }
    public int getVisibility() { return visibility; }

    public void setEnabled(boolean enabled) { this.enabled = enabled; invalidate(); }
    public boolean isEnabled() { return enabled; }
    public void setClickable(boolean clickable) { this.clickable = clickable; }
    public boolean isClickable() { return clickable || onClickListener != null; }
    public boolean isPressed() { return pressed; }

    public void setAlpha(float alpha) { this.alpha = Math.max(0f, Math.min(1f, alpha)); invalidate(); }
    public float getAlpha() { return alpha; }

    public void setPadding(int left, int top, int right, int bottom) {
        this.paddingLeft = left;
        this.paddingTop = top;
        this.paddingRight = right;
        this.paddingBottom = bottom;
        requestLayout();
    }

    public int getPaddingLeft() { return paddingLeft; }
    public int getPaddingTop() { return paddingTop; }
    public int getPaddingRight() { return paddingRight; }
    public int getPaddingBottom() { return paddingBottom; }

    public void setMinimumWidth(int minWidth) { this.minWidth = minWidth; }
    public void setMinimumHeight(int minHeight) { this.minHeight = minHeight; }

    public void setBackgroundColor(int color) {
        setBackground(new ColorDrawable(color));
    }

    public void setBackground(Drawable background) {
        this.background = background;
        invalidate();
    }

    public void setBackgroundDrawable(Drawable background) {
        setBackground(background);
    }

    public Drawable getBackground() { return background; }

    public void setLayoutParams(ViewGroup.LayoutParams params) {
        this.layoutParams = params;
        requestLayout();
    }
    public ViewGroup.LayoutParams getLayoutParams() { return layoutParams; }

    public void setOnClickListener(OnClickListener l) {
        this.onClickListener = l;
        this.clickable = (l != null);
    }

    public void setOnTouchListener(OnTouchListener l) {
        this.onTouchListener = l;
    }

    public boolean performClick() {
        if (onClickListener != null && enabled) {
            onClickListener.onClick(this);
            return true;
        }
        return false;
    }

    public final int getLeft() { return left; }
    public final int getTop() { return top; }
    public final int getRight() { return right; }
    public final int getBottom() { return bottom; }
    public final int getWidth() { return Math.max(0, right - left); }
    public final int getHeight() { return Math.max(0, bottom - top); }
    public final int getMeasuredWidth() { return measuredWidth; }
    public final int getMeasuredHeight() { return measuredHeight; }

    protected final void setMeasuredDimension(int measuredWidth, int measuredHeight) {
        this.measuredWidth = Math.max(minWidth, measuredWidth);
        this.measuredHeight = Math.max(minHeight, measuredHeight);
    }

    public final void measure(int widthMeasureSpec, int heightMeasureSpec) {
        onMeasure(widthMeasureSpec, heightMeasureSpec);
    }

    protected void onMeasure(int widthMeasureSpec, int heightMeasureSpec) {
        setMeasuredDimension(
            MeasureSpec.getDefaultSize(minWidth + paddingLeft + paddingRight, widthMeasureSpec),
            MeasureSpec.getDefaultSize(minHeight + paddingTop + paddingBottom, heightMeasureSpec)
        );
    }

    public final void layout(int l, int t, int r, int b) {
        this.left = l;
        this.top = t;
        this.right = r;
        this.bottom = b;
        onLayout(true, l, t, r, b);
    }

    protected void onLayout(boolean changed, int left, int top, int right, int bottom) {}

    public void draw(Canvas canvas) {
        if (visibility != VISIBLE) return;
        int w = getWidth();
        int h = getHeight();
        if (w <= 0 || h <= 0) return;

        if (background != null) {
            background.setBounds(0, 0, w, h);
            background.draw(canvas);
        }
        onDraw(canvas);
        dispatchDraw(canvas);
    }

    protected void onDraw(Canvas canvas) {}
    protected void dispatchDraw(Canvas canvas) {}

    public boolean dispatchTouchEvent(MotionEvent event) {
        if (visibility != VISIBLE || !enabled) return false;
        if (onTouchListener != null && onTouchListener.onTouch(this, event)) {
            return true;
        }
        return onTouchEvent(event);
    }

    public boolean onTouchEvent(MotionEvent event) {
        if (!isClickable()) return false;
        int action = event.getActionMasked();
        if (action == MotionEvent.ACTION_DOWN) {
            pressed = true;
            invalidate();
            return true;
        } else if (action == MotionEvent.ACTION_MOVE) {
            float x = event.getX();
            float y = event.getY();
            boolean inside = x >= 0 && x < getWidth() && y >= 0 && y < getHeight();
            if (pressed != inside) {
                pressed = inside;
                invalidate();
            }
            return true;
        } else if (action == MotionEvent.ACTION_UP) {
            boolean wasPressed = pressed;
            pressed = false;
            invalidate();
            if (wasPressed) {
                performClick();
            }
            return true;
        } else if (action == MotionEvent.ACTION_CANCEL) {
            pressed = false;
            invalidate();
            return true;
        }
        return false;
    }

    public <T extends View> T findViewById(int id) {
        if (id == NO_ID) return null;
        if (this.id == id) {
            @SuppressWarnings("unchecked")
            T self = (T) this;
            return self;
        }
        return null;
    }

    public void invalidate() {
        if (parent != null) parent.invalidate();
    }

    public void requestLayout() {
        if (parent != null) parent.requestLayout();
    }

    public boolean post(Runnable action) {
        return new Handler(Looper.getMainLooper()).post(action);
    }

    public boolean postDelayed(Runnable action, long delayMillis) {
        return new Handler(Looper.getMainLooper()).postDelayed(action, delayMillis);
    }

    public void scrollTo(int x, int y) {
        this.scrollX = x;
        this.scrollY = y;
        invalidate();
    }

    public void scrollBy(int dx, int dy) {
        scrollTo(Math.round(scrollX + dx), Math.round(scrollY + dy));
    }

    public int getScrollX() { return Math.round(scrollX); }
    public int getScrollY() { return Math.round(scrollY); }
}
