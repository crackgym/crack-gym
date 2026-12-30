# Crack GYM

회원과 강사를 잇는 PT 앱. 강사가 회원을 등록해 초대 코드로 연결하고, 수업 개설(세션 수·소진 기한), 일정(일간·주간·월간·여러 날 한꺼번에), 회원 요청(수업 일정·취소), 노쇼, 과제(도장), 알림을 관리합니다. 인바디·운동 기록·심박·영양·회복 가이드는 기존 PT 키트에서 이어받았습니다.

- 앱: React 18 단일 파일 `app/app.jsx` → `node build/build.mjs app/` → `app/crackgym.html` + `docs/index.html`
- 서버: Supabase (로그인 + Postgres + Storage). `supabase/schema.sql` 하나로 새 서버 구성 (다시 실행해도 안전)
- 공개: GitHub Pages, `main` 브랜치의 `/docs` 폴더

## 1. 서버 만들기 (한 번)

1. supabase.com 에서 새 프로젝트를 만듭니다. (DB 비밀번호는 직접 정하고 보관)
2. **SQL Editor** → `supabase/schema.sql` 전체를 붙여넣고 **Run**.
3. 본인 계정으로 앱에서 **강사**로 가입한 뒤 (구독 전 강사는 잠금 화면이 보여요), SQL Editor에서 마스터로 지정:
   ```sql
   update public.profiles set is_master = true, role = 'trainer'
   where id = (select id from auth.users where email = '본인 이메일');
   ```
4. **Project Settings → API**에서 *Project URL*과 *anon public* 키를 복사합니다.
   - 앱에 넣는 키는 **anon public 키만**. `service_role` / `sb_secret_` 키는 앱·채팅·저장소 어디에도 넣지 않습니다.
5. `app/app.jsx`의 `SUPABASE_URL`, `SUPABASE_ANON_KEY`에 넣고 빌드하거나, 비워 둔 채 앱의 **사람 아이콘 → 마이페이지 → 서버 설정**에서 넣습니다.
6. (선택) Authentication → URL Configuration의 Site URL을 GitHub Pages 주소로 바꾸면 인증 메일 링크가 앱으로 돌아옵니다.

## 2. 빌드 · 공개

```bash
npm i
node build/build.mjs app/              # app/crackgym.html, docs/index.html
python3 manual-src/build_manual.py     # docs/guide/member.html, trainer.html
python3 manual-src/glossary-src/make.py  # docs/guide/glossary.html
```
GitHub 저장소 Settings → Pages → *Deploy from a branch* → `main` / `/docs`.

## 3. 테스트

로컬 Postgres 16(사용자 postgres / 비밀번호 pg / DB sb)에 `tests/test-supabase-shim.sql`을 먼저, 그다음 `supabase/schema.sql`을 실행한 뒤:
```bash
TZ=Asia/Seoul node tests/e2e-fit.js /tmp/fitshots
```
강사·회원·두 번째 강사·마스터 계정으로 연결, 수업 개설, 일정(일간·주간·월간·일괄), 요청 승인, 노쇼, 세션 복구, 과제 도장, 알림, 구독, 서버 권한(RLS), 440px·320px 화면 넘침, 초대 코드로 기록 합치기(개설한 수업 유지)까지 확인합니다 (282개).
```bash
TZ=Asia/Seoul node tests/e2e-ui.js /tmp/uishots
```
일정(수업·보강·과제 탭, 날짜 고르기, 달력 설정, 끌어서 시간 변경·복사), 회원 목록 수업 현황, 강사 탭, PC 배치, 파스텔 모드(계정 저장, 화면마다 글자 대비 4.5 이상)를 확인합니다 (27개).
```bash
TZ=Asia/Seoul node tests/e2e-match.js /tmp/matchshots
```
템트(TEMPT PT)와 똑같이 맞춘 기본 화면(큰 탭, 한 줄 회원 목록, 추가+, 접는 카드, 상단 메뉴, 알림 창, 안내글 X)을 확인합니다 (49개). 다른 시험에서는 `tests/unfold.js`가 접힌 카드를 바로 펼칩니다.
```bash
TZ=Asia/Seoul node tests/e2e-billing.js /tmp/billshots
```
가짜 토스페이먼츠로 카드 등록·첫 결제·등급 올리기(차액)·내리기 예약·정기 결제·실패와 재시도·잠금·다시 구독·해지·7일 환불·서버 보안을 확인합니다 (76개).

## 4. 강사 구독 결제 켜기 (토스페이먼츠 자동결제)

앱의 `TOSS_CLIENT_KEY`가 비어 있으면 예전처럼 "구독 신청 → 마스터가 +1개월"로 동작합니다. 켜는 순서:

1. **토스페이먼츠 개발자센터**(developers.tosspayments.com)에 가입하면 테스트 키(`test_ck_…`, `test_sk_…`)가 바로 나옵니다. 실제 판매는 사업자등록·통신판매업 신고 뒤 가맹 심사(자동결제 별도 계약)를 받고 라이브 키(`live_…`)로 바꿉니다.
2. Supabase **SQL Editor**에서 `supabase/schema.sql`을 다시 실행합니다 (결제 표·함수 추가, 기존 데이터 그대로).
3. Supabase **Edge Functions**에 `billing` 함수를 만듭니다: `supabase/functions/billing/index.ts`와 `core.js` 두 파일. **Verify JWT는 끕니다** (함수가 직접 로그인 확인). CLI라면 `supabase functions deploy billing`.
4. **Edge Functions → Secrets**에 `TOSS_SECRET_KEY` = 시크릿 키. (시크릿 키는 앱·저장소·채팅에 넣지 않습니다. `SUPABASE_SERVICE_ROLE_KEY`는 Supabase가 함수에 자동으로 넣어 줍니다.)
5. **Database → Extensions**에서 `pg_cron`, `pg_net`을 켜고, SQL Editor에서 한 번:
   ```sql
   select public.billing_schedule('https://<프로젝트 ref>.supabase.co/functions/v1/billing');
   ```
   매일 09:00(KST)에 정기 결제·실패 재시도·확인 안 된 주문 정리를 합니다.
6. `app/app.jsx`의 `TOSS_CLIENT_KEY`에 클라이언트 키(공개해도 되는 값)를 넣고 빌드합니다.
7. 사업자 정보: `app/app.jsx`의 `BIZ`와 `manual-src/legal/make.py`의 `BIZ`를 채우고 `python3 manual-src/legal/make.py` → `docs/legal/*.html` (이용약관·환불 정책·개인정보처리방침).

규칙: 결제일부터 한 달(11.29 → 12.28), 다음 결제는 12.29 아침. 실패하면 3일 동안 하루 한 번 다시 시도하고, 그래도 안 되면 잠김(회원·기록은 그대로). 올리기는 바로 + 남은 기간 차액, 내리기는 다음 결제일부터. 해지해도 결제한 기간 끝까지 사용. 첫 결제 7일 안 + 회원 연결 없음이면 전액 환불. 빌링키는 `billing_keys`(앱에서 못 읽음), 결제 상태는 서버 함수만 바꿈.

## 5. TEMPT PT와 음식 공유 켜기

'뉴트리션 아카이브' 탭과 영양 탭에서 쓰는 음식 성분표(`shared_foods`)만 TEMPT PT와 함께 씁니다. TEMPT PT 서버가 `supabase/functions/food-link`를 부르고, 이 함수는 음식 검색·내가 등록한 음식 보기·등록·지우기·사용·신고·탈퇴 정리 일곱 가지만 합니다. 회원 정보에는 닿지 않고, TEMPT PT 이용자는 익명 번호로만 셉니다.

1. SQL Editor에서 `supabase/schema.sql`을 다시 실행합니다 (기존 데이터 그대로).
2. Edge Functions에 `food-link`(`index.ts`, `core.js`)를 배포합니다. **Verify JWT는 끕니다** (비밀 키로 직접 확인).
3. Edge Functions → Secrets에 `FOOD_LINK_KEY` = 긴 무작위 글자. TEMPT PT 서버에도 같은 값을 넣습니다. 지우면 연결만 끊깁니다.

시험: `E2E_DB=<새 시험 DB> node tests/food-link.js`

## 원칙

- 권한은 화면과 서버(RLS) 둘 다에서 막습니다. 역할: 마스터 / 강사 / 회원.
- 강사는 가입은 자유지만 구독(sub_until) 전에는 잠금 화면 + 서버에서 회원 등록·수업·일정·과제 불가. 구독 신청은 마스터에게 알림, 마스터가 +1개월로 엶.
- 강사 구독 등급: 베이직 월 9,000원·15명 / 스탠다드 15,000원·30명 / 프로 23,800원·무제한. 회원은 무료. 인원 한도는 서버 트리거(members_limit)로도 막음. 등급·만료일은 결제 서버 함수(billing_*) 또는 마스터(set_subscription)만 바꿈.
- 세션 소진·남은 세션·과제 도장은 저장하지 않고 일정에서 계산합니다 (삭제·취소하면 자동 복구).
- "선생님"이 아니라 "강사".
- 아이폰 17 Pro Max(440×956) 기준, 320px에서도 글자 넘침·쪼개짐 없음.
- 회원 실명단·전화번호는 저장소에 올리지 않습니다. 안내서 화면은 예시 데이터만.
- 기본 화면과 UI는 템트(tempt-fit/tempt-fit.github.io)와 똑같이 맞춥니다. 기능은 각 앱의 역할대로 다릅니다.
- 화면 모드는 다크·골드(기본)와 파스텔 두 가지. 색은 `app/crackgym.html` 머리의 CSS 변수로만 쓰고 값을 직접 적지 않습니다. 새 화면은 두 모드 모두에서 봅니다.
- 폭 1024px부터는 PC 배치(왼쪽 메뉴, 회원 목록과 기록 나란히)입니다.
