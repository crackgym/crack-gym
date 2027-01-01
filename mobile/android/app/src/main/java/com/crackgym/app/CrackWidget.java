package com.crackgym.app;

import android.app.AlarmManager;
import android.app.PendingIntent;
import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProvider;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.os.Bundle;
import org.json.JSONObject;

/** 홈 화면 위젯 네 가지의 공통 동작. 30분마다(시스템), 앱에서 일정이 바뀔 때, 수업 시작·끝과 자정에 새로 그림 */
public abstract class CrackWidget extends AppWidgetProvider {
    static final String VIEW = "com.crackgym.app.WIDGET_VIEW", TICK = "com.crackgym.app.WIDGET_TICK", PREFS = "widget_views";
    static final Class<?>[] ALL = { Cal.class, Next.class, Tasks.class, Left.class };
    public static class Cal extends CrackWidget {}
    public static class Next extends CrackWidget {}
    public static class Tasks extends CrackWidget {}
    public static class Left extends CrackWidget {}

    @Override public void onUpdate(Context c, AppWidgetManager m, int[] ids) { renderAll(c); refresh(c); }
    @Override public void onAppWidgetOptionsChanged(Context c, AppWidgetManager m, int id, Bundle o) { renderAll(c); }
    @Override public void onDeleted(Context c, int[] ids) { for (int id : ids) c.getSharedPreferences(PREFS, 0).edit().remove("v" + id).apply(); }
    @Override public void onReceive(Context c, Intent i) {
        if (VIEW.equals(i.getAction())) { c.getSharedPreferences(PREFS, 0).edit().putString("v" + i.getIntExtra("id", 0), i.getStringExtra("view")).apply(); renderAll(c); }
        else if (TICK.equals(i.getAction())) { renderAll(c); refresh(c); }
        else super.onReceive(c, i);
    }

    private void refresh(Context c) {
        if (WidgetStore.config(c) == null) return;
        PendingResult r = goAsync();
        Context a = c.getApplicationContext();
        new Thread(() -> { try { WidgetStore.fetch(a); renderAll(a); } finally { if (r != null) r.finish(); } }).start();
    }

    static boolean placed(Context c) { for (Class<?> k : ALL) if (AppWidgetManager.getInstance(c).getAppWidgetIds(new ComponentName(c, k)).length > 0) return true; return false; }

    static void renderAll(Context c) {
        AppWidgetManager m = AppWidgetManager.getInstance(c); if (m == null) return;
        long now = System.currentTimeMillis(); JSONObject cf = WidgetStore.config(c); WidgetFeed f = WidgetStore.feed(c);
        boolean any = false;
        for (Class<?> k : ALL) for (int id : m.getAppWidgetIds(new ComponentName(c, k))) {
            any = true;
            Bundle o = m.getAppWidgetOptions(id);
            int w = o.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH), h = o.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT); // 세로 화면 기준
            WidgetRender r = new WidgetRender(c, f, cf != null, cf != null && "pastel".equals(cf.optString("theme")), now, w > 0 ? w : 160, h > 0 ? h : 160); r.weekTime = cf != null && "time".equals(cf.optString("week"));
            m.updateAppWidget(id, k == Cal.class ? r.calendar(c.getSharedPreferences(PREFS, 0).getString("v" + id, "day"), id) : k == Next.class ? r.next() : k == Tasks.class ? r.tasks() : r.left());
        }
        AlarmManager am = (AlarmManager) c.getSystemService(Context.ALARM_SERVICE);
        PendingIntent p = PendingIntent.getBroadcast(c, 1, new Intent(c, Next.class).setAction(TICK), PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
        if (am == null) return;
        if (any && f != null) am.set(AlarmManager.RTC, f.nextChange(now) + 1000, p); else am.cancel(p); // 휴대폰을 깨우지 않는 알람
    }
}
