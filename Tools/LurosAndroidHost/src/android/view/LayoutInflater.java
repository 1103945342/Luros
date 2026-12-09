package android.view;

import android.content.Context;
import android.widget.LinearLayout;
import android.widget.TextView;

public class LayoutInflater {
    private final Context context;

    private LayoutInflater(Context context) {
        this.context = context;
    }

    public static LayoutInflater from(Context context) {
        return new LayoutInflater(context);
    }

    public View inflate(int resource, ViewGroup root) {
        return inflate(resource, root, root != null);
    }

    public View inflate(int resource, ViewGroup root, boolean attachToRoot) {
        LinearLayout placeholder = new LinearLayout(context);
        placeholder.setOrientation(LinearLayout.VERTICAL);
        placeholder.setGravity(Gravity.CENTER);
        TextView tv = new TextView(context);
        tv.setText("XML Layout 0x" + Integer.toHexString(resource));
        tv.setTextColor(0xFFE2E8F0);
        placeholder.addView(tv);
        if (attachToRoot && root != null) {
            root.addView(placeholder);
        }
        return placeholder;
    }
}
