package android.content;

import android.os.Bundle;

public class Intent {
    public static final String ACTION_MAIN = "android.intent.action.MAIN";
    public static final String ACTION_VIEW = "android.intent.action.VIEW";

    private String action;
    private String className;
    private String packageName;
    private final Bundle extras = new Bundle();

    public Intent() {}
    public Intent(String action) { this.action = action; }
    public Intent(Context packageContext, Class<?> cls) {
        if (packageContext != null) this.packageName = packageContext.getPackageName();
        if (cls != null) this.className = cls.getName();
    }

    public Intent setClassName(String packageName, String className) {
        this.packageName = packageName;
        this.className = className;
        return this;
    }

    public String getAction() { return action; }
    public String getClassName() { return className; }
    public String getPackageName() { return packageName; }

    public Intent putExtra(String name, String value) { extras.putString(name, value); return this; }
    public Intent putExtra(String name, int value) { extras.putInt(name, value); return this; }
    public Intent putExtra(String name, boolean value) { extras.putBoolean(name, value); return this; }
    public Intent putExtra(String name, long value) { extras.putLong(name, value); return this; }
    public Intent putExtra(String name, float value) { extras.putFloat(name, value); return this; }
    public Intent putExtra(String name, Bundle value) { extras.putAll(value); return this; }

    public String getStringExtra(String name) { return extras.getString(name); }
    public int getIntExtra(String name, int def) { return extras.getInt(name, def); }
    public boolean getBooleanExtra(String name, boolean def) { return extras.getBoolean(name, def); }
    public long getLongExtra(String name, long def) { return extras.getLong(name, def); }
    public float getFloatExtra(String name, float def) { return extras.getFloat(name, def); }
    public Bundle getExtras() { return extras; }
}
