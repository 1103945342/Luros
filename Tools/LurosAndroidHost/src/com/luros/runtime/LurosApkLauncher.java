package com.luros.runtime;

import android.app.Activity;
import android.app.Application;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.res.Resources;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.os.Bundle;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Log;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;
import java.io.BufferedReader;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStreamReader;
import java.net.URL;
import java.net.URLClassLoader;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Deque;
import java.util.Enumeration;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Properties;
import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

/**
 * Loads an Android APK built in Luros (Kotlin/Java bytecode + compiled resources)
 * and renders its Activity View hierarchy at 60 FPS onto Luros's zero-copy
 * shared-memory framebuffer (`display.shm`) with live UDP touch routing.
 */
public final class LurosApkLauncher implements Activity.NavigationHost {
    private static final String TAG = "LurosApkHost";

    private static final class ApkMetadata {
        String packageName = "com.luros.app";
        String appLabel = "Android App";
        String versionName = "1.0";
        String launchActivity = "";
        final List<String> nativeLibs = new ArrayList<>();
        final List<String> dexFiles = new ArrayList<>();
    }

    private static final class HostContext extends Context {
        final String packageName;
        final Resources resources;
        final File filesDir;
        final File cacheDir;
        final File prefsDir;
        Application application;
        Activity.NavigationHost navHost;

        HostContext(String packageName, Resources resources, File dataBase) {
            this.packageName = packageName;
            this.resources = resources;
            this.filesDir = new File(dataBase, "files/" + packageName);
            this.cacheDir = new File(dataBase, "cache/" + packageName);
            this.prefsDir = new File(dataBase, "prefs/" + packageName);
            this.filesDir.mkdirs();
            this.cacheDir.mkdirs();
            this.prefsDir.mkdirs();
        }

        @Override public Resources getResources() { return resources; }
        @Override public String getPackageName() { return packageName; }
        @Override public Context getApplicationContext() { return application != null ? application : this; }
        @Override public Looper getMainLooper() { return Looper.getMainLooper(); }
        @Override public File getFilesDir() { return filesDir; }
        @Override public File getCacheDir() { return cacheDir; }

        @Override
        public SharedPreferences getSharedPreferences(String name, int mode) {
            return new FileSharedPreferences(new File(prefsDir, name + ".properties"));
        }

        @Override
        public void startActivity(Intent intent) {
            if (navHost != null) navHost.startActivity(null, intent);
        }

        @Override
        public Object getSystemService(String name) {
            if (LAYOUT_INFLATER_SERVICE.equals(name)) {
                return android.view.LayoutInflater.from(this);
            }
            return null;
        }
    }

    private static final class FileSharedPreferences implements SharedPreferences {
        private final File file;
        private final Properties props = new Properties();

        FileSharedPreferences(File file) {
            this.file = file;
            if (file.isFile()) {
                try (FileInputStream in = new FileInputStream(file)) {
                    props.load(in);
                } catch (Exception ignored) {
                }
            }
        }

        @Override
        public Map<String, ?> getAll() {
            Map<String, String> out = new HashMap<>();
            for (String k : props.stringPropertyNames()) out.put(k, props.getProperty(k));
            return out;
        }

        @Override public String getString(String key, String defValue) { return props.getProperty(key, defValue); }
        @Override public int getInt(String key, int defValue) {
            try { return Integer.parseInt(props.getProperty(key, String.valueOf(defValue))); }
            catch (Exception e) { return defValue; }
        }
        @Override public long getLong(String key, long defValue) {
            try { return Long.parseLong(props.getProperty(key, String.valueOf(defValue))); }
            catch (Exception e) { return defValue; }
        }
        @Override public float getFloat(String key, float defValue) {
            try { return Float.parseFloat(props.getProperty(key, String.valueOf(defValue))); }
            catch (Exception e) { return defValue; }
        }
        @Override public boolean getBoolean(String key, boolean defValue) {
            String v = props.getProperty(key);
            return v != null ? Boolean.parseBoolean(v) : defValue;
        }
        @Override public boolean contains(String key) { return props.containsKey(key); }

        @Override
        public Editor edit() {
            return new Editor() {
                private final Properties next = (Properties) props.clone();
                @Override public Editor putString(String k, String v) { if (v == null) next.remove(k); else next.setProperty(k, v); return this; }
                @Override public Editor putInt(String k, int v) { next.setProperty(k, String.valueOf(v)); return this; }
                @Override public Editor putLong(String k, long v) { next.setProperty(k, String.valueOf(v)); return this; }
                @Override public Editor putFloat(String k, float v) { next.setProperty(k, String.valueOf(v)); return this; }
                @Override public Editor putBoolean(String k, boolean v) { next.setProperty(k, String.valueOf(v)); return this; }
                @Override public Editor remove(String k) { next.remove(k); return this; }
                @Override public Editor clear() { next.clear(); return this; }
                @Override public boolean commit() {
                    props.clear();
                    props.putAll(next);
                    try (FileOutputStream out = new FileOutputStream(file)) {
                        props.store(out, "Luros SharedPreferences");
                        return true;
                    } catch (Exception e) {
                        return false;
                    }
                }
                @Override public void apply() { commit(); }
            };
        }
    }

    private static final class TouchItem {
        final int type, x, y;
        final long ts;
        TouchItem(int type, int x, int y, long ts) {
            this.type = type; this.x = x; this.y = y; this.ts = ts;
        }
    }

    private final HostContext hostContext;
    private final ApkMetadata meta;
    private final ClassLoader apkClassLoader;
    private final Deque<Activity> activityStack = new ArrayDeque<>();
    private final ConcurrentLinkedQueue<TouchItem> pendingTouches = new ConcurrentLinkedQueue<>();
    private volatile boolean running = true;

    private LurosApkLauncher(HostContext hostContext, ApkMetadata meta, ClassLoader apkClassLoader) {
        this.hostContext = hostContext;
        this.meta = meta;
        this.apkClassLoader = apkClassLoader;
        this.hostContext.navHost = this;
    }

    @Override
    public void startActivity(Activity current, Intent intent) {
        String target = intent != null ? intent.getClassName() : null;
        if (target == null || target.isEmpty()) {
            Log.w(TAG, "startActivity called with empty component");
            return;
        }
        try {
            Activity next = instantiateActivity(target, intent);
            if (current != null) {
                current.performPause();
            }
            activityStack.push(next);
            next.performCreate(null);
            next.performStart();
            next.performResume();
        } catch (Throwable t) {
            Log.e(TAG, "Failed to launch activity " + target, t);
        }
    }

    @Override
    public void finishActivity(Activity current) {
        if (activityStack.size() > 1 && activityStack.peek() == current) {
            Activity popped = activityStack.pop();
            popped.performPause();
            popped.performStop();
            popped.performDestroy();
            if (!activityStack.isEmpty()) {
                activityStack.peek().performResume();
                activityStack.peek().getWindow().markDirty();
            }
        } else {
            Toast.makeText(hostContext, "Root activity requested finish()", Toast.LENGTH_SHORT).show();
        }
    }

    private Activity instantiateActivity(String className, Intent intent) throws Exception {
        Class<?> cls = Class.forName(className, true, apkClassLoader);
        Object obj = cls.getDeclaredConstructor().newInstance();
        if (!(obj instanceof Activity)) {
            throw new IllegalStateException(className + " does not extend android.app.Activity");
        }
        Activity act = (Activity) obj;
        act.attachHostContext(hostContext, hostContext.application, this, intent);
        return act;
    }

    private Activity buildInspectorFallbackActivity(String reason) {
        Activity fallback = new Activity() {
            @Override
            protected void onCreate(Bundle savedInstanceState) {
                super.onCreate(savedInstanceState);
                LinearLayout root = new LinearLayout(this);
                root.setOrientation(LinearLayout.VERTICAL);
                root.setGravity(Gravity.CENTER);
                root.setBackgroundColor(Color.parseColor("#0B1020"));
                root.setPadding(36, 48, 36, 48);

                TextView title = new TextView(this);
                title.setText(meta.appLabel);
                title.setTextSize(28f);
                title.setTypeface(Typeface.DEFAULT_BOLD);
                title.setTextColor(Color.parseColor("#38BDF8"));
                title.setGravity(Gravity.CENTER);
                root.addView(title);

                TextView info = new TextView(this);
                info.setText(
                    meta.packageName + " · v" + meta.versionName + "\n"
                    + "Activity: " + (meta.launchActivity.isEmpty() ? "(none)" : meta.launchActivity) + "\n"
                    + "DEX: " + meta.dexFiles.size() + " · Native(.so): " + meta.nativeLibs.size() + "\n\n"
                    + reason
                );
                info.setTextSize(14f);
                info.setTextColor(Color.parseColor("#CBD5E1"));
                info.setGravity(Gravity.CENTER);
                info.setPadding(0, 20, 0, 24);
                root.addView(info);

                setContentView(root);
            }
        };
        fallback.attachHostContext(hostContext, hostContext.application, this, new Intent(Intent.ACTION_MAIN));
        return fallback;
    }

    private static ApkMetadata parseApkMetadata(String apkPath, String aapt2Path) {
        ApkMetadata meta = new ApkMetadata();
        if (aapt2Path != null && new File(aapt2Path).canExecute()) {
            try {
                Process p = new ProcessBuilder(aapt2Path, "dump", "badging", apkPath)
                    .redirectErrorStream(true).start();
                try (BufferedReader br = new BufferedReader(new InputStreamReader(p.getInputStream(), StandardCharsets.UTF_8))) {
                    String line;
                    while ((line = br.readLine()) != null) {
                        if (line.startsWith("package:")) {
                            String pkg = extractQuoted(line, "name='");
                            if (pkg != null) meta.packageName = pkg;
                            String ver = extractQuoted(line, "versionName='");
                            if (ver != null) meta.versionName = ver;
                        } else if (line.startsWith("application-label:")) {
                            String lbl = extractQuoted(line, "application-label:'");
                            if (lbl != null) meta.appLabel = lbl;
                        } else if (line.startsWith("launchable-activity:")) {
                            String act = extractQuoted(line, "name='");
                            if (act != null) meta.launchActivity = act;
                        }
                    }
                }
                p.waitFor();
            } catch (Exception e) {
                Log.w(TAG, "aapt2 dump badging failed: " + e.getMessage());
            }
        }
        if (meta.launchActivity.startsWith(".")) {
            meta.launchActivity = meta.packageName + meta.launchActivity;
        }
        try (ZipFile zf = new ZipFile(apkPath)) {
            Enumeration<? extends ZipEntry> en = zf.entries();
            while (en.hasMoreElements()) {
                String n = en.nextElement().getName();
                if (n.endsWith(".dex") && !n.contains("/")) {
                    meta.dexFiles.add(n);
                } else if (n.startsWith("lib/") && n.endsWith(".so")) {
                    meta.nativeLibs.add(n);
                }
            }
        } catch (Exception e) {
            Log.w(TAG, "zip inspect failed: " + e.getMessage());
        }
        return meta;
    }

    private static String extractQuoted(String line, String prefix) {
        int i = line.indexOf(prefix);
        if (i < 0) return null;
        int start = i + prefix.length();
        int end = line.indexOf('\'', start);
        return end > start ? line.substring(start, end) : null;
    }

    private static void loadStringResources(Resources res, String apkPath, String aapt2Path) {
        if (aapt2Path == null || !new File(aapt2Path).canExecute()) return;
        try {
            Process p = new ProcessBuilder(aapt2Path, "dump", "resources", apkPath)
                .redirectErrorStream(true).start();
            Pattern idPat = Pattern.compile("resource\\s+(0x[0-9a-fA-F]+)\\s+string/");
            Pattern strPat = Pattern.compile("\\(.*?\\)\\s+\"(.*)\"");
            int pendingId = 0;
            try (BufferedReader br = new BufferedReader(new InputStreamReader(p.getInputStream(), StandardCharsets.UTF_8))) {
                String line;
                while ((line = br.readLine()) != null) {
                    Matcher mId = idPat.matcher(line);
                    if (mId.find()) {
                        pendingId = (int) Long.parseLong(mId.group(1).substring(2), 16);
                        continue;
                    }
                    if (pendingId != 0) {
                        Matcher mStr = strPat.matcher(line);
                        if (mStr.find()) {
                            res.putStringResource(pendingId, mStr.group(1));
                        }
                        if (!line.trim().isEmpty()) {
                            pendingId = 0;
                        }
                    }
                }
            }
            p.waitFor();
        } catch (Exception e) {
            Log.w(TAG, "aapt2 dump resources skipped: " + e.getMessage());
        }
    }

    public static void main(String[] args) throws Exception {
        Looper.prepareMainLooper();

        String apkPath = null;
        String shmPath = null;
        int inputPort = 15556;
        String aapt2Path = null;
        String classesArg = "";
        String overrideActivity = null;
        int maxFrames = 0;

        for (int i = 0; i < args.length; i++) {
            switch (args[i]) {
                case "--apk": if (i + 1 < args.length) apkPath = args[++i]; break;
                case "--display-shm": if (i + 1 < args.length) shmPath = args[++i]; break;
                case "--input-port": if (i + 1 < args.length) inputPort = Integer.parseInt(args[++i]); break;
                case "--aapt2": if (i + 1 < args.length) aapt2Path = args[++i]; break;
                case "--classes": if (i + 1 < args.length) classesArg = args[++i]; break;
                case "--activity": if (i + 1 < args.length) overrideActivity = args[++i]; break;
                case "--frames": if (i + 1 < args.length) maxFrames = Integer.parseInt(args[++i]); break;
                default: break;
            }
        }

        if (apkPath == null || shmPath == null) {
            System.err.println("Usage: LurosApkLauncher --apk <apk> --display-shm <shm> [--input-port 15556] [--aapt2 <path>] [--classes <paths>] [--frames N]");
            System.exit(2);
        }

        ApkMetadata meta = parseApkMetadata(apkPath, aapt2Path);
        if (overrideActivity != null && !overrideActivity.isEmpty()) {
            meta.launchActivity = overrideActivity;
        }
        Log.i(TAG, "Launching " + meta.packageName + " (" + meta.launchActivity + ")");

        Resources resources = new Resources();
        loadStringResources(resources, apkPath, aapt2Path);

        File dataBase = new File(shmPath).getParentFile();
        if (dataBase == null) dataBase = new File("/tmp/luros-android-data");
        HostContext hostCtx = new HostContext(meta.packageName, resources, dataBase);
        Application app = new Application(hostCtx);
        hostCtx.application = app;
        app.onCreate();

        List<URL> urls = new ArrayList<>();
        if (classesArg != null && !classesArg.isEmpty()) {
            for (String entry : classesArg.split(Pattern.quote(File.pathSeparator))) {
                String trimmed = entry.trim();
                if (!trimmed.isEmpty()) {
                    File f = new File(trimmed);
                    if (f.exists()) urls.add(f.toURI().toURL());
                }
            }
        }
        ClassLoader loader = new URLClassLoader(urls.toArray(new URL[0]), LurosApkLauncher.class.getClassLoader());
        LurosApkLauncher host = new LurosApkLauncher(hostCtx, meta, loader);

        Activity rootActivity;
        if (!meta.launchActivity.isEmpty() && !urls.isEmpty()) {
            try {
                rootActivity = host.instantiateActivity(meta.launchActivity, new Intent(Intent.ACTION_MAIN));
            } catch (Throwable t) {
                Log.w(TAG, "Activity bytecode fallback for " + meta.launchActivity + ": " + t);
                rootActivity = host.buildInspectorFallbackActivity(
                    "Unable to run bytecode directly (" + t.getClass().getSimpleName() + ": " + t.getMessage() + ").\n"
                    + "Install High-VA ART in Settings ▸ Environment ▸ Android for arbitrary third-party DEX/Compose apps."
                );
            }
        } else {
            rootActivity = host.buildInspectorFallbackActivity(
                urls.isEmpty()
                    ? "External APK has compiled classes.dex without local project .class directory.\nBuild an Android project in Luros or install High-VA ART."
                    : "No launchable-activity declared in AndroidManifest.xml."
            );
        }

        host.activityStack.push(rootActivity);
        try {
            rootActivity.performCreate(null);
            rootActivity.performStart();
            rootActivity.performResume();
        } catch (Throwable t) {
            Log.e(TAG, "Activity lifecycle threw; switching to safe fallback", t);
            host.activityStack.clear();
            Activity fb = host.buildInspectorFallbackActivity("Lifecycle error: " + t.getClass().getSimpleName() + " " + t.getMessage());
            host.activityStack.push(fb);
            fb.performCreate(null);
            fb.performStart();
            fb.performResume();
        }

        LurosDisplayBridge bridge = new LurosDisplayBridge(shmPath, inputPort);
        bridge.setTouchListener((type, pid, x, y, ts) -> host.pendingTouches.add(new TouchItem(type, x, y, ts)));

        int[] framePixels = new int[LurosDisplayBridge.WIDTH * LurosDisplayBridge.HEIGHT];
        int framesRendered = 0;
        int lastNonBg = 0;
        long nextTickNs = System.nanoTime();
        final long frameIntervalNs = 16_666_667L;
        String lastToast = null;

        while (host.running) {
            Looper.getMainLooper().drainDue();

            Activity active = host.activityStack.peek();
            if (active == null) break;

            TouchItem touch;
            while ((touch = host.pendingTouches.poll()) != null) {
                int action = MotionEvent.ACTION_MOVE;
                if (touch.type == LurosDisplayBridge.TOUCH_DOWN) action = MotionEvent.ACTION_DOWN;
                else if (touch.type == LurosDisplayBridge.TOUCH_UP) action = MotionEvent.ACTION_UP;
                else if (touch.type == LurosDisplayBridge.TOUCH_CANCEL) action = MotionEvent.ACTION_CANCEL;
                MotionEvent ev = new MotionEvent(action, touch.x, touch.y, SystemClock.uptimeMillis());
                active.getWindow().getDecorView().dispatchTouchEvent(ev);
                active.getWindow().markDirty();
            }

            View decor = active.getWindow().getDecorView();
            boolean needLayout = active.getWindow().consumeLayoutRequested();
            if (needLayout) {
                int wSpec = View.MeasureSpec.makeMeasureSpec(LurosDisplayBridge.WIDTH, View.MeasureSpec.EXACTLY);
                int hSpec = View.MeasureSpec.makeMeasureSpec(LurosDisplayBridge.HEIGHT, View.MeasureSpec.EXACTLY);
                decor.measure(wSpec, hSpec);
                decor.layout(0, 0, LurosDisplayBridge.WIDTH, LurosDisplayBridge.HEIGHT);
            }

            String toastMsg = Toast.currentActiveMessage();
            boolean toastChanged = (toastMsg == null ? lastToast != null : !toastMsg.equals(lastToast));
            lastToast = toastMsg;

            boolean dirty = active.getWindow().consumeDirty() || needLayout || toastChanged || framesRendered == 0;
            if (dirty || maxFrames > 0) {
                Canvas canvas = new Canvas(framePixels, LurosDisplayBridge.WIDTH, LurosDisplayBridge.HEIGHT);
                canvas.drawColor(0xFF0B1020);
                decor.draw(canvas);
                if (toastMsg != null && !toastMsg.isEmpty()) {
                    drawToastBanner(canvas, toastMsg);
                }
                lastNonBg = bridge.present(framePixels, 600);
                framesRendered++;
            }

            if (maxFrames > 0 && framesRendered >= maxFrames) {
                break;
            }

            nextTickNs += frameIntervalNs;
            long sleepNs = nextTickNs - System.nanoTime();
            if (sleepNs > 500_000L) {
                Thread.sleep(sleepNs / 1_000_000L, (int) (sleepNs % 1_000_000L));
            } else if (sleepNs < -frameIntervalNs * 4) {
                nextTickNs = System.nanoTime();
            }
        }

        bridge.close();
        String actName = host.activityStack.isEmpty() ? meta.launchActivity : host.activityStack.peek().getClass().getName();
        System.out.println("LUROS_APK_RENDERED: package=" + meta.packageName
            + " activity=" + actName + " frames=" + framesRendered + " non_bg_pixels=" + lastNonBg);
        System.out.flush();
    }

    private static void drawToastBanner(Canvas canvas, String msg) {
        Paint bg = new Paint(Paint.ANTI_ALIAS_FLAG);
        bg.setColor(0xDD1E293B);
        RectF pill = new RectF(44, LurosDisplayBridge.HEIGHT - 140, LurosDisplayBridge.WIDTH - 44, LurosDisplayBridge.HEIGHT - 86);
        canvas.drawRoundRect(pill, 22f, 22f, bg);

        Paint fg = new Paint(Paint.ANTI_ALIAS_FLAG);
        fg.setColor(0xFFFFFFFF);
        fg.setTextSize(20f);
        fg.setTextAlign(Paint.Align.CENTER);
        canvas.drawText(msg, LurosDisplayBridge.WIDTH / 2f, LurosDisplayBridge.HEIGHT - 106, fg);
    }
}
