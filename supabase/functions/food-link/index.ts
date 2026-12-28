// Supabase Edge Function: food-link (TEMPT PT와 회원 음식 공유)
// TEMPT PT 서버의 food-share 함수만 부름. 회원 정보·기록에는 닿지 않고, 받는 것도 음식 값과 익명 번호뿐.
// 배포: Supabase 대시보드 › Edge Functions › food-link (core.js와 함께), "Verify JWT" 끔(x-food-key로 직접 확인)
// 비밀 값: Edge Functions › Secrets 에 FOOD_LINK_KEY = 긴 무작위 글자 (TEMPT PT 서버의 FOOD_LINK_KEY와 같은 값)
// 끄기: FOOD_LINK_KEY를 지우면 연결만 끊기고 Crack GYM 앱은 그대로 동작
import { createClient } from "npm:@supabase/supabase-js@2.45.4";
import { handleFoodLink } from "./core.js";

const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const rpc = async (name: string, args: Record<string, unknown>) => {
  const { data, error } = await sb.rpc(name, args);
  if (error) throw new Error(error.message);
  return data;
};
Deno.serve(async (req) => {
  const [status, out] = await handleFoodLink({
    body: await req.json().catch(() => ({})), key: req.headers.get("x-food-key") ?? "", secret: Deno.env.get("FOOD_LINK_KEY") ?? "", rpc,
  });
  return new Response(JSON.stringify(out), { status, headers: { "Content-Type": "application/json" } });
});
