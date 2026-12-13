package android.content;

public final class Context {
    public Context getApplicationContext() { return this; }
    public ClassLoader getClassLoader() { return Context.class.getClassLoader(); }
}
