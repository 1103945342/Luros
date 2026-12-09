package android.os;

public class Build {
    public static final String MODEL = "Luros Android 15 (iPhone A16)";
    public static final String MANUFACTURER = "Luros";
    public static final String BRAND = "Luros";
    public static final String DEVICE = "luros_arm64";
    public static final String HARDWARE = "apple_a16";
    public static final String BOARD = "arm64";
    public static final String ABIS[] = new String[] { "arm64-v8a" };
    public static final String[] SUPPORTED_ABIS = new String[] { "arm64-v8a" };
    public static final String[] SUPPORTED_64_BIT_ABIS = new String[] { "arm64-v8a" };

    public static class VERSION {
        public static final int SDK_INT = 35;
        public static final String RELEASE = "15";
        public static final String CODENAME = "REL";
    }

    public static class VERSION_CODES {
        public static final int N = 24;
        public static final int O = 26;
        public static final int P = 28;
        public static final int Q = 29;
        public static final int R = 30;
        public static final int S = 31;
        public static final int TIRAMISU = 33;
        public static final int UPSIDE_DOWN_CAKE = 34;
        public static final int VANILLA_ICE_CREAM = 35;
    }
}
