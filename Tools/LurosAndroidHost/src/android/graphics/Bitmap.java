package android.graphics;

public class Bitmap {
    public enum Config {
        ARGB_8888, RGB_565
    }

    private final int[] pixels;
    private final int width;
    private final int height;

    private Bitmap(int width, int height) {
        this.width = Math.max(1, width);
        this.height = Math.max(1, height);
        this.pixels = new int[this.width * this.height];
    }

    public static Bitmap createBitmap(int width, int height, Config config) {
        return new Bitmap(width, height);
    }

    public int[] getPixelsArray() { return pixels; }
    public int getWidth() { return width; }
    public int getHeight() { return height; }

    public void eraseColor(int c) {
        java.util.Arrays.fill(pixels, c);
    }
}
