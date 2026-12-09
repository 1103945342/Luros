package android.content;

import android.content.res.Resources;
import android.os.Looper;
import java.io.File;

public class ContextWrapper extends Context {
    protected Context base;

    public ContextWrapper(Context base) {
        this.base = base;
    }

    protected void attachBaseContext(Context base) {
        this.base = base;
    }

    public Context getBaseContext() { return base; }

    @Override public Resources getResources() { return base.getResources(); }
    @Override public String getPackageName() { return base.getPackageName(); }
    @Override public Context getApplicationContext() { return base.getApplicationContext(); }
    @Override public Looper getMainLooper() { return base.getMainLooper(); }
    @Override public File getFilesDir() { return base.getFilesDir(); }
    @Override public File getCacheDir() { return base.getCacheDir(); }
    @Override public SharedPreferences getSharedPreferences(String name, int mode) {
        return base.getSharedPreferences(name, mode);
    }
    @Override public void startActivity(Intent intent) { base.startActivity(intent); }
    @Override public Object getSystemService(String name) { return base.getSystemService(name); }
}
