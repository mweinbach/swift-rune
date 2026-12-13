package dev.rune;
final class Probe {
    static final class Window { boolean flag; int sets; }
    public static void main(String[] args) {
        RuneCapturePolicy<Window> policy = new RuneCapturePolicy<>(new RuneCapturePolicy.Access<Window>() {
            public boolean secure(Window window) { return window.flag; }
            public void secure(Window window, boolean enabled) { window.flag = enabled; window.sets++; }
        });
        RuneCapturePolicy<Window>.Claim root = policy.new Claim(), overlay = policy.new Claim();
        Window first = new Window(), second = new Window();
        root.apply(first, true);
        overlay.apply(first, true);
        root.apply(first, true);
        if (!first.flag || first.sets != 1) throw new AssertionError();
        root.release();
        if (!first.flag) throw new AssertionError();
        overlay.apply(second, true);
        if (first.flag || !second.flag || first.sets != 2 || second.sets != 1) throw new AssertionError();
        overlay.release();
        overlay.release();
        if (second.flag || second.sets != 2) throw new AssertionError();
        first.flag = true;
        root.apply(first, true);
        root.release();
        if (!first.flag || first.sets != 2) throw new AssertionError("cleared host protection");
        root.apply(first, true);
        first.flag = false;
        root.apply(first, true);
        if (!first.flag || first.sets != 3) throw new AssertionError("lost protection");
        System.out.println("Android window capture claim tests passed");
    }
}
