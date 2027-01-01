package com.crackgym.app;

import android.content.Context;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import org.json.JSONObject;

/** 위젯 열쇠와 마지막으로 받은 내용. 클라우드 백업에 들어가지 않는 폴더에 둠 */
final class WidgetStore {
    private static final Object LOCK = new Object();
    private static File file(Context c, String n) { return new File(c.getNoBackupFilesDir(), n); }
    private static String read(Context c, String n) {
        synchronized (LOCK) { try (InputStream in = new FileInputStream(file(c, n))) { return all(in); } catch (Exception e) { return null; } }
    }
    private static void write(Context c, String n, String v) {
        synchronized (LOCK) {
            File f = file(c, n), t = file(c, n + ".tmp");
            try (FileOutputStream o = new FileOutputStream(t)) { o.write(v.getBytes(StandardCharsets.UTF_8)); } catch (Exception e) { return; }
            t.renameTo(f);
        }
    }
    private static String all(InputStream in) throws java.io.IOException {
        ByteArrayOutputStream o = new ByteArrayOutputStream(); byte[] b = new byte[8192]; int n;
        while ((n = in.read(b)) > 0) o.write(b, 0, n);
        return o.toString("UTF-8");
    }
    static void config(Context c, JSONObject o) {
        JSONObject old = config(c);
        if (old == null || !old.optString("token").equals(o.optString("token"))) file(c, "widget-feed.json").delete(); // 다른 계정의 내용이 남지 않게
        write(c, "widget-config.json", o.toString());
    }
    static JSONObject config(Context c) { try { return new JSONObject(read(c, "widget-config.json")); } catch (Exception e) { return null; } }
    static WidgetFeed feed(Context c) { String s = config(c) == null ? null : read(c, "widget-feed.json"); return s == null ? null : WidgetFeed.parse(s); }
    static void clear(Context c) { synchronized (LOCK) { file(c, "widget-config.json").delete(); file(c, "widget-feed.json").delete(); } }

    /** 서버에서 새로 받음. 인터넷이 안 되면 가지고 있던 내용을 그대로 씀 */
    static void fetch(Context c) {
        JSONObject cf = config(c); if (cf == null) return;
        String tok = cf.optString("token");
        HttpURLConnection h = null;
        try {
            h = (HttpURLConnection) new URL(cf.getString("url") + "/rest/v1/rpc/widget_feed").openConnection();
            h.setConnectTimeout(4000); h.setReadTimeout(4000); h.setRequestMethod("POST"); h.setDoOutput(true);
            h.setRequestProperty("Content-Type", "application/json"); h.setRequestProperty("apikey", cf.getString("key")); h.setRequestProperty("Authorization", "Bearer " + cf.getString("key"));
            h.getOutputStream().write(new JSONObject().put("tok", tok).toString().getBytes(StandardCharsets.UTF_8));
            if (h.getResponseCode() != 200) return;
            String s = all(h.getInputStream()).trim();
            synchronized (LOCK) {
                JSONObject now = config(c); if (now == null || !tok.equals(now.optString("token"))) return; // 받는 사이 로그아웃·계정 바뀜
                if (s.equals("null")) clear(c); else if (WidgetFeed.parse(s) != null) write(c, "widget-feed.json", s);
            }
        } catch (Exception e) { /* 다음 새로고침 때 다시 */ } finally { if (h != null) h.disconnect(); }
    }
}
