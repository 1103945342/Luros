package android.content;

import android.content.res.Resources;
import android.os.Looper;
import java.io.File;

public abstract class Context {
    public static final int MODE_PRIVATE = 0;

    public abstract Resources getResources();
    public abstract String getPackageName();
    public abstract Context getApplicationContext();
    public abstract Looper getMainLooper();
    public abstract File getFilesDir();
    public abstract File getCacheDir();
    public abstract SharedPreferences getSharedPreferences(String name, int mode);
    public abstract void startActivity(Intent intent);
    public abstract Object getSystemService(String name);

    public final String getString(int resId) {
        return getResources().getString(resId);
    }

    public final String getString(int resId, Object... formatArgs) {
        return getResources().getString(resId, formatArgs);
    }

    public final CharSequence getText(int resId) {
        return getResources().getText(resId);
    }

    public final int getColor(int id) {
        return getResources().getColor(id);
    }

    public static final String LAYOUT_INFLATER_SERVICE = "layout_inflater";
}
