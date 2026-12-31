// 휴대폰 캘린더 자동 등록 e2e (스토어 앱만, 켠 사람만, 앱 → 휴대폰 한 방향)
// 실행: TZ=Asia/Seoul node tests/e2e-phonecal.js [스크린샷 폴더]   (로컬 Postgres 16, 빈 DB)
// 가짜 휴대폰 캘린더: @ebarooni/capacitor-calendar의 아이폰·안드로이드 동작(종일 일정 시각, 빈 calendarIds, 권한)을 흉내 냄. 기기 저장(localStorage)에 두어 새로고침해도 남음
const { chromium } = require("playwright");
const fs = require("fs");
const path = require("path");
const { handle, pool, ANON } = require("./fake");
const ROOT = path.resolve(__dirname, ".."), FILE = "http://app.test/crackgym.html", SHOTS = process.argv[2] || "/tmp/phonecalshots";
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
  const load = () => JSON.parse(localStorage.getItem("__cal") || '{"perm":"prompt","answer":"granted","asked":0,"n":100,"cals":[{"id":"1","title":"개인"}],"ev":[{"id":"9","calendarId":"1","title":"치과","description":"개인 메모","startDate":4e12,"endDate":4e12,"isAllDay":false}]}');
  const save = (s) => localStorage.setItem("__cal", JSON.stringify(s));
  if (!localStorage.getItem("__cal")) save(load());
  window.__cal = { load, save };
  const DAY = 864e5, android = plat === "android", mid = (t) => { const d = new Date(t); return +new Date(d.getFullYear(), d.getMonth(), d.getDate()); };
  const fix = (e) => { if (!e.isAllDay) return e; const s = mid(e.startDate); if (!android) return { ...e, startDate: s, endDate: s + DAY - 1000 }; const d = new Date(s), u = Date.UTC(d.getFullYear(), d.getMonth(), d.getDate()); return { ...e, startDate: u, endDate: u + DAY }; };
  const need = (s) => { if (s.perm !== "granted") throw new Error("permission"); };
  const cal = {
    checkPermission: async () => ({ result: load().perm }),
    requestFullCalendarAccess: async () => { const s = load(); s.asked++; if (s.perm === "prompt") s.perm = s.answer; save(s); return { result: s.perm }; },
    listCalendars: async () => { const s = load(); need(s); return { result: s.cals.map((c) => ({ ...c, allowsContentModifications: android ? null : true, isSubscribed: android ? null : false })) }; },
    fetchAllCalendarSources: async () => ({ result: [{ id: "bad" }, { id: "local" }] }),
    createCalendar: async (o) => { const s = load(); need(s); if (android && (!o.accountName || !o.ownerAccount || !/^#/.test(o.color))) throw new Error("args"); if (s.noCloud && o.sourceId !== "local") throw new Error("source"); const id = String(++s.n); s.cals.push({ id, title: o.title }); save(s); return { id }; },
    listEventsInRange: async ({ from, to, calendarIds }) => { const s = load(); need(s); return { result: s.ev.filter((e) => (!calendarIds || !calendarIds.length || calendarIds.includes(e.calendarId)) && e.startDate < to && e.endDate > from) }; },
    createEvent: async (o) => { const s = load(); need(s); if (typeof o.calendarId !== "string") throw new Error("calendarId"); const id = String(++s.n); s.ev.push({ ...fix(o), id, creationDate: s.n }); save(s); return { id }; },
    modifyEvent: async ({ id, ...o }) => { const s = load(); need(s); const i = s.ev.findIndex((e) => e.id === id); if (i < 0) throw new Error("nf"); s.ev[i] = fix({ ...s.ev[i], ...o }); s.mod = (s.mod || 0) + 1; save(s); },
    deleteEventsById: async ({ ids }) => { const s = load(); need(s); s.ev = s.ev.filter((e) => !ids.includes(e.id)); save(s); return { result: { deleted: ids, failed: [] } }; },
  };
  window.Capacitor = { isNativePlatform: () => true, getPlatform: () => plat, registerPlugin: (n) => (n === "CapacitorCalendar" ? cal : n === "FirebaseMessaging" ? { checkPermissions: async () => ({ receive: "denied" }), addListener: async () => ({ remove() {} }) } : {}) };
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
const gear = async (p) => { await p.click("nav [data-tab=schedule]"); if (!(await p.$("#cal-set"))) await p.click("#cal-gear"); await p.waitForSelector("#cal-set"); };
const cal = (p) => p.evaluate(() => window.__cal.load());
const mine = async (p) => (await cal(p)).ev.filter((e) => e.calendarId !== "1").sort((a, b) => a.startDate - b.startDate);
const titles = async (p) => (await mine(p)).map((e) => e.title).join(" / ");
const until = async (f, m) => { for (let i = 0; i < 60; i++) { if (await f()) return ok(true, m); await wait(100); } ok(false, m); };
const reload = async (p) => { await p.reload(); await p.waitForSelector("nav.nav"); await wait(1200); };
const shotSet = async (p, n) => { await p.locator("#pcal").scrollIntoViewIfNeeded(); await wait(150); await p.screenshot({ path: `${SHOTS}/${n}.png` }); };

(async () => {
  const browser = await chromium.launch();
  const T = await open(browser, "강사", "android"); await signup(T, "강사", "김코치", "t@pc.kr");
  const M = await open(browser, "회원", "ios"); await signup(M, "회원", "박회원", "m@pc.kr");
  const [tid, uid] = [(await q1("select id from profiles where display_name='김코치'"))[0].id, (await q1("select id from profiles where display_name='박회원'"))[0].id];
  await q1("update profiles set sub_until = current_date + 30, plan = 'basic' where id=$1", [tid]);
  let mid = (await q1("select id from members where user_id=$1", [uid]))[0]; mid = mid ? mid.id : (await q1("insert into members(id,user_id,name,data) values('mm',$1,'박회원','{\"sex\":\"F\",\"goal\":\"diet\"}') returning id", [uid]))[0].id;
  await q1("insert into member_trainers(member_id, trainer_id) values ($1,$2)", [mid, tid]);
  await q1("insert into members(id, trainer_id, name, data) values ('u2',$1,'이회원','{\"sex\":\"F\",\"goal\":\"diet\"}')", [tid]); await q1("insert into member_trainers(member_id, trainer_id) values ('u2',$1) on conflict do nothing", [tid]);
  const add = (id, m, date, t, kind = "lesson", status = "planned") => q1("insert into schedules(id,trainer_id,member_id,kind,starts_at,minutes,status,note) values($1,$2,$3,$4,$5,50,$6,'비밀 메모')", [id, tid, m, kind, at(date, t), status]);
  await add("a", mid, addD(1), "10:00"); await add("b", mid, addD(2), "11:00", "bonus"); await add("c", "u2", addD(3), "12:00"); await add("x", mid, addD(4), "09:00", "lesson", "canceled"); await add("far", mid, addD(120), "09:00"); await add("old", mid, addD(-3), "09:00");
  await q1("insert into assignments(id,trainer_id,member_id,title,due_on) values('h1',$1,$2,'스쿼트 3세트',$3)", [tid, mid, addD(5)]);

  // 회원 (아이폰)
  await reload(M); await gear(M);
  ok(!(await M.isChecked("#pcal-on")) && (await cal(M)).asked === 0 && (await mine(M)).length === 0, "처음에는 꺼져 있고 권한을 묻지 않음");
  await M.evaluate(() => { const s = window.__cal.load(); s.noCloud = true; window.__cal.save(s); });
  await M.click("#pcal-on"); await until(async () => (await mine(M)).length === 2, "켜면 내 예정 수업·보강만 들어감(취소·지난 일정·90일 뒤 제외, iCloud가 없어도 만들어짐)");
  ok((await titles(M)) === "수업 · 김코치 강사 / 보강 · 김코치 강사", "회원 제목: " + (await titles(M)));
  let e = (await mine(M))[0]; ok(e.startDate === +new Date(at(addD(1), "10:00")) && e.endDate - e.startDate === 50 * 6e4 && !/비밀/.test(JSON.stringify(e)), "시간이 맞고 수업 메모는 들어가지 않음");
  ok((await cal(M)).cals.filter((c) => c.title === "Crack GYM").length === 1 && (await cal(M)).ev.some((x) => x.title === "치과"), "별도 캘린더 하나, 개인 일정 그대로"); await shotSet(M, "member-on");
  await M.click("#pcal-task"); await until(async () => /과제 기한 · 스쿼트 3세트/.test(await titles(M)), "‘과제 기한도 넣기’를 켜면 종일 일정으로 들어감");
  let mod = (await cal(M)).mod || 0; await reload(M); ok(((await cal(M)).mod || 0) === mod && (await mine(M)).length === 3, "아이폰: 바뀐 것이 없으면 다시 열어도 고치거나 두 번 넣지 않음");
  await q1("update schedules set starts_at=$1 where id='a'", [at(addD(1), "15:30")]); await q1("update schedules set status='canceled' where id='b'"); await add("n", mid, addD(6), "08:00");
  await reload(M); e = await mine(M); ok(e.length === 3 && e[0].startDate === +new Date(at(addD(1), "15:30")) && !/보강/.test(await titles(M)), "앱에서 바뀐 시간·취소·새 수업이 앱을 열 때 맞춰짐");
  await M.evaluate(() => { const s = window.__cal.load(), L = s.ev.filter((x) => x.calendarId !== "1"); L[0].startDate += 36e5; L[0].title = "내가 고침"; s.ev = s.ev.filter((x) => x !== L[1]); s.ev.push({ ...L[2], id: "dup", creationDate: 9999 }); window.__cal.save(s); });
  await reload(M); e = await mine(M); ok(e.length === 3 && e[0].title === "수업 · 김코치 강사" && e[0].startDate === +new Date(at(addD(1), "15:30")) && !e.some((x) => x.id === "dup"), "휴대폰에서 고치거나 지운 일정은 앱 내용으로 돌아가고, 두 번 들어간 것은 하나로");
  ok(+(await q1("select count(*) from schedules where status='planned'"))[0].count === 5, "휴대폰 캘린더를 고쳐도 앱 일정은 그대로");
  await q1("insert into schedules(id,trainer_id,member_id,kind,starts_at,minutes) values('soon',$1,$2,'lesson',$3,50)", [tid, mid, at(addD(0), "00:00")]); await reload(M);
  ok((await mine(M)).length === 4, "오늘 일정은 시간이 지났어도 들어감");

  // 권한이 꺼짐 / 거절
  await M.evaluate(() => { const s = window.__cal.load(); s.perm = "denied"; window.__cal.save(s); }); await reload(M); await gear(M);
  ok(/권한이 꺼져/.test(await M.textContent("#pcal-msg")), "나중에 권한을 끄면 이유를 알려 줌"); await M.evaluate(() => { const s = window.__cal.load(); s.perm = "granted"; window.__cal.save(s); });
  await reload(M); await gear(M);

  // 강사 (안드로이드)
  await T.evaluate(() => { const s = window.__cal.load(); s.answer = "denied"; window.__cal.save(s); }); await reload(T); await gear(T); await T.click("#pcal-on"); await T.waitForSelector("#pcal-msg.errtxt");
  ok(!(await T.isChecked("#pcal-on")) && (await mine(T)).length === 0, "권한을 거절하면 켜지지 않음"); await shotSet(T, "denied");
  await T.evaluate(() => { const s = window.__cal.load(); s.perm = "prompt"; s.answer = "granted"; window.__cal.save(s); });
  await T.click("#pcal-on"); await until(async () => (await mine(T)).length === 4, "강사: 내가 하는 수업이 모두 들어감");
  ok(/수업 · 박회원/.test(await titles(T)) && /수업 · 이회원/.test(await titles(T)), "강사 제목에 회원 이름");
  await T.click("#pcal-task"); await until(async () => /과제 기한 · 박회원/.test(await titles(T)), "강사도 과제 기한을 켤 수 있음"); await shotSet(T, "trainer-on");
  mod = (await cal(T)).mod || 0; await reload(T); ok(((await cal(T)).mod || 0) === mod && (await mine(T)).length === 5, "안드로이드: 종일 일정(UTC)도 다시 고치거나 두 번 넣지 않음");
  await gear(T); await T.click("#pcal-hide"); await until(async () => !/회원/.test(await titles(T)), "‘회원 이름 가리기’를 켜면 들어간 일정에서도 이름이 사라짐");
  const n0 = (await mine(T)).length; await q1("update profiles set sub_until = current_date - 1 where id=$1", [tid]); await T.reload(); await T.waitForSelector("#trainer-lock"); await wait(1200); ok((await mine(T)).length === n0, "구독이 끝나 잠긴 동안에는 그대로 둠");
  await q1("update profiles set sub_until = current_date + 30 where id=$1", [tid]); await reload(T); await gear(T); await T.click("#pcal-on"); await until(async () => (await mine(T)).length === 0 && (await cal(T)).ev.some((x) => x.title === "치과"), "끄면 앱이 넣은 일정만 지워지고 개인 일정은 남음");

  // 로그아웃, 인터넷 없음, 다른 계정
  await M.evaluate(() => { const s = window.__cal.load(), c = s.cals.find((x) => x.title === "Crack GYM").id; s.ev.push({ id: "77", calendarId: c, title: "다른 계정", description: "[cg:ffffffff:sz]", startDate: Date.now() + 1e8, endDate: Date.now() + 1.1e8, isAllDay: false }); window.__cal.save(s); });
  await reload(M); ok((await titles(M)).includes("다른 계정"), "같은 캘린더에 있는 다른 계정의 일정은 건드리지 않음");
  await logout(M); await until(async () => (await titles(M)) === "다른 계정", "로그아웃하면 이 계정 일정만 지워짐");
  await login(M, "m@pc.kr"); await until(async () => (await mine(M)).length === 5, "다시 로그인하면 이 휴대폰 설정대로 다시 들어감");
  await M.evaluate(() => { const k = "crackgym.v1.auth", a = JSON.parse(localStorage.getItem(k)); a.expires_at = 1; localStorage.setItem(k, JSON.stringify(a)); });
  await M.context().route("**/auth/v1/token**", (r) => r.abort()); await M.reload(); await wait(2500); ok((await mine(M)).length === 5, "인터넷이 없어 로그인 확인을 못 해도 일정은 지우지 않음");

  // 웹에서는 보이지 않음
  const W = await open(browser, "웹", null); await login(W, "t@pc.kr"); await gear(W); ok(!(await W.$("#pcal")), "웹(스토어 앱 아님)에서는 설정이 보이지 않음");
  ok(await T.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "가로로 넘치지 않음");
  const bad = errors.filter((x) => !/Failed to fetch/.test(x)); ok(bad.length === 0, "화면 오류 없음 " + bad.join(" | ")); // Failed to fetch: 위에서 일부러 끊은 인터넷
  console.log(`통과 ${passed}`); await browser.close(); await pool.end();
})().catch(async (e) => { console.error(e, errors.slice(0, 4)); for (const [t, p] of PAGES) { await p.screenshot({ path: `${SHOTS}/fail-${t}.png` }).catch(() => {}); console.log(t, await cal(p).then((s) => JSON.stringify(s.ev.map((x) => [x.title, new Date(x.startDate).toISOString()]))).catch(() => "")); } process.exit(1); });
