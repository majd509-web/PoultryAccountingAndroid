package com.example.poultryaccounting;

import android.app.Activity;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.provider.Settings;
import android.util.Base64;
import android.webkit.JavascriptInterface;
import android.webkit.ValueCallback;
import android.webkit.WebChromeClient;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Toast;

import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.KeyFactory;
import java.security.Signature;
import java.security.spec.X509EncodedKeySpec;

public class MainActivity extends Activity {
    private static final int CREATE_BACKUP = 4101;
    private static final int OPEN_BACKUP = 4102;
    private static final String LICENSE_URL = "https://fragrant-salad-d012.majd-509.workers.dev";
    private static final String PUBLIC_KEY = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA5OBrmmEVxH+q9Vntxu8DgWt+tF1CzFBTuo+3DeF3+gfLj/W+WLRsywg+XjYKV22rnVPBQ/uhNUFQKrMuZnB7VNbbrPTt32evA3RRNwYlSA2YXQn0IvIc6xT9sf9AovvOy9o/YvKNM+KRoYKmh0Km/cTW61ZxQNennila+0l54mbjPmVALeJMtHfOG05iEjS/NeysnfZiupGDSNosDXGfUIyWmvTLlJQj7wPuf4dVqqbTBTOm3S3xOet8H0XPYVOIFP7j07bsznXrr+Ryo991rTIp1sZxBkvN3Rjk3+z9j8LSsyqIVvSi1/g+CYU+GXuX2361XKwZxlwqMjK42UZruQIDAQAB";
    private static final String PREFS = "poultry_license";
    private static final String TOKEN = "signed_token";
    private static final String LICENSE_ID = "license_id";
    private WebView webView;
    private ValueCallback<Uri[]> fileCallback;
    private String pendingBackup = "{}";
    private String pendingName = "backup.json";

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        webView = new WebView(this);
        setContentView(webView);
        WebSettings settings = webView.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(true);
        settings.setAllowContentAccess(true);
        settings.setSupportZoom(false);
        webView.addJavascriptInterface(new AndroidBridge(), "AndroidBridge");
        webView.setWebViewClient(new WebViewClient());
        webView.setWebChromeClient(new WebChromeClient() {
            @Override public boolean onShowFileChooser(WebView view, ValueCallback<Uri[]> callback, FileChooserParams params) {
                if (fileCallback != null) fileCallback.onReceiveValue(null);
                fileCallback = callback;
                Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT);
                intent.addCategory(Intent.CATEGORY_OPENABLE);
                intent.setType("application/json");
                startActivityForResult(intent, OPEN_BACKUP);
                return true;
            }
        });
        webView.loadUrl("file:///android_asset/index.html");
    }

    private String deviceId() {
        String id = Settings.Secure.getString(getContentResolver(), Settings.Secure.ANDROID_ID);
        return "android-" + (id == null ? "unknown-device" : id);
    }

    private String deviceName() {
        return Build.MANUFACTURER + " " + Build.MODEL;
    }

    private SharedPreferences licensePrefs() {
        return getSharedPreferences(PREFS, MODE_PRIVATE);
    }

    private boolean verifyToken(String token, String expectedDevice) {
        try {
            String[] parts = token.split("\\.");
            if (parts.length != 2) return false;
            byte[] keyBytes = Base64.decode(PUBLIC_KEY, Base64.DEFAULT);
            X509EncodedKeySpec spec = new X509EncodedKeySpec(keyBytes);
            java.security.PublicKey key = KeyFactory.getInstance("RSA").generatePublic(spec);
            Signature verifier = Signature.getInstance("SHA256withRSA");
            verifier.initVerify(key);
            verifier.update(parts[0].getBytes(StandardCharsets.UTF_8));
            byte[] signature = Base64.decode(parts[1], Base64.URL_SAFE | Base64.NO_WRAP | Base64.NO_PADDING);
            if (!verifier.verify(signature)) return false;
            byte[] payloadBytes = Base64.decode(parts[0], Base64.URL_SAFE | Base64.NO_WRAP | Base64.NO_PADDING);
            JSONObject payload = new JSONObject(new String(payloadBytes, StandardCharsets.UTF_8));
            return expectedDevice.equals(payload.optString("deviceId"))
                    && payload.optInt("v") == 1
                    && payload.optString("licenseId").length() > 0;
        } catch (Exception e) {
            return false;
        }
    }

    private JSONObject postJson(String endpoint, JSONObject body) throws Exception {
        HttpURLConnection conn = (HttpURLConnection) new URL(LICENSE_URL + endpoint).openConnection();
        conn.setRequestMethod("POST");
        conn.setConnectTimeout(5000);
        conn.setReadTimeout(7000);
        conn.setDoOutput(true);
        conn.setRequestProperty("Content-Type", "application/json; charset=utf-8");
        try (OutputStream out = conn.getOutputStream()) {
            out.write(body.toString().getBytes(StandardCharsets.UTF_8));
        }
        int status = conn.getResponseCode();
        InputStream stream = status >= 200 && status < 400 ? conn.getInputStream() : conn.getErrorStream();
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        if (stream != null) {
            try (InputStream in = stream) {
                byte[] buffer = new byte[2048];
                int n;
                while ((n = in.read(buffer)) != -1) bytes.write(buffer, 0, n);
            }
        }
        String response = new String(bytes.toByteArray(), StandardCharsets.UTF_8);
        conn.disconnect();
        JSONObject result = new JSONObject(response);
        result.put("_httpStatus", status);
        return result;
    }

    private JSONObject licenseState() {
        JSONObject result = new JSONObject();
        try {
            String token = licensePrefs().getString(TOKEN, "");
            String id = licensePrefs().getString(LICENSE_ID, "");
            String device = deviceId();
            if (token.isEmpty() || id.isEmpty() || !verifyToken(token, device)) {
                result.put("licensed", false);
                return result;
            }
            // Open immediately from the locally verified signed ticket.
            // Check remote revocation in the background so slow/offline networks never block startup.
            checkRemoteStatusAsync(id, device);
            result.put("licensed", true);
        } catch (Exception e) {
            try { result.put("licensed", false); result.put("error", "تعذر التحقق من الترخيص."); } catch (Exception ignored) {}
        }
        return result;
    }

    private void checkRemoteStatusAsync(String licenseId, String device) {
        Thread checker = new Thread(() -> {
            try {
                JSONObject request = new JSONObject();
                request.put("licenseId", licenseId);
                request.put("deviceId", device);
                JSONObject status = postJson("/api/status", request);
                if (!status.optBoolean("ok") || !status.optBoolean("active")) {
                    SharedPreferences prefs = licensePrefs();
                    if (licenseId.equals(prefs.getString(LICENSE_ID, ""))) {
                        prefs.edit().clear().apply();
                        runOnUiThread(() -> {
                            if (webView != null) {
                                webView.evaluateJavascript(
                                    "showLicenseGate('تم إيقاف ترخيص هذا الجهاز. راجع مدير البرنامج.')", null);
                            }
                        });
                    }
                }
            } catch (Exception ignored) {
                // No internet or server timeout: keep the valid signed local ticket.
            }
        }, "license-status-check");
        checker.setDaemon(true);
        checker.start();
    }

    private JSONObject activate(String code) {
        JSONObject result = new JSONObject();
        try {
            JSONObject request = new JSONObject();
            request.put("code", code);
            request.put("deviceId", deviceId());
            request.put("deviceName", deviceName());
            JSONObject response = postJson("/api/activate", request);
            if (!response.optBoolean("ok")) {
                result.put("ok", false);
                result.put("error", response.optString("error", "الكود غير صالح."));
                return result;
            }
            String token = response.optString("token", "");
            if (token.isEmpty() || !verifyToken(token, deviceId())) {
                result.put("ok", false);
                result.put("error", "تعذر التحقق من توقيع الترخيص. راجع إعداد المفتاح العام.");
                return result;
            }
            String[] parts = token.split("\\.");
            byte[] payloadBytes = Base64.decode(parts[0], Base64.URL_SAFE | Base64.NO_WRAP | Base64.NO_PADDING);
            JSONObject payload = new JSONObject(new String(payloadBytes, StandardCharsets.UTF_8));
            licensePrefs().edit().putString(TOKEN, token).putString(LICENSE_ID, payload.getString("licenseId")).apply();
            result.put("ok", true);
        } catch (Exception e) {
            try { result.put("ok", false); result.put("error", "تعذر الاتصال بخادم التفعيل. تحقق من الإنترنت ثم أعد المحاولة."); } catch (Exception ignored) {}
        }
        return result;
    }

    private class AndroidBridge {
        @JavascriptInterface public String getLicenseState() { return licenseState().toString(); }
        @JavascriptInterface public String activateLicense(String code) { return activate(code == null ? "" : code.trim()).toString(); }

        @JavascriptInterface public void saveBackup(String filename, String contents) {
            runOnUiThread(() -> {
                pendingName = filename == null ? "backup.json" : filename;
                pendingBackup = contents == null ? "{}" : contents;
                Intent intent = new Intent(Intent.ACTION_CREATE_DOCUMENT);
                intent.addCategory(Intent.CATEGORY_OPENABLE);
                intent.setType("application/json");
                intent.putExtra(Intent.EXTRA_TITLE, pendingName);
                startActivityForResult(intent, CREATE_BACKUP);
            });
        }
        @JavascriptInterface public void openBackupPicker() {
            runOnUiThread(() -> {
                Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT);
                intent.addCategory(Intent.CATEGORY_OPENABLE);
                intent.setType("application/json");
                startActivityForResult(intent, OPEN_BACKUP);
            });
        }
    }

    @Override protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode == CREATE_BACKUP && resultCode == RESULT_OK && data != null) {
            try (OutputStream out = getContentResolver().openOutputStream(data.getData())) {
                out.write(pendingBackup.getBytes(StandardCharsets.UTF_8));
                Toast.makeText(this, "تم حفظ النسخة الاحتياطية", Toast.LENGTH_LONG).show();
            } catch (Exception e) { Toast.makeText(this, "تعذر حفظ النسخة الاحتياطية", Toast.LENGTH_LONG).show(); }
        }
        if (requestCode == OPEN_BACKUP && fileCallback != null) {
            Uri[] result = resultCode == RESULT_OK && data != null ? new Uri[]{data.getData()} : null;
            fileCallback.onReceiveValue(result);
            fileCallback = null;
        }
    }

    @Override public void onBackPressed() {
        if (webView != null && webView.canGoBack()) webView.goBack(); else super.onBackPressed();
    }
}