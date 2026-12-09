package android.widget;

import android.content.Context;
import android.os.SystemClock;
import android.util.Log;

public class Toast {
    public static final int LENGTH_SHORT = 0;
    public static final int LENGTH_LONG = 1;

    private static volatile String activeMessage;
    private static volatile long expireAtMs;

    private final CharSequence message;
    private final int duration;

    private Toast(CharSequence message, int duration) {
        this.message = message;
        this.duration = duration;
    }

    public static Toast makeText(Context context, CharSequence text, int duration) {
        return new Toast(text, duration);
    }

    public static Toast makeText(Context context, int resId, int duration) {
        return new Toast(context != null ? context.getString(resId) : String.valueOf(resId), duration);
    }

    public void show() {
        activeMessage = message != null ? message.toString() : "";
        expireAtMs = SystemClock.uptimeMillis() + (duration == LENGTH_LONG ? 3500L : 2000L);
        Log.i("Toast", activeMessage);
    }

    public static String currentActiveMessage() {
        if (activeMessage != null && SystemClock.uptimeMillis() <= expireAtMs) {
            return activeMessage;
        }
        return null;
    }
}
