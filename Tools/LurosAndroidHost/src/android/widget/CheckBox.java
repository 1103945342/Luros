package android.widget;

import android.content.Context;

public class CheckBox extends Button {
    private boolean checked;

    public CheckBox(Context context) {
        super(context);
        setOnClickListener(v -> toggle());
    }

    public void setChecked(boolean checked) { this.checked = checked; invalidate(); }
    public boolean isChecked() { return checked; }
    public void toggle() { setChecked(!checked); }
}
