package android.view;

public class MotionEvent {
    public static final int ACTION_DOWN = 0;
    public static final int ACTION_UP = 1;
    public static final int ACTION_MOVE = 2;
    public static final int ACTION_CANCEL = 3;

    private final int action;
    private float x;
    private float y;
    private final long eventTime;

    public MotionEvent(int action, float x, float y, long eventTime) {
        this.action = action;
        this.x = x;
        this.y = y;
        this.eventTime = eventTime;
    }

    public int getAction() { return action; }
    public int getActionMasked() { return action & 0xff; }
    public float getX() { return x; }
    public float getY() { return y; }
    public void offsetLocation(float dx, float dy) {
        this.x += dx;
        this.y += dy;
    }
    public MotionEvent copyOffset(float dx, float dy) {
        return new MotionEvent(action, x + dx, y + dy, eventTime);
    }
    public long getEventTime() { return eventTime; }
}
