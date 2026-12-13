// 스토어 앱용 화면 파일 만들기: docs/index.html(웹 공개본) → mobile/www/index.html
// React·Supabase 라이브러리를 인터넷(CDN) 대신 앱 안에 넣어서, 앱을 켜자마자 뜨게 함. 글꼴(구글 폰트)만 인터넷에서 받음.
// 사용: (저장소 루트에서 node build/build.mjs app/ 한 뒤) cd mobile && node prepare.mjs
import { readFileSync, writeFileSync, mkdirSync, copyFileSync, rmSync, cpSync } from "node:fs";
const here = new URL(".", import.meta.url).pathname, root = new URL("..", import.meta.url).pathname;
const NM = root + "node_modules/";   // 라이브러리는 저장소 루트에서 npm i 한 것(버전이 웹과 같음)
const www = here + "www/";
rmSync(www, { recursive: true, force: true }); mkdirSync(www + "lib", { recursive: true });
const LIBS = [
  ["https://cdnjs.cloudflare.com/ajax/libs/react/18.3.1/umd/react.production.min.js", "react/umd/react.production.min.js"],
  ["https://cdnjs.cloudflare.com/ajax/libs/react-dom/18.3.1/umd/react-dom.production.min.js", "react-dom/umd/react-dom.production.min.js"],
  ["https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.45.4/dist/umd/supabase.js", "@supabase/supabase-js/dist/umd/supabase.js"],
];
let html = readFileSync(root + "docs/index.html", "utf8");
for (const [cdn, mod] of LIBS) {
  if (!html.includes(`src="${cdn}"`)) throw new Error("index.html에 없는 라이브러리 주소: " + cdn);
  const name = mod.split("/").pop();
  copyFileSync(NM + mod, www + "lib/" + name);
  html = html.replace(new RegExp(`<script src="${cdn.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}"[^>]*></script>`), `<script src="lib/${name}"></script>`);
}
html = html.replace(/<link rel="manifest"[^>]*>\n?/, "");   // 앱에는 웹앱 설치 정보가 필요 없음
writeFileSync(www + "index.html", html);
cpSync(root + "docs/icons", www + "icons", { recursive: true });
// 안내서·용어집·약관도 앱 안에 넣어서, 앱 안 창(DocViewer)으로 열고 뒤로가기로 돌아옴
cpSync(root + "docs/guide", www + "guide", { recursive: true });
cpSync(root + "docs/legal", www + "legal", { recursive: true });
console.log("www ok", (html.length / 1024) | 0, "KB");
