package android.graphics.drawable;

import android.graphics.Canvas;
import android.graphics.Rect;

public abstract class Drawable {
    protected final Rect bounds = new Rect();

    public void setBounds(int left, int top, int right, int bottom) {
        bounds.set(left, top, right, bottom);
    }

    public void setBounds(Rect bounds) {
        if (bounds != null) this.bounds.set(bounds.left, bounds.top, bounds.right, bounds.bottom);
    }

    public Rect getBounds() { return bounds; }
    public abstract void draw(Canvas canvas);
}
