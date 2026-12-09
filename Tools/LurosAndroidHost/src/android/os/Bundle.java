package android.os;

import java.util.HashMap;
import java.util.Map;
import java.util.Set;

public class Bundle {
    public static final Bundle EMPTY = new Bundle();
    private final Map<String, Object> map = new HashMap<>();

    public Bundle() {}

    public Bundle(Bundle b) {
        if (b != null) map.putAll(b.map);
    }

    public boolean isEmpty() { return map.isEmpty(); }
    public boolean containsKey(String key) { return map.containsKey(key); }
    public Set<String> keySet() { return map.keySet(); }
    public void remove(String key) { map.remove(key); }
    public void clear() { map.clear(); }

    public void putString(String key, String value) { map.put(key, value); }
    public String getString(String key) { return getString(key, null); }
    public String getString(String key, String def) {
        Object v = map.get(key);
        return v instanceof String ? (String) v : def;
    }

    public void putInt(String key, int value) { map.put(key, value); }
    public int getInt(String key) { return getInt(key, 0); }
    public int getInt(String key, int def) {
        Object v = map.get(key);
        return v instanceof Number ? ((Number) v).intValue() : def;
    }

    public void putLong(String key, long value) { map.put(key, value); }
    public long getLong(String key) { return getLong(key, 0L); }
    public long getLong(String key, long def) {
        Object v = map.get(key);
        return v instanceof Number ? ((Number) v).longValue() : def;
    }

    public void putBoolean(String key, boolean value) { map.put(key, value); }
    public boolean getBoolean(String key) { return getBoolean(key, false); }
    public boolean getBoolean(String key, boolean def) {
        Object v = map.get(key);
        return v instanceof Boolean ? (Boolean) v : def;
    }

    public void putFloat(String key, float value) { map.put(key, value); }
    public float getFloat(String key) { return getFloat(key, 0f); }
    public float getFloat(String key, float def) {
        Object v = map.get(key);
        return v instanceof Number ? ((Number) v).floatValue() : def;
    }

    public void putDouble(String key, double value) { map.put(key, value); }
    public double getDouble(String key) { return getDouble(key, 0.0); }
    public double getDouble(String key, double def) {
        Object v = map.get(key);
        return v instanceof Number ? ((Number) v).doubleValue() : def;
    }

    public void putAll(Bundle bundle) {
        if (bundle != null) map.putAll(bundle.map);
    }
}
