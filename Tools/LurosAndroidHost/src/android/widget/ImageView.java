package android.widget;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.drawable.Drawable;
import android.view.View;

public class ImageView extends View {
    private Bitmap bitmap;
    private Drawable drawable;

    public ImageView(Context context) { super(context); }

    public void setImageBitmap(Bitmap bm) {
        this.bitmap = bm;
        this.drawable = null;
        requestLayout();
    }

    public void setImageDrawable(Drawable d) {
        this.drawable = d;
        this.bitmap = null;
        invalidate();
    }

    public void setImageResource(int resId) {
        invalidate();
    }

    @Override
    protected void onDraw(Canvas canvas) {
        if (bitmap != null) {
            canvas.drawBitmap(bitmap, paddingLeft, paddingTop, new Paint());
        } else if (drawable != null) {
            drawable.setBounds(paddingLeft, paddingTop, getWidth() - paddingRight, getHeight() - paddingBottom);
            drawable.draw(canvas);
        }
    }
}
