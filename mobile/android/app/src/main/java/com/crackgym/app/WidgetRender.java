package com.crackgym.app;

import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.graphics.Paint;
import android.net.Uri;
import android.view.View;
import android.widget.RemoteViews;
import java.util.List;

/** 위젯 화면 그리기. 색은 앱의 다크·파스텔 모드와 같음. w, h는 위젯 크기(dp) */
final class WidgetRender {
    private final Context c; private final WidgetFeed f; private final boolean signed, pastel; private final long now; private final int w, h;
    private final int ink, muted, accent, onAccent, warn;

    boolean weekTime; // 주간에 이름 대신 시간
    WidgetRender(Context c, WidgetFeed f, boolean signed, boolean pastel, long now, int w, int h) {
        this.c = c; this.f = f; this.signed = signed; this.pastel = pastel; this.now = now; this.w = w; this.h = h;
        ink = pastel ? 0xFF2D2A3A : 0xFFF2EEE4; muted = pastel ? 0xFF6A657C : 0xFF9A968C; accent = pastel ? 0xFF6A59AE : 0xFFD4AF5F; onAccent = pastel ? 0xFFFFFFFF : 0xFF161A1D; warn = pastel ? 0xFFB3402F : 0xFFF08A76;
    }

    private RemoteViews view(int layout) { return new RemoteViews(c.getPackageName(), layout); }
    private PendingIntent open(String to) {
        Intent i = new Intent(Intent.ACTION_VIEW, Uri.parse("crackgym://" + to), c, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        return PendingIntent.getActivity(c, 0, i, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }
    private RemoteViews frame(String title, String to) {
        RemoteViews v = view(R.layout.widget_frame);
        v.setInt(R.id.w_root, "setBackgroundResource", pastel ? R.drawable.widget_bg_pastel : R.drawable.widget_bg_dark);
        v.setTextViewText(R.id.w_title, title); v.setTextColor(R.id.w_title, muted);
        v.removeAllViews(R.id.w_body);
        v.setOnClickPendingIntent(R.id.w_root, open(to));
        boolean old = f != null && now - f.at > 2 * 3600000L; // 오래 새로고침하지 못했으면 언제 내용인지 적음
        v.setViewVisibility(R.id.w_stamp, old ? View.VISIBLE : View.GONE);
        if (old) { v.setTextViewText(R.id.w_stamp, WidgetFeed.md(f.at) + " " + WidgetFeed.hm(f.at) + " 기준"); v.setTextColor(R.id.w_stamp, muted); }
        return v;
    }
    private void text(RemoteViews v, int layout, String s, int color) { RemoteViews t = view(layout); t.setTextViewText(R.id.w_text, s); t.setTextColor(R.id.w_text, color); v.addView(R.id.w_body, t); }
    /** 로그인 전·잠김·처음 받는 중이면 안내를 적고 true */
    private boolean notice(RemoteViews v) {
        String s = !signed ? "앱을 열어 로그인하면 여기에 보여요" : f == null ? "앱을 한 번 열어 주세요" : f.lock ? "앱을 열어 확인해 주세요" : null;
        if (s != null) text(v, R.layout.widget_note, s, ink);
        return s != null;
    }
    private int rows(int used, int each) { return Math.max(1, (h - 24 - 24 - used) / each); }

    RemoteViews next() {
        WidgetFeed.Lesson l = f == null ? null : f.next(now);
        RemoteViews v = frame("다음 수업", l == null ? "cal" : "cal?id=" + Uri.encode(l.id));
        if (notice(v)) return v;
        if (l == null) { text(v, R.layout.widget_note, "잡힌 수업이 없어요", ink); return v; }
        boolean live = l.start <= now;
        text(v, R.layout.widget_big, WidgetFeed.dayLabel(l.start, now) + " " + WidgetFeed.hm(l.start), ink);
        text(v, R.layout.widget_line, f.name(l), ink);
        if (h >= 125 || l.plan.isEmpty()) text(v, R.layout.widget_line, WidgetFeed.until(l, now), live ? accent : muted);
        if (!l.plan.isEmpty()) text(v, R.layout.widget_line, l.plan, muted);
        return v;
    }

    RemoteViews tasks() {
        List<WidgetFeed.Line> L = f == null ? null : f.todo(now);
        String id = f == null ? null : f.firstTodoId(now);
        RemoteViews v = frame(f != null && !f.member ? "회원 과제" : "오늘 과제", id == null ? "assign" : "assign?id=" + Uri.encode(id));
        if (notice(v)) return v;
        if (L.isEmpty()) {
            WidgetFeed.Task t = f.nextTask(now);
            text(v, R.layout.widget_note, "오늘 과제가 없어요", ink);
            if (t != null) text(v, R.layout.widget_line, "다음 과제 " + WidgetFeed.md(t.due), muted);
            return v;
        }
        v.setTextViewText(R.id.w_title, (f.member ? "오늘 과제 " : "회원 과제 ") + L.size() + "개");
        int n = rows(0, 25), show = L.size() > n ? Math.max(1, n - 1) : L.size();
        for (int i = 0; i < show; i++) {
            WidgetFeed.Line x = L.get(i); RemoteViews r = view(R.layout.widget_task);
            r.setTextViewText(R.id.w_text, x.text); r.setTextColor(R.id.w_text, ink); r.setTextColor(R.id.w_mark, accent);
            r.setViewVisibility(R.id.w_tag, x.late ? View.VISIBLE : View.GONE); r.setTextColor(R.id.w_tag, warn);
            v.addView(R.id.w_body, r);
        }
        if (show < L.size()) text(v, R.layout.widget_line, "외 " + (L.size() - show) + "개", muted);
        return v;
    }

    RemoteViews left() {
        boolean tr = f != null && !f.member && !f.lock;
        RemoteViews v = frame(tr ? "곧 끝나는 회원" : "남은 수업", "left");
        if (notice(v)) return v;
        if (tr) {
            if (f.low.isEmpty()) { text(v, R.layout.widget_note, "곧 끝나는 회원이 없어요", ink); return v; }
            v.setTextViewText(R.id.w_title, "곧 끝나는 회원 " + f.low.size() + "명");
            int n = rows(0, 23), show = f.low.size() > n ? Math.max(1, n - 1) : f.low.size();
            for (int i = 0; i < show; i++) text(v, R.layout.widget_line, f.low.get(i).who + " · " + f.low.get(i).left + "회 남음", ink);
            if (show < f.low.size()) text(v, R.layout.widget_line, "외 " + (f.low.size() - show) + "명", muted);
            return v;
        }
        if (!f.hasPkAt(now)) { text(v, R.layout.widget_note, "진행 중인 수업이 없어요", ink); return v; }
        int left = f.total - f.usedAt(now);
        text(v, R.layout.widget_big, left + "회 남음", ink);
        RemoteViews b = view(pastel ? R.layout.widget_bar_pastel : R.layout.widget_bar_dark); b.setProgressBar(R.id.w_bar, f.total, left, false); v.addView(R.id.w_body, b);
        text(v, R.layout.widget_line, "전체 " + f.total + "회 · " + WidgetFeed.md(f.exp) + "까지", muted);
        return v;
    }

    RemoteViews calendar(String mode, int id) {
        long d0 = WidgetFeed.dayStart(now, 0);
        String title = "week".equals(mode) ? WidgetFeed.md(WidgetFeed.dayStart(now, -WidgetFeed.weekday(now))) + "–" + WidgetFeed.md(WidgetFeed.dayStart(now, 6 - WidgetFeed.weekday(now)))
            : "month".equals(mode) ? (WidgetFeed.cal(now).get(java.util.Calendar.MONTH) + 1) + "월" : WidgetFeed.md(now) + " " + WidgetFeed.WD[WidgetFeed.weekday(now)];
        RemoteViews v = frame(title, "cal?view=" + mode);
        v.setTextColor(R.id.w_title, ink);
        v.setViewVisibility(R.id.w_tabs, View.VISIBLE);
        tab(v, R.id.w_day, "day", mode, id); tab(v, R.id.w_week, "week", mode, id); tab(v, R.id.w_month, "month", mode, id);
        if (notice(v)) return v;
        if ("week".equals(mode)) week(v, d0); else if ("month".equals(mode)) month(v, d0); else day(v, d0, rows(8, 27));
        return v;
    }
    private void tab(RemoteViews v, int vid, String k, String mode, int id) {
        boolean on = k.equals(mode);
        v.setTextColor(vid, on ? onAccent : muted);
        v.setInt(vid, "setBackgroundResource", on ? (pastel ? R.drawable.widget_tab_pastel : R.drawable.widget_tab_dark) : android.R.color.transparent);
        Intent i = new Intent(c, CrackWidget.Cal.class).setAction(CrackWidget.VIEW).setData(Uri.parse("crackgym-view://" + id + "/" + k)).putExtra("id", id).putExtra("view", k);
        v.setOnClickPendingIntent(vid, PendingIntent.getBroadcast(c, 0, i, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
    }
    private void day(RemoteViews v, long d0, int n) {
        List<WidgetFeed.Lesson> L = f.on(d0); int tasks = f.tasksOn(d0);
        if (L.isEmpty()) {
            WidgetFeed.Lesson x = f.next(now);
            text(v, R.layout.widget_note, "오늘 일정이 없어요", ink);
            if (x != null) text(v, R.layout.widget_line, "다음 " + WidgetFeed.dayLabel(x.start, now) + " " + WidgetFeed.hm(x.start) + " " + f.name(x), muted);
            if (tasks > 0) text(v, R.layout.widget_line, "오늘 과제 " + tasks + "개", muted);
            return;
        }
        if (tasks > 0) n = Math.max(1, n - 1);
        // 칸이 모자라면 끝난 수업부터 뺌
        int from = 0; while (L.size() - from > n && L.get(from).end <= now) from++;
        int show = L.size() - from > n ? Math.max(1, n - 1) : L.size() - from;
        for (int i = from; i < from + show; i++) {
            WidgetFeed.Lesson l = L.get(i); boolean done = l.end <= now, live = !done && l.start <= now; RemoteViews r = view(R.layout.widget_row);
            r.setTextViewText(R.id.w_time, WidgetFeed.hm(l.start)); r.setTextColor(R.id.w_time, live ? accent : muted);
            r.setTextViewText(R.id.w_text, f.name(l) + (live ? " · 지금" : "")); r.setTextColor(R.id.w_text, live ? accent : done ? muted : ink);
            if (done) r.setInt(R.id.w_text, "setPaintFlags", Paint.STRIKE_THRU_TEXT_FLAG | Paint.ANTI_ALIAS_FLAG);
            r.setOnClickPendingIntent(R.id.w_row, open("cal?id=" + Uri.encode(l.id)));
            v.addView(R.id.w_body, r);
        }
        if (from + show < L.size()) text(v, R.layout.widget_line, "외 " + (L.size() - from - show) + "개", muted);
        if (tasks > 0) text(v, R.layout.widget_line, "오늘 과제 " + tasks + "개", muted);
    }
    private RemoteViews chip(String s, int color) { RemoteViews t = view(R.layout.widget_chip); t.setTextViewText(R.id.w_text, s); t.setTextColor(R.id.w_text, color); return t; }
    private void week(RemoteViews v, long d0) {
        RemoteViews row = view(R.layout.widget_cols); int k0 = WidgetFeed.weekday(now), n = Math.max(1, (h - 24 - 24 - 42) / (weekTime ? 18 : 20));
        for (int k = 0; k < 7; k++) {
            long d = WidgetFeed.dayStart(d0, k - k0); RemoteViews col = view(R.layout.widget_col); List<WidgetFeed.Lesson> L = f.on(d);
            if (k == k0) col.setInt(R.id.w_col, "setBackgroundResource", pastel ? R.drawable.widget_today_pastel : R.drawable.widget_today_dark);
            col.addView(R.id.w_col, chip(WidgetFeed.WD[k], k == k0 ? ink : muted));
            col.addView(R.id.w_col, chip(String.valueOf(WidgetFeed.cal(d).get(java.util.Calendar.DAY_OF_MONTH)), k == k0 ? ink : muted));
            int show = L.size() > n ? n - 1 : L.size();
            for (int i = 0; i < show; i++) col.addView(R.id.w_col, chip(weekTime ? WidgetFeed.hm(L.get(i).start) : WidgetFeed.shortName(L.get(i).who), L.get(i).end <= now ? muted : accent));
            if (show < L.size()) col.addView(R.id.w_col, chip(show == 0 ? L.size() + "개" : "+" + (L.size() - show), muted));
            col.setOnClickPendingIntent(R.id.w_col, open("cal?date=" + WidgetFeed.iso(d)));
            row.addView(R.id.w_cols, col);
        }
        v.addView(R.id.w_body, row);
    }
    private void month(RemoteViews v, long d0) {
        java.util.Calendar m = WidgetFeed.cal(d0); int mon = m.get(java.util.Calendar.MONTH); m.set(java.util.Calendar.DAY_OF_MONTH, 1);
        long first = m.getTimeInMillis(); int lead = WidgetFeed.weekday(first), weeks = (lead + m.getActualMaximum(java.util.Calendar.DAY_OF_MONTH) + 6) / 7;
        RemoteViews head = view(R.layout.widget_cols_head);
        for (int k = 0; k < 7; k++) { RemoteViews col = view(R.layout.widget_cell); col.setTextViewText(R.id.w_text, WidgetFeed.WD[k]); col.setTextColor(R.id.w_text, muted); col.setViewVisibility(R.id.w_dot, View.GONE); head.addView(R.id.w_cols, col); }
        v.addView(R.id.w_body, head);
        boolean list = h >= 320;
        boolean dots = h - (list ? 70 : 0) - 24 - 24 - 20 >= weeks * 27; // 낮은 위젯에서는 점 대신 숫자 색으로
        for (int r = 0; r < weeks; r++) {
            RemoteViews row = view(R.layout.widget_cols);
            for (int k = 0; k < 7; k++) {
                long d = WidgetFeed.dayStart(first, r * 7 + k - lead); java.util.Calendar x = WidgetFeed.cal(d); boolean in = x.get(java.util.Calendar.MONTH) == mon, today = d == d0;
                RemoteViews cell = view(R.layout.widget_cell); boolean les = in && !f.on(d).isEmpty(), task = in && f.tasksOn(d) > 0;
                cell.setTextViewText(R.id.w_text, in ? String.valueOf(x.get(java.util.Calendar.DAY_OF_MONTH)) : "");
                cell.setTextColor(R.id.w_text, !dots && les ? accent : today ? ink : muted);
                cell.setViewVisibility(R.id.w_dot, dots ? View.VISIBLE : View.GONE);
                cell.setTextViewText(R.id.w_dot, les || task ? "●" : ""); cell.setTextColor(R.id.w_dot, les ? accent : muted);
                if (today) cell.setInt(R.id.w_col, "setBackgroundResource", pastel ? R.drawable.widget_today_pastel : R.drawable.widget_today_dark);
                if (in) cell.setOnClickPendingIntent(R.id.w_col, open("cal?date=" + WidgetFeed.iso(d)));
                row.addView(R.id.w_cols, cell);
            }
            v.addView(R.id.w_body, row);
        }
        if (list) day(v, d0, 2);
    }
}
