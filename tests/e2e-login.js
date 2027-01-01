// Crack GYM 로그인 e2e (이미 있는 이메일, 비밀번호 재설정, 만료된 메일 링크)
// 실행: TZ=Asia/Seoul node tests/e2e-login.js [스크린샷 폴더]   (로컬 Postgres 16 + test-supabase-shim.sql 먼저)
const { chromium } = require("playwright");
const fs = require("fs");
const path = require("path");
const { handle, pool, ANON, log } = require("./fake");
const ROOT = path.resolve(__dirname, "..");
const FILE = "https://app.test/crack-gym/", HTML = fs.readFileSync(ROOT + "/app/crackgym.html"); // file://은 새로고침 때 저장 값이 가끔 비워짐
const SHOTS = process.argv[2] || "/tmp/loginshots";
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

async function open(browser, tag, native, hash) {
  const ctx = await browser.newContext(PHONE);
  await ctx.route("**/*", async (route) => {
    const req = route.request(); const url = req.url();
    if (url.startsWith("https://app.test/")) return route.fulfill({ status: 200, contentType: "text/html", body: HTML });
    if (url.startsWith("https://test.supabase.co/")) {
      if (req.method() === "OPTIONS") return route.fulfill({ status: 204, headers: { "access-control-allow-origin": "*", "access-control-allow-headers": "*", "access-control-allow-methods": "*" } });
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
  await p.goto(FILE + (hash || ""));
  await p.waitForSelector(".authwrap");
  return p;
}
const shot = (p, n) => p.screenshot({ path: `${SHOTS}/${n}.png` });
const text = (p) => p.textContent("#a-msg");
const login = async (p, email, pw) => { await p.fill("#a-email", email); await p.fill("#a-pw", pw); await p.click("button[type=submit]"); };
(async () => {
  const browser = await chromium.launch();
  const A = await open(browser, "first", true);
  await A.click(".authwrap .seg >> text=가입"); await A.fill("#a-name", "재설정회원"); await login(A, "rp+trainer@test.kr", "secret12"); await A.waitForSelector("nav.nav");
  ok(log.some((l) => l.includes("/auth/v1/signup") && decodeURIComponent(l).includes("redirect_to=https://crackgym.github.io/crack-gym/")), "가입 인증 메일의 링크도 공개 앱 주소로");
  // 메일 링크에 들어가는 토큰은 서버가 준 로그인 정보와 같은 모양
  const [, s] = await handle("POST", "https://test.supabase.co/auth/v1/token?grant_type=password", {}, JSON.stringify({ email: "rp+trainer@test.kr", password: "secret12" }));

  const B = await open(browser, "again", true);
  await B.click(".authwrap .seg >> text=가입"); await B.fill("#a-name", "다시"); await login(B, "rp+trainer@test.kr", "other123"); await B.waitForSelector("#a-msg");
  ok(/이미 가입된 이메일/.test(await text(B)) && !(await B.$("#a-name")), "이미 있는 이메일로 가입하면 로그인하라고 알려 줌"); await shot(B, "used");
  await login(B, "rp+trainer@test.kr", "wrong123"); await B.waitForFunction(() => /맞지 않습니다/.test((document.querySelector("#a-msg") || {}).textContent || "")); ok(true, "틀린 비밀번호 안내");
  await B.click("#a-forgot"); ok(!(await B.$("#a-pw")) && (await B.inputValue("#a-email")) === "rp+trainer@test.kr", "재설정 화면: 이메일만 받고 쓰던 이메일이 남아 있음");
  await B.click("button[type=submit]"); await B.waitForSelector("text=재설정 메일이 가요");
  ok(log.some((l) => l.includes("/auth/v1/recover") && decodeURIComponent(l).includes("https://crackgym.github.io/crack-gym/")), "재설정 메일 요청, 링크는 공개 앱 주소로"); await shot(B, "forgot");
  ok(await B.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "가로로 넘치지 않음");

  const R = await open(browser, "recover", false, `#access_token=${s.access_token}&expires_in=3600&expires_at=${s.expires_at}&refresh_token=${s.refresh_token}&token_type=bearer&type=recovery`);
  await R.waitForSelector("#np-a"); await shot(R, "new"); ok(/rp\+trainer@test\.kr/.test(await R.textContent(".authwrap")), "메일 링크를 열면 새 비밀번호 화면");
  await R.fill("#np-a", "new12345"); await R.fill("#np-b", "new1234"); await R.click("#np-save"); ok(/서로 달라요/.test(await R.textContent("#np-err")), "두 번 다르게 쓰면 막음");
  await R.fill("#np-b", "new12345"); await R.click("#np-save"); await R.waitForSelector("nav.nav"); ok(!/access_token/.test(R.url()), "바꾸면 바로 앱으로, 주소에 토큰이 남지 않음");
  await R.reload(); await R.waitForSelector("nav.nav"); ok(!(await R.$("#np-a")), "새로 열면 다시 묻지 않음");

  await B.click(".authwrap .seg >> text=로그인"); await login(B, "rp+trainer@test.kr", "secret12"); await B.waitForFunction(() => /맞지 않습니다/.test((document.querySelector("#a-msg") || {}).textContent || ""));
  await login(B, "rp+trainer@test.kr", "new12345"); await B.waitForSelector("nav.nav"); ok(true, "예전 비밀번호는 안 되고 새 비밀번호로 로그인됨");

  const E = await open(browser, "expired", false, "#error=access_denied&error_code=otp_expired&error_description=Email+link+is+invalid+or+has+expired");
  await E.waitForSelector("#a-msg"); ok(/기한이 지난 메일 링크/.test(await text(E)) && !/otp_expired/.test(E.url()), "만료된 메일 링크: 무엇을 할지 알려 줌"); await shot(E, "expired");
  ok(errors.filter((e) => !/status of 4/.test(e)).length === 0, "화면 오류 없음 " + errors.join(" | "));
  console.log(`통과 ${passed}`); await browser.close(); await pool.end();
})().catch(async (e) => { console.error(e, errors.slice(0, 4)); for (const [i, p] of (global.PAGES || []).entries()) await p.screenshot({ path: `${SHOTS}/fail-${i}.png` }).catch(() => {}); process.exit(1); });
