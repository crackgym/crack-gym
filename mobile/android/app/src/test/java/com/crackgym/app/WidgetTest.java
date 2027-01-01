package com.crackgym.app;

import static org.junit.Assert.*;

import android.app.Activity;
import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.RemoteViews;
import android.widget.TextView;
import java.io.File;
import java.io.FileOutputStream;
import java.util.Calendar;
import java.util.TimeZone;
import org.json.JSONArray;
import org.json.JSONObject;
import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.annotation.Config;
import org.robolectric.annotation.GraphicsMode;

/** 위젯에 적히는 글과 화면. 그림은 app/build/widget-shots에 저장 */
@RunWith(RobolectricTestRunner.class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = 34, application = android.app.Application.class, qualifiers = "ko-rKR-w411dp-h891dp-xhdpi")
public class WidgetTest {
    long now; Context c;
    static long at(int d, int h, int m) { Calendar c = Calendar.getInstance(); c.clear(); c.set(2027, 0, d, h, m); return c.getTimeInMillis(); }
    @Before public void up() { TimeZone.setDefault(TimeZone.getTimeZone("Asia/Seoul")); now = at(6, 11, 20); c = Robolectric.buildActivity(Activity.class).setup().get(); }

    JSONObject sch(String id, long s, String who, String k, String plan) throws Exception { return new JSONObject().put("id", id).put("s", s).put("m", 50).put("k", k).put("who", who).put("plan", plan); }
    JSONObject asg(String id, String due, String who, String... items) throws Exception {
        JSONArray a = new JSONArray(); for (String s : items) a.put(new JSONObject().put("n", s).put("c", 3));
        return new JSONObject().put("id", id).put("due", due).put("title", "하체").put("who", who).put("items", a);
    }
    JSONObject base(String role) throws Exception { return new JSONObject().put("v", 1).put("role", role).put("at", now).put("lock", false).put("sch", new JSONArray()).put("asg", new JSONArray()).put("pk", JSONObject.NULL).put("low", new JSONArray()); }
    WidgetFeed member() throws Exception {
        JSONObject o = base("member");
        o.getJSONArray("sch").put(sch("a", at(4, 19, 0), "박지훈 강사", "lesson", "")).put(sch("b", at(7, 19, 0), "박지훈 강사", "lesson", "스쿼트, 런지, 데드리프트")).put(sch("c", at(9, 10, 0), "박지훈 강사", "bonus", "")).put(sch("d", at(18, 19, 0), "박지훈 강사", "lesson", ""));
        o.getJSONArray("asg").put(asg("h0", "2027-01-05", "", "플랭크")).put(asg("h1", "2027-01-06", "", "스쿼트", "런지", "힙 쓰러스트")).put(asg("h2", "2027-01-20", "", "버피"));
        o.put("pk", new JSONObject().put("total", 20).put("used", 12).put("exp", "2027-03-12").put("ends", new JSONArray().put(at(6, 11, 0)).put(at(7, 19, 50))));
        return WidgetFeed.parse(o.toString());
    }
    WidgetFeed trainer() throws Exception {
        JSONObject o = base("trainer"); String[] n = { "김민수", "이서연", "최유진", "정하늘", "한도윤", "오지우" }; int[] h = { 9, 11, 14, 16, 19, 20 };
        for (int d = 1; d <= 30; d++) for (int i = 0; i < 6; i++) if ((d + i) % 3 == 0 || d == 6) if (d % 7 != 3) o.getJSONArray("sch").put(sch("s" + d + i, at(d, h[i], 0), n[i], i == 3 ? "bonus" : "lesson", i == 1 ? "벤치프레스" : ""));
        o.getJSONArray("asg").put(asg("h1", "2027-01-05", "김민수")).put(asg("h2", "2027-01-06", "이서연"));
        o.getJSONArray("low").put(new JSONObject().put("who", "최유진").put("left", 1)).put(new JSONObject().put("who", "정하늘").put("left", 2));
        return WidgetFeed.parse(o.toString());
    }
    WidgetRender r(WidgetFeed f, boolean pastel, int w, int h) { return new WidgetRender(c, f, true, pastel, now, w, h); }

    static void texts(View v, StringBuilder b) {
        if (v.getVisibility() != View.VISIBLE) return;
        if (v instanceof TextView) b.append(((TextView) v).getText()).append('|');
        if (v instanceof ViewGroup) for (int i = 0; i < ((ViewGroup) v).getChildCount(); i++) texts(((ViewGroup) v).getChildAt(i), b);
    }
    static java.util.List<View> all(View v) { java.util.List<View> l = new java.util.ArrayList<>(); l.add(v); if (v instanceof ViewGroup) for (int i = 0; i < ((ViewGroup) v).getChildCount(); i++) l.addAll(all(((ViewGroup) v).getChildAt(i))); return l; }
    /** 그려서 저장하고 적힌 글을 돌려줌. 몸통이 칸 아래로 넘치면 실패 */
    String shot(String name, RemoteViews rv, int w, int h) throws Exception {
        float d = c.getResources().getDisplayMetrics().density; FrameLayout box = new FrameLayout(c); View v = rv.apply(c, box); box.addView(v);
        int W = Math.round(w * d), H = Math.round(h * d);
        box.measure(View.MeasureSpec.makeMeasureSpec(W, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(H, View.MeasureSpec.EXACTLY)); box.layout(0, 0, W, H);
        Bitmap b = Bitmap.createBitmap(W, H, Bitmap.Config.ARGB_8888); box.draw(new Canvas(b));
        File dir = new File("build/widget-shots"); dir.mkdirs(); try (FileOutputStream o = new FileOutputStream(new File(dir, name + ".png"))) { b.compress(Bitmap.CompressFormat.PNG, 100, o); }
        ViewGroup body = v.findViewById(R.id.w_body);
        for (int i = 0; i < body.getChildCount(); i++) assertTrue(name + ": 아래로 넘침 " + body.getChildAt(i).getBottom() + " > " + body.getHeight(), body.getChildAt(i).getBottom() <= body.getHeight() + 1);
        for (View x : all(body)) if (x.getId() == R.id.w_col) { ViewGroup g = (ViewGroup) x; if (g.getChildCount() > 0) { View z = g.getChildAt(g.getChildCount() - 1); assertTrue(name + " " + h + ": 칸 아래로 잘림 " + z.getBottom() + " > " + g.getHeight(), z.getBottom() <= g.getHeight() + 1 && ((View) g.getParent()).getBottom() <= body.getHeight() + 1 && (!(z instanceof TextView) || ((TextView) z).getLayout() == null || z.getHeight() >= ((TextView) z).getLayout().getHeight())); } }
        StringBuilder s = new StringBuilder(); texts(v, s); return s.toString();
    }

    @Test public void member_widgets() throws Exception {
        WidgetFeed f = member(); String s;
        s = shot("m-next", r(f, false, 170, 170).next(), 170, 170); assertTrue(s, s.contains("내일 19:00|수업 · 박지훈 강사|1일 뒤|스쿼트, 런지, 데드리프트"));
        s = shot("m-tasks", r(f, false, 170, 170).tasks(), 170, 170); assertTrue(s, s.contains("오늘 과제 4개") && s.contains("플랭크 3세트|지남") && s.contains("스쿼트 3세트") && !s.contains("버피"));
        s = shot("m-tasks-small", r(f, false, 150, 110).tasks(), 150, 110); assertTrue(s, s.contains("외 3개"));
        s = shot("m-left", r(f, false, 170, 170).left(), 170, 170); assertTrue(s, s.contains("7회 남음") && s.contains("전체 20회 · 3.12까지")); // 11:00에 끝난 수업까지 차감
        s = shot("m-day", r(f, false, 350, 170).calendar("day", 1), 350, 170); assertTrue(s, s.contains("오늘 일정이 없어요") && s.contains("다음 내일 19:00") && s.contains("오늘 과제 1개"));
        s = shot("m-month", r(f, true, 350, 360).calendar("month", 1), 350, 360); assertTrue(s, s.contains("1월") && s.contains("31"));
    }
    @Test public void trainer_widgets() throws Exception {
        WidgetFeed f = trainer(); String s;
        s = shot("t-next", r(f, true, 170, 170).next(), 170, 170); assertTrue(s, s.contains("오늘 11:00|이서연|지금 수업 중"));
        s = shot("t-day", r(f, false, 350, 260).calendar("day", 1), 350, 260); assertTrue(s, s.contains("09:00|김민수") && s.contains("이서연 · 지금") && s.contains("정하늘 · 보강") && s.contains("20:00"));
        s = shot("t-day-small", r(f, false, 250, 110).calendar("day", 1), 250, 110); assertTrue(s, !s.contains("09:00") && s.contains("이서연 · 지금") && s.contains("외"));
        s = shot("t-week", r(f, false, 350, 260).calendar("week", 1), 350, 260); assertTrue(s, s.contains("1.4–1.10") && s.contains("이서연") && !s.contains("19:00"));
        for (int y = 110; y <= 260; y += 10) shot("tmp", r(f, false, 350, y).calendar("week", 1), 350, y); // 어떤 높이에서도 이름이 잘리지 않음
        WidgetRender wt = r(f, false, 350, 260); wt.weekTime = true; s = shot("t-week-time", wt.calendar("week", 1), 350, 260); assertTrue(s, s.contains("19:00") && !s.contains("이서연"));
        s = shot("t-week-mid", r(f, false, 350, 170).calendar("week", 1), 350, 170); assertTrue(s, s.contains("+"));
        assertEquals("박지훈", WidgetFeed.shortName("박지훈 강사"));
        s = shot("t-week-small", r(f, true, 250, 110).calendar("week", 1), 250, 110); assertTrue(s, s.contains("개"));
        shot("t-month", r(f, false, 350, 260).calendar("month", 1), 350, 260); shot("t-month-big", r(f, false, 350, 400).calendar("month", 1), 350, 400); shot("t-month-small", r(f, false, 250, 170).calendar("month", 1), 250, 170);
        s = shot("t-tasks", r(f, true, 170, 170).tasks(), 170, 170); assertTrue(s, s.contains("회원 과제 2개") && s.contains("김민수 · 하체|지남"));
        s = shot("t-left", r(f, true, 170, 170).left(), 170, 170); assertTrue(s, s.contains("곧 끝나는 회원 2명") && s.contains("최유진 · 1회 남음"));
    }
    @Test public void empty_and_signed_out() throws Exception {
        String s = shot("x-out", new WidgetRender(c, null, false, false, now, 170, 170).next(), 170, 170); assertTrue(s, s.contains("로그인하면"));
        WidgetFeed f = WidgetFeed.parse(base("member").toString());
        assertTrue(shot("x-left", r(f, false, 170, 170).left(), 170, 170).contains("진행 중인 수업이 없어요")); assertTrue(shot("x-tasks", r(f, false, 170, 170).tasks(), 170, 170).contains("오늘 과제가 없어요"));
        f.at = now - 5 * 3600000L; assertTrue(shot("x-old", r(f, false, 250, 110).calendar("day", 1), 250, 110).contains("06:20 기준"));
        f = WidgetFeed.parse(base("trainer").put("lock", true).toString()); assertTrue(shot("x-lock", r(f, false, 250, 110).calendar("week", 1), 250, 110).contains("앱을 열어 확인"));
        assertNull(WidgetFeed.parse("null")); assertEquals(at(6, 11, 50), trainer().nextChange(now)); assertEquals(at(7, 0, 0), member().nextChange(now));
    }
}
