package android.view;

import android.content.Context;
import android.widget.FrameLayout;

public class Window {
    private final FrameLayout decorView;
    private int statusBarColor = 0xFF000000;
    private int navigationBarColor = 0xFF000000;
    private boolean layoutRequested = true;
    private boolean dirty = true;

    public Window(Context context) {
        this.decorView = new FrameLayout(context) {
            @Override
            public void requestLayout() {
                layoutRequested = true;
                dirty = true;
            }

            @Override
            public void invalidate() {
                dirty = true;
            }
        };
        this.decorView.setBackgroundColor(0xFF0B1020);
    }

    public View getDecorView() { return decorView; }

    public void setContentView(View view) {
        decorView.removeAllViews();
        if (view != null) {
            if (view.getLayoutParams() == null) {
                view.setLayoutParams(new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT
                ));
            }
            decorView.addView(view);
        }
        layoutRequested = true;
        dirty = true;
    }

    public <T extends View> T findViewById(int id) {
        return decorView.findViewById(id);
    }

    public void setStatusBarColor(int color) {
        this.statusBarColor = color;
        this.dirty = true;
    }
    public int getStatusBarColor() { return statusBarColor; }

    public void setNavigationBarColor(int color) {
        this.navigationBarColor = color;
        this.dirty = true;
    }
    public int getNavigationBarColor() { return navigationBarColor; }

    public boolean consumeLayoutRequested() {
        boolean r = layoutRequested;
        layoutRequested = false;
        return r;
    }

    public boolean consumeDirty() {
        boolean d = dirty;
        dirty = false;
        return d;
    }

    public void markDirty() {
        dirty = true;
    }
}
