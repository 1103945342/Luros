package android.os;

public class Handler {
    private final Looper looper;

    public Handler() {
        this.looper = Looper.myLooper();
    }

    public Handler(Looper looper) {
        this.looper = looper != null ? looper : Looper.getMainLooper();
    }

    public Looper getLooper() {
        return looper;
    }

    public final boolean post(Runnable r) {
        looper.enqueue(r, 0L, null);
        return true;
    }

    public final boolean postDelayed(Runnable r, long delayMillis) {
        looper.enqueue(r, delayMillis, null);
        return true;
    }

    public final boolean postAtFrontOfQueue(Runnable r) {
        looper.enqueue(r, 0L, null);
        return true;
    }

    public final void removeCallbacks(Runnable r) {
        looper.removeCallbacks(r, null);
    }

    public final void removeCallbacksAndMessages(Object token) {
        looper.removeCallbacks(null, token);
    }
}
