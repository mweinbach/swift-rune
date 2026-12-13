import java.util.Arrays;

/** Exercise the production optional guest bridge on a checked desktop JVM. */
public final class Probe {
    private static native void drive(Object view, int generation);
    static final class Rich {
        int editors, menus, captures, icons, backs;
        void setImeState(boolean active, boolean restart, int type, int options, String hint,
                boolean off, int l, int t, int r, int b, boolean content) {
            if (active && restart && type == 11 && options == 12 && "emailAddress".equals(hint)
                    && !off && l == 2 && t == 3 && r == 4 && b == 5 && content) editors++;
        }
        void updateSelectionUi(boolean a, float b, float c, float d,
                boolean e, float f, float g, float h, boolean i, float j, float k, float l,
                boolean m, float n, float o, int mask, String[] slots, String learn,
                float left, float top, float right, float bottom) {
            if (a && b == 1 && c == 2 && d == 3 && !e && f == 4 && g == 5 && h == 6
                    && i && j == 7 && k == 8 && l == 9 && !m && n == 10 && o == 11 && mask == 18
                    && Arrays.equals(slots, new String[] {"🌍", "", "foo"}) && "Ajouter".equals(learn)
                    && left == 20 && top == 21 && right == 22 && bottom == 23) menus++;
        }
        void setExcludeFromCapture(boolean value) {
            if (value && captures++ == 0) throw new IllegalStateException("window lost");
        }
        void setPointerIconType(int icon) { if (icon == 1002) icons++; }
        void setBackGestureInterceptEnabled(boolean value) { if (value) backs++; }
        int openDocumentFd(String uri, String mode) {
            return "content://files/🌍".equals(uri) && "r".equals(mode) ? 7 : -1;
        }
        String openUrl(String url) { return url.endsWith("🌍") ? null : "refused"; }
    }
    static final class Legacy {
        int editors, menus;
        void setImeState(boolean active, int type, int options, boolean restart) {
            if (active && type == 11 && options == 12 && restart) editors++;
        }
        void updateSelectionUi(boolean a, float b, float c, float d,
                boolean e, float f, float g, float h, boolean i, float j, float k, float l,
                boolean m, float n, float o, int mask, float left, float top, float right, float bottom) {
            if (b == 1 && !e && mask == 18 && left == 20 && bottom == 23) menus++;
        }
        boolean openUrl(String url) { return url.endsWith("🌍"); }
    }
    public static void main(String[] args) {
        System.load(args[0]);
        Rich rich = new Rich();
        drive(rich, 1);
        assert rich.editors == 512 && rich.menus == 512 && rich.captures == 512;
        assert rich.icons == 512 && rich.backs == 512;
        Legacy legacy = new Legacy();
        drive(legacy, 2);
        assert legacy.editors == 512 && legacy.menus == 512;
        System.out.println("AndroidViewBridge passed 1024 rounds of checked modern and legacy JNI");
    }
}
