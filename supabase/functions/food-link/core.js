// 자매 앱(TEMPT PT) 서버가 보낸 음식 공유 요청 처리. 할 수 있는 일은 아래 7가지뿐이고, 음식 표 말고는 닿지 않음.
const num = (v) => { const n = Number(v ?? 0); if (!Number.isFinite(n)) throw new Error("bad_number"); return n; };
const opt = (v) => (v == null || v === "" ? null : num(v)); // 안 적은 성분은 빈칸
const str = (v, n) => String(v ?? "").slice(0, n);
const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const fid = (v) => { if (!UUID.test(String(v))) throw new Error("bad_id"); return v; };
const ACTIONS = {
  search: (b) => ["ext_find_shared_foods", { q: String(b.q ?? "").slice(0, 40) }],
  mine: (b, ext) => ["ext_find_my_foods", { p_ext: ext }],
  add: (b, ext) => ["ext_add_shared_food", { p_ext: ext, p_name: str(b.name, 40), p_kind: str(b.kind, 12), p_source: str(b.source, 40), p_unit: str(b.unit, 30),
    p_kcal: num(b.kcal), p_carb: num(b.carb), p_protein: num(b.protein), p_fat: num(b.fat), p_sugar: opt(b.sugar), p_satfat: opt(b.satfat), p_sodium: opt(b.sodium) }],
  remove: (b, ext) => ["ext_remove_shared_food", { p_ext: ext, fid: fid(b.id) }],
  use: (b, ext) => ["ext_use_shared_food", { p_ext: ext, fid: fid(b.id) }],
  report: (b, ext) => ["ext_report_shared_food", { p_ext: ext, fid: fid(b.id) }],
  forget: (b, ext) => ["ext_forget_shared_food_user", { p_ext: ext }],
};
// 비밀 키 비교: 앞에서부터 몇 글자가 맞았는지 걸린 시간으로 알 수 없게
async function sameKey(a, b) {
  if (!a || !b) return false;
  const h = async (s) => new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s)));
  const [x, y] = [await h(a), await h(b)];
  let d = 0; for (let i = 0; i < x.length; i++) d |= x[i] ^ y[i];
  return d === 0;
}
export async function handleFoodLink({ body, key, secret, rpc }) {
  if (!secret) return [503, { error: "not_ready" }];
  if (!(await sameKey(key, secret))) return [401, { error: "unauthorized" }];
  const b = body && typeof body === "object" ? body : {};
  const make = Object.hasOwn(ACTIONS, b.action) ? ACTIONS[b.action] : null;
  if (!make || (b.action !== "search" && !/^[0-9a-f]{64}$/.test(String(b.who ?? "")))) return [400, { error: "bad_request" }];
  let call;
  try { call = make(b, "tempt:" + b.who); } catch (e) { return [400, { error: e.message }]; }
  try { return [200, { data: (await rpc(...call)) ?? null }]; }
  catch (e) { return [400, { error: ["too_many", "name_required", "unit_required", "source_required", "food_hidden"].find((x) => String(e.message).includes(x)) || "rejected" }]; }
}
