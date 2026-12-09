package android.graphics;

public class Paint {
    public static final int ANTI_ALIAS_FLAG = 0x01;

    public enum Style {
        FILL, STROKE, FILL_AND_STROKE
    }

    public enum Align {
        LEFT, CENTER, RIGHT
    }

    private int color = Color.BLACK;
    private float textSize = 18f;
    private float strokeWidth = 1f;
    private Style style = Style.FILL;
    private Align textAlign = Align.LEFT;
    private Typeface typeface = Typeface.DEFAULT;
    private boolean antiAlias = true;

    public Paint() {}
    public Paint(int flags) {
        this.antiAlias = (flags & ANTI_ALIAS_FLAG) != 0;
    }
    public Paint(Paint src) {
        if (src != null) {
            this.color = src.color;
            this.textSize = src.textSize;
            this.strokeWidth = src.strokeWidth;
            this.style = src.style;
            this.textAlign = src.textAlign;
            this.typeface = src.typeface;
            this.antiAlias = src.antiAlias;
        }
    }

    public void setColor(int color) { this.color = color; }
    public int getColor() { return color; }
    public void setAlpha(int a) { this.color = (this.color & 0x00FFFFFF) | ((a & 0xFF) << 24); }
    public int getAlpha() { return Color.alpha(color); }
    public void setTextSize(float textSize) { this.textSize = Math.max(1f, textSize); }
    public float getTextSize() { return textSize; }
    public void setStrokeWidth(float width) { this.strokeWidth = Math.max(0.5f, width); }
    public float getStrokeWidth() { return strokeWidth; }
    public void setStyle(Style style) { if (style != null) this.style = style; }
    public Style getStyle() { return style; }
    public void setTextAlign(Align align) { if (align != null) this.textAlign = align; }
    public Align getTextAlign() { return textAlign; }
    public void setTypeface(Typeface typeface) { this.typeface = typeface != null ? typeface : Typeface.DEFAULT; }
    public Typeface getTypeface() { return typeface; }
    public void setAntiAlias(boolean aa) { this.antiAlias = aa; }
    public boolean isBoldText() { return typeface != null && typeface.isBold(); }
}
