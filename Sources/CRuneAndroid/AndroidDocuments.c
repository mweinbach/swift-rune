#if defined(__ANDROID__)
#include "RuneAndroidSemantics.h"
#include "AndroidJava.h"
#include <pthread.h>
#include <string.h>

// The application ContentResolver outlives the Activity, the picking View
// and any particular rendering thread. Retaining a View here would leak the
// UI and would make document handles unusable after a configuration change.
static pthread_mutex_t document_mutex = PTHREAD_MUTEX_INITIALIZER;
static JavaVM *document_vm;
static jclass document_class;
static jmethodID document_open;

int32_t rune_android_documents_init(void *vm, void *context) {
    if (!vm || !context) return 0;
    pthread_mutex_lock(&document_mutex);
    int ready = document_class != NULL;
    pthread_mutex_unlock(&document_mutex);
    if (ready) return 1;
    int attached = 0;
    JNIEnv *env = rune_java_enter(vm, &attached);
    if (!env) return 0;
    jclass cls = rune_java_class(env, context, "dev.rune.RuneDocumentPicker");
    if (cls) {
        jmethodID install = (*env)->GetStaticMethodID(env, cls, "install", "(Ljava/lang/Object;)Z");
        if (rune_java_failed(env) || !install) goto done;
        jmethodID open = (*env)->GetStaticMethodID(env, cls, "openFd", "([BZ)I");
        if (rune_java_failed(env) || !open) goto done;
        jboolean ok = (*env)->CallStaticBooleanMethod(env, cls, install, context);
        if (rune_java_failed(env) || !ok) goto done;
        pthread_mutex_lock(&document_mutex);
        if (!document_class) {
            document_class = (jclass)(*env)->NewGlobalRef(env, cls);
            if (rune_java_failed(env)) document_class = NULL;
            document_vm = vm;
            document_open = open;
        }
        ready = document_class != NULL;
        pthread_mutex_unlock(&document_mutex);
    }
done:
    rune_java_exit(vm, env, attached);
    return ready;
}

int32_t rune_android_documents_open(const char *uri, const char *mode) {
    if (!uri || !mode || (strcmp(mode, "r") && strcmp(mode, "wt"))) return -1;
    size_t length = strlen(uri);
    if (!length || length > INT32_MAX) return -1;
    pthread_mutex_lock(&document_mutex);
    JavaVM *vm = document_vm;
    jclass cls = document_class;
    jmethodID open = document_open;
    pthread_mutex_unlock(&document_mutex);
    if (!cls) return -1;

    int attached = 0;
    JNIEnv *env = rune_java_enter(vm, &attached);
    if (!env) return -1;
    jbyteArray bytes = rune_java_bytes(env, uri, (int32_t)length);
    jint fd = -1;
    if (bytes) {
        fd = (*env)->CallStaticIntMethod(env, cls, open, bytes, mode[0] == 'w' ? JNI_TRUE : JNI_FALSE);
        if (rune_java_failed(env)) fd = -1;
    }
    rune_java_exit(vm, env, attached);
    return fd;
}
#endif
