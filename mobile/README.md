# Crack GYM 스토어 앱 (안드로이드 · iOS)

웹앱(`docs/index.html`)을 [Capacitor](https://capacitorjs.com)로 감싼 앱입니다. 화면은 웹과 같고, 스토어 앱에서만 다음이 다릅니다.

- **결제 화면 없음**: 강사 구독 가격·결제·환불 버튼과 결제 안내를 숨깁니다. 강사 구독은 웹사이트에서만 결제합니다(애플 심사 규정 3.1.3(f) 무료 독립 앱).
- **푸시 알림**: 로그인하면 알림 허락을 묻고 기기 토큰을 서버(`push_tokens`)에 저장합니다. 로그아웃하면 지웁니다.
- 약관·개인정보처리방침·안내서는 웹 주소로 열립니다.

## 빌드

GitHub Actions `mobile` 워크플로가 만듭니다(`.github/workflows/mobile.yml`). 비밀 값이 없으면 빌드가 되는지만 확인하고, 비밀 값을 넣으면 안드로이드 AAB(서명됨)를 결과물로 저장하고 아이폰 앱은 TestFlight에 바로 올립니다. Mac이 없어도 됩니다.

직접 해 보려면:

```
npm ci && node build/build.mjs app/        # 저장소 루트
cd mobile && npm ci && node prepare.mjs && npx cap sync
npx cap open android   # 또는 ios (Mac)
```

아이콘·시작 화면을 바꾸려면 `mobile/assets/`의 그림을 바꾸고 `npx capacitor-assets generate --android --ios`.

## 푸시 알림 켜기 (한 번만)

1. Firebase 프로젝트에 안드로이드 앱(`com.crackgym.app`)과 iOS 앱(같은 ID)을 추가하고, 설정 파일 두 개를 GitHub 비밀 값 `GOOGLE_SERVICES_JSON`, `GOOGLE_SERVICE_INFO_PLIST`에 넣습니다.
2. 애플 푸시 키(.p8)를 Firebase › 프로젝트 설정 › 클라우드 메시징 › Apple 앱 구성에 올립니다.
3. Firebase 서비스 계정 JSON을 Supabase › Edge Functions › Secrets `FCM_SERVICE_ACCOUNT`에 넣고 `push` 함수를 배포합니다("Verify JWT" 끔).
4. Supabase SQL Editor에서 pg_net 확장을 켜고 `select public.push_setup('https://<프로젝트>.supabase.co/functions/v1/push');`

## 계정 삭제

계정 · 저장 창 아래 **계정 삭제**(서버 `delete_my_account()`). 결제 기록은 법에 따라 `payments_archive`에 5년 보관합니다.

## 테스트

`TZ=Asia/Seoul node tests/e2e-store.js` (계정 삭제 · 스토어 앱 화면 · 푸시 토큰)

## 홈 화면 위젯
캘린더(일간·주간·월간), 다음 수업, 오늘 과제, 남은 수업. 앱이 '위젯 열쇠'를 만들어 넘기면 위젯이 서버의 `widget_feed`에서 직접 읽습니다(서버에는 열쇠의 해시만 저장, 로그아웃하면 삭제).
- 공개 순서: ① 실서버에 `supabase/17-widgets.sql` ② 애플 계정에 확장 `com.crackgym.app.widgets`와 App Group `group.com.crackgym.app` 등록(앱과 확장 둘 다) ③ main.
- 글 규칙은 `WidgetFeed.java`(안드로이드)와 `WidgetFeed.swift`(아이폰)가 같아야 합니다. 한쪽을 고치면 다른 쪽도 고칩니다.
- 스토어에 올리지 않고 시험만: Actions › mobile › Run workflow에서 `check`에 `both`. 서명과 업로드 없이 빌드하고 위젯 그림을 남깁니다.
- 시험: `TZ=Asia/Seoul node tests/e2e-widgets.js`
