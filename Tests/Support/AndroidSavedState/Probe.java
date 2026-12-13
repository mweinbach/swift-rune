package dev.rune;

import java.util.Arrays;

/** Exercises the same staged bytes and synchronous reentrancy gates as the two Android hosts. */
public final class Probe {
    public static void main(String[] args) {
        RuneSavedState state = new RuneSavedState();
        assert "dev.rune.saved_state".equals(RuneSavedState.KEY);
        assert RuneSavedState.LIMIT == 256 * 1024;
        byte[] original = {42, 9, 0};
        state.stage(original);
        original[0] = -1;
        assert Arrays.equals(state.take(), new byte[] {42, 9, 0});
        assert state.take() == null;
        state.stage(original);
        state.clear();
        assert state.take() == null;
        for (byte[] bad : new byte[][] {null, new byte[0], new byte[RuneSavedState.LIMIT + 1]}) {
            state.stage(bad);
            assert state.take() == null;
            assert state.save(() -> state.accept(bad)) == null;
        }
        state.accept(original);
        assert state.save(() -> {}) == null;
        byte[] cap = new byte[RuneSavedState.LIMIT];
        assert Arrays.equals(cap, state.save(() -> {
            assert state.save(() -> { throw new AssertionError(); }) == null;
            state.accept(cap);
        }));
        try {
            state.save(() -> { state.accept(original); throw new IllegalArgumentException(); });
            throw new AssertionError();
        } catch (IllegalArgumentException expected) {}
        assert state.save(() -> {}) == null;
        assert Arrays.equals(state.save(() -> state.accept(original)), original);
    }
}
