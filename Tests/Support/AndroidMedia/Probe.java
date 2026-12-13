import android.content.Context;

public final class Probe {
    private static native void drive(Context context);
    public static void main(String[] args) {
        System.load(args[0]);
        drive(new Context());
    }
}
