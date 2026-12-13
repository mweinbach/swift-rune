#if defined(__ANDROID__)
#include "CRuneAndroid.h"
#include "AndroidJava.h"
#include <android/native_activity.h>

static jobject object_property(JNIEnv *env, jobject object, const char *name, const char *signature) {
    if (!object) return NULL;
    jclass type = (*env)->GetObjectClass(env, object);
    if (rune_java_failed(env) || !type) return NULL;
    jmethodID method = (*env)->GetMethodID(env, type, name, signature);
    if (rune_java_failed(env) || !method) return NULL;
    jobject result = (*env)->CallObjectMethod(env, object, method);
    return rune_java_failed(env) ? NULL : result;
}

static jstring application_tags(JNIEnv *env, jobject context) {
    // The locale service is optional before API 33. No API 33 class is
    // resolved on earlier versions of Android.
    jclass type = (*env)->GetObjectClass(env, context);
    if (rune_java_failed(env) || !type) return NULL;
    jmethodID service = (*env)->GetMethodID(env, type, "getSystemService",
                                            "(Ljava/lang/String;)Ljava/lang/Object;");
    if (rune_java_failed(env) || !service) return NULL;
    jstring locale = (*env)->NewStringUTF(env, "locale");
    if (rune_java_failed(env) || !locale) return NULL;
    jobject manager = (*env)->CallObjectMethod(env, context, service, locale);
    if (rune_java_failed(env) || !manager) return NULL;
    jobject list = object_property(env, manager, "getApplicationLocales", "()Landroid/os/LocaleList;");
    return object_property(env, list, "toLanguageTags", "()Ljava/lang/String;");
}

static jstring configuration_tags(JNIEnv *env, jobject context) {
    jobject resources = object_property(env, context, "getResources", "()Landroid/content/res/Resources;");
    jobject config = object_property(env, resources, "getConfiguration", "()Landroid/content/res/Configuration;");
    if (!config) return NULL;
    jobject list = object_property(env, config, "getLocales", "()Landroid/os/LocaleList;");
    if (list) return object_property(env, list, "toLanguageTags", "()Ljava/lang/String;");

    // Android 21–23 offers a single Locale.
    jclass type = (*env)->GetObjectClass(env, config);
    if (rune_java_failed(env) || !type) return NULL;
    jfieldID field = (*env)->GetFieldID(env, type, "locale", "Ljava/util/Locale;");
    if (rune_java_failed(env) || !field) return NULL;
    jobject single = (*env)->GetObjectField(env, config, field);
    if (rune_java_failed(env)) return NULL;
    return object_property(env, single, "toLanguageTag", "()Ljava/lang/String;");
}

int32_t rune_android_read_hour_cycle(void *context) {
    ANativeActivity *host = context;
    if (!host || !host->clazz) return 0;
    int attached = 0;
    JNIEnv *env = rune_java_enter(host->vm, &attached);
    if (!env) return 0;
    int32_t cycle = 0;
    jclass type = (*env)->FindClass(env, "android/text/format/DateFormat");
    if (!rune_java_failed(env) && type) {
        jmethodID method = (*env)->GetStaticMethodID(env, type, "is24HourFormat", "(Landroid/content/Context;)Z");
        if (!rune_java_failed(env) && method) {
            jboolean is24 = (*env)->CallStaticBooleanMethod(env, type, method, host->clazz);
            if (!rune_java_failed(env)) cycle = is24 ? 24 : 12;
        }
    }
    rune_java_exit(host->vm, env, attached);
    return cycle;
}

void rune_android_read_languages(void *context, void *result, RuneAndroidLanguagesReply reply) {
    ANativeActivity *host = context;
    if (!host || !host->clazz || !reply) return;
    int attached = 0;
    JNIEnv *env = rune_java_enter(host->vm, &attached);
    if (!env) return;

    jstring app = application_tags(env, host->clazz);
    jstring system = configuration_tags(env, host->clazz);
    const char *app_tags = app ? (*env)->GetStringUTFChars(env, app, NULL) : NULL;
    rune_java_failed(env);
    const char *system_tags = system ? (*env)->GetStringUTFChars(env, system, NULL) : NULL;
    rune_java_failed(env);
    // BCP 47 tags are ASCII. Their JNI modified UTF-8 is ordinary UTF-8.
    if (app_tags || system_tags) reply(result, app_tags ? app_tags : "", system_tags ? system_tags : "");
    if (app_tags) (*env)->ReleaseStringUTFChars(env, app, app_tags);
    if (system_tags) (*env)->ReleaseStringUTFChars(env, system, system_tags);
    rune_java_exit(host->vm, env, attached);
}
#endif
