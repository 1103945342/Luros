package android.content.res;

import android.util.DisplayMetrics;
import java.util.HashMap;
import java.util.Map;

public class Resources {
    private final DisplayMetrics metrics = new DisplayMetrics();
    private final Configuration configuration = new Configuration();
    private final Map<Integer, String> strings = new HashMap<>();
    private final Map<Integer, Integer> colors = new HashMap<>();

    public DisplayMetrics getDisplayMetrics() { return metrics; }
    public Configuration getConfiguration() { return configuration; }

    public void putStringResource(int id, String value) {
        if (value != null) strings.put(id, value);
    }

    public void putColorResource(int id, int argb) {
        colors.put(id, argb);
    }

    public String getString(int id) {
        String s = strings.get(id);
        return s != null ? s : ("@string/0x" + Integer.toHexString(id));
    }

    public String getString(int id, Object... formatArgs) {
        String s = getString(id);
        try {
            return String.format(s, formatArgs);
        } catch (Throwable ignored) {
            return s;
        }
    }

    public CharSequence getText(int id) {
        return getString(id);
    }

    public int getColor(int id) {
        Integer c = colors.get(id);
        return c != null ? c : 0xFFFFFFFF;
    }

    public float getDimension(int id) { return 0f; }
}
