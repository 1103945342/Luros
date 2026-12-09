package android.app;

import android.content.Context;
import android.content.ContextWrapper;
import android.content.Intent;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.LayoutInflater;
import android.view.View;
import android.view.Window;

public class Activity extends ContextWrapper {
    public interface NavigationHost {
        void startActivity(Activity current, Intent intent);
        void finishActivity(Activity current);
    }

    private Window window;
    private Intent intent = new Intent(Intent.ACTION_MAIN);
    private CharSequence title = "";
    private NavigationHost navigationHost;
    private Application application;
    private final Handler uiHandler = new Handler(Looper.getMainLooper());
    private boolean finished = false;

    public Activity() {
        super(null);
    }

    public void attachHostContext(Context base, Application app, NavigationHost host, Intent launchIntent) {
        attachBaseContext(base);
        this.application = app;
        this.navigationHost = host;
        if (launchIntent != null) this.intent = launchIntent;
        this.window = new Window(this);
    }

    public final Application getApplication() {
        return application;
    }

    public Window getWindow() {
        if (window == null) window = new Window(this);
        return window;
    }

    public Intent getIntent() { return intent; }
    public void setIntent(Intent newIntent) { this.intent = newIntent; }

    public void setTitle(CharSequence title) { this.title = title; }
    public void setTitle(int titleId) { this.title = getString(titleId); }
    public CharSequence getTitle() { return title; }

    public void setContentView(View view) {
        getWindow().setContentView(view);
    }

    public void setContentView(int layoutResID) {
        View v = LayoutInflater.from(this).inflate(layoutResID, null, false);
        getWindow().setContentView(v);
    }

    public <T extends View> T findViewById(int id) {
        return getWindow().findViewById(id);
    }

    public void runOnUiThread(Runnable action) {
        if (action == null) return;
        uiHandler.post(action);
    }

    @Override
    public void startActivity(Intent intent) {
        if (navigationHost != null) {
            navigationHost.startActivity(this, intent);
        }
    }

    public void finish() {
        finished = true;
        if (navigationHost != null) {
            navigationHost.finishActivity(this);
        }
    }

    public boolean isFinishing() { return finished; }

    protected void onCreate(Bundle savedInstanceState) {}
    protected void onStart() {}
    protected void onResume() {}
    protected void onPause() {}
    protected void onStop() {}
    protected void onDestroy() {}

    public final void performCreate(Bundle savedInstanceState) { onCreate(savedInstanceState); }
    public final void performStart() { onStart(); }
    public final void performResume() { onResume(); }
    public final void performPause() { onPause(); }
    public final void performStop() { onStop(); }
    public final void performDestroy() { onDestroy(); }
}
