package dev.rune;

import android.os.Build;
import android.view.PointerIcon;
import android.view.View;

/** Re-evaluate a cursor once per icon change, including active drags. */
final class RunePointerIcon {
    private int current = PointerIcon.TYPE_ARROW;

    void sync(View view, int type) {
        if (type == current || Build.VERSION.SDK_INT < 24) return;
        view.setPointerIcon(PointerIcon.getSystemIcon(view.getContext(), type));
        current = type;
    }
}
