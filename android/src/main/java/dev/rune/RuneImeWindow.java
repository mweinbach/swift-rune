package dev.rune;

/** UTF-16 queries over the editor's current published window. Never split a surrogate pair. */
final class RuneImeWindow {
    final int start, end;
    private final CharSequence text;

    private RuneImeWindow(CharSequence text, int start, int end) {
        this.text = text;
        this.start = start;
        this.end = end;
    }

    static RuneImeWindow read(CharSequence text, int anchor, int focus, boolean accessible) {
        if (!accessible || text == null || anchor < 0 || focus < 0
                || anchor > text.length() || focus > text.length()) return null;
        int a = Math.min(anchor, focus), b = Math.max(anchor, focus);
        if (splitsPair(text, a)) a--;
        if (splitsPair(text, b)) b = anchor == focus ? a : b + 1;
        return new RuneImeWindow(text, a, b);
    }

    private static boolean splitsPair(CharSequence text, int at) {
        return at > 0 && at < text.length() && Character.isSurrogatePair(text.charAt(at - 1), text.charAt(at));
    }

    String before(int count) {
        if (count < 0) return null;
        int first = Math.max(0, start - count);
        if (splitsPair(text, first)) first++;
        return text.subSequence(first, start).toString();
    }

    String after(int count) {
        if (count < 0) return null;
        int last = end + Math.min(count, text.length() - end);
        if (splitsPair(text, last)) last--;
        return text.subSequence(end, last).toString();
    }

    String selected() { return start == end ? null : text.subSequence(start, end).toString(); }
    String contents() { return text.toString(); }

    static final class Batch {
        private int depth;
        boolean begin() {
            if (depth == Integer.MAX_VALUE) return false;
            depth++;
            return true;
        }
        boolean end() {
            if (depth > 0) depth--;
            return depth > 0;
        }
        void reset() { depth = 0; }
    }
}
