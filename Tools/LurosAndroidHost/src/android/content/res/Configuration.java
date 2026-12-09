package android.content.res;

import android.util.DisplayMetrics;
import java.util.Locale;

public class Configuration {
    public int orientation = 1; // ORIENTATION_PORTRAIT
    public Locale locale = Locale.getDefault();
    public float fontScale = 1.0f;

    public static final int ORIENTATION_PORTRAIT = 1;
    public static final int ORIENTATION_LANDSCAPE = 2;
}
