package android.widget;

import android.content.Context;
import android.view.ViewGroup;

public class RelativeLayout extends FrameLayout {
    public static final int CENTER_IN_PARENT = 13;
    public static final int ALIGN_PARENT_TOP = 10;
    public static final int ALIGN_PARENT_BOTTOM = 12;

    public static class LayoutParams extends FrameLayout.LayoutParams {
        public LayoutParams(int w, int h) { super(w, h); }
        public void addRule(int verb) {
            if (verb == CENTER_IN_PARENT) this.gravity = android.view.Gravity.CENTER;
            else if (verb == ALIGN_PARENT_BOTTOM) this.gravity = android.view.Gravity.BOTTOM;
        }
    }

    public RelativeLayout(Context context) {
        super(context);
    }

    @Override protected ViewGroup.LayoutParams generateDefaultLayoutParams() {
        return new LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT);
    }
}
