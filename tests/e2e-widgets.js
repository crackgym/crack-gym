// 홈 화면 위젯 e2e (스토어 앱만): 위젯 열쇠 · 서버 widget_feed · 눌러서 열기 · 로그아웃
// 실행: TZ=Asia/Seoul node tests/e2e-widgets.js [스크린샷 폴더]   (로컬 Postgres 16, 빈 DB)
const { chromium } = require("playwright");
const fs = require("fs");
const path = require("path");
const { handle, pool, ANON } = require("./fake");
const ROOT = path.resolve(__dirname, ".."), FILE = "http://app.test/crackgym.html", SHOTS = process.argv[2] || "/tmp/widgetshots";
fs.mkdirSync(SHOTS, { recursive: true });
const NM = ROOT + "/node_modules/";
const LIBS = { "react.production.min.js": NM + "react/umd/react.production.min.js", "react-dom.production.min.js": NM + "react-dom/umd/react-dom.production.min.js", "supabase.js": NM + "@supabase/supabase-js/dist/umd/supabase.js" };
const q1 = async (sql, a) => (await pool.query(sql, a)).rows;
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
let passed = 0; const errors = [], PAGES = [];
const ok = (c, m) => { if (!c) throw new Error("FAIL: " + m); passed++; console.log("✓", m); };
const PHONE = { viewport: { width: 440, height: 956 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, timezoneId: "Asia/Seoul", locale: "ko-KR" };
const iso = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
const addD = (n) => { const x = new Date(); x.setDate(x.getDate() + n); return iso(x); };
const at = (date, t) => new Date(`${date}T${t}:00`).toISOString();

const FAKE = (plat) => {
  window.__w = { up: [], cleared: 0, on: {}, launch: sessionStorage.getItem("__launch") };
  const P = {
    CrackWidgets: { update: async (o) => { window.__w.up.push(o); }, clear: async () => { window.__w.cleared++; } },
    FirebaseMessaging: { checkPermissions: async () => ({ receive: "denied" }), addListener: async () => ({ remove() {} }) },
    App: { addListener: async (n, f) => { window.__w.on[n] = f; return { remove() {} }; }, getLaunchUrl: async () => (window.__w.launch ? { url: window.__w.launch } : undefined), exitApp() {} },
  };
  window.Capacitor = { isNativePlatform: () => true, getPlatform: () => plat, registerPlugin: (n) => P[n] || {} };
};
async function open(browser, tag, plat) {
  const ctx = await browser.newContext(PHONE);
  await ctx.route("**/*", async (route) => {
    const req = route.request(), url = req.url();
    if (url.startsWith(FILE)) return route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: fs.readFileSync(ROOT + "/app/crackgym.html") });
    if (url.startsWith("https://test.supabase.co/")) { const buf = req.postDataBuffer(); const [status, body] = await handle(req.method(), url, req.headers(), buf ? buf.toString("utf8") : null, buf); return route.fulfill({ status, contentType: "application/json", headers: { "access-control-allow-origin": "*" }, body: body == null ? "" : JSON.stringify(body) }); }
    const name = url.split("/").pop(); return route.fulfill(LIBS[name] ? { status: 200, contentType: "application/javascript", body: fs.readFileSync(LIBS[name]) } : { status: 200, body: "" });
  });
  if (plat) await ctx.addInitScript(FAKE, plat);
  await ctx.addInitScript(require("./unfold"));
  await ctx.addInitScript((k) => { localStorage.setItem("crackgym.v1.server", JSON.stringify({ url: "https://test.supabase.co", key: k })); localStorage.setItem("crackgym.v1.tour", "*"); }, ANON);
  const p = await ctx.newPage(); p.setDefaultTimeout(8000); PAGES.push([tag, p]); p.on("pageerror", (e) => errors.push(tag + " " + e.message));
  p.on("console", (m) => { if (m.type() === "error" && !/Failed to load resource/.test(m.text())) errors.push(tag + " console " + m.text()); });
  await p.goto(FILE); await p.waitForSelector("text=로그인 없이 이 기기에서만 쓰기"); return p;
}
const signup = async (p, role, name, email) => { await p.click(".authwrap .seg >> text=가입"); await p.click(`.authwrap .seg button:has-text("${role}")`); await p.fill("#a-name", name); await p.fill("#a-email", email); await p.fill("#a-pw", "secret12"); await p.click("button[type=submit]"); await p.waitForSelector("nav.nav, #trainer-lock"); };
const login = async (p, email) => { await p.click(".authwrap .seg >> text=로그인"); await p.fill("#a-email", email); await p.fill("#a-pw", "secret12"); await p.click("button[type=submit]"); await p.waitForSelector("nav.nav"); };
const logout = async (p) => { await p.click("#my-btn"); await p.click("#acct-logout"); await p.waitForSelector("#a-email"); };
const until = async (f, m) => { for (let i = 0; i < 60; i++) { if (await f()) return ok(true, m); await wait(100); } ok(false, m); };
const reload = async (p) => { await p.reload(); await p.waitForSelector("nav.nav"); await wait(1200); };
const last = (p) => p.evaluate(() => window.__w.up[window.__w.up.length - 1] || null), count = (p) => p.evaluate(() => window.__w.up.length);
const tap = (p, u) => p.evaluate((x) => window.__w.on.appUrlOpen({ url: x }), u);
// 위젯처럼 로그인 없이 열쇠만으로 읽음
const feed = async (tok) => { const [s, b] = await handle("POST", "https://test.supabase.co/rest/v1/rpc/widget_feed", { authorization: "Bearer " + ANON }, JSON.stringify({ tok })); if (s >= 300) throw new Error("feed " + s + JSON.stringify(b)); return b; };

(async () => {
  const browser = await chromium.launch();
  const T = await open(browser, "강사", "android"); await signup(T, "강사", "김코치", "t@w.kr");
  const M = await open(browser, "회원", "ios"); await signup(M, "회원", "박회원", "m@w.kr");
  const [tid, uid] = [(await q1("select id from profiles where display_name='김코치'"))[0].id, (await q1("select id from profiles where display_name='박회원'"))[0].id];
  await q1("update profiles set sub_until = current_date + 30, plan = 'basic' where id=$1", [tid]);
  let mid = (await q1("select id from members where user_id=$1", [uid]))[0]; mid = mid ? mid.id : (await q1("insert into members(id,user_id,name,data) values('mm',$1,'박회원','{\"sex\":\"F\",\"goal\":\"diet\"}') returning id", [uid]))[0].id;
  await q1("insert into member_trainers(member_id, trainer_id) values ($1,$2)", [mid, tid]);
  await q1("insert into members(id, trainer_id, name, data) values ('u2',$1,'이회원','{\"sex\":\"F\",\"goal\":\"diet\"}')", [tid]); await q1("insert into member_trainers(member_id, trainer_id) values ('u2',$1) on conflict do nothing", [tid]);
  const pkg = (id, m, total, start, exp) => q1("insert into packages(id,trainer_id,member_id,total,starts_on,expires_on) values($1,$2,$3,$4,$5,$6)", [id, tid, m, total, addD(start), addD(exp)]);
  await pkg("p1", mid, 10, -20, 40); await pkg("gone", mid, 20, -90, -1); await pkg("p2", "u2", 2, -5, 60);
  const add = (id, m, date, t, x = {}) => q1("insert into schedules(id,trainer_id,member_id,kind,starts_at,minutes,status,note,package_id,plan) values($1,$2,$3,$4,$5,50,$6,'비밀 메모',$7,$8)", [id, tid, m, x.kind || "lesson", at(date, t), x.status || "planned", x.pkg || null, JSON.stringify(x.plan || [])]);
  await add("old", mid, addD(-2), "09:00", { pkg: "p1" }); await add("a", mid, addD(1), "10:00", { pkg: "p1", plan: [{ exId: "bench", sets: [{}] }, { name: "내 운동", sets: [] }] });
  await add("b", mid, addD(2), "11:00", { kind: "bonus" }); await add("x", mid, addD(3), "09:00", { status: "canceled", pkg: "p1" }); await add("c", "u2", addD(1), "12:00"); await add("far", mid, addD(120), "09:00");
  const asg = (id, m, title, due, self = false, done = null) => q1("insert into assignments(id,trainer_id,member_id,title,due_on,items,self,done_at) values($1,$2,$3,$4,$5,$6,$7,$8)", [id, self ? uid : tid, m, title, addD(due), JSON.stringify([{ exId: "bench", name: "x", sets: [{ r: 10 }, { r: 10 }] }]), self, done]);
  await asg("h1", mid, "가슴", 0); await asg("h2", mid, "끝낸 것", 0, false, new Date()); await q1("alter table assignments disable trigger user"); await q1("update assignments set done_at = now() where id = 'h2'"); await q1("alter table assignments enable trigger user"); await asg("h3", mid, "지난 것", -3); await asg("s1", mid, "자율", 1, true);

  // 회원
  await reload(M); await until(async () => !!(await last(M)), "로그인하면 위젯에 열쇠를 넘김");
  let w = await last(M); ok(/^[0-9a-f]{64}$/.test(w.token) && w.url === "https://test.supabase.co" && w.theme === "dark" && w.week === "time", "주소·열쇠·화면 모드를 넘김");
  ok(!(await q1("select hash from widget_tokens")).some((r) => r.hash === w.token), "서버에는 열쇠 대신 해시만 저장");
  let f = await feed(w.token);
  ok(f.role === "member" && f.sch.filter((s) => s.s > Date.now()).map((s) => s.id).join() === "a,b" && f.sch.some((s) => s.id === "old"), "회원: 내 일정만, 취소와 먼 일정 제외");
  ok(f.sch.every((s) => s.who === "김코치 강사") && f.sch.find((s) => s.id === "a").plan === "벤치프레스, 내 운동" && !/비밀|이회원/.test(JSON.stringify(f)), "강사 이름·미리 적은 운동은 보이고, 수업 메모와 다른 회원은 없음");
  ok(f.asg.map((a) => a.id).join() === "h3,h1,s1" && f.asg[1].items[0].n === "벤치프레스" && f.asg[1].items[0].c === 2, "안 끝낸 과제만(지난 것·자율학습 포함), 운동과 세트 수");
  ok(f.pk.total === 10 && f.pk.used === 1 && f.pk.exp === addD(40) && f.pk.ends.length === 1, "남은 수업: 기한 지난 수업 제외, 끝난 수업만 차감");
  await q1("delete from schedules where id='old'"); await q1("delete from packages where id in ('p1','gone')"); ok((await feed(w.token)).pk === null, "진행 중인 수업이 없으면 비움");
  ok((await feed("x".repeat(64))) === null && (await feed("")) === null, "모르는 열쇠로는 아무것도 못 읽음");
  const [st] = await handle("GET", "https://test.supabase.co/rest/v1/widget_tokens?select=*", { authorization: "Bearer " + ANON }, null); ok(st >= 400, "열쇠 표는 직접 못 읽음");

  // 눌러서 열기
  await tap(M, "crackgym://cal?date=" + addD(2)); await M.waitForSelector("nav [data-tab=schedule].on, nav [data-tab=schedule][aria-current]"); ok(true, "캘린더 위젯을 누르면 일정으로");
  await tap(M, "crackgym://assign?id=h1"); await M.waitForSelector("#as-sheet"); ok(/가슴/.test(await M.textContent("#as-sheet")), "과제 위젯을 누르면 그 과제가 열림");
  await M.click("#as-sheet >> text=닫기"); await tap(M, "https://evil.test/?cal"); await wait(200); ok(!(await M.$("#as-sheet")), "다른 주소는 무시");
  await M.evaluate((u) => sessionStorage.setItem("__launch", u), "crackgym://cal?id=a"); await reload(M); await M.waitForSelector(".modal"); ok(/벤치프레스|10:00/.test(await M.textContent(".modal")), "앱이 꺼져 있다 위젯으로 열면 로그인 확인 뒤 그 수업이 열림"); await M.evaluate(() => sessionStorage.removeItem("__launch")); await reload(M);

  // 강사
  await reload(T); await until(async () => !!(await last(T)), "강사도 열쇠를 넘김"); w = await last(T); f = await feed(w.token);
  ok(f.role === "trainer" && !f.lock && f.sch.filter((s) => s.s > Date.now()).map((s) => s.who).join() === "박회원,이회원,박회원", "강사: 내 수업과 회원 이름");
  ok(f.asg.map((a) => a.id).join() === "h3,h1" && f.pk === null && f.low.length === 1 && f.low[0].who === "이회원" && f.low[0].left === 2, "강사: 내가 준 과제, 곧 끝나는 회원");
  ok(w.week === "name", "강사 주간 위젯은 회원 이름이 기본");
  const openGear = async () => { await T.click("nav [data-tab=schedule]"); if (!(await T.$("#cal-set"))) await T.click("#cal-gear"); await T.waitForSelector("#wid-hide"); };
  await openGear(); await T.locator("#wid-set").scrollIntoViewIfNeeded(); await T.screenshot({ path: SHOTS + "/setting.png" });
  let n = await count(T); await T.click("#wid-hide"); await until(async () => (await count(T)) > n, "이름 가리기를 켜면 위젯을 바로 새로고침"); f = await feed(w.token);
  ok(f.sch.every((s) => /^[가-힣]○○$/.test(s.who)) && f.asg[0].who === "박○○" && f.low[0].who === "이○○" && !/박회원|이회원/.test(JSON.stringify(f)), "이름을 가리면 서버가 보내는 내용에도 이름이 없음");
  await T.click('#wid-week [data-v=time]'); await until(async () => (await last(T)).week === "time", "주간 위젯을 시간으로 바꾸면 바로 새로고침");
  n = await count(T); await q1("update schedules set status='canceled' where id='c'"); ok(!(await feed(w.token)).sch.some((s) => s.id === "c"), "앱을 열지 않아도 취소가 위젯 내용에 바로 반영"); await reload(T);
  await q1("update profiles set sub_until = current_date - 2 where id=$1", [tid]); f = await feed(w.token); ok(f.lock && !f.sch.length && !f.low.length, "구독이 끝난 강사는 내용을 보내지 않음"); await q1("update profiles set sub_until = current_date + 30 where id=$1", [tid]);
  await q1("update widget_tokens set updated_at = now() - interval '61 days'"); ok((await feed(w.token)) === null, "60일 동안 앱을 안 열면 열쇠가 끊김");
  await T.evaluate(() => { const k = "crackgym.v1.widget", v = JSON.parse(localStorage.getItem(k)); v.day = "2000-01-01"; localStorage.setItem(k, JSON.stringify(v)); }); await reload(T); ok((await feed(w.token)) !== null, "앱을 다시 열면 이어짐");

  // 로그아웃
  await logout(T); ok((await T.evaluate(() => window.__w.cleared)) === 1 && (await feed(w.token)) === null && !(await T.evaluate(() => localStorage.getItem("crackgym.v1.widget"))), "로그아웃하면 위젯을 비우고 서버 열쇠도 지움");
  await login(T, "m@w.kr"); await until(async () => !!(await last(T)) && (await last(T)).token !== w.token, "다른 계정으로 로그인하면 새 열쇠");
  const W = await open(browser, "웹", null); await login(W, "m@w.kr"); await W.click("nav [data-tab=schedule]"); await W.click("#cal-gear"); await W.waitForSelector("#cal-set"); ok(!(await W.$("#wid-set")), "웹에서는 위젯 설정이 안 보임");
  ok(!errors.length, "화면 오류 없음 " + errors.join(" | "));
  console.log(`\n${passed}개 통과`); await browser.close(); await pool.end();
})().catch(async (e) => { console.error(e.message, errors); for (const [t, p] of PAGES) await p.screenshot({ path: `${SHOTS}/fail-${t}.png` }).catch(() => {}); process.exit(1); });
