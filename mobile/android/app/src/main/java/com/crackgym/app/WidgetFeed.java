package com.crackgym.app;

import java.util.ArrayList;
import java.util.Calendar;
import java.util.List;
import java.util.Locale;
import org.json.JSONArray;
import org.json.JSONObject;

/** 서버 widget_feed가 보낸 내용과, 위젯에 적을 글 만들기. 아이폰의 WidgetFeed.swift와 같은 규칙 */
final class WidgetFeed {
    static final String[] WD = { "월", "화", "수", "목", "금", "토", "일" };

    static final class Lesson { String id, who, plan; long start, end; boolean bonus; }
    static final class Item { String name; int sets; }
    static final class Task { String id, due, title, who; final List<Item> items = new ArrayList<>(); }
    static final class Low { String who; int left; }
    /** 과제 위젯 한 줄 */
    static final class Line { final String text; final boolean late; Line(String t, boolean l) { text = t; late = l; } }

    boolean member, lock, hasPk;
    long at;
    final List<Lesson> lessons = new ArrayList<>();
    final List<Task> tasks = new ArrayList<>();
    final List<Low> low = new ArrayList<>();
    int total, used;
    String exp = "";
    final List<Long> ends = new ArrayList<>();

    static WidgetFeed parse(String json) {
        try {
            JSONObject o = new JSONObject(json);
            WidgetFeed f = new WidgetFeed();
            f.member = "member".equals(o.optString("role")); f.lock = o.optBoolean("lock"); f.at = o.optLong("at");
            JSONArray a = o.getJSONArray("sch");
            for (int i = 0; i < a.length(); i++) {
                JSONObject s = a.getJSONObject(i); Lesson l = new Lesson();
                l.id = s.getString("id"); l.who = s.optString("who"); l.plan = s.optString("plan");
                l.start = s.getLong("s"); l.end = l.start + s.optInt("m", 50) * 60000L; l.bonus = "bonus".equals(s.optString("k"));
                f.lessons.add(l);
            }
            a = o.getJSONArray("asg");
            for (int i = 0; i < a.length(); i++) {
                JSONObject s = a.getJSONObject(i); Task t = new Task();
                t.id = s.getString("id"); t.due = s.getString("due"); t.title = s.optString("title"); t.who = s.optString("who");
                JSONArray b = s.optJSONArray("items");
                for (int k = 0; b != null && k < b.length(); k++) { Item it = new Item(); it.name = b.getJSONObject(k).optString("n"); it.sets = b.getJSONObject(k).optInt("c"); t.items.add(it); }
                f.tasks.add(t);
            }
            JSONObject p = o.optJSONObject("pk");
            if (p != null) {
                f.hasPk = true; f.total = p.getInt("total"); f.used = p.getInt("used"); f.exp = p.optString("exp");
                JSONArray b = p.optJSONArray("ends");
                for (int k = 0; b != null && k < b.length(); k++) f.ends.add(b.getLong(k));
            }
            a = o.optJSONArray("low");
            for (int i = 0; a != null && i < a.length(); i++) { Low l = new Low(); l.who = a.getJSONObject(i).optString("who"); l.left = a.getJSONObject(i).optInt("left"); f.low.add(l); }
            return f;
        } catch (Exception e) { return null; }
    }

    // ── 날짜 ──
    static Calendar cal(long ms) { Calendar c = Calendar.getInstance(); c.setTimeInMillis(ms); return c; }
    static long dayStart(long ms, int plus) {
        Calendar c = cal(ms); c.set(Calendar.HOUR_OF_DAY, 0); c.set(Calendar.MINUTE, 0); c.set(Calendar.SECOND, 0); c.set(Calendar.MILLISECOND, 0);
        c.add(Calendar.DAY_OF_MONTH, plus); return c.getTimeInMillis();
    }
    static String iso(long ms) { Calendar c = cal(ms); return String.format(Locale.US, "%04d-%02d-%02d", c.get(Calendar.YEAR), c.get(Calendar.MONTH) + 1, c.get(Calendar.DAY_OF_MONTH)); }
    /** 월요일이 0 */
    static int weekday(long ms) { return (cal(ms).get(Calendar.DAY_OF_WEEK) + 5) % 7; }
    static String hm(long ms) { Calendar c = cal(ms); return String.format(Locale.US, "%02d:%02d", c.get(Calendar.HOUR_OF_DAY), c.get(Calendar.MINUTE)); }
    static String md(long ms) { Calendar c = cal(ms); return (c.get(Calendar.MONTH) + 1) + "." + c.get(Calendar.DAY_OF_MONTH); }
    static String md(String iso) { try { return Integer.parseInt(iso.substring(5, 7)) + "." + Integer.parseInt(iso.substring(8, 10)); } catch (Exception e) { return iso; } }
    static String dayLabel(long ms, long now) {
        if (iso(ms).equals(iso(now))) return "오늘";
        if (iso(ms).equals(iso(dayStart(now, 1)))) return "내일";
        return md(ms) + " " + WD[weekday(ms)];
    }

    // ── 내용 ──
    List<Lesson> on(long day) { List<Lesson> out = new ArrayList<>(); String d = iso(day); for (Lesson l : lessons) if (iso(l.start).equals(d)) out.add(l); return out; }
    Lesson next(long now) { for (Lesson l : lessons) if (l.end > now) return l; return null; }
    int tasksOn(long day) { int n = 0; String d = iso(day); for (Task t : tasks) if (t.due.equals(d)) n++; return n; }
    String name(Lesson l) { return member ? (l.bonus ? "보강 · " : "수업 · ") + l.who : l.who + (l.bonus ? " · 보강" : ""); }
    static String until(Lesson l, long now) {
        long d = l.start - now;
        if (d <= 0) return "지금 수업 중";
        if (d < 3600000L) return "곧 시작해요";
        if (d < 86400000L) return "약 " + Math.round(d / 3600000.0) + "시간 뒤";
        return Math.round((dayStart(l.start, 0) - dayStart(now, 0)) / 86400000.0) + "일 뒤";
    }
    /** 오늘까지 해야 하는 과제. 회원은 운동마다, 강사는 회원마다 한 줄 */
    List<Line> todo(long now) {
        List<Line> out = new ArrayList<>(); String today = iso(now);
        for (Task t : tasks) {
            if (t.due.compareTo(today) > 0) continue;
            boolean late = t.due.compareTo(today) < 0;
            if (!member) out.add(new Line(t.who + (t.title.isEmpty() ? "" : " · " + t.title), late));
            else if (t.items.isEmpty()) out.add(new Line(t.title.isEmpty() ? "운동 과제" : t.title, late));
            else for (Item i : t.items) out.add(new Line(i.name + (i.sets > 0 ? " " + i.sets + "세트" : ""), late));
        }
        return out;
    }
    Task nextTask(long now) { String today = iso(now); for (Task t : tasks) if (t.due.compareTo(today) > 0) return t; return null; }
    String firstTodoId(long now) { String id = null, today = iso(now); int n = 0; for (Task t : tasks) if (t.due.compareTo(today) <= 0) { id = t.id; n++; } return n == 1 ? id : null; }
    int usedAt(long now) { int n = used; for (long e : ends) if (e <= now) n++; return Math.min(n, total); }
    boolean hasPkAt(long now) { return hasPk && exp.compareTo(iso(now)) >= 0 && usedAt(now) < total; }
    /** 화면이 바뀌어야 하는 다음 시각: 수업 시작·끝, 자정 */
    long nextChange(long now) {
        long t = dayStart(now, 1);
        for (Lesson l : lessons) { if (l.start > now && l.start < t) t = l.start; if (l.end > now && l.end < t) t = l.end; }
        return t;
    }
    /** 좁은 주간 칸에 넣을 이름 */
    static String shortName(String who) { return who.endsWith(" 강사") ? who.substring(0, who.length() - 3) : who; }
}
