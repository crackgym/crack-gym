// 화면 e2e: 일정(종류 탭·날짜 고르기·설정·끌어서 옮기기/복사) · 회원 목록 수업 현황 · 강사 탭 · PC 배치 · 파스텔 모드 글자 대비
// 실행: TZ=Asia/Seoul node tests/e2e-ui.js [스크린샷 폴더]   (e2e-fit.js처럼 로컬 Postgres 16, 빈 DB)
const { chromium } = require("playwright");
const fs = require("fs");
const path = require("path");
const { handle, pool, ANON } = require("./fake");
const ROOT = path.resolve(__dirname, "..");
const FILE = "http://app.test/crackgym.html"; // file://는 새로고침하면 저장소가 가끔 비워져서 http로
const SHOTS = process.argv[2] || "/tmp/uishots";
fs.mkdirSync(SHOTS, { recursive: true });
const NM = ROOT + "/node_modules/";
const LIBS = {
  "react.production.min.js": NM + "react/umd/react.production.min.js",
  "react-dom.production.min.js": NM + "react-dom/umd/react-dom.production.min.js",
  "supabase.js": NM + "@supabase/supabase-js/dist/umd/supabase.js",
};
async function setup(ctx) {
  await ctx.route("**/*", async (route) => {
    const req = route.request(); const url = req.url();
    if (url.startsWith("file://")) return route.continue();
    if (url === FILE) return route.fulfill({ status: 200, contentType: "text/html; charset=utf-8", body: fs.readFileSync(ROOT + "/app/crackgym.html") });
    if (url.startsWith("https://test.supabase.co/")) {
      const buf = req.postDataBuffer();
      const [status, body] = await handle(req.method(), url, req.headers(), buf ? buf.toString("utf8") : null, buf);
      if (body && body.__raw) return route.fulfill({ status, contentType: body.mime, headers: { "access-control-allow-origin": "*" }, body: body.__raw });
      return route.fulfill({ status, contentType: "application/json", headers: { "access-control-allow-origin": "*" }, body: body == null ? "" : JSON.stringify(body) });
    }
    const name = url.split("/").pop();
    if (LIBS[name]) return route.fulfill({ status: 200, contentType: "application/javascript", body: fs.readFileSync(LIBS[name]) });
    return route.fulfill({ status: 200, body: "" });
  });
}
const q1 = async (sql, a) => (await pool.query(sql, a)).rows;
const asRole = async (sub, sql, a) => { const c = await pool.connect(); try { await c.query("begin"); await c.query("set local role authenticated"); await c.query("select set_config('request.jwt.claim.sub', $1, true)", [sub]); const r = await c.query(sql, a); await c.query("rollback"); return r; } catch (e) { await c.query("rollback").catch(() => {}); return { error: e.message }; } finally { c.release(); } };
const count = async (t) => +(await q1(`select count(*) from ${t}`))[0].count;
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
let passed = 0;
const ok = (c, m) => { if (!c) throw new Error("FAIL: " + m); passed++; console.log("✓", m); };
const errors = [];
const PAGES = [];
const PNG = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGP4z8DAwMDAxMDAwMDAAAANHQEDasKb6QAAAABJRU5ErkJggg==", "base64");
const iso = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
const addD = (n) => { const x = new Date(); x.setDate(x.getDate() + n); return iso(x); };
const at = (date, t) => new Date(`${date}T${t}:00`).toISOString();
const PHONE = { viewport: { width: 440, height: 956 }, deviceScaleFactor: 1, isMobile: true, hasTouch: true, timezoneId: "Asia/Seoul", locale: "ko-KR" };

async function open(browser, tag, opts = PHONE) {
  const ctx = await browser.newContext(opts); await setup(ctx);
  const p = await ctx.newPage(); PAGES.push([tag, p]); p.on("pageerror", (e) => errors.push(tag + " " + e.message));
  p.on("console", (m) => { if (m.type() === "error" && !/Failed to load resource/.test(m.text())) errors.push(tag + " console " + m.text()); });
  await ctx.addInitScript(require("./unfold"));
  await ctx.addInitScript((k) => { localStorage.setItem("crackgym.v1.server", JSON.stringify({ url: "https://test.supabase.co", key: k })); if (!sessionStorage.getItem("cg-tour")) localStorage.setItem("crackgym.v1.tour", "*"); }, ANON);
  await p.goto(FILE);
  await p.waitForSelector("text=로그인 없이 이 기기에서만 쓰기");
  return p;
}
async function signup(p, role, name, email) {
  await p.click(".authwrap .seg >> text=가입");
  await p.click(`.authwrap .seg button:has-text("${role}")`);
  await p.fill("#a-name", name); await p.fill("#a-email", email); await p.fill("#a-pw", "secret12");
  await p.click("button[type=submit]");
  await p.waitForSelector("nav.nav, #trainer-lock");
}
async function overflowCheck(p, tag) {
  const bad = await p.evaluate(() => {
    const out = [];
    if (document.documentElement.scrollWidth > window.innerWidth + 1) out.push("page-x " + document.documentElement.scrollWidth);
    document.querySelectorAll(".app button, .app .pill, .app .cnt, .app .tag, .app .chip, .app .mev, .app .tg-ev b, .app .tg-ev span, .app .slot, .app .stamp, .app h3, .app .kv3 b, .app .kv3 span, .modal button, .modal h3").forEach((el) => {
      const r = el.getBoundingClientRect(); if (!r.width || !r.height || el.classList.contains("icon")) return; // 알림 숫자 배지는 일부러 밖으로
      if (el.scrollWidth > el.clientWidth + 1 && getComputedStyle(el).overflowX !== "auto") out.push((el.id || el.className) + ": " + (el.textContent || "").trim().slice(0, 30) + " " + el.scrollWidth + ">" + el.clientWidth);
    });
    // 한 줄 라벨이 두 줄로 쪼개졌는지 (버튼·칩·알약·숫자)
    document.querySelectorAll(".app .btn, .app .pill, .app .cnt, .app .chip, .app .seg button, .nav button span, .modal .btn").forEach((el) => {
      const r = el.getBoundingClientRect(); if (!r.width) return;
      const lh = parseFloat(getComputedStyle(el).lineHeight) || parseFloat(getComputedStyle(el).fontSize) * 1.5;
      const pad = parseFloat(getComputedStyle(el).paddingTop) + parseFloat(getComputedStyle(el).paddingBottom) + parseFloat(getComputedStyle(el).borderTopWidth) * 2;
      if (!el.closest(".tiles") && r.height - pad > lh * 1.6) out.push("wrap " + (el.id || el.className) + ": " + el.textContent.trim().slice(0, 30));
    });
    return out;
  });
  ok(bad.length === 0, `${tag}: 넘침·줄바꿈 없음` + (bad.length ? " → " + bad.slice(0, 6).join(" | ") : ""));
}
// 화면에 보이는 글자의 바탕 대비 계산. 흐리게 둔 것(opacity)·잠긴 단추는 뺌
const lowContrast = (p) => p.evaluate(() => {
  const cv = document.createElement("canvas").getContext("2d", { willReadFrequently: true }), memo = {};
  const rgba = (c) => memo[c] || (cv.clearRect(0, 0, 1, 1), cv.fillStyle = c, cv.fillRect(0, 0, 1, 1), memo[c] = [...cv.getImageData(0, 0, 1, 1).data].map((v, i) => (i === 3 ? v / 255 : v)));
  const over = (a, b) => [0, 1, 2].map((i) => a[i] * a[3] + b[i] * (1 - a[3])).concat(1);
  const lum = (c) => { const [r, g, b] = c.map((v) => { v /= 255; return v <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4; }); return .2126 * r + .7152 * g + .0722 * b; };
  const cols = (s) => s.match(/(?:rgba?|color|oklab)\([^()]*\)/g) || [];
  const bgOf = (el) => { const st = []; for (let e = el; e; e = e.parentElement) { const s = getComputedStyle(e); if (s.backgroundImage !== "none" && s.backgroundClip !== "text" && !/repeating|url/.test(s.backgroundImage)) { const c = cols(s.backgroundImage); if (c.length) st.push(rgba(c[c.length - 1])); } st.push(rgba(s.backgroundColor)); if (st.some((x) => x[3] === 1)) break; }
    return st.reverse().reduce((b, c) => over(c, b), [255, 255, 255, 1]); };
  const out = {}, w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT); let n;
  while ((n = w.nextNode())) {
    const el = n.parentElement, t = n.nodeValue.trim(); if (!t || /SCRIPT|STYLE|OPTION/.test(el.tagName)) continue;
    const r = el.getBoundingClientRect(); if (!r.width || !r.height || r.top > innerHeight || r.bottom < 0) continue;
    const top = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); if (top && !el.contains(top) && !top.contains(el)) continue;
    let dim = false; for (let e = el; e; e = e.parentElement) if (+getComputedStyle(e).opacity < 1 || e.disabled) dim = true; if (dim) continue;
    const s = getComputedStyle(el), clip = s.backgroundClip === "text" ? cols(s.backgroundImage) : null, bg = bgOf(el), f = over(rgba(clip ? clip[0] : s.webkitTextFillColor), bg);
    const a = lum(f), b = lum(bg), k = (Math.max(a, b) + .05) / (Math.min(a, b) + .05), need = parseFloat(s.fontSize) >= 24 || el.closest(".wm") ? 3 : 4.5;
    if (k < need - .05) out[(el.className || el.tagName) + "|" + s.color] = `${k.toFixed(1)} ${el.tagName}.${el.className} "${t.slice(0, 16)}"`;
  }
  return Object.values(out);
});


const shot = (p, n) => p.screenshot({ path: `${SHOTS}/${n}.png` });
const SUB = { usage: "소진률", inbox: "문의", workout: "운동", nutrition: "영양", stats: "분석" };
const tab = async (p, k) => { if (SUB[k] && !(await p.$(`nav [data-tab=${k}]`))) { await p.click("nav [data-tab=member]"); await wait(150); await p.click(`#sub-member > .seg button:has-text("${SUB[k]}")`); } else await p.click(`nav [data-tab=${k}]`); await wait(250); };
const DESK = { viewport: { width: 1440, height: 900 }, timezoneId: "Asia/Seoul", locale: "ko-KR" };
const login = async (p, email) => { await p.fill("#a-email", email); await p.fill("#a-pw", "secret12"); await p.click("form button[type=submit]"); await p.waitForSelector("nav.nav"); await wait(600); };
const names = (p) => p.$$eval(".mlist .mlrow", (l) => l.map((x) => x.dataset.member).sort().join());

(async () => {
  const browser = await chromium.launch();
  const T = await open(browser, "강사"); await signup(T, "강사", "김코치", "t@ui.kr");
  const tid = (await q1("select id from profiles where display_name='김코치'"))[0].id;
  await q1("update profiles set sub_until = current_date + 30, plan = 'basic' where id=$1", [tid]);
  for (const [id, name, total] of [["u1", "가회원", 10], ["u2", "나회원", 2], ["u3", "다회원", 0]]) {
    await q1("insert into members(id, trainer_id, name, data) values ($1,$2,$3,'{\"sex\":\"F\",\"goal\":\"diet\"}')", [id, tid, name]); await q1("insert into member_trainers(member_id, trainer_id) values ($1,$2) on conflict do nothing", [id, tid]);
    if (total) await q1("insert into packages(id, trainer_id, member_id, total, per_days, starts_on, expires_on) values ($1,$2,$3,$4,7,current_date,current_date+60)", ["p" + id, tid, id, total]);
  }
  const day = addD(8); // 다음 주: 지난 일정과 섞이지 않게
  for (const [id, m, t, k] of [["s1", "u1", "10:00", "lesson"], ["s2", "u1", "13:00", "bonus"]]) await q1("insert into schedules(id, trainer_id, member_id, kind, starts_at, minutes, package_id, note) values ($1,$2,$3,$4,$5,50,$6,'하체')", [id, tid, m, k, at(day, t), k === "lesson" ? "p" + m : null]);
  await q1("insert into assignments(id, trainer_id, member_id, title, items, due_on) values ('as1',$1,'u1','하체 홈트','[]',$2)", [tid, day]);

  const D = await open(browser, "PC", DESK); await login(D, "t@ui.kr");
  // ── PC 배치
  const box = (s) => D.$eval(s, (e) => { const r = e.getBoundingClientRect(); return { x: r.x, y: r.y, w: r.width, h: r.height }; });
  const nav = await box("nav.nav"), main = await box("main.main"); ok(nav.x === 0 && nav.h > 500 && main.x >= nav.w && main.w > 1000, "PC: 왼쪽 메뉴 + 넓은 본문");
  await tab(D, "member"); await overflowCheck(D, "PC 회원 관리"); const l = await box(".mdlist"), b = await box(".mdbody"); ok(b.x > l.x + l.w - 1 && Math.abs(b.y - l.y) < 5, "PC: 회원 목록과 회원 정보를 나란히"); await shot(D, "pc-member");
  // ── 수업 현황
  const hd = () => D.$$eval("#hold-dash .utile", (x) => x.map((e) => e.textContent).join());
  ok(await hd() === "2명진행 중,1명곧 끝남,1명수업 없음", "수업 현황 개수 " + await hd());
  ok((await D.textContent('.mlrow[data-member="가회원"] .mhold')).includes("10회 수업10/10회 남음") && (await D.textContent('.mlrow[data-member="다회원"] .mhold')).includes("수업 없음"), "회원 목록에 남은 수업");
  await D.click('#hold-dash [data-h="none"]'); ok(await names(D) === "다회원", "수업 없음만 보기"); await D.click("#hold-filter .linkbtn"); ok(await names(D) === "가회원,나회원,다회원", "전체 보기");
  // ── 일정: 날짜 고르기 · 종류 탭
  await tab(D, "schedule"); await D.click(".calbar .seg >> text=일간"); await D.click("#cal-jump"); await D.waitForSelector(".datepop"); await shot(D, "pc-datepop"); await D.keyboard.press("Escape"); await wait(200); ok(!(await D.$(".datepop")), "날짜 고르기 창 Esc로 닫기");
  for (let i = 0; i < 8; i++) await D.click('button[aria-label="다음"]');
  ok((await D.textContent("#cal-tabs")).replace(/\s/g, "") === "전체수업1보강1과제1", "종류 탭 개수"); await D.click('#cal-tabs [data-k="bonus"]');
  ok(!(await D.$('[data-sch="s1"]')) && !!(await D.$('[data-sch="s2"]')), "보강 탭: 보강만 보임"); await D.click('#cal-tabs [data-k="all"]');
  // ── 끌어서 시간 변경 · 복사
  const evAt = async (h) => { const a = await D.$eval('[data-sch="s2"]', (e) => { e.scrollIntoView({ block: "center" }); const r = e.getBoundingClientRect(); return [r.x + r.width / 2, r.y + 3, parseFloat(getComputedStyle(e.closest(".tgrid")).getPropertyValue("--hp"))]; }); return a; };
  const dragBy = async (hours) => { const [x, y, hp] = await evAt(); await D.mouse.move(x, y); await D.mouse.down(); await D.mouse.move(x, y + hours * hp / 2, { steps: 4 }); await D.mouse.move(x, y + hours * hp, { steps: 4 }); };
  const time = async (id) => (await q1("select to_char(starts_at at time zone 'Asia/Seoul','YYYY-MM-DD HH24:MI') t from schedules where id=$1", [id]))[0].t;
  await dragBy(2); ok((await D.textContent("#tg-drop")).includes("15:00"), "끄는 동안 놓을 시간 표시"); await D.mouse.up(); await D.waitForSelector("#drop-sheet"); await shot(D, "pc-drop"); await overflowCheck(D, "끌어 놓기 창");
  await D.click("#drop-move"); await D.waitForSelector("#drop-sheet", { state: "detached" }); await wait(500); ok(await time("s2") === `${day} 15:00`, "시간 변경 → 서버 저장 " + await time("s2"));
  await dragBy(-3); await D.mouse.up(); await D.waitForSelector("#drop-sheet"); await D.click("#drop-copy"); await D.waitForSelector("#drop-sheet", { state: "detached" }); await wait(500);
  const cp = await q1("select kind, minutes, note from schedules where id not in ('s1','s2')"); ok(cp.length === 1 && cp[0].kind === "bonus" && cp[0].note === "하체" && await time("s2") === `${day} 15:00`, "수업 복사: 원래 일정은 그대로, 같은 내용 하나 더");
  await dragBy(1); await D.keyboard.press("Escape"); await D.mouse.up(); await wait(150); ok(!(await D.$("#drop-sheet")) && !(await D.$("#tg-drop")), "끄는 중 Esc: 그만두기");
  // ── 달력 설정은 계정에 저장
  await D.click("#cal-gear"); await D.click('#cal-first [data-v="month"]'); await wait(400); await D.click("#cal-gear"); await tab(D, "home"); await tab(D, "schedule"); ok(!!(await D.$("#cal-month")), "달력 설정: 일정을 열 때 월간 먼저");
  await D.click("#cal-add"); await D.waitForSelector("#qa-members"); ok((await D.$$("#qa-members [data-m]")).length === 3, "+ 버튼: 회원 골라 일정 추가"); await D.keyboard.press("Escape"); await wait(200);
  // ── 강사 탭
  await tab(D, "staff"); await D.fill("#tp-philo-in", "오래 운동하는 몸"); ok((await D.textContent("#tp-preview")).includes("오래 운동하는 몸"), "강사 탭: 적는 대로 회원에게 보이는 모습"); await D.click("#tp-save"); await D.waitForSelector("#tp-msg"); await D.context().close();

  // ── 휴대폰: 길게 눌러 끌기, 짧게 밀면 화면만 움직임
  const P = await open(browser, "휴대폰"); await login(P, "t@ui.kr"); await tab(P, "schedule"); await P.click(".calbar .seg >> text=일간"); for (let i = 0; i < 8; i++) await P.click('button[aria-label="다음"]');
  const finger = async (hold) => { const c = await P.context().newCDPSession(P); await P.$eval('[data-sch="s2"]', (e) => e.scrollIntoView({ block: "center" })); await wait(150); const [x, y] = await P.$eval('[data-sch="s2"]', (e) => { const r = e.getBoundingClientRect(); return [r.x + 20, r.y + 10]; });
    const go = (type, dy) => c.send("Input.dispatchTouchEvent", { type, touchPoints: type === "touchEnd" ? [] : [{ x, y: y + dy }] }); await go("touchStart", 0); await wait(hold); for (const dy of [15, 30, 45, 56]) { await go("touchMove", dy); await wait(30); } const seen = !!(await P.$("#tg-drop")); await go("touchEnd", 0); await wait(300); return seen; };
  ok(!(await finger(20)) && !(await P.$("#drop-sheet")), "휴대폰: 짧게 밀면 일정이 안 끌림"); ok(await finger(700) && !!(await P.waitForSelector("#drop-sheet")), "휴대폰: 길게 눌러 끌기"); await P.keyboard.press("Escape"); await wait(200);

  // ── 회원: 담당이 한 명이면 바로 프로필
  const M = await open(browser, "회원"); await signup(M, "회원", "가회원", "m@ui.kr"); const code = (await q1("select invite_code from members where id='u1'"))[0].invite_code;
  await M.waitForSelector("#claim-code"); await M.fill("#claim-code", code); await M.click("#claim-go"); await wait(1200); await tab(M, "trainers"); await M.waitForSelector("#tr-profile"); ok((await M.textContent("#tr-profile")).includes("오래 운동하는 몸") && !!(await M.$("#tp-chat")), "회원 강사 탭: 바로 프로필 + 채팅하기");
  await M.click("#tp-chat"); await M.waitForSelector("#chat-room"); await M.fill("#chat-text", "안녕하세요"); await M.click("#chat-send"); await M.waitForSelector(".msg.me");

  // ── 파스텔 모드: 바로 적용 · 계정 저장 · 화면마다 글자 대비 4.5
  const mode = (p) => p.evaluate(() => document.documentElement.dataset.theme);
  await P.click("#my-btn"); await P.click("#menu-my"); ok(await mode(P) === "dark", "처음에는 다크 모드"); await P.click('[data-mode="pastel"]'); await wait(400); ok(await mode(P) === "pastel", "파스텔 모드 바로 적용"); await P.click(".sheet >> text=닫기");
  const E = await open(browser, "다른 기기"); await login(E, "t@ui.kr"); ok(await mode(E) === "pastel", "다른 기기에서 로그인해도 고른 모드");
  await M.click("#my-btn"); await M.click("#menu-my"); await M.click('[data-mode="pastel"]'); await wait(300); await M.click(".sheet >> text=닫기");
  const bad = []; const chk = async (p, n) => { await wait(250); (await lowContrast(p)).forEach((x) => bad.push(n + ": " + x)); await shot(p, "pastel-" + n); };
  await chk(M, "m-chat"); for (const k of ["home", "schedule", "trainers", "workout", "nutrition", "stats", "member"]) { await tab(M, k); await chk(M, "m-" + k); }
  await tab(M, "trainers"); await M.click('#trainers > .seg button:has-text("강사 찾기")'); await chk(M, "m-find");
  for (const k of ["home", "schedule", "member", "staff", "workout", "nutrition", "stats", "usage", "inbox"]) { await tab(E, k); await chk(E, "t-" + k); }
  await E.click('#chat-list [data-chat] .minfo').catch(async () => { await tab(E, "inbox"); await E.click('#chat-list [data-chat] .minfo'); }); await E.waitForSelector("#chat-room"); await chk(E, "t-chat");
  if (bad.length) console.log([...new Set(bad)].join("\n")); ok(!bad.length, "파스텔: 화면마다 글자 대비 (찾기·채팅·문의 포함)");
  await E.click("#my-btn"); await E.click("#menu-my"); await E.click('[data-mode="dark"]'); await wait(300); await E.reload(); ok(await mode(E) === "dark", "다크로 되돌리고 새로고침해도 그대로");
  ok(!errors.length, "페이지 오류 없음 " + errors.join(" | "));
  console.log(`\n${passed}개 통과`); await browser.close(); await pool.end();
})().catch(async (e) => { console.error(e); for (const [t, p] of PAGES) { try { await p.screenshot({ path: `${SHOTS}/FAIL-${t}.png` }); } catch (x) {} } process.exit(1); });
