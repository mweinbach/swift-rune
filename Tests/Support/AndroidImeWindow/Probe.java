package dev.rune;

import java.util.Objects;

/** Android-independent UTF-16 window regressions. Exercise the production query helper. */
public final class Probe {
    private static boolean boundary(String text, int at) {
        return at == 0 || at == text.length() || !Character.isLowSurrogate(text.charAt(at));
    }

    public static void main(String[] args) {
        int trials = 0;
        for (String s : new String[]{"", "a\uD83D\uDE00b\uD83D\uDE0E", "\uD800\uDC00\uDBFF\uDFFF", "e\u0301\nabc"}) {
            for (int a = 0; a <= s.length(); a++) for (int f = 0; f <= s.length(); f++) {
                assert RuneImeWindow.read(s, a, f, false) == null;
                RuneImeWindow w = RuneImeWindow.read(s, a, f, true);
                assert w.contents().equals(s);
                assert w.start <= w.end && boundary(s, w.start) && boundary(s, w.end);
                if (a == f) assert w.start == w.end;
                if (boundary(s, a) && boundary(s, f))
                    assert w.start == Math.min(a, f) && w.end == Math.max(a, f);
                assert Objects.equals(w.selected(), w.start == w.end ? null : s.substring(w.start, w.end));
                assert w.before(-1) == null && w.after(-1) == null;
                for (int count : new int[]{0, 1, 2, 3, 5, 7, Integer.MAX_VALUE}) {
                    int from = Math.max(0, w.start - count);
                    int to = (int)Math.min((long)s.length(), (long)w.end + count);
                    if (!boundary(s, from)) from++;
                    if (!boundary(s, to)) to--;
                    assert w.before(count).equals(s.substring(from, w.start));
                    assert w.after(count).equals(s.substring(w.end, to));
                    trials++;
                }
            }
        }
        assert RuneImeWindow.read(null, 0, 0, true) == null;
        assert RuneImeWindow.read("", 0, 1, true) == null;
        assert RuneImeWindow.read("ok", -1, 0, true) == null;
        RuneImeWindow.Batch b = new RuneImeWindow.Batch();
        assert !b.end() && b.begin() && b.begin() && b.end() && !b.end() && !b.end();
        assert b.begin() && b.begin();
        b.reset();
        assert !b.end();
        System.out.println("IME window checks passed (" + trials + " queries plus batch and privacy checks)");
    }
}
