// 스토어 등록용 스크린샷 (가짜 데모 데이터, 스토어 앱 화면 = 결제 화면 없음)
// TZ=Asia/Seoul node tests/store-shots.js <폴더> [ios|android]
//   ios: 1320×2868 (6.9인치 아이폰) · android: 1100×2200 (구글 플레이 휴대전화, 2:1 이하)
const { chromium } = require("playwright");
const fs = require("fs"); const path = require("path");
const { handle, pool, ANON } = require("./fake");
const ROOT = path.resolve(__dirname, ".."); const FILE = "file://" + ROOT + "/app/crackgym.html";
const OUT = process.argv[2]; fs.mkdirSync(OUT, { recursive: true });
const NM = ROOT + "/node_modules/";
const LIBS = { "react.production.min.js": NM + "react/umd/react.production.min.js", "react-dom.production.min.js": NM + "react-dom/umd/react-dom.production.min.js", "supabase.js": NM + "@supabase/supabase-js/dist/umd/supabase.js" };
async function setup(ctx) { await ctx.route("**/*", async (route) => { const req = route.request(); const url = req.url();
  if (url.startsWith("file://")) return route.continue();
  if (url.startsWith("https://test.supabase.co/")) { const buf = req.postDataBuffer(); const [status, body] = await handle(req.method(), url, req.headers(), buf ? buf.toString("utf8") : null, buf);
    if (body && body.__raw) return route.fulfill({ status, contentType: body.mime, headers: { "access-control-allow-origin": "*" }, body: body.__raw });
    return route.fulfill({ status, contentType: "application/json", headers: { "access-control-allow-origin": "*" }, body: body == null ? "" : JSON.stringify(body) }); }
  const name = url.split("/").pop(); if (LIBS[name]) return route.fulfill({ status: 200, contentType: "application/javascript", body: fs.readFileSync(LIBS[name]) });
  return route.fulfill({ status: 200, body: "" }); }); }
const q = async (s, a) => (await pool.query(s, a)).rows;
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const iso = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
const addD = (n) => { const x = new Date(); x.setDate(x.getDate() + n); return iso(x); };
const at = (date, t) => new Date(`${date}T${t}:00`).toISOString();
const KIND = process.argv[3] || "ios";
const PHONE = { viewport: KIND === "android" ? { width: 440, height: 880 } : { width: 440, height: 956 }, deviceScaleFactor: KIND === "android" ? 2.5 : 3, isMobile: true, hasTouch: true, timezoneId: "Asia/Seoul", locale: "ko-KR" };
async function open(browser) { const ctx = await browser.newContext(PHONE); await setup(ctx); const p = await ctx.newPage(); p.setDefaultTimeout(8000); p.on("pageerror", (e) => console.log("PAGEERR", e.message));
  await ctx.addInitScript(() => { window.Capacitor = { isNativePlatform: () => true, getPlatform: () => "ios", registerPlugin: () => ({ checkPermissions: async () => ({ receive: "denied" }), addListener: async () => ({}) }) }; });
  await ctx.addInitScript((k) => { localStorage.setItem("crackgym.v1.server", JSON.stringify({ url: "https://test.supabase.co", key: k })); if (!sessionStorage.getItem("cg-tour")) localStorage.setItem("crackgym.v1.tour", "*"); }, ANON);
  await p.goto(FILE); await p.waitForSelector("text=로그인 없이 이 기기에서만 쓰기"); return p; }
async function signup(p, role, name, email) { await p.click(".authwrap .seg >> text=가입"); await p.click(`.authwrap .seg button:has-text("${role}")`);
  await p.fill("#a-name", name); await p.fill("#a-email", email); await p.fill("#a-pw", "secret12"); await p.click("button[type=submit]"); await p.waitForSelector("nav.nav, #trainer-lock"); }
const shot = (p, n) => p.screenshot({ path: `${OUT}/${n}.png` });
async function refresh(p) { while (await p.$(".modal-bg")) { await p.keyboard.press("Escape"); await wait(150); }
  await p.click("#my-btn"); await p.click("#menu-my"); await p.click("text=서버에서 새로고침"); await wait(900); await p.click(".sheet >> text=닫기"); await wait(400); }
async function relog(p, email) { await p.reload(); await p.waitForSelector("nav.nav, #a-email"); await wait(1500);
  if (!(await p.$("nav.nav"))) { await p.fill("#a-email", email); await p.fill("#a-pw", "secret12"); await p.click("form button[type=submit]"); await p.waitForSelector("nav.nav"); }
  await wait(1200); }
const SUB = { assign: ["schedule", "과제"], trainersOld: ["member", "내 강사"] };
const tab = async (p, k) => { if (SUB[k]) { await p.click(`nav [data-tab=${SUB[k][0]}]`); await wait(250); await p.click(`#sub-${SUB[k][0]} > .seg button:has-text("${SUB[k][1]}")`); } else await p.click(`nav [data-tab=${k}]`); await wait(300); };

(async () => {
  for (const t of ["notifications", "requests", "assignments", "schedules", "packages", "sessions", "measurements", "member_aliases", "member_trainers", "members", "exercises", "profiles"]) await pool.query(`delete from public.${t}`);
  const browser = await chromium.launch();
  const T = await open(browser); await signup(T, "강사", "강코치", "coach@demo.kr");
  const tid = (await q("select id from profiles where display_name='강코치'"))[0].id;
  await q(`update profiles set sub_until = current_date + 30, plan='standard', tprofile=$2 where id=$1`, [tid, JSON.stringify({ nickname: "코치 강", philosophy: "무리하지 않고, 오래, 꾸준히", career: "퍼스널 트레이너 8년\n재활·체형 교정 전문", certs: "생활스포츠지도사 2급\nNSCA-CPT" })]);
  await T.click("#lock-check"); await T.waitForSelector("nav.nav");
  const NAMES = ["김하늘", "이준호", "박서연", "최민재", "정지우", "한도윤", "윤예린", "오현우", "서유나", "임태오", "장소희", "문시우"];
  const ids = [];
  for (let i = 0; i < NAMES.length; i++) { const id = "dm" + i; ids.push(id);
    await q("insert into members(id, trainer_id, name, data) values ($1,$2,$3,$4)", [id, tid, NAMES[i], JSON.stringify({ sex: i % 2 ? "M" : "F", goal: ["diet", "lean", "maintain", "bulk"][i % 4], birth: "199" + (i % 9) + "-0" + (1 + i % 9) + "-15", restingHR: 60 + i, hrFormula: "tanaka", zoneMethod: "karvonen", activityMode: "auto", activityManual: 1.55, meals: 4, memo: "" })]);
    await q("insert into member_trainers(member_id, trainer_id) values ($1,$2) on conflict do nothing", [id, tid]);
    await q("insert into packages(id, trainer_id, member_id, total, per_days, starts_on, expires_on) values ($1,$2,$3,$4,7,current_date-21,current_date+120)", ["pk" + i, tid, id, [20, 30, 10, 20, 30, 20, 10, 20, 30, 20, 10, 20][i]]);
  }
  // 지난 3주 + 이번 주 + 다음 2주 일정
  const SLOTS = [["07:00", 0], ["09:00", 1], ["10:30", 2], ["12:00", 3], ["14:00", 4], ["16:30", 5], ["18:00", 6], ["19:30", 7], ["21:00", 8]];
  let n = 0; const mon = (() => { const d = new Date(); const w = (d.getDay() + 6) % 7; d.setDate(d.getDate() - w); return d; })();
  for (let wk = -3; wk <= 2; wk++) for (let dd = 0; dd < 6; dd++) for (const [t, k] of SLOTS) {
    if ((dd * 3 + k + wk) % 4 === 0) continue; if (dd === 5 && k > 4) continue;
    const d = new Date(mon); d.setDate(d.getDate() + wk * 7 + dd); const ds = iso(d);
    const mi = (k + dd * 2 + (wk + 3)) % NAMES.length; const kind = (k + dd) % 9 === 4 ? "bonus" : "lesson";
    const status = wk < 0 && (n % 23 === 5) ? "noshow" : "planned";
    await q("insert into schedules(id, trainer_id, member_id, kind, starts_at, minutes, status, package_id) values ($1,$2,$3,$4,$5,50,$6,$7)", ["s" + n++, tid, ids[mi], kind, at(ds, t), status, kind === "lesson" ? "pk" + mi : null]);
  }
  const item = (name, muscle, w, r) => ({ exId: name, name, muscle, cat: "웨이트", sets: [{ w, r, rir: 2 }, { w, r, rir: 2 }, { w, r, rir: 1 }] });
  const A = [["하체 홈트", 0, addD(1), null], ["코어 루틴", 0, addD(-1), addD(-2)], ["상체 밀기", 1, addD(-2), addD(-3)], ["유산소 30분", 2, addD(2), null], ["스트레칭", 3, addD(-1), addD(0)]];
  let ai = 0; for (const [title, m, due, done] of A) await q("insert into assignments(id, trainer_id, member_id, title, items, due_on, done_at, member_note) values ($1,$2,$3,$4,$5,$6,$7,$8)", ["a" + ai++, tid, ids[m], title, JSON.stringify([item("스쿼트", "하체", 40, 12), item("런지", "하체", 10, 10), item("플랭크", "코어", 0, 60)]), due, done ? at(done, "20:30") : null, done ? "마지막 세트 힘들었어요!" : ""]);
  await q("insert into requests(trainer_id, member_id, kind, want_at, reason) values ($1,$2,'book',$3,'')", [tid, ids[1], at(addD(3), "20:00")]).catch((e) => console.log("req", e.message));
  await q("insert into requests(trainer_id, member_id, kind, schedule_id, reason) values ($1,$2,'cancel','s5','야근이 잡혔어요')", [tid, ids[2]]).catch((e) => console.log("req2", e.message));
  { const c = await pool.connect(); await c.query("begin"); await c.query("select set_config('app.admin','1',true)"); await c.query("update assignments set done_at=$1, member_note='마지막 세트까지 완료!' where id in ('a1','a2','a4')", [at(addD(-2), "20:30")]); await c.query("commit"); c.release(); }
  // 김하늘: 인바디와 운동 기록
  for (let k = 0; k < 3; k++) await q("insert into measurements(id, member_id, date, height_cm, weight_kg, smm_kg, body_fat_pct) values ($1,'dm0',$2,164,$3,$4,$5)", ["ms" + k, addD(-56 + k * 27), 60.4 - k * 1.1, 22.1 + k * 0.4, 28.6 - k * 1.5]);
  const st = (w, r) => [0, 1, 2].map((i) => ({ w, r: r - i, rir: 2 - (i > 1 ? 1 : 0) }));
  const LOG = [[1, ["squat", 45, 10], ["hipthrust", 70, 10]], [3, ["latpull", 32.5, 12], ["row", 30, 12]], [6, ["squat", 42.5, 10], ["legcurl", 25, 12]], [8, ["bench", 25, 10], ["ohp", 17.5, 10]], [11, ["hipthrust", 65, 10], ["rdl", 40, 10]], [13, ["latpull", 30, 12]]];
  for (const [ago, ...ex] of LOG) await q("insert into sessions(id, member_id, date, time, entries, trainer_ids) values ($1,'dm0',$2,'19:00',$3,$4)", ["ss" + ago, addD(-ago), JSON.stringify(ex.map(([exId, w, r], i) => ({ id: "e" + i, kind: "strength", exId, sets: st(w, r) })).concat(ago === 3 ? [{ id: "c", kind: "cardio", mode: "러닝", minutes: 30, avgHR: 142 }] : [])), [tid]]);
  await relog(T, "coach@demo.kr");
  await tab(T, "home"); await shot(T, "t-home");
  await tab(T, "schedule"); await T.click(".calbar .seg >> text=주간"); await wait(300); await T.click("#cal-now"); await wait(300); await shot(T, "t-week");
  await T.click('button[aria-label="다음"]'); await wait(300); await shot(T, "t-week-next");
  await T.click(".calbar .seg >> text=월간"); await wait(300); await T.click("#cal-now"); await wait(300); await shot(T, "t-month");
  await T.click(".calbar .seg >> text=일간"); await wait(300); await T.click("#cal-now"); await T.click('button[aria-label="다음"]'); await T.click('button[aria-label="다음"]'); await wait(300); await shot(T, "t-day");
  await tab(T, "assign"); await shot(T, "t-assign");
  await tab(T, "member"); await shot(T, "t-members");
  // 회원 계정
  const M = await open(browser); await signup(M, "회원", "김하늘", "sky@demo.kr");
  const muid = (await q("select id from profiles where display_name='김하늘' and role='member'"))[0].id;
  const code = (await q("select invite_code from members where id='dm0'"))[0].invite_code;
  await M.waitForSelector("#claim-code"); await M.fill("#claim-code", code); await M.click("#claim-go"); await wait(1500);
  await q("select 1 where false and $1::text is null, member_note='마지막 세트 힘들었어요!', items=(select jsonb_agg(x || '{\"done\":true}') from jsonb_array_elements(items) x) where id='a1'", [at(addD(-2), "20:30")]).catch((e) => console.log("upd", e.message));
  console.log(await q("select id, done_at from assignments where member_id='dm0'"));
  await relog(M, "sky@demo.kr");
  await shot(M, "m-home");
  await tab(M, "schedule"); await M.click(".calbar .seg >> text=주간").catch(() => {}); await wait(300); await shot(M, "m-week");
  await M.click(".calbar .seg >> text=월간"); await wait(300); await shot(M, "m-month");
  await tab(M, "assign"); await shot(M, "m-assign");
  await M.click('[data-as="코어 루틴"] .asrow').catch((e) => console.log("as", e.message)); await wait(400); await shot(M, "m-stamp");
  await M.keyboard.press("Escape"); await wait(200);
  while (await M.$(".modal-bg")) { await M.keyboard.press("Escape"); await wait(150); }
  await tab(M, "trainers"); await wait(400); await shot(M, "m-trainer");
  await tab(M, "workout"); await shot(M, "m-workout"); await tab(M, "nutrition"); await shot(M, "m-nutrition"); await tab(M, "stats"); await shot(M, "m-stats");
  await browser.close(); await pool.end(); console.log("done");
})().catch((e) => { console.error(e); process.exit(1); });
