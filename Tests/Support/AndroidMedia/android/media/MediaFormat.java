package android.media;

public final class MediaFormat {
    public String getString(String key) { return "video/test"; }
    public boolean containsKey(String key) { return true; }
    public long getLong(String key) { return 200_000; }
    public int getInteger(String key) {
        switch (key) {
            case "width": return 4;
            case "height": return 2;
            case "rotation-degrees": return 90;
            case "color-standard": return 6;
            case "color-transfer": return 7;
            default: return 1;
        }
    }
    public void setInteger(String key, int value) {
        assert "rotation-degrees".equals(key) && value == 0;
    }
    public float getFloat(String key) { return 10; }
}
