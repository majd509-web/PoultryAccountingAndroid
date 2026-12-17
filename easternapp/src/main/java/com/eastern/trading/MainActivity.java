package com.eastern.trading;

import android.app.Activity;
import android.os.Bundle;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import org.json.JSONObject;

public class MainActivity extends Activity {
    private WebView webView;
    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        webView = new WebView(this);
        setContentView(webView);
        WebSettings settings = webView.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setSupportZoom(false);

        final String capturePage = getIntent().getStringExtra("capture_page");
        final String apiUrl = getIntent().getStringExtra("api_url");
        final String apiUsername = getIntent().getStringExtra("api_username");
        final String apiPassword = getIntent().getStringExtra("api_password");

        webView.setWebViewClient(new WebViewClient() {
            @Override public void onPageFinished(WebView view, String url) {
                super.onPageFinished(view, url);
                if (apiUrl != null && apiUsername != null && apiPassword != null) {
                    String js = "window.EasternERP.login({apiUrl:" + JSONObject.quote(apiUrl)
                        + ",username:" + JSONObject.quote(apiUsername)
                        + ",password:" + JSONObject.quote(apiPassword)
                        + "}).then(data=>{"
                        + "const s=document.getElementById('api-status');if(s)s.textContent='متصل: '+data.user.display_name_ar;const b=document.getElementById('login-backdrop');if(b)b.style.display='none';"
                        + "if(window.loadApiPage)window.loadApiPage(" + JSONObject.quote(capturePage == null ? "home" : capturePage) + ");"
                        + "}).catch(error=>console.error('ERP demo login failed',error));";
                    view.evaluateJavascript(js, null);
                }
            }
        });

        if (capturePage != null && capturePage.matches("[a-z]+")) {
            webView.loadUrl("file:///android_asset/index.html?capture=" + capturePage);
        } else {
            webView.loadUrl("file:///android_asset/index.html");
        }
    }

    @Override public void onBackPressed() {
        if (webView != null && webView.canGoBack()) webView.goBack();
        else super.onBackPressed();
    }
}
