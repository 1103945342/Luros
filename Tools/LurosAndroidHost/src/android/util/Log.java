package android.util;

import java.text.SimpleDateFormat;
import java.util.Date;

public final class Log {
    private static final SimpleDateFormat FMT = new SimpleDateFormat("HH:mm:ss.SSS");
    private Log() {}

    public static int v(String tag, String msg) { return print("V", tag, msg, null); }
    public static int d(String tag, String msg) { return print("D", tag, msg, null); }
    public static int i(String tag, String msg) { return print("I", tag, msg, null); }
    public static int w(String tag, String msg) { return print("W", tag, msg, null); }
    public static int e(String tag, String msg) { return print("E", tag, msg, null); }
    public static int w(String tag, String msg, Throwable tr) { return print("W", tag, msg, tr); }
    public static int e(String tag, String msg, Throwable tr) { return print("E", tag, msg, tr); }

    private static synchronized int print(String level, String tag, String msg, Throwable tr) {
        String ts = FMT.format(new Date());
        String line = ts + " " + level + "/" + (tag == null ? "Android" : tag) + ": " + msg;
        System.out.println(line);
        if (tr != null) {
            tr.printStackTrace(System.out);
        }
        System.out.flush();
        return line.length();
    }
}
