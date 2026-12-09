package android.os;

import java.util.PriorityQueue;
import java.util.concurrent.atomic.AtomicLong;

public final class Looper {
    private static final Looper MAIN_LOOPER = new Looper();
    private static final ThreadLocal<Looper> THREAD_LOOPER = new ThreadLocal<>();

    static final class ScheduledTask implements Comparable<ScheduledTask> {
        final long whenMs;
        final long seq;
        final Runnable runnable;
        final Object token;

        ScheduledTask(long whenMs, long seq, Runnable runnable, Object token) {
            this.whenMs = whenMs;
            this.seq = seq;
            this.runnable = runnable;
            this.token = token;
        }

        @Override
        public int compareTo(ScheduledTask o) {
            int cmp = Long.compare(this.whenMs, o.whenMs);
            return cmp != 0 ? cmp : Long.compare(this.seq, o.seq);
        }
    }

    private final PriorityQueue<ScheduledTask> queue = new PriorityQueue<>();
    private final AtomicLong seqGen = new AtomicLong();
    private volatile Thread thread;

    private Looper() {}

    public static Looper getMainLooper() {
        return MAIN_LOOPER;
    }

    public static Looper myLooper() {
        Looper l = THREAD_LOOPER.get();
        return l != null ? l : MAIN_LOOPER;
    }

    public static void prepare() {
        if (THREAD_LOOPER.get() == null) {
            Looper l = new Looper();
            l.thread = Thread.currentThread();
            THREAD_LOOPER.set(l);
        }
    }

    public static void prepareMainLooper() {
        MAIN_LOOPER.thread = Thread.currentThread();
        THREAD_LOOPER.set(MAIN_LOOPER);
    }

    public Thread getThread() {
        return thread != null ? thread : Thread.currentThread();
    }

    public synchronized void enqueue(Runnable r, long delayMs, Object token) {
        if (r == null) return;
        long when = SystemClock.uptimeMillis() + Math.max(0L, delayMs);
        queue.add(new ScheduledTask(when, seqGen.incrementAndGet(), r, token));
        notifyAll();
    }

    public synchronized void removeCallbacks(Runnable r, Object token) {
        queue.removeIf(t -> (r == null || t.runnable == r) && (token == null || t.token == token));
    }

    public void drainDue() {
        while (true) {
            Runnable next;
            synchronized (this) {
                ScheduledTask head = queue.peek();
                if (head == null || head.whenMs > SystemClock.uptimeMillis()) {
                    return;
                }
                queue.poll();
                next = head.runnable;
            }
            try {
                next.run();
            } catch (Throwable t) {
                t.printStackTrace();
            }
        }
    }
}
