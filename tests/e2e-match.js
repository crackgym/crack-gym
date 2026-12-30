// 템트와 맞춘 화면 e2e: 큰 탭 · 한 줄 회원 목록 · 추가+ · 접는 카드 · 상단 메뉴 · 알림 창 · 안내글 X · 바닥 회사 정보는 홈에만
// 실행: TZ=Asia/Seoul node tests/e2e-match.js [스크린샷 폴더]   (e2e-fit.js처럼 로컬 Postgres 16, 빈 DB)
const { chromium } = require("playwright"), fs = require("fs"), path = require("path");
const { users, handle, pool, ANON } = require("./fake");
const ROOT = path.resolve(__dirname, ".."), NM = ROOT + "/node_modules/", FILE = "https://app.test/", KEY = "crackgym.v1", SHOTS = process.argv[2] || "/tmp/matchshots";
const LIBS = { "react.production.min.js": NM + "react/umd/react.production.min.js", "react-dom.production.min.js": NM + "react-dom/umd/react-dom.production.min.js", "supabase.js": NM + "@supabase/supabase-js/dist/umd/supabase.js" };
const wait = (ms) => new Promise((r) => setTimeout(r, ms)), errors = [], PAGES = []; let passed = 0;
const ok = (c, m) => { if (!c) throw new Error("FAIL: " + m); passed++; console.log("✓", m); };
const q = async (s, a) => (await pool.query(s, a)).rows;
const PHONE = { width: 440, height: 956 }, DESK = { width: 1440, height: 900 };
async function open(b, { view = PHONE, tour, theme } = {}) {
  const ctx = await b.newContext({ viewport: view, isMobile: view === PHONE, hasTouch: view === PHONE, timezoneId: "Asia/Seoul", locale: "ko-KR" });
  await ctx.route("**/*", async (r) => {
    const x = r.request(), u = x.url(); if (u === FILE) return r.fulfill({ contentType: "text/html; charset=utf-8", body: fs.readFileSync(ROOT + "/app/crackgym.html") });
    if (u.startsWith("https://test.supabase.co/")) { const f = x.postDataBuffer(), [status, body] = await handle(x.method(), u, x.headers(), f ? f.toString("utf8") : null, f); return r.fulfill({ status, contentType: "application/json", headers: { "access-control-allow-origin": "*" }, body: body == null ? "" : JSON.stringify(body) }); }
    const n = u.split("/").pop(); return LIBS[n] ? r.fulfill({ contentType: "application/javascript", body: fs.readFileSync(LIBS[n]) }) : r.fulfill({ status: 200, body: "" });
  });
  await ctx.addInitScript(([k, key, t, th]) => { localStorage.setItem(key + ".server", JSON.stringify({ url: "https://test.supabase.co", key: k })); if (!t) localStorage.setItem(key + ".tour", "*"); if (th) localStorage.setItem(key + ".theme", th); }, [ANON, KEY, tour, theme]);
  const p = await ctx.newPage(); PAGES.push(p); p.setDefaultTimeout(8000); p.on("pageerror", (e) => errors.push(e.message));
  await p.goto(FILE); await p.waitForSelector("#a-email");
  p.login = async (e) => { await p.fill("#a-email", e); await p.fill("#a-pw", "secret12"); await p.click("form button[type=submit]"); await p.waitForSelector("nav.nav"); await wait(500); };
  p.tab = async (k) => { await p.click(`nav [data-tab=${k}]`); await wait(200); };
  p.shot = (n) => p.screenshot({ path: `${SHOTS}/${n}.png` });
  return p;
}
const signup = async (p, role, name, email) => { await p.click(".authwrap .seg >> text=가입"); await p.click(`.authwrap .seg button:has-text("${role}")`); await p.fill("#a-name", name); await p.fill("#a-email", email); await p.fill("#a-pw", "secret12"); await p.click("button[type=submit]"); await p.waitForSelector("nav.nav, #trainer-lock"); };
const fits = (p, m) => p.evaluate(() => document.documentElement.scrollWidth <= innerWidth && [...document.querySelectorAll(".top button, .top input, .findbar *, .notebar *, .tiles button")].every((e) => { const r = e.getBoundingClientRect(); return !r.width || (r.left >= -1 && r.right <= innerWidth + 1); })).then((v) => ok(v, "안 넘침: " + m));
(async () => {
  fs.mkdirSync(SHOTS, { recursive: true });
  const b = await chromium.launch(), S = await open(b); await signup(S, "강사", "김코치", "t@m.kr"); await signup(await open(b), "회원", "강예시", "m@m.kr");
  const tid = (await q("select id from profiles where display_name='김코치'"))[0].id, uid = (await q("select id from profiles where display_name='강예시'"))[0].id;
  await q("update profiles set sub_until=current_date+30, plan='standard' where id=$1", [tid]);
  for (const [i, n] of ["강예시", "김예시", "박예시"].entries()) { await q("insert into members(id,trainer_id,name,data) values($1,$2,$3,$4)", ["u" + i, tid, n, JSON.stringify({ sex: "F", goal: "diet", phone: "010-1234-000" + i })]); await q("insert into member_trainers(member_id,trainer_id) values($1,$2) on conflict do nothing", ["u" + i, tid]); }
  await q("insert into packages(id,trainer_id,member_id,total,per_days,starts_on,expires_on) values('p0',$1,'u0',10,7,current_date,current_date+60)", [tid]);
  await q("delete from notifications");
  for (const [k, t] of [["request", "수업 일정 요청"], ["submitted", "과제 제출"], ["chat", "새 채팅"], ["consult", "상담 요청"]]) await q("insert into notifications(user_id,kind,title,body) values($1,$2,$3,'예시')", [tid, k, t]);
  await q("insert into notifications(user_id,kind,title,body) values($1,'link','다른 사람 알림','예시')", [uid]);
  await S.context().close(); const unread = async (id) => +(await q("select count(*) from notifications where user_id=$1 and not read", [id]))[0].count;

  // 휴대폰
  const p = await open(b); await p.login("t@m.kr"); ok(await p.isVisible("#biz-info") && await p.isVisible("#foot-legal"), "홈 아래에는 회사 정보와 약관");
  for (const k of ["schedule", "member"]) { await p.tab(k); ok(!(await p.$("#biz-info")) && (await p.$$(".seg.tiles button svg path[d]")).length === (await p.$$(".seg.tiles button")).length, k + ": 그림 있는 큰 탭, 회사 정보 없음"); }
  ok((await p.$$(".seg.tiles button")).length === 6 && (await p.textContent(".seg.tiles")).includes("문의"), "크랙의 문의 화면은 그대로 있음");
  ok(!(await p.$(".mbtns")) && (await p.textContent('.card button[aria-label="회원 추가"]')) === "추가+", "회원 목록: 줄마다 버튼 없음, 추가+"); await p.shot("phone-list");
  await p.click('.mlrow[data-member="강예시"] .minfo'); await p.waitForSelector("#m-back"); ok(!(await p.isVisible("#m-name")), "줄을 누르면 회원 화면, 회원 정보는 접힘"); ok((await p.$$("#pkg-new")).length === 1, "수업·세션 칸은 하나");
  await p.click('[data-fold="회원 정보"] .foldh'); ok(await p.isVisible("#m-name"), "누르면 펼침"); await p.click('[data-fold="회원 정보"] .foldh'); ok(!(await p.isVisible("#m-name")), "다시 누르면 접힘"); await p.shot("phone-detail");
  await p.click("#pkg-new"); ok(await p.isVisible("#pkg-form"), "추가+: 새 수업 개설"); await p.click("#pkg-new"); ok(!(await p.$("#pkg-form")), "닫기");
  await p.tab("home"); await p.click("#top-find"); await p.fill("#top-q", "0001"); ok((await p.$$eval("[data-find]", (x) => x.map((e) => e.dataset.find))).join() === "김예시", "전화번호로 회원 찾기"); await p.shot("phone-find"); await p.click("[data-find]"); await p.waitForSelector("#m-back"); ok((await p.textContent("#sub-member")).includes("김예시"), "고르면 그 회원 화면");
  await p.click("#my-btn"); ok((await p.$$eval("#my-menu [role=menuitem]", (x) => x.map((e) => e.textContent))).join() === "마이페이지,로그아웃", "내 메뉴: 마이페이지·로그아웃"); await p.shot("phone-menu"); await p.click(".mmenu-bg");
  await p.click("#bell"); await p.waitForSelector("#notify"); await wait(300); ok(await unread(tid) === 4, "알림: 열기만 하면 안 읽은 채로"); await p.shot("phone-notify");
  ok((await p.$$eval("#note-type option", (x) => x.map((e) => e.textContent))).join() === "전체 알림,일정 요청,과제,채팅,상담 요청", "있는 종류만 고르기 (채팅·상담 포함)");
  await p.selectOption("#note-type", "chat"); await p.click("#note-all"); await wait(300); ok(await unread(tid) === 3, "고른 종류만 모두 읽음"); await p.selectOption("#note-type", "");
  await p.click('[data-type="task"] [data-act="read"]'); await wait(300); ok(await unread(tid) === 2, "하나만 읽음"); await p.click('[data-type="consult"] [data-act="go"]'); await p.waitForSelector("#inbox"); await wait(300); ok(await unread(tid) === 1, "상담 요청 보기: 문의 화면으로, 읽음");
  const c = await pool.connect(); await c.query("begin"); await c.query("set local role authenticated"); await c.query("select set_config('request.jwt.claim.sub',$1,true)", [tid]); await c.query("select read_notes(array(select id from notifications))"); await c.query("commit"); c.release();
  await q("select 1"); ok(await unread(uid) === 1, "서버: 남의 알림은 읽음으로 못 바꿈");
  for (const w of [390, 360, 320]) { await p.setViewportSize({ width: w, height: 760 }); await p.tab("member"); await fits(p, w + "px 회원 관리"); await p.tab("home"); if (!(await p.$(".findbar"))) await p.click("#top-find"); await fits(p, w + "px 검색줄"); await p.click("#bell"); await fits(p, w + "px 알림"); await p.click("#notify >> text=닫기"); }
  await p.context().close();

  // PC
  for (const theme of ["dark", "pastel"]) {
    const d = await open(b, { view: DESK, theme }); await d.login("t@m.kr"); ok((await d.textContent(".whoname")).trim() === "김코치 강사", "PC: 이름과 역할");
    await d.tab("member"); ok(!(await d.$(".foldh")) && await d.isVisible("#m-name") && !(await d.$("#ml-q")) && (await d.$$("#pkg-new")).length === 1, "PC: 카드는 펼침, 검색창은 위에 하나");
    await d.fill("#top-q", "박예시"); await wait(150); ok((await d.$$(".mlrow")).length === 1, "PC: 위에서 찾으면 목록을 바로 거름"); await d.press("#top-q", "Escape"); ok((await d.$$(".mlrow")).length === 3, "Esc로 지우기");
    await d.click("#top-add"); ok(!!(await d.$("#new-name")), "PC: 상단 회원 추가"); await d.click(".addbar >> text=취소"); await d.shot("pc-" + theme); await d.context().close();
  }

  // 회원
  const m = await open(b, { tour: true }); await m.login("m@m.kr"); await m.waitForSelector("#tour-x"); await m.shot("phone-tour"); await m.click("#tour-x"); await wait(300); ok(!(await m.$("#tour")), "안내글 X로 닫기");
  await m.reload(); await m.waitForSelector("nav.nav"); await wait(600); ok(!(await m.$("#tour")) && users.get("m@m.kr").meta.tour === true, "닫은 안내글은 다시 안 뜨고 계정에도 저장");
  ok(!(await m.$("#top-find")) && !(await m.$("#top-add")), "회원: 회원 찾기·추가 없음"); await m.tab("trainers"); ok((await m.$$eval("#trainers > .tiles button", (x) => x.map((e) => e.textContent))).join() === "내 강사,강사 찾기,채팅", "강사 탭: 내 강사·강사 찾기·채팅 큰 탭"); await m.shot("phone-trainers");
  await m.click('#trainers > .tiles button:has-text("강사 찾기")'); await wait(300); await m.shot("phone-findtr"); for (const w of [360, 320]) { await m.setViewportSize({ width: w, height: 760 }); await fits(m, w + "px 강사 찾기"); } await m.context().close();

  // 마스터
  await q("update profiles set is_master=true where id=$1", [tid]); await signup(await open(b), "강사", "이코치", "t2@m.kr");
  const x = await open(b); await x.login("t@m.kr"); await x.tab("master"); ok(!(await x.$("#ms-trainers select")), "마스터: 강사는 한 줄 목록"); await x.click('[data-user="이코치"] .mrow'); await x.click('[data-user="이코치"] >> text=+1개월'); await wait(600);
  ok((await q("select sub_until > current_date as on from profiles where display_name='이코치'"))[0].on, "마스터: 눌러서 펼치고 구독 +1개월"); await x.shot("phone-master"); await fits(x, "마스터");
  ok(!errors.length, "페이지 오류 없음 " + errors.join(" | ")); console.log(`\n${passed}개 통과`); await b.close(); await pool.end();
})().catch(async (e) => { console.error(e.message, errors); for (const [i, p] of PAGES.entries()) if (!p.isClosed()) await p.screenshot({ path: `${SHOTS}/FAIL-${i}.png` }).catch(() => {}); process.exit(1); });
