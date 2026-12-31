// Crack GYM 신고 · 차단 · 부적절한 말 막기 e2e (애플 심사 1.2)
// 실행: TZ=Asia/Seoul node tests/e2e-safety.js [스크린샷 폴더]   (로컬 Postgres 16 + test-supabase-shim.sql 먼저)
const { chromium } = require("playwright");
const fs = require("fs");
const path = require("path");
const { handle, pool, ANON } = require("./fake");
const ROOT = path.resolve(__dirname, "..");
const FILE = "file://" + ROOT + "/app/crackgym.html";
const SHOTS = process.argv[2] || "/tmp/safeshots";
fs.mkdirSync(SHOTS, { recursive: true });
const NM = ROOT + "/node_modules/";
const LIBS = {
  "react.production.min.js": NM + "react/umd/react.production.min.js",
  "react-dom.production.min.js": NM + "react-dom/umd/react-dom.production.min.js",
  "supabase.js": NM + "@supabase/supabase-js/dist/umd/supabase.js",
};
const q1 = async (sql, a) => (await pool.query(sql, a)).rows;
const admin = async (sql, a) => { const c = await pool.connect(); try { await c.query("begin"); await c.query("select set_config('app.admin', '1', true)"); await c.query(sql, a); await c.query("commit"); } finally { c.release(); } };
const count = async (t) => +(await q1(`select count(*) from ${t}`))[0].count;
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
let passed = 0;
const ok = (c, m) => { if (!c) throw new Error("FAIL: " + m); passed++; console.log("✓", m); };
const errors = [];
const PHONE = { viewport: { width: 440, height: 956 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, timezoneId: "Asia/Seoul", locale: "ko-KR" };

// 스토어 앱 흉내: Capacitor 네이티브 + Firebase 메시징 플러그인
const FAKE_NATIVE = () => {
  window.__push = { token: "fcm-test-token-0123456789abcdef", asked: 0 };
  window.Capacitor = {
    isNativePlatform: () => true, getPlatform: () => "ios",
    registerPlugin: (name) => name !== "FirebaseMessaging" ? {} : {
      checkPermissions: async () => ({ receive: "prompt" }),
      requestPermissions: async () => { window.__push.asked++; return { receive: "granted" }; },
      getToken: async () => ({ token: window.__push.token }),
      addListener: async () => ({ remove() {} }),
    },
  };
};

async function open(browser, tag, native) {
  const ctx = await browser.newContext(PHONE);
  await ctx.route("**/*", async (route) => {
    const req = route.request(); const url = req.url();
    if (url.startsWith("file://")) return route.continue();
    if (url.startsWith("https://test.supabase.co/")) {
      const buf = req.postDataBuffer();
      const [status, body] = await handle(req.method(), url, req.headers(), buf ? buf.toString("utf8") : null, buf);
      return route.fulfill({ status, contentType: "application/json", headers: { "access-control-allow-origin": "*" }, body: body == null ? "" : JSON.stringify(body) });
    }
    const name = url.split("/").pop();
    if (LIBS[name]) return route.fulfill({ status: 200, contentType: "application/javascript", body: fs.readFileSync(LIBS[name]) });
    return route.fulfill({ status: 200, body: "" });
  });
  if (native) await ctx.addInitScript(FAKE_NATIVE);
  await ctx.addInitScript((k) => { localStorage.setItem("crackgym.v1.server", JSON.stringify({ url: "https://test.supabase.co", key: k })); if (!sessionStorage.getItem("cg-tour")) localStorage.setItem("crackgym.v1.tour", "*"); }, ANON);
  const p = await ctx.newPage(); p.setDefaultTimeout(7000); (global.PAGES = global.PAGES || []).push(p);
  p.on("pageerror", (e) => errors.push(tag + " " + e.message));
  p.on("console", (m) => { if (m.type() === "error" && !/Failed to load resource/.test(m.text())) errors.push(tag + " console " + m.text()); });
  await p.goto(FILE);
  await p.waitForSelector("text=로그인 없이 이 기기에서만 쓰기");
  return p;
}
const asUser = async (uid, sql, a) => { const c = await pool.connect(); try { await c.query("begin"); await c.query("set local role authenticated"); await c.query("select set_config('request.jwt.claim.sub', $1, true)", [uid]); const r = await c.query(sql, a); await c.query("commit"); return { rows: r.rows }; } catch (e) { await c.query("rollback"); return { error: e.message }; } finally { c.release(); } };
async function signup(p, role, name, email) {
  await p.click(".authwrap .seg >> text=가입");
  await p.click(`.authwrap .seg button:has-text("${role}")`);
  await p.fill("#a-name", name); await p.fill("#a-email", email); await p.fill("#a-pw", "secret12");
  await p.click("button[type=submit]");
  await p.waitForSelector("nav.nav, #trainer-lock");
}
const acct = async (p) => { await p.click("#my-btn"); await p.click("#menu-my"); await p.waitForSelector(".sheet"); };
const closeSheet = async (p) => { await p.click(".sheet >> text=닫기"); await wait(200); };
async function overflowCheck(p, tag) {
  const bad = await p.evaluate(() => {
    const out = [];
    if (document.documentElement.scrollWidth > window.innerWidth + 1) out.push("page-x " + document.documentElement.scrollWidth);
    document.querySelectorAll(".btn, .pill, h3").forEach((el) => {
      const r = el.getBoundingClientRect(); if (!r.width || el.classList.contains("icon")) return;
      if (el.scrollWidth > el.clientWidth + 1) out.push("x " + (el.id || el.className) + ": " + el.textContent.trim().slice(0, 30));
      const lh = parseFloat(getComputedStyle(el).lineHeight) || parseFloat(getComputedStyle(el).fontSize) * 1.5;
      const pad = parseFloat(getComputedStyle(el).paddingTop) + parseFloat(getComputedStyle(el).paddingBottom) + parseFloat(getComputedStyle(el).borderTopWidth) * 2;
      if (el.classList.contains("btn") && r.height - pad > lh * 1.6) out.push("wrap " + (el.id || el.className) + ": " + el.textContent.trim().slice(0, 30));
    });
    return out;
  });
  ok(bad.length === 0, `${tag}: 넘침·줄바꿈 없음` + (bad.length ? " → " + bad.slice(0, 6).join(" | ") : ""));
}
const shot = (p, n) => p.screenshot({ path: `${SHOTS}/${n}.png` });
const sub = async (p, k, t) => { await p.click(`nav [data-tab=${k}]`); await wait(300); await p.click(`main .seg button:has-text("${t}")`); await wait(400); };
const refresh = async (p) => { await acct(p); await p.click("text=서버에서 새로고침"); await wait(900); if (await p.$(".sheet")) await closeSheet(p); };

(async () => {
  for (const t of ["user_reports", "user_blocks", "user_bans", "push_tokens", "chat_messages", "chat_rooms", "consult_targets", "consults", "notifications", "requests", "assignments", "schedules", "packages", "sessions", "measurements", "member_aliases", "member_trainers", "members", "payments", "subscriptions", "profiles"]) await pool.query(`delete from public.${t}`);
  await pool.query("delete from auth.users");
  const browser = await chromium.launch();
  const T = await open(browser, "trainer", true); await signup(T, "강사", "신고강사", "st@test.kr");
  const tid = (await q1("select id from profiles where display_name='신고강사'"))[0].id;
  await admin("update profiles set sub_until=current_date+30, plan='basic', tprofile=$2 where id=$1", [tid, JSON.stringify({ philosophy: "꾸준히", regions: ["서울"], services: ["diet"], listed: true })]);
  await T.click("#lock-check"); await T.waitForSelector("nav.nav");
  const X = await open(browser, "master"); await signup(X, "강사", "운영자", "sx@test.kr");
  const xid = (await q1("select id from profiles where display_name='운영자'"))[0].id;
  await admin("update profiles set is_master=true where id=$1", [xid]);

  const M = await open(browser, "member", true);
  await M.click(".authwrap .seg >> text=가입"); await M.waitForSelector("#a-terms"); ok((await M.textContent("#a-terms")).includes("이용약관"), "가입 화면: 약관 동의와 금지 내용 안내");
  ok(!(await M.$("text=서버 설정")), "스토어 앱 로그인 화면: 서버 설정 버튼 없음"); await shot(M, "signup");
  await signup(M, "회원", "신고회원", "sm@test.kr");
  const mid = (await q1("select id from profiles where display_name='신고회원'"))[0].id;
  await M.click("text=내 기록 만들기"); await wait(900);

  // 문의 → 부적절한 말 막기
  await sub(M, "trainers", "강사 찾기"); await M.waitForSelector('#find-list [data-trainer="신고강사"]');
  await M.click('#find-list [data-trainer="신고강사"] .minfo'); await M.waitForSelector("#pub-safe"); await overflowCheck(M, "강사 프로필"); await shot(M, "profile");
  await M.click("#pub-ask"); await M.waitForSelector("#chat-room");
  await M.fill("#chat-text", "안녕하세요 다시 발목 운동 문의드려요"); await M.click("#chat-send"); await M.waitForSelector(".msg.me");
  await M.fill("#chat-text", "야 씨발아"); await M.click("#chat-send"); await wait(500);
  ok((await count("chat_messages")) === 1, "욕설 메시지는 보내지지 않음"); ok(!!(await M.$("text=표현을 바꿔 주세요")), "욕설 안내가 화면에 나옴");
  ok(/bad_words/.test((await asUser(tid, "update profiles set tprofile = tprofile || '{\"philosophy\":\"조건만남\"}' where id=$1", [tid])).error || ""), "서버: 강사 소개에 성적인 권유를 못 씀");
  const rid = (await q1("select id from chat_rooms"))[0].id;
  await asUser(tid, "select send_chat($1, '회원님 돈부터 보내세요')", [rid]);

  await M.fill("#chat-text", ""); await wait(4500);   // 안내 글이 사라진 뒤
  // 회원: 채팅에서 신고 + 차단
  await M.waitForSelector("#chat-safe"); await M.click("#chat-safe"); await M.waitForSelector("#safety"); ok(await M.$eval("#rp-go", (b) => b.disabled), "이유를 고르기 전에는 신고 버튼이 꺼짐");
  await M.selectOption("#rp-reason", "fraud"); await M.fill("#rp-detail", "돈을 요구해요"); await overflowCheck(M, "신고 창"); await shot(M, "sheet");
  await M.click("#rp-go"); await M.waitForSelector("#safety", { state: "detached" }); await wait(500);
  const rep = (await q1("select * from user_reports"))[0];
  ok(rep.target === tid && rep.reporter === mid && rep.evidence.includes("상대: 회원님 돈부터"), "신고 저장: 상대와 최근 메시지");
  ok((await count(`user_blocks where blocker='${mid}' and blocked='${tid}'`)) === 1, "신고하면서 차단");
  ok(!(await M.$("#chat-list [data-chat]")), "차단한 사람의 채팅은 목록에서 사라짐");
  ok(/chat_blocked/.test((await asUser(tid, "select send_chat($1, '왜 답이 없어요')", [rid])).error || ""), "서버: 차단당한 쪽은 메시지를 못 보냄");
  ok((await asUser(mid, "select * from find_trainers()")).rows.length === 0, "차단한 강사는 찾기에 안 나옴");
  ok(/chat_blocked/.test((await asUser(mid, "select open_chat($1)", [tid])).error || ""), "차단 중에는 새 문의도 안 됨");
  const sc = await asUser(mid, "select send_consult('서울', '', '{diet}', '') r"); ok(sc.rows[0].r.sent === 0, "차단한 강사에겐 상담 요청이 안 감");
  ok(!!(await asUser(mid, "select * from user_reports")).error && !!(await asUser(mid, "select * from user_blocks")).error, "서버: 신고·차단 표는 직접 못 읽음");
  ok(/master_only/.test((await asUser(mid, "select * from reported_users()")).error || "") && /master_only/.test((await asUser(tid, "select moderate_user($1,'dismiss')", [rep.id])).error || ""), "서버: 신고 처리는 마스터만");
  ok(/not_found/.test((await asUser(mid, "select report_user($1,'chat','abuse','')", [xid])).error || ""), "서버: 대화한 적 없는 사람은 신고 못 함");

  // 차단 풀기
  await acct(M); await M.waitForSelector("#blocked"); await overflowCheck(M, "차단한 사람"); await M.locator("#blocked").scrollIntoViewIfNeeded(); await shot(M, "blocked");
  await M.click("#blocked button"); await M.waitForSelector("#blocked", { state: "detached" }); await closeSheet(M);
  ok(!(await asUser(tid, "select send_chat($1, '안녕하세요')", [rid])).error, "차단을 풀면 다시 대화할 수 있음");

  // 마스터: 알림 → 이용 제한 → 풀기
  await X.reload(); await wait(1500); if (await X.$("#a-email")) { await X.fill("#a-email", "sx@test.kr"); await X.fill("#a-pw", "secret12"); await X.click("button[type=submit]"); }
  await X.waitForSelector("nav.nav [data-tab=master]"); ok((await count(`notifications where user_id='${xid}' and kind='report'`)) === 1, "마스터에게 신고 알림");
  await X.click("nav [data-tab=master]"); await X.waitForSelector('#ms-reports [data-user="신고강사"]'); await X.click("#ms-reports summary"); await X.locator("#ms-reports").scrollIntoViewIfNeeded(); await overflowCheck(X, "마스터 신고 목록"); await shot(X, "master");
  await X.click('#ms-reports [data-act="ban"]'); await X.waitForSelector('#ms-reports [data-act="unban"]');
  ok(/chat_banned/.test((await asUser(tid, "select send_chat($1, 'x')", [rid])).error || ""), "이용 제한: 메시지를 못 보냄"); ok((await asUser(mid, "select * from find_trainers()")).rows.length === 0, "이용 제한: 강사 찾기에 안 나옴");
  await X.click('#ms-reports [data-act="unban"]'); await wait(600); ok((await count("user_bans")) === 0 && (await asUser(mid, "select * from find_trainers()")).rows.length === 1, "제한을 풀면 되돌아옴");

  // 강사: 상담 요청서에서 차단
  await asUser(mid, "select send_consult('서울', '', '{diet}', '저녁 가능')"); await refresh(T); await sub(T, "member", "문의");
  await T.click('#consult-list [data-act="safe"]'); await T.waitForSelector("#safety"); await T.click("#bl-ask"); await T.click("#bl-go"); await wait(700);
  ok((await count(`user_blocks where blocker='${tid}'`)) === 1 && !(await T.$('#consult-list [data-consult]')), "강사: 상담 요청서에서 차단하면 목록에서 사라짐");
  await M.setViewportSize({ width: 320, height: 640 }); await asUser(tid, "select unblock_user($1)", [mid]); await sub(M, "trainers", "강사 찾기"); await sub(M, "trainers", "채팅"); await M.click("#chat-list .minfo"); await M.waitForSelector("#chat-safe"); await overflowCheck(M, "320px 채팅방"); await M.click("#chat-safe"); await M.waitForSelector("#safety"); await overflowCheck(M, "320px 신고 창"); await shot(M, "sheet-320");

  // 계정 삭제하면 신고·차단도 정리
  await asUser(tid, "select delete_my_account()"); ok((await count("user_reports")) === 0 && (await count("user_blocks")) === 0, "신고당한 사람이 탈퇴하면 신고·차단 기록도 지워짐");
  const bad = errors.filter((e) => !/status of 4/.test(e)); ok(bad.length === 0, "화면 오류 없음" + (bad.length ? " → " + bad.join(" | ") : ""));
  console.log(`통과 ${passed}`); await browser.close(); await pool.end();
})().catch(async (e) => { console.error(e, errors.slice(0, 4)); for (const [i, p] of (global.PAGES || []).entries()) await p.screenshot({ path: `${SHOTS}/fail-${i}.png` }).catch(() => {}); process.exit(1); });
