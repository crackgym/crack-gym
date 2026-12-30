// 스토어 앱 뒤로가기·앱 안 설명 창·피드백 반영 화면 확인 (서버 없이 이 기기 모드)
// 실행: node tests/e2e-back.js [스크린샷 폴더]
// 가짜 Capacitor(네이티브)로 App 플러그인의 backButton 이벤트를 흉내 내서, 안드로이드 뒤로 버튼을 누른 것처럼 확인
const { chromium } = require("playwright");
const fs = require("fs");
const path = require("path");
const ROOT = path.resolve(__dirname, "..");
const FILE = "file://" + ROOT + "/app/crackgym.html";
const SHOTS = process.argv[2] || "/tmp/backshots";
fs.mkdirSync(SHOTS, { recursive: true });
const NM = ROOT + "/node_modules/";
const LIBS = {
  "react.production.min.js": NM + "react/umd/react.production.min.js",
  "react-dom.production.min.js": NM + "react-dom/umd/react-dom.production.min.js",
  "supabase.js": NM + "@supabase/supabase-js/dist/umd/supabase.js",
};
let passed = 0;
const ok = (c, m) => { if (!c) throw new Error("FAIL: " + m); passed++; console.log("✓", m); };
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
(async () => {
  const browser = await chromium.launch();
  const ctx = await browser.newContext({ viewport: { width: 440, height: 956 } });
  await ctx.route("**/*", async (route) => {
    const url = route.request().url();
    if (url.startsWith("file://")) return route.continue();
    const name = url.split("/").pop();
    if (LIBS[name]) return route.fulfill({ status: 200, contentType: "application/javascript", body: fs.readFileSync(LIBS[name]) });
    return route.fulfill({ status: 200, body: "" });
  });
  await ctx.addInitScript(require("./unfold"));
  await ctx.addInitScript(() => {
    if (window !== window.top) return;
    localStorage.setItem("crackgym.v1.localOnly", "1");
    window.__back = []; window.__exit = 0;
    window.Capacitor = {
      isNativePlatform: () => true,
      registerPlugin: (name) => name === "App"
        ? { addListener: (ev, fn) => { if (ev === "backButton") window.__back.push(fn); return Promise.resolve({ remove: () => { window.__back = window.__back.filter((f) => f !== fn); } }); }, exitApp: () => { window.__exit++; } }
        : new Proxy({}, { get: () => () => Promise.resolve({}) }),
    };
  });
  const page = await ctx.newPage();
  const errors = [];
  page.on("pageerror", (e) => errors.push(e.message));
  await page.goto(FILE);
  await page.waitForSelector(".nav");
  const back = async () => { await page.evaluate(() => window.__back.forEach((f) => f({ canGoBack: false }))); await wait(150); };
  // 운동·영양·분석은 회원 관리 탭 안의 위쪽 버튼
  const SEG = { workout: "운동", nutrition: "영양", stats: "분석" };
  const rec = async (k) => { if (!(await page.$("#sub-member"))) await page.click('.nav [data-tab="member"]'); await page.click(`#sub-member > .seg >> text="${SEG[k]}"`); };
  const cur = async () => { const n = await page.$eval(".nav button.on", (b) => b.dataset.tab); if (n !== "member") return n; const t = await page.$eval("#sub-member > .seg button.on", (b) => b.textContent); return Object.keys(SEG).find((k) => SEG[k] === t) || n; };
  ok((await page.evaluate(() => window.__back.length)) === 1, "스토어 앱: 뒤로 버튼 듣기 등록");

  // 탭 이동 → 뒤로가기로 이전 탭
  await page.click('.nav [data-tab="home"]');
  await rec("workout"); await rec("nutrition");
  await back(); ok((await cur()) === "workout", "뒤로: 영양 → 운동");
  await back(); ok((await cur()) === "member", "뒤로: 운동 → 회원 목록");
  await back(); ok((await cur()) === "home", "뒤로: 회원 목록 → 홈");
  ok((await page.evaluate(() => window.__exit)) === 0, "탭이 남아 있으면 앱이 닫히지 않음");

  // 창(근거 문헌) 열고 뒤로 → 창만 닫힘
  await page.click("#foot-refs"); await page.waitForSelector(".sheet");
  ok(!(await page.$(".sheet-h .seg")) && (await page.textContent(".sheet-h")).includes("근거 문헌"), "일반 사용자에게 데이터 구조 탭 없음 (근거 문헌만)");
  await back(); ok(!(await page.$(".sheet")) && (await cur()) === "home", "뒤로: 열린 창만 닫힘");

  // 용어 말풍선 → 자세한 설명 보기 → 앱 안 용어집 창 → 뒤로
  await rec("stats");
  await page.click('.seg button:has-text("회복")').catch(() => {});
  await page.waitForSelector('[data-term="mu_quads"]');
  await page.locator('[data-term="mu_quads"]').first().scrollIntoViewIfNeeded(); await wait(300);
  await page.click('[data-term="mu_quads"]'); await page.waitForSelector(".termpop");
  ok(!!(await page.$('.termpop .bodymap [data-mu="quads"].on')), "부위 말풍선에 신체도 (그 부위 표시)");
  ok((await page.textContent(".termpop")).includes("허벅지 앞쪽"), "부위 이름 말풍선 (대퇴사두 = 허벅지 앞쪽)");
  await page.screenshot({ path: SHOTS + "/term-mu.png" });
  await page.click(".termpop a"); await page.waitForSelector("#docview iframe");
  ok((await page.$eval("#docview iframe", (f) => f.getAttribute("src"))) === "guide/glossary.html#mu_quads", "자세한 설명 보기 → 앱 안 용어집 창 (밖으로 안 나감)");
  await back(); ok(!(await page.$("#docview")), "뒤로: 용어집 창 닫힘, 보던 화면 그대로");
  ok((await cur()) === "stats", "용어집 닫은 뒤 분석 탭 그대로");
  await page.click('#rec-map [data-mu="glutes"] path'); await page.waitForSelector("#rec-pick");
  ok((await page.textContent("#rec-pick")).includes("엉덩이"), "회복 신체도: 부위 누르면 이름·위치 설명");
  ok((await page.$$("#rec-map .bm-mu")).length === 15, "회복 신체도: 앞 8·뒤 7 부위 (12개 부위)");
  await page.evaluate(() => document.querySelector("#rec-map").scrollIntoView()); await page.screenshot({ path: SHOTS + "/recovery-map.png" });
  await page.click("#mu-desc summary"); ok((await page.textContent("#mu-desc")).includes("위팔 뒤쪽"), "회복 탭: 부위 이름 풀이 목록");
  ok((await page.textContent(".tbl-wrap:has(#rest-guide) + p")).includes("젊은 남성 21명"), "휴식 가이드: 연구 대상 구체화");
  await page.screenshot({ path: SHOTS + "/recovery.png", fullPage: true });

  // 유산소 종목 고르기, 심박 없이 기록
  await rec("workout"); await page.click('.seg button:has-text("기록하기")');
  await page.selectOption("#s-exmus", "forearms");
  ok((await page.$$eval("#s-ex option", (o) => o.map((x) => x.textContent))).filter((x) => x.includes("컬")).length === 5 && (await page.$eval("#s-ex", (s) => s.selectedOptions[0].textContent)) !== "벤치프레스", "기록하기: 부위(전완)로 운동을 좁혀 고르기");
  await page.screenshot({ path: SHOTS + "/record-filter.png" });
  await page.click('#s-mode button:has-text("유산소")'); await page.waitForSelector("#c-type");
  const opts = await page.$$eval("#c-type option", (o) => o.map((x) => x.textContent));
  ok(["경보 (빠르게 걷기)", "계단 오르기", "스텝밀", "자전거", "인클라인 걷기", "줄넘기", "달리기"].every((t) => opts.includes(t)), "유산소 종목 목록 (경보·계단·스텝밀·자전거·인클라인·줄넘기·달리기)");
  await page.selectOption("#c-type", "스텝밀");
  await page.click('button:has-text("유산소 추가")');
  ok((await page.textContent(".entry")).includes("스텝밀") && (await page.textContent(".entry")).includes("심박 없음"), "심박을 몰라도 유산소 기록 가능");
  await page.selectOption("#c-type", "__own"); await page.fill("#c-mode", "에어로빅"); await page.click('button:has-text("유산소 추가")');
  ok((await page.$$eval(".entry b", (b) => b.map((x) => x.textContent))).includes("에어로빅"), "목록에 없는 종목은 직접 입력");
  await page.screenshot({ path: SHOTS + "/cardio.png" });

  // 영양: 린매스업·카니보어 풀이
  await rec("nutrition");
  await page.click('.seg button:has-text("린매스업")');
  ok((await page.textContent("main")).includes("체지방은 거의 늘리지 않고"), "린매스업 고르면 한 줄 설명");
  await page.click('.seg button:has-text("카니보어")');
  ok((await page.textContent("main")).includes("동물성 식품만"), "카니보어 고르면 한 줄 설명");
  await page.screenshot({ path: SHOTS + "/nutrition.png" });

  // 식단: 음식 찾아 추가 → 목표 대비 % 바로 반영, 직접 입력·내 음식 저장, 홈에도 %
  await page.waitForSelector("#meal-goal");
  ok((await page.$eval('[data-g="kcal"]', (x) => x.textContent)).includes("0%"), "식단: 처음엔 목표 대비 0%");
  await page.fill("#food-q", "닭가슴"); await page.click('.food-hit:has-text("닭가슴살 (삶은)")');
  await page.click('#food-form .seg button:has-text("2배")');
  ok((await page.inputValue("#fd-protein")) === "56.2", "양 2배 → 단백질 56.2g 자동 계산 (식약처 100g당 28.09g)");
  await page.click("#food-add");
  ok(!!(await page.$('[data-meal="닭가슴살 (삶은)"]')), "식단 목록에 추가");
  const pk = await page.$eval('[data-g="protein"]', (x) => x.textContent);
  ok(/56/.test(pk) && /\d+%/.test(pk) && !pk.includes(" 0%"), "단백질 목표 대비 % 실시간 반영 " + pk.replace(/\s+/g, " "));
  await page.fill("#food-q", "엄마표 잡채"); await page.click("#food-own");
  await page.fill("#fd-kcal", "300"); await page.fill("#fd-carb", "45"); await page.fill("#fd-protein", "8"); await page.fill("#fd-fat", "10");
  await page.click("#food-add");
  ok((await page.$eval('[data-g="kcal"]', (x) => x.textContent)).includes("554"), "직접 입력 음식도 합계에 (254+300=554kcal)");
  await page.fill("#food-q", "잡채"); ok((await page.textContent("#food-hits")).includes("★ 엄마표 잡채"), "직접 입력한 음식은 ‘내 음식’(★)으로 다시 검색");
  await page.fill("#food-q", "");
  const src = await page.textContent("#food-src");
  ok(src.includes("제품마다 차이가 있을 수 있어요") && src.includes("뒷면 성분표") && !src.includes("포장지가 있으면"), "식단 안내 문구: 제품마다 차이·뒷면 성분표 참고");
  ok((await page.getAttribute("#fooddb-link", "href")).startsWith("https://various.foodsafetykorea.go.kr/nutrient"), "식품영양성분 DB 찾기 링크");
  await page.$eval('#food-src [data-term="fooddb"]', (x) => x.scrollIntoView({ block: "center" })); await wait(300);
  await page.click('#food-src [data-term="fooddb"]');
  ok((await page.textContent(".termpop")).includes("식약처") && (await page.getAttribute(".termpop a.termurl", "href")).includes("foodsafetykorea"), "‘식품영양성분 DB’ 말풍선: 설명 + DB 링크");
  await page.screenshot({ path: SHOTS + "/fooddb-term.png" });
  await back(); ok(!(await page.$(".termpop")), "뒤로 → 말풍선 닫힘");
  await page.screenshot({ path: SHOTS + "/meal.png", fullPage: true });
  // 직접 입력: 100g당 성분표 + 먹은 150g → 1.5배로 계산해 실제 먹은 양과 당류까지 남김
  await page.fill("#food-q", "시험 요거트"); await page.click("#food-own");
  ok((await page.inputValue("#fd-per")) === "100" && (await page.inputValue("#fd-eat")) === "100", "직접 입력: 처음엔 100g당, 먹은 양도 100g");
  await page.fill("#fd-eat", "150");
  for (const [k, v] of [["kcal", 120], ["carb", 12], ["sugar", 8], ["protein", 7], ["fat", 5]]) await page.fill("#fd-" + k, String(v));
  ok(/150g 먹음 · 180kcal.*탄18\(당12\) 단11 지8/.test(await page.textContent("#fd-now")), "먹은 양만큼 미리 계산: " + (await page.textContent("#fd-now")));
  await page.screenshot({ path: SHOTS + "/meal-own.png", fullPage: true });
  await page.fill("#fd-eat", ""); ok(await page.isDisabled("#food-add"), "먹은 양이 비면 추가 못 함"); await page.fill("#fd-eat", "99999999"); ok(await page.isDisabled("#food-add") && !!(await page.$("#fd-bad")), "너무 큰 숫자는 막음"); await page.fill("#fd-eat", "150");
  await page.click("#food-add");
  const yo = await page.textContent('[data-meal="시험 요거트"]');
  ok(yo.includes("150g") && yo.includes("180kcal") && yo.includes("당12"), "식단에 먹은 양·당류 표시: " + yo);
  ok(/당류 12g/.test(await page.textContent("#meal-sugar")), "하루 당류 합계");
  await page.fill("#food-q", "시험 요거트"); await page.click('.food-hit:has-text("★ 시험 요거트")');
  ok((await page.inputValue("#fd-kcal")) === "120" && (await page.inputValue("#fd-sugar")) === "8", "내 음식에는 100g당 값으로 저장");
  await page.fill("#fd-eat", "80"); ok((await page.inputValue("#fd-kcal")) === "96" && (await page.inputValue("#fd-sugar")) === "6.4", "내 음식: 먹은 g을 적으면 다시 계산");
  await page.click("#food-add"); ok((await page.$$eval('[data-meal="시험 요거트"]', (x) => x.map((y) => y.textContent))).some((x) => x.includes("80g") && x.includes("96kcal")), "내 음식도 먹은 양으로 기록");
  await page.fill("#food-q", "현미"); await page.click('.food-hit:has-text("현미밥")'); await page.fill("#fd-eat", "105"); await page.fill("#fd-sugar", "1");
  ok((await page.inputValue("#fd-kcal")) === "180.5" && (await page.inputValue("#fd-eat")) === "105", "목록 음식도 g으로 적기 (210g 중 105g), 당류를 더 적어도 양은 그대로");
  await page.click('#food-form .seg button:has-text("2배")'); ok((await page.inputValue("#fd-sugar")) === "4" && (await page.inputValue("#fd-eat")) === "420", "배수를 고르면 g과 당류도 같이");
  await page.click('#food-form button:has-text("취소")');
  await page.fill("#food-q", "시험 두유"); await page.click("#food-own"); await page.selectOption("#fd-pu", "ml"); ok((await page.inputValue("#fd-per")) === "100", "ml도 100 기준"); await page.selectOption("#fd-pu", "개"); ok((await page.inputValue("#fd-per")) === "1" && (await page.inputValue("#fd-eat")) === "1", "개를 고르면 1개 기준");
  await page.click('#food-form button:has-text("취소")');
  while (await page.$('[data-meal="시험 요거트"] .x')) await page.click('[data-meal="시험 요거트"] .x');
  ok(!(await page.$("#meal-sugar")), "당류를 적은 음식이 없으면 합계도 안 보임");
  await page.click('.nav [data-tab="home"]'); ok((await page.textContent("#home-meal")).includes("554kcal"), "홈 오늘 목표 섭취에도 먹은 양·% 표시");
  await rec("nutrition");
  await page.click('[data-meal="엄마표 잡채"] .x'); ok(!(await page.$('[data-meal="엄마표 잡채"]')), "식단 빼기");

  // 심박 처음이라면 안내
  await rec("stats"); await page.click('.seg button:has-text("심박")');
  ok(!!(await page.$("#hr-start")), "심박 탭: 처음이라면 안내");

  // 맨 처음 화면에서 뒤로 두 번 → 앱 닫힘 (한 번은 안내만)
  for (let i = 0; i < 12; i++) await back();
  ok((await cur()) === "home", "뒤로를 계속 누르면 홈까지");
  await wait(2100);
  const before = await page.evaluate(() => window.__exit);
  await back(); ok((await page.evaluate(() => window.__exit)) === before && (await page.textContent(".toast")).includes("한 번 더"), "홈에서 뒤로 한 번: 닫히지 않고 ‘한 번 더 누르면 앱이 닫혀요’");
  await back(); ok((await page.evaluate(() => window.__exit)) === before + 1, "곧바로 한 번 더: 앱 닫힘");
  ok(errors.length === 0, "화면 오류 없음 " + errors.join(" | "));
  console.log(`\n${passed}개 통과`);
  await browser.close();
})().catch((e) => { console.error(e); process.exit(1); });
