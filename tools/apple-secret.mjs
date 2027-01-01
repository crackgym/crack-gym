// 웹·안드로이드용 애플 로그인 비밀 값 만들기 (6개월마다 새로 만들어 Supabase › Authentication › Apple › Secret Key에 붙여 넣기)
// 사용: node tools/apple-secret.mjs <팀 ID> <키 ID> <Services ID> <AuthKey_XXXX.p8 경로>
import { readFileSync } from "node:fs";
import { appleSecret } from "../supabase/functions/apple/core.js";
const [teamId, keyId, clientId, file] = process.argv.slice(2);
if (!file) { console.error("사용: node tools/apple-secret.mjs <팀 ID> <키 ID> <Services ID> <.p8 경로>"); process.exit(1); }
const ttl = 180 * 86400;
console.log(await appleSecret({ teamId, keyId, clientId, privateKey: readFileSync(file, "utf8"), ttl }));
console.error("이 값은 " + new Date(Date.now() + ttl * 1000).toISOString().slice(0, 10) + "까지 쓸 수 있어요. 채팅이나 저장소에 올리지 마세요.");
