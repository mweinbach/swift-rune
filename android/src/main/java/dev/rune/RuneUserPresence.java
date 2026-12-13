package dev.rune;

import android.annotation.TargetApi;
import android.app.Activity;
import android.app.KeyguardManager;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.hardware.biometrics.BiometricManager;
import android.hardware.biometrics.BiometricPrompt;
import android.os.Build;
import android.os.CancellationSignal;
import android.os.Handler;
import android.os.Looper;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.Executor;
import org.json.JSONException;
import org.json.JSONObject;

/** Activity-owned system prompts. All requests and completions use the main looper. */
final class RuneUserPresence {
    private static final int REQUEST_CODE = 0x5256;
    private static final int OK = 0, UNAVAILABLE = 1, NOT_ENROLLED = 2, CANCELLED = 3, FAILED = 5;
    private final RuneActivity activity;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Executor executor = command -> main.post(command);
    private long promptID;
    private long credentialID;
    private CancellationSignal signal;

    RuneUserPresence(RuneActivity activity) { this.activity = activity; }

    void launch(long id, byte[] options) {
        cancelBiometric();
        try {
            JSONObject json = new JSONObject(new String(options, StandardCharsets.UTF_8));
            String reason = json.getString("reason");
            boolean credentials = json.getBoolean("allowDeviceCredential");
            String cancel = json.optString("cancel", activity.getString(android.R.string.cancel));
            int sdk = Build.VERSION.SDK_INT;
            if (sdk >= 29 || (sdk == 28 && !credentials)) {
                promptID = id;
                signal = new CancellationSignal();
                Api28.launch(this, id, reason, cancel, credentials);
            } else if (sdk >= 26 && credentials) {
                launchKeyguard(id, reason);
            } else {
                deliver(id, UNAVAILABLE, null, null);
            }
        } catch (JSONException | RuntimeException error) {
            if (id == promptID) claim(id);
            if (id == credentialID) credentialID = 0;
            deliver(id, FAILED, error.getMessage(), null);
        }
    }

    @SuppressWarnings("deprecation")
    private void launchKeyguard(long id, String reason) {
        KeyguardManager manager = activity.getSystemService(KeyguardManager.class);
        if (manager == null || credentialID != 0) {
            deliver(id, UNAVAILABLE, null, null);
            return;
        }
        if (!manager.isDeviceSecure()) {
            deliver(id, NOT_ENROLLED, null, null);
            return;
        }
        Intent intent = manager.createConfirmDeviceCredentialIntent(reason, null);
        if (intent == null) {
            deliver(id, NOT_ENROLLED, null, null);
            return;
        }
        credentialID = id;
        try {
            activity.startActivityForResult(intent, REQUEST_CODE);
        } catch (ActivityNotFoundException error) {
            credentialID = 0;
            deliver(id, UNAVAILABLE, null, null);
        }
    }

    boolean onActivityResult(int request, int result) {
        if (request != REQUEST_CODE || credentialID == 0) return false;
        long id = credentialID;
        credentialID = 0;
        deliver(id, result == Activity.RESULT_OK ? OK : CANCELLED, null, null);
        return true;
    }

    // A Keyguard intent itself pauses this Activity, so keep it until its result arrives.
    void onPause() { cancelBiometric(); }

    long pendingCredential() { return credentialID; }
    void restoreCredential(long id) { credentialID = id; }
    void detachForConfigChange() {
        cancelBiometric();
        credentialID = 0;
    }

    void onDestroy() {
        cancelBiometric();
        if (credentialID != 0) deliver(credentialID, CANCELLED, null, null);
        credentialID = 0;
    }

    private void cancelBiometric() {
        long id = promptID;
        CancellationSignal previous = signal;
        if (!claim(id)) return;
        previous.cancel();
        deliver(id, CANCELLED, null, null);
    }

    private boolean claim(long id) {
        if (id == 0 || promptID != id || signal == null) return false;
        promptID = 0;
        signal = null;
        return true;
    }

    private void deliver(long id, int status, String message, Integer code) {
        // Queue even immediate failures to avoid reentering Swift from the frame that opened the prompt.
        main.post(() -> {
            try {
                JSONObject result = new JSONObject()
                    .put("requestID", Long.toUnsignedString(id)).put("status", status)
                    .put("message", message).put("biometricErrorCode", code);
                activity.runeAction("presence", -1, result);
            } catch (JSONException impossible) {
                throw new AssertionError(impossible);
            }
        });
    }

    // Keep newer platform classes out of the verifier on API 26 and 27.
    @TargetApi(28)
    private static final class Api28 {
        static void launch(RuneUserPresence host, long id, String reason, String cancel, boolean credentials) {
            BiometricPrompt.Builder builder = new BiometricPrompt.Builder(host.activity).setTitle(reason);
            if (Build.VERSION.SDK_INT >= 30) Api30.configure(builder, credentials);
            else if (Build.VERSION.SDK_INT >= 29) Api29.configure(builder, credentials);
            if (!credentials) {
                builder.setNegativeButton(cancel, host.executor, (dialog, which) -> {
                    if (host.claim(id)) host.deliver(id, CANCELLED, null, null);
                });
            }
            builder.build().authenticate(host.signal, host.executor, new BiometricPrompt.AuthenticationCallback() {
                @Override public void onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult result) {
                    if (host.claim(id)) host.deliver(id, OK, null, null);
                }
                @Override public void onAuthenticationError(int code, CharSequence message) {
                    if (host.claim(id)) host.deliver(id, FAILED, message == null ? null : message.toString(), code);
                }
                // A rejected scan is retriable. The system owns the prompt until a terminal callback.
                @Override public void onAuthenticationFailed() {}
            });
        }
    }

    @TargetApi(29)
    private static final class Api29 {
        @SuppressWarnings("deprecation")
        static void configure(BiometricPrompt.Builder builder, boolean credentials) {
            builder.setDeviceCredentialAllowed(credentials);
        }
    }

    @TargetApi(30)
    private static final class Api30 {
        static void configure(BiometricPrompt.Builder builder, boolean credentials) {
            int policy = BiometricManager.Authenticators.BIOMETRIC_STRONG;
            if (credentials) policy |= BiometricManager.Authenticators.DEVICE_CREDENTIAL;
            builder.setAllowedAuthenticators(policy);
        }
    }
}
