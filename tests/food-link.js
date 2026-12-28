// 자매 앱(TEMPT PT) 음식 공유 통로 시험: 비밀 키, 음식 외 접근 차단, 두 앱 인원 합산, 신고, 탈퇴
// 실행: E2E_DB=<새 시험 DB> node tests/food-link.js   (e2e-fit.js처럼 로컬 Postgres에 shim + schema.sql을 넣은 DB, 실행마다 새 DB)
const { Pool } = require("pg");
const path = require("path");
const pool = new Pool({ host: "localhost", user: "postgres", password: "pg", database: process.env.E2E_DB || "sb" });
let passed = 0;
const ok = (c, m) => { if (!c) throw new Error("FAIL: " + m); passed++; console.log("✓", m); };
const as = async (role, sub, sql, a) => {
  const c = await pool.connect();
  try { await c.query("begin"); await c.query("set local role " + role); await c.query("select set_config('request.jwt.claim.sub', $1, true)", [sub || ""]); const r = await c.query(sql, a); await c.query("commit"); return r.rows; }
  catch (e) { await c.query("rollback"); return { error: e.message }; } finally { c.release(); }
};
const rpc = async (fn, args) => {
  const k = Object.keys(args);
  const r = await as("service_role", "", `select * from public.${fn}(${k.map((x, i) => `${x} => $${i + 1}`).join(",")})`, k.map((x) => args[x]));
  if (r.error) throw new Error(r.error);
  return /search/.test(fn) ? r : Object.values(r[0] || {})[0];
};
(async () => {
  const { handleFoodLink } = await import(path.resolve(__dirname, "../supabase/functions/food-link/core.js"));
  const KEY = "test-key", W = (n) => String(n).repeat(64);
  const call = (body, key = KEY, secret = KEY) => handleFoodLink({ body, key, secret, rpc });
  const mk = async (name, role) => (await pool.query("insert into auth.users(raw_user_meta_data) values ($1) returning id", [{ role, display_name: name }])).rows[0].id;
  const a = await mk("크랙회원", "member"), b = await mk("크랙회원2", "member"), t = await mk("마스터", "trainer");
  await pool.query("update profiles set is_master = true where id = $1", [t]);
  const search = async (q) => (await call({ action: "search", who: W(1), q }))[1].data;
  const app = (sub, q) => as("authenticated", sub, "select * from public.search_shared_foods($1)", [q]);

  const s1 = { action: "search", who: W(1), q: "x" };
  ok((await call(s1, "wrong"))[0] === 401 && (await call(s1, ""))[0] === 401, "키가 틀리거나 없으면 거절");
  ok((await call(s1, "", ""))[0] === 503, "키를 안 넣은 서버에서는 통로가 닫혀 있음");
  for (const action of ["members", "constructor", "__proto__", undefined]) ok((await call({ action, who: W(1) }))[0] === 400, `음식 외 요청 거절 (${action})`);
  ok((await call({ action: "use", who: "김회원", id: W(1) }))[0] === 400, "익명 번호 모양이 아니면 거절");
  ok((await call({ action: "use", who: W(1), id: "1; select 1" }))[0] === 400, "음식 번호 모양이 아니면 거절");
  const odd = { action: "share", who: W(1), name: "이상한 값" };
  ok((await call({ ...odd, kcal: "abc" }))[0] === 400 && (await call({ ...odd, kcal: -5 }))[0] === 400, "숫자가 아니거나 음수면 거절");

  const mine = { action: "share", name: "템프트 샐러드", unit: "1접시", kcal: 320, carb: 20, protein: 25, fat: 14 };
  const [st, r] = await call({ ...mine, who: W(1) });
  ok(st === 200 && r.data, "자매 앱 회원이 음식 공유");
  await call({ ...mine, who: W(1) });
  ok((await search("샐러드")).length === 0 && (await app(a, "샐러드")).length === 0, "한 사람이 두 번 올려도 1명: 두 앱 모두 검색에 안 나옴");
  await as("authenticated", a, "select public.share_food('템프트샐러드', '1접시', 320.4, 20, 25, 14)");
  const x = await search("샐러드"), y = await app(a, "샐러드");
  ok(x.length === 1 && x[0].users === 2 && y.length === 1 && y[0].users === 2, "두 앱에서 한 명씩 쓰면 합쳐서 2명 → 양쪽 검색에 나옴");
  ok(Object.keys(x[0]).sort().join() === "carb,fat,id,kcal,name,protein,unit,users", "검색 결과에 올린 사람 정보 없음");
  await call({ action: "use", who: W(2), id: x[0].id });
  ok((await app(b, "샐러드"))[0].users === 3, "자매 앱에서 골라 쓰면 쓴 사람 +1");

  const rp = (who) => call({ action: "report", who, id: x[0].id });
  await rp(W(1)); await rp(W(1)); await rp(W(2));
  ok((await app(b, "샐러드")).length === 1, "같은 사람이 여러 번 신고해도 한 번 (2명 신고: 아직 보임)");
  await as("authenticated", b, "select public.report_shared_food($1)", [x[0].id]);
  ok((await search("샐러드")).length === 0 && (await app(b, "샐러드")).length === 0, "두 앱 합쳐 3명 신고 → 양쪽에서 숨김");
  const rep = await as("authenticated", t, "select * from public.reported_shared_foods()");
  ok(rep.some((z) => z.id === x[0].id && z.reports === 3 && z.users === 3), "마스터 신고 목록에 두 앱 합친 수");
  await as("authenticated", t, "select public.moderate_shared_food($1, 'restore')", [x[0].id]);
  ok((await search("샐러드")).length === 1 && (await rp(W(1)))[0] === 200 && (await search("샐러드")).length === 1, "마스터가 되살리면 신고 수가 0부터 다시, 검색에 나옴");

  for (const who of ["anon", "authenticated"]) {
    const calls = ["select public.ext_share_food('tempt:' || repeat('a', 64), 'x', '1회', 1, 0, 0, 0)", "select * from public.ext_search_shared_foods('샐러드')",
      "select public.put_shared_food('x', '1회', 1, 0, 0, 0, null, null)", "select public.ext_forget_shared_food_user('tempt:' || repeat('1', 64))", "select public.ext_report_shared_food('tempt:' || repeat('1', 64), null)"];
    const res = []; for (const c of calls) res.push(await as(who, a, c));
    ok(res.every((z) => /permission denied/.test(z.error || "")), `앱에서는 통로 함수를 직접 못 부름 (${who})`);
    const rows = await as(who, a, "select * from public.shared_food_ext_uses");
    ok(rows.error || rows.length === 0, `익명 번호 표를 직접 못 읽음 (${who})`);
  }
  for (let i = 0; i < 30; i++) await call({ ...mine, who: W(3), name: "많이 " + i });
  const over = await call({ ...mine, who: W(3), name: "많이 31" });
  ok(over[0] === 400 && over[1].error === "too_many", "한 사람이 하루 30개까지만 새로 올림");

  await call({ action: "forget", who: W(1) });
  const left = await pool.query("select (select count(*) from shared_food_ext_uses where ext_id = $1) + (select count(*) from shared_food_ext_reports where ext_id = $1) + (select count(*) from shared_foods where created_ext = $1) n", ["tempt:" + W(1)]);
  ok(+left.rows[0].n === 0, "탈퇴하면 익명 번호를 모두 지움");
  console.log(`\n${passed} passed`);
  await pool.end();
})().catch((e) => { console.error(e); process.exit(1); });
