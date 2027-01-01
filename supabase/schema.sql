-- Crack GYM · Supabase 데이터베이스 설정
-- 사용법: Supabase 대시보드 > SQL Editor > New query 에 이 파일 전체를 붙여넣고 Run.
-- 새 프로젝트에 한 번 실행하면 되고, 여러 번 실행해도 안전합니다(기존 데이터는 그대로 두고 규칙만 다시 적용).
--
-- 계정: 마스터(운영자 1명) · 강사 · 회원. 센터(관리자) 계정은 없습니다.
--   강사: 회원을 등록하고 초대 코드를 보내 연결. 연결된 회원의 기록·일정·수업 패키지·과제를 관리.
--   회원: 코드 없이 가입해 혼자 기록할 수 있고, 강사에게 받은 초대 코드로 여러 강사와 연결.
--   마스터: 모든 계정·기록을 보고 고칠 수 있음. 지정은 맨 아래 안내대로 SQL로 한 번만.
-- 저장 원칙: 회원 / 인바디 / 운동 기록 / 일정 / 수업 패키지 / 요청 / 과제 / 알림.
--   남은 세션·소진 수·과제 도장은 저장하지 않고 일정·제출 시각에서 계산합니다(어긋날 일이 없게).

create extension if not exists pgcrypto;

-- ───────── 1. 계정 프로필 ─────────
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  role text not null default 'member' check (role in ('trainer', 'member')),
  display_name text not null default '',
  is_master boolean not null default false,
  fav_exercises text[] not null default '{}',
  tprofile jsonb not null default '{}'::jsonb,   -- 강사 프로필: nickname, philosophy, career, certs
  sub_until date,                                 -- 강사 구독 만료일 (결제 연동 전에는 마스터가 지정). 회원은 무료라 쓰지 않음
  created_at timestamptz not null default now()
);
-- 강사 구독 등급 (2026-11-26, 요금 2027-01-01): basic 4,500원 회원 15명 / standard 7,500원 30명 / pro 11,900원 무제한. 회원은 무료
alter table public.profiles add column if not exists plan text;
do $$ declare c text; begin
  for c in select conname from pg_constraint where conrelid = 'public.profiles'::regclass and contype = 'c' and pg_get_constraintdef(oid) like '%plan%' loop
    execute format('alter table public.profiles drop constraint %I', c);
  end loop;
end $$;
update public.profiles set plan = 'pro' where plan = 'unlimited';   -- 예전 무제한 등급 → 프로
alter table public.profiles add constraint profiles_plan_check check (plan in ('basic', 'standard', 'pro'));

create or replace function public.is_master() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select p.is_master from public.profiles p where p.id = auth.uid()), false);
$$;
create or replace function public.is_trainer() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select p.role = 'trainer' or p.is_master from public.profiles p where p.id = auth.uid()), false);
$$;

-- 구독 중인 강사 (마스터는 언제나). 구독 전 강사는 가입만 되고 회원 등록·수업·일정·과제를 못 함
create or replace function public.is_active_trainer() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select p.is_master or (p.role = 'trainer' and p.sub_until >= (now() at time zone 'Asia/Seoul')::date)
    from public.profiles p where p.id = auth.uid()), false);
$$;

-- 가입하면 프로필 자동 생성 (가입 화면에서 고른 역할: 강사 또는 회원)
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, role, display_name)
  values (new.id,
    case when new.raw_user_meta_data->>'role' = 'trainer' then 'trainer' else 'member' end,
    coalesce(new.raw_user_meta_data->>'display_name', ''))
  on conflict (id) do nothing;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();
insert into public.profiles (id, role, display_name)
select u.id, case when u.raw_user_meta_data->>'role' = 'trainer' then 'trainer' else 'member' end, coalesce(u.raw_user_meta_data->>'display_name', '')
from auth.users u on conflict (id) do nothing;

-- 본인이 바꿀 수 있는 건 이름·강사 프로필·즐겨찾기뿐 (역할·마스터·구독은 못 바꿈)
create or replace function public.profile_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(current_setting('app.admin', true), '') <> '1' and auth.uid() is not null then
    new.id := old.id; new.role := old.role; new.is_master := old.is_master; new.created_at := old.created_at;
    if not public.is_master() then new.sub_until := old.sub_until; new.plan := old.plan; end if;
  end if;
  return new;
end $$;
drop trigger if exists profiles_guard on public.profiles;
create trigger profiles_guard before update on public.profiles for each row execute function public.profile_guard();

create or replace function public.set_fav_exercises(ids text[]) returns void
language sql security definer set search_path = public as $$
  update public.profiles set fav_exercises = coalesce(ids[1:10], '{}') where id = auth.uid();
$$;

-- 오늘 날짜 (한국 시간)
create or replace function public.kst_today() returns date
language sql stable as $$ select (now() at time zone 'Asia/Seoul')::date; $$;

-- ───────── 2. 회원 · 강사 연결 ─────────
create table if not exists public.members (
  id text primary key,
  trainer_id uuid references public.profiles(id) on delete set null,     -- 이 회원을 등록한 강사
  user_id uuid unique references public.profiles(id) on delete set null,  -- 회원 본인 계정 (연결 전에는 비어 있음)
  invite_code text not null unique default upper(substr(md5(random()::text || clock_timestamp()::text), 1, 6)),
  name text not null default '',
  data jsonb not null default '{}'::jsonb,  -- 성별·생년월일·전화·목적·안정시 심박·식단 방식·메모 등
  updated_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);
create index if not exists members_trainer_idx on public.members(trainer_id);

create table if not exists public.member_trainers (
  member_id text not null references public.members(id) on delete cascade,
  trainer_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (member_id, trainer_id)
);
create index if not exists member_trainers_trainer_idx on public.member_trainers(trainer_id);

-- 예전 회원 id(기록을 합칠 때)로 저장된 사진 경로를 위해
create table if not exists public.member_aliases (
  old_id text primary key,
  member_id text not null references public.members(id) on delete cascade
);

create or replace function public.is_member_owner(mid text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.members m where m.id = mid and m.user_id = auth.uid())
      or exists (select 1 from public.member_aliases a join public.members m on m.id = a.member_id where a.old_id = mid and m.user_id = auth.uid());
$$;
create or replace function public.is_linked_trainer(mid text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.member_trainers t where t.member_id = mid and t.trainer_id = auth.uid())
      or exists (select 1 from public.member_aliases a join public.member_trainers t on t.member_id = a.member_id where a.old_id = mid and t.trainer_id = auth.uid());
$$;
create or replace function public.can_access_member(mid text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_master() or public.is_member_owner(mid) or public.is_linked_trainer(mid);
$$;
-- 서로 연결된 사람끼리 (강사 ↔ 연결된 회원)
create or replace function public.connected(a uuid, b uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select a = b or exists (
    select 1 from public.member_trainers t join public.members m on m.id = t.member_id
    where (t.trainer_id = a and m.user_id = b) or (t.trainer_id = b and m.user_id = a));
$$;

-- 강사가 등록한 회원은 그 강사와 자동 연결
create or replace function public.member_added() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.trainer_id is not null then
    insert into public.member_trainers (member_id, trainer_id) values (new.id, new.trainer_id) on conflict do nothing;
  end if;
  return new;
end $$;
drop trigger if exists on_member_added on public.members;
create trigger on_member_added after insert on public.members for each row execute function public.member_added();

-- 회원 정보: 계정·등록 강사·초대 코드는 앱에서 못 바꿈. 강사 메모(data.memo)는 회원 본인이 못 바꿈
create or replace function public.member_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(current_setting('app.admin', true), '') <> '1' then
    new.user_id := old.user_id; new.trainer_id := old.trainer_id; new.invite_code := old.invite_code; new.created_at := old.created_at;
    if new.user_id = auth.uid() and not public.is_master() then
      new.data := jsonb_set(coalesce(new.data, '{}'::jsonb), '{memo}', coalesce(old.data -> 'memo', '""'::jsonb));
    end if;
  end if;
  return new;
end $$;
drop trigger if exists members_guard on public.members;
create trigger members_guard before update on public.members for each row execute function public.member_guard();

-- 회원이 강사 초대 코드로 연결. 이미 내 기록이 있으면 강사가 만들어 둔 기록을 내 기록으로 합침
create or replace function public.claim_member(code text) returns text
language plpgsql security definer set search_path = public as $$
declare rec public.members; own text;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  if (select role from public.profiles where id = auth.uid()) <> 'member' then raise exception 'member_only'; end if;
  select * into rec from public.members where invite_code = upper(trim(code));
  if rec.id is null then raise exception 'invalid_code'; end if;
  if rec.user_id = auth.uid() then raise exception 'already_linked'; end if;
  if rec.user_id is not null then raise exception 'invalid_code'; end if;
  perform set_config('app.admin', '1', true);
  select id into own from public.members where user_id = auth.uid();
  if own is null then
    update public.members set user_id = auth.uid(), updated_at = now() where id = rec.id;
    perform public.notify_trainers(rec.id, 'link', '회원 연결', coalesce(nullif(rec.name, ''), '회원') || ' 회원이 앱에 연결했어요.', rec.id);
    perform set_config('app.admin', '', true);
    return rec.id;
  end if;
  insert into public.member_trainers (member_id, trainer_id, created_at) select own, trainer_id, created_at from public.member_trainers where member_id = rec.id on conflict do nothing;
  update public.sessions set member_id = own where member_id = rec.id;
  update public.measurements set member_id = own where member_id = rec.id;
  update public.meals set member_id = own where member_id = rec.id;
  update public.packages set member_id = own where member_id = rec.id;
  update public.schedules set member_id = own where member_id = rec.id;
  update public.requests set member_id = own where member_id = rec.id;
  update public.assignments set member_id = own where member_id = rec.id;
  update public.member_aliases set member_id = own where member_id = rec.id;
  insert into public.member_aliases (old_id, member_id) values (rec.id, own) on conflict (old_id) do update set member_id = excluded.member_id;
  update public.members set data = case when coalesce(data->>'memo', '') = '' and coalesce(rec.data->>'memo', '') <> '' then jsonb_set(data, '{memo}', rec.data->'memo') else data end, updated_at = now() where id = own;
  delete from public.members where id = rec.id;
  perform public.notify_trainers(own, 'link', '회원 연결', coalesce(nullif((select name from public.members where id = own), ''), '회원') || ' 회원이 앱에 연결했어요.', own);
  perform set_config('app.admin', '', true);
  return own;
end $$;

-- 연결 해제: 회원 본인 또는 그 강사(또는 마스터). 계정 없는 회원이 마지막 강사와 끊기면 기록째 지움
create or replace function public.unlink_trainer(mid text, tid uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not (public.is_master() or public.is_member_owner(mid) or tid = auth.uid() and public.is_linked_trainer(mid)) then raise exception 'not_allowed'; end if;
  delete from public.member_trainers where member_id = mid and trainer_id = tid;
  delete from public.schedules where member_id = mid and trainer_id = tid and starts_at > now();
  delete from public.requests where member_id = mid and trainer_id = tid and status = 'pending';
  delete from public.members m where m.id = mid and m.user_id is null and not exists (select 1 from public.member_trainers t where t.member_id = mid);
end $$;

-- ───────── 3. 인바디 · 운동 기록 ─────────
create table if not exists public.measurements (
  id text primary key,
  member_id text not null references public.members(id) on delete cascade,
  date date not null,
  height_cm numeric, weight_kg numeric, smm_kg numeric, body_fat_pct numeric,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists measurements_member_idx on public.measurements(member_id, date);

create table if not exists public.sessions (
  id text primary key,
  member_id text not null references public.members(id) on delete cascade,
  date date not null,
  time text,
  entries jsonb not null default '[]'::jsonb,   -- 세트·유산소·사진/영상 경로
  trainer_ids uuid[] not null default '{}',      -- 수업한 강사 (비어 있으면 개인 운동)
  note text not null default '',
  schedule_id text,                               -- 수업 일정에서 이어 쓴 기록
  assignment_id text,                             -- 과제 제출로 생긴 기록
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);
create index if not exists sessions_member_idx on public.sessions(member_id, date);

-- 쓴 사람·쓴 시각은 서버가 정함
create or replace function public.record_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    if auth.uid() is not null then new.created_by := auth.uid(); new.created_at := now(); end if;
  elsif coalesce(current_setting('app.admin', true), '') <> '1' then
    new.member_id := old.member_id; new.created_by := old.created_by; new.created_at := old.created_at;
  end if;
  return new;
end $$;
-- 식단 (회원이 직접 적는 먹은 음식). 회원 본인만 쓰고, 연결된 강사·마스터는 보기만
create table if not exists public.meals (
  id text primary key,
  member_id text not null references public.members(id) on delete cascade,
  date date not null,
  slot text not null default 'snack' check (slot in ('breakfast', 'lunch', 'dinner', 'snack')),
  name text not null default '',
  amount numeric not null default 1,        -- 몇 인분(1회 제공량의 배수)
  unit text not null default '',            -- 1회 제공량 설명 (예: 1공기 210g)
  kcal numeric not null default 0 check (kcal >= 0 and kcal <= 10000),
  carb numeric not null default 0 check (carb >= 0 and carb <= 2000),
  protein numeric not null default 0 check (protein >= 0 and protein <= 2000),
  fat numeric not null default 0 check (fat >= 0 and fat <= 2000),
  food_id text,                              -- 앱 음식 목록에서 고른 경우 그 id
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);
-- 당류 g (선택, 모르면 비어 있음. 탄수화물에 포함된 양)
alter table public.meals add column if not exists sugar numeric check (sugar >= 0 and sugar <= 2000);
create index if not exists meals_member_idx on public.meals(member_id, date);
drop trigger if exists meals_stamp on public.meals;
create trigger meals_stamp before insert or update on public.meals for each row execute function public.record_stamp();
drop trigger if exists sessions_stamp on public.sessions;
create trigger sessions_stamp before insert or update on public.sessions for each row execute function public.record_stamp();
drop trigger if exists measurements_stamp on public.measurements;
create trigger measurements_stamp before insert or update on public.measurements for each row execute function public.record_stamp();

-- 고치기·지우기: 회원은 자기가 쓴 기록, 강사는 자기가 쓴 기록을 3일 안에, 마스터는 언제든
create or replace function public.can_edit_record(mid text, by uuid, cat timestamptz) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_master()
    or (public.is_member_owner(mid) and by = auth.uid())
    or (public.is_linked_trainer(mid) and by = auth.uid() and cat > now() - interval '3 days');
$$;

-- ───────── 4. 운동 목록 (기본 운동 + 각자 추가한 운동, 연결된 사람끼리 공유) ─────────
create table if not exists public.exercises (
  id text primary key,
  name text not null,
  category text not null default 'gym' check (category in ('gym', 'pilates')),
  muscles text[] not null default '{}',
  muscles2 text[] not null default '{}',
  equipment text not null default '',
  note text not null default '',
  media jsonb not null default '[]'::jsonb,
  created_by uuid references public.profiles(id) on delete set null,  -- 비어 있으면 기본 운동
  updated_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);
insert into public.exercises (id, name, muscles, muscles2, equipment) values
  ('bench', '벤치프레스', '{chest}', '{triceps,shoulders}', '바벨'),
  ('incline_db', '인클라인 덤벨프레스', '{chest}', '{shoulders,triceps}', '덤벨'),
  ('dip', '딥스', '{chest,triceps}', '{shoulders}', '맨몸'),
  ('ohp', '오버헤드프레스', '{shoulders}', '{triceps}', '바벨'),
  ('lateral', '사이드 레터럴 레이즈', '{shoulders}', '{}', '덤벨'),
  ('pushdown', '트라이셉스 푸시다운', '{triceps}', '{}', '케이블'),
  ('deadlift', '데드리프트', '{hamstrings,glutes,back}', '{quads}', '바벨'),
  ('row', '바벨 로우', '{back}', '{biceps}', '바벨'),
  ('pullup', '풀업', '{back}', '{biceps}', '맨몸'),
  ('latpull', '랫풀다운', '{back}', '{biceps}', '머신'),
  ('curl', '바벨 컬', '{biceps}', '{}', '바벨'),
  ('squat', '백스쿼트', '{quads,glutes}', '{hamstrings}', '바벨'),
  ('legpress', '레그프레스', '{quads}', '{glutes}', '머신'),
  ('rdl', '루마니안 데드리프트', '{hamstrings}', '{glutes,back}', '바벨'),
  ('hipthrust', '힙 쓰러스트', '{glutes}', '{hamstrings}', '바벨'),
  ('legcurl', '레그 컬', '{hamstrings}', '{}', '머신'),
  ('calf', '카프 레이즈', '{calves}', '{}', '머신'),
  ('cablecrunch', '케이블 크런치', '{abs}', '{}', '케이블')
on conflict (id) do nothing;
-- 도감에서 옮긴 헬스 운동 (app.jsx CATALOG와 같은 내용)
insert into public.exercises (id, name, muscles, muscles2, equipment, note) values
  ('g002', '덤벨 벤치프레스', '{chest}', '{triceps,shoulders}', '덤벨', ''),
  ('g003', '인클라인 바벨 벤치프레스', '{chest}', '{shoulders,triceps}', '바벨', ''),
  ('g005', '디클라인 바벨 벤치프레스', '{chest}', '{triceps,shoulders}', '바벨', ''),
  ('g006', '디클라인 덤벨 벤치프레스', '{chest}', '{triceps,shoulders}', '덤벨', ''),
  ('g007', '스미스 머신 벤치프레스', '{chest}', '{triceps,shoulders}', '머신', ''),
  ('g008', '머신 체스트 프레스', '{chest}', '{triceps,shoulders}', '머신', ''),
  ('g009', '인클라인 머신 체스트 프레스', '{chest}', '{shoulders,triceps}', '머신', ''),
  ('g010', '펙덱 플라이', '{chest}', '{shoulders}', '머신', ''),
  ('g011', '덤벨 플라이', '{chest}', '{shoulders}', '덤벨', ''),
  ('g012', '인클라인 덤벨 플라이', '{chest}', '{shoulders}', '덤벨', ''),
  ('g013', '하이 케이블 플라이', '{chest}', '{shoulders}', '케이블', ''),
  ('g014', '미드 케이블 플라이', '{chest}', '{shoulders}', '케이블', ''),
  ('g015', '로우 케이블 플라이', '{chest}', '{shoulders}', '케이블', ''),
  ('g016', '원 암 케이블 플라이', '{chest}', '{shoulders}', '케이블', ''),
  ('g017', '푸시업', '{chest}', '{triceps,shoulders}', '맨몸', ''),
  ('g018', '인클라인 푸시업', '{chest}', '{triceps,shoulders}', '맨몸', ''),
  ('g019', '디클라인 푸시업', '{chest}', '{shoulders,triceps}', '맨몸', ''),
  ('g020', '다이아몬드 푸시업', '{chest}', '{triceps,shoulders}', '맨몸', ''),
  ('g021', '와이드 푸시업', '{chest}', '{shoulders,triceps}', '맨몸', ''),
  ('g023', '덤벨 풀오버', '{chest}', '{back}', '덤벨', ''),
  ('g024', '케이블 풀오버', '{chest}', '{back}', '케이블', ''),
  ('g025', '플로어 프레스', '{chest}', '{triceps,shoulders}', '바벨', ''),
  ('g026', '밴드 체스트 프레스', '{chest}', '{shoulders,triceps}', '밴드', ''),
  ('g027', '클로즈 그립 벤치프레스', '{chest}', '{triceps,shoulders}', '바벨', ''),
  ('g028', '원 암 덤벨 벤치프레스', '{chest}', '{triceps,shoulders}', '덤벨', ''),
  ('g029', '덤벨 트위스트 프레스', '{chest}', '{triceps,shoulders}', '덤벨', ''),
  ('g030', '플라이오 푸시업', '{chest}', '{triceps,shoulders}', '맨몸', ''),
  ('g031', '랫 풀다운 (와이드 그립)', '{back}', '{biceps}', '머신', ''),
  ('g032', '랫 풀다운 (언더그립 내로우)', '{back}', '{biceps}', '머신', ''),
  ('g033', '랫 풀다운 (뉴트럴 그립)', '{back}', '{biceps}', '머신', ''),
  ('g034', '원 암 랫 풀다운', '{back}', '{biceps}', '케이블', ''),
  ('g036', '친업', '{back}', '{biceps}', '맨몸', ''),
  ('g037', '뉴트럴 그립 풀업', '{back}', '{biceps}', '맨몸', ''),
  ('g038', '어시스트 풀업 머신', '{back}', '{biceps}', '머신', ''),
  ('g039', '네거티브 풀업', '{back}', '{biceps}', '맨몸', ''),
  ('g040', '인버티드 로우', '{back}', '{biceps}', '맨몸', ''),
  ('g042', '펜들레이 로우', '{back}', '{biceps}', '바벨', ''),
  ('g043', '원 암 덤벨 로우', '{back}', '{biceps}', '덤벨', ''),
  ('g044', '덤벨 벤트오버 로우', '{back}', '{biceps}', '덤벨', ''),
  ('g045', '시티드 케이블 로우', '{back}', '{biceps}', '케이블', ''),
  ('g046', '와이드 그립 시티드 로우', '{back}', '{biceps}', '케이블', ''),
  ('g047', '체스트 서포티드 로우 머신', '{back}', '{biceps}', '머신', ''),
  ('g048', 'T바 로우', '{back}', '{biceps}', '바벨', ''),
  ('g049', '랜드마인 원 암 로우', '{back}', '{biceps}', '바벨', ''),
  ('g050', '스트레이트 암 풀다운', '{back}', '{}', '케이블', ''),
  ('g051', '케이블 풀오버 (등 버전)', '{back}', '{}', '케이블', ''),
  ('g052', '페이스 풀', '{shoulders}', '{back}', '케이블', ''),
  ('g053', '바벨 슈러그', '{back}', '{}', '바벨', ''),
  ('g054', '덤벨 슈러그', '{back}', '{}', '덤벨', ''),
  ('g055', '머신 슈러그', '{back}', '{}', '머신', ''),
  ('g056', '백 익스텐션 (로만 체어)', '{back}', '{glutes}', '맨몸', ''),
  ('g057', '굿모닝', '{back}', '{glutes}', '바벨', ''),
  ('g058', '원 암 케이블 풀다운 (하프 니링)', '{back}', '{biceps}', '케이블', ''),
  ('g059', '인클라인 덤벨 로우', '{back}', '{biceps}', '덤벨', ''),
  ('g060', '밴드 시티드 로우', '{back}', '{biceps}', '밴드', ''),
  ('g061', '스캐퓰러 풀업', '{back}', '{}', '맨몸', ''),
  ('g062', '파머스 워크', '{back}', '{forearms}', '덤벨', ''),
  ('g064', '시티드 바벨 숄더 프레스', '{shoulders}', '{triceps}', '바벨', ''),
  ('g065', '시티드 덤벨 숄더 프레스', '{shoulders}', '{triceps}', '덤벨', ''),
  ('g066', '스탠딩 덤벨 숄더 프레스', '{shoulders}', '{triceps}', '덤벨', ''),
  ('g067', '머신 숄더 프레스', '{shoulders}', '{triceps}', '머신', ''),
  ('g068', '아놀드 프레스', '{shoulders}', '{triceps}', '덤벨', ''),
  ('g069', '랜드마인 프레스', '{shoulders}', '{triceps}', '바벨', ''),
  ('g071', '케이블 사이드 레터럴 레이즈', '{shoulders}', '{}', '케이블', ''),
  ('g072', '머신 사이드 레터럴 레이즈', '{shoulders}', '{back}', '머신', ''),
  ('g073', '인클라인 원암 사이드 레터럴 레이즈', '{shoulders}', '{}', '덤벨', ''),
  ('g074', '덤벨 프런트 레이즈', '{shoulders}', '{}', '덤벨', ''),
  ('g075', '플레이트 프런트 레이즈', '{shoulders}', '{}', '플레이트', ''),
  ('g076', '케이블 프런트 레이즈', '{shoulders}', '{}', '케이블', ''),
  ('g077', '벤트오버 덤벨 리어 델트 레이즈', '{shoulders}', '{back}', '덤벨', ''),
  ('g078', '리버스 펙덱 플라이', '{shoulders}', '{back}', '머신', ''),
  ('g079', '케이블 리어 델트 플라이', '{shoulders}', '{back}', '케이블', ''),
  ('g080', '바벨 업라이트 로우', '{shoulders}', '{back}', '바벨', ''),
  ('g081', '덤벨 업라이트 로우', '{shoulders}', '{back}', '덤벨', ''),
  ('g082', '케이블 페이스 풀 (어깨 편)', '{shoulders}', '{}', '케이블', ''),
  ('g083', '핸드스탠드 푸시업', '{shoulders}', '{triceps}', '맨몸', ''),
  ('g084', '밴드 익스터널 로테이션', '{shoulders}', '{}', '밴드', ''),
  ('g085', '사이드 라잉 덤벨 익스터널 로테이션', '{shoulders}', '{}', '덤벨', ''),
  ('g086', '케이블 인터널 로테이션', '{shoulders}', '{chest}', '케이블', ''),
  ('g087', '덤벨 암 서클', '{shoulders}', '{}', '덤벨', ''),
  ('g088', '하이 케이블 리어 델트 풀', '{shoulders}', '{back}', '케이블', ''),
  ('g090', 'EZ바 컬', '{biceps}', '{}', '바벨', ''),
  ('g091', '덤벨 얼터네이트 컬', '{biceps}', '{}', '덤벨', ''),
  ('g092', '해머 컬', '{biceps}', '{forearms}', '덤벨', ''),
  ('g093', '인클라인 덤벨 컬', '{biceps}', '{}', '덤벨', ''),
  ('g094', '프리처 컬', '{biceps}', '{}', '바벨', ''),
  ('g095', '컨센트레이션 컬', '{biceps}', '{}', '덤벨', ''),
  ('g096', '케이블 컬', '{biceps}', '{}', '케이블', ''),
  ('g097', '하이 케이블 더블 바이셉스 컬', '{biceps}', '{}', '케이블', ''),
  ('g098', '스파이더 컬', '{biceps}', '{}', '덤벨', ''),
  ('g099', '리버스 컬', '{forearms}', '{biceps}', '바벨', ''),
  ('g100', '조트맨 컬', '{biceps}', '{forearms}', '덤벨', ''),
  ('g101', '머신 컬', '{biceps}', '{}', '머신', ''),
  ('g102', '밴드 컬', '{biceps}', '{}', '밴드', ''),
  ('g103', '원암 프리처 컬', '{biceps}', '{}', '덤벨', ''),
  ('g104', '드래그 컬', '{biceps}', '{}', '바벨', ''),
  ('g105', '케이블 로프 푸시다운', '{triceps}', '{}', '케이블', ''),
  ('g106', '케이블 스트레이트바 푸시다운', '{triceps}', '{}', '케이블', ''),
  ('g107', '케이블 V바 푸시다운', '{triceps}', '{}', '케이블', ''),
  ('g108', '케이블 오버헤드 트라이셉스 익스텐션', '{triceps}', '{}', '케이블', ''),
  ('g109', '프렌치 프레스', '{triceps}', '{}', '바벨', ''),
  ('g110', '덤벨 오버헤드 익스텐션', '{triceps}', '{}', '덤벨', ''),
  ('g111', '원암 덤벨 오버헤드 익스텐션', '{triceps}', '{}', '덤벨', ''),
  ('g112', '덤벨 킥백', '{triceps}', '{}', '덤벨', ''),
  ('g113', '케이블 킥백 (삼두)', '{triceps}', '{}', '케이블', ''),
  ('g114', '딥스 (삼두 버전)', '{triceps}', '{chest,shoulders}', '맨몸', ''),
  ('g115', '벤치 딥스', '{triceps}', '{chest,shoulders}', '맨몸', ''),
  ('g116', 'JM 프레스', '{triceps}', '{chest}', '바벨', ''),
  ('g117', '라잉 트라이셉스 익스텐션', '{triceps}', '{}', '바벨', ''),
  ('g118', '머신 트라이셉스 푸시다운', '{triceps}', '{}', '머신', ''),
  ('g119', '다이아몬드 푸시업 (삼두 버전)', '{triceps}', '{chest}', '맨몸', ''),
  ('g120', '밴드 트라이셉스 푸시다운', '{triceps}', '{}', '밴드', ''),
  ('g122', '프론트 스쿼트', '{quads}', '{glutes}', '바벨', ''),
  ('g123', '고블릿 스쿼트', '{quads}', '{glutes}', '덤벨', ''),
  ('g124', '스미스 머신 스쿼트', '{quads}', '{glutes}', '머신', ''),
  ('g125', '핵 스쿼트 머신', '{quads}', '{glutes}', '머신', ''),
  ('g127', '내로우 레그 프레스', '{quads}', '{glutes}', '머신', ''),
  ('g128', '원레그 레그 프레스', '{quads}', '{glutes}', '머신', ''),
  ('g129', '레그 익스텐션', '{quads}', '{}', '머신', ''),
  ('g130', '원레그 레그 익스텐션', '{quads}', '{}', '머신', ''),
  ('g131', '제자리 런지', '{quads}', '{glutes}', '덤벨', ''),
  ('g132', '워킹 런지', '{quads}', '{glutes}', '덤벨', ''),
  ('g133', '리버스 런지', '{quads}', '{glutes}', '덤벨', ''),
  ('g134', '불가리안 스플릿 스쿼트', '{quads}', '{glutes}', '덤벨', ''),
  ('g135', '스텝업', '{quads}', '{glutes}', '덤벨', ''),
  ('g136', '사이드 런지', '{quads}', '{glutes}', '덤벨', ''),
  ('g137', '코사크 스쿼트', '{quads}', '{glutes}', '맨몸', ''),
  ('g138', '시시 스쿼트', '{quads}', '{abs}', '맨몸', ''),
  ('g139', '피스톨 스쿼트', '{quads}', '{glutes}', '맨몸', ''),
  ('g140', '맨몸 스쿼트', '{quads}', '{glutes}', '맨몸', ''),
  ('g141', '월 싯', '{quads}', '{glutes}', '맨몸', ''),
  ('g142', '박스 점프', '{quads}', '{glutes}', '맨몸', ''),
  ('g143', '바벨 박스 스쿼트', '{quads}', '{glutes}', '바벨', ''),
  ('g144', '포즈 스쿼트', '{quads}', '{glutes}', '바벨', ''),
  ('g145', '세이프티 바 스쿼트', '{quads}', '{glutes}', '바벨', ''),
  ('g146', '랜드마인 스쿼트', '{quads}', '{glutes}', '바벨', ''),
  ('g147', '밴드 스쿼트', '{quads}', '{glutes}', '밴드', ''),
  ('g148', '스모 스쿼트', '{quads}', '{adductors,glutes}', '덤벨', ''),
  ('g151', '스모 데드리프트', '{glutes}', '{adductors,quads,back}', '바벨', ''),
  ('g152', '싱글 레그 루마니안 데드리프트', '{hamstrings}', '{glutes,back}', '덤벨', ''),
  ('g153', '덤벨 루마니안 데드리프트', '{hamstrings}', '{glutes,back}', '덤벨', ''),
  ('g154', '트랩바 데드리프트', '{glutes}', '{quads,back}', '바벨', ''),
  ('g156', '힙 쓰러스트 머신', '{glutes}', '{hamstrings}', '머신', ''),
  ('g157', '싱글 레그 힙 쓰러스트', '{glutes}', '{hamstrings}', '맨몸', ''),
  ('g158', '글루트 브릿지', '{glutes}', '{hamstrings}', '맨몸', ''),
  ('g159', '라잉 레그 컬', '{hamstrings}', '{calves}', '머신', ''),
  ('g160', '시티드 레그 컬', '{hamstrings}', '{calves}', '머신', ''),
  ('g161', '스탠딩 싱글 레그 컬', '{hamstrings}', '{calves}', '머신', ''),
  ('g162', '노르딕 햄스트링 컬', '{hamstrings}', '{glutes}', '맨몸', ''),
  ('g163', '굿모닝 (햄스트링·엉덩이)', '{hamstrings}', '{glutes}', '바벨', ''),
  ('g164', '머신 힙 익스텐션', '{glutes}', '{hamstrings}', '머신', ''),
  ('g165', '케이블 킥백 (둔근)', '{glutes}', '{hamstrings}', '케이블', ''),
  ('g166', '머신 힙 어브덕션', '{glutes}', '{}', '머신', ''),
  ('g167', '머신 힙 어덕션', '{adductors}', '{}', '머신', ''),
  ('g168', '밴드 클램셸', '{glutes}', '{}', '밴드', ''),
  ('g169', '밴드 사이드 워크', '{glutes}', '{}', '밴드', ''),
  ('g170', '케이블 데드리프트', '{glutes}', '{hamstrings}', '케이블', ''),
  ('g171', '백 익스텐션 (엉덩이·햄스트링)', '{glutes}', '{hamstrings}', '맨몸', ''),
  ('g172', '리버스 하이퍼익스텐션', '{glutes}', '{hamstrings}', '머신', ''),
  ('g173', '버드 독', '{glutes}', '{back}', '맨몸', ''),
  ('g174', '싱글 레그 글루트 브릿지', '{glutes}', '{hamstrings}', '맨몸', ''),
  ('g175', '케틀벨 스윙', '{glutes}', '{hamstrings}', '케틀벨', ''),
  ('g176', '케이블 스트레이트 레그 킥백', '{glutes}', '{hamstrings}', '케이블', ''),
  ('g177', '스탠딩 카프 레이즈 머신', '{calves}', '{}', '머신', ''),
  ('g178', '시티드 카프 레이즈 머신', '{calves}', '{}', '머신', ''),
  ('g179', '레그 프레스 카프 레이즈', '{calves}', '{}', '머신', ''),
  ('g180', '싱글 레그 카프 레이즈', '{calves}', '{}', '맨몸', ''),
  ('g181', '스미스 머신 카프 레이즈', '{calves}', '{}', '머신', ''),
  ('g182', '덤벨 카프 레이즈', '{calves}', '{}', '덤벨', ''),
  ('g183', '동키 카프 레이즈', '{calves}', '{}', '머신', ''),
  ('g184', '익스플로시브 카프 레이즈', '{calves}', '{}', '맨몸', ''),
  ('g185', '시티드 싱글 레그 카프 레이즈', '{calves}', '{}', '덤벨', ''),
  ('g186', '밴드 카프 레이즈', '{calves}', '{}', '밴드', ''),
  ('g187', '플랭크', '{abs}', '{}', '맨몸', ''),
  ('g188', '사이드 플랭크', '{abs}', '{}', '맨몸', ''),
  ('g189', '플랭크 암 리치', '{abs}', '{}', '맨몸', ''),
  ('g190', '크런치', '{abs}', '{}', '맨몸', ''),
  ('g191', '디클라인 크런치', '{abs}', '{}', '맨몸', ''),
  ('g193', '머신 크런치', '{abs}', '{}', '머신', ''),
  ('g194', '라잉 레그 레이즈', '{abs}', '{}', '맨몸', ''),
  ('g195', '행잉 레그 레이즈', '{abs}', '{}', '맨몸', ''),
  ('g196', '행잉 니 레이즈', '{abs}', '{}', '맨몸', ''),
  ('g197', '앱 롤아웃', '{abs}', '{}', '기타', ''),
  ('g198', '데드버그', '{abs}', '{}', '맨몸', ''),
  ('g199', '케이블 우드 찹', '{abs}', '{}', '케이블', ''),
  ('g200', '팔로프 프레스', '{abs}', '{}', '케이블', ''),
  ('g201', '러시안 트위스트', '{abs}', '{}', '맨몸', ''),
  ('g202', '브이업', '{abs}', '{}', '맨몸', ''),
  ('g203', '바이시클 크런치', '{abs}', '{}', '맨몸', ''),
  ('g204', '마운틴 클라이머', '{abs}', '{}', '맨몸', ''),
  ('g205', '파머스 워크 (코어 버전)', '{abs}', '{}', '덤벨', ''),
  ('g206', '수트케이스 캐리', '{abs}', '{}', '덤벨', ''),
  ('g207', '드래곤 플래그', '{abs}', '{}', '맨몸', ''),
  ('g208', '리버스 크런치', '{abs}', '{}', '맨몸', ''),
  ('g209', '밴드 안티로테이션', '{abs}', '{}', '밴드', ''),
  ('g210', '덤벨 사이드 벤드', '{abs}', '{}', '덤벨', ''),
  ('g211', '바벨 리스트 컬', '{forearms}', '{}', '바벨', ''),
  ('g212', '바벨 리버스 리스트 컬', '{forearms}', '{}', '바벨', ''),
  ('g213', '덤벨 리스트 컬', '{forearms}', '{}', '덤벨', ''),
  ('g214', '핸드 그립 트레이닝', '{forearms}', '{}', '기타', ''),
  ('g215', '타월 행', '{forearms}', '{}', '맨몸', ''),
  ('g216', '데드행', '{forearms}', '{}', '맨몸', ''),
  ('g217', '팻 바 홀드', '{forearms}', '{}', '바벨', ''),
  ('g218', '플레이트 핀치', '{forearms}', '{}', '플레이트', ''),
  ('g219', '리스트 롤러', '{forearms}', '{shoulders}', '기타', ''),
  ('g220', '덤벨 리스트 데비에이션', '{forearms}', '{}', '덤벨', ''),
  ('g221', '리버스 바벨 컬 (전완 버전)', '{forearms}', '{biceps}', '바벨', ''),
  ('g222', '밴드 핑거 익스텐션', '{forearms}', '{}', '밴드', ''),
  ('g223', '바벨 클린 앤 저크', '{glutes}', '{quads,shoulders}', '바벨', ''),
  ('g224', '바벨 하이 풀', '{glutes}', '{quads,back}', '바벨', ''),
  ('g225', '덤벨 스내치', '{glutes}', '{quads,shoulders}', '덤벨', ''),
  ('g226', '버피', '{quads}', '{chest}', '맨몸', ''),
  ('g227', '케틀벨 터키시 겟업', '{abs}', '{shoulders}', '케틀벨', ''),
  ('g228', '슬레드 푸시', '{quads}', '{glutes}', '기타', ''),
  ('g229', '배틀 로프', '{shoulders}', '{back}', '기타', ''),
  ('g236', '슬레드 푸시 스프린트', '{glutes}', '{quads,calves}', '기타', ''),
  ('g237', '덤벨 쓰러스터', '{quads}', '{glutes,shoulders}', '덤벨', ''),
  ('g238', '랜드마인 로테이셔널 프레스', '{shoulders}', '{abs}', '바벨', ''),
  ('g239', '메디신볼 슬램', '{back}', '{abs}', '기타', ''),
  ('g240', '마운틴 클라이머 스프린트', '{abs}', '{}', '맨몸', '')
on conflict (id) do nothing;
insert into public.exercises (id, name, category, muscles, muscles2, equipment) values
  ('pi_footwork', '풋워크', 'pilates', '{quads,glutes}', '{calves}', '리포머'),
  ('pi_hundred', '헌드레드', 'pilates', '{abs}', '{}', '매트'),
  ('pi_rollup', '롤업', 'pilates', '{abs}', '{}', '매트'),
  ('pi_elephant', '엘리펀트', 'pilates', '{hamstrings,abs}', '{}', '리포머'),
  ('pi_longstretch', '롱 스트레치', 'pilates', '{abs,shoulders}', '{chest}', '리포머'),
  ('pi_rolldown', '롤다운', 'pilates', '{abs}', '{back}', '캐딜락'),
  ('pi_legspring', '레그 스프링', 'pilates', '{hamstrings,glutes}', '{abs}', '캐딜락'),
  ('pi_pumpchair', '풋워크 (체어)', 'pilates', '{quads,glutes}', '{calves}', '체어'),
  ('pi_swanchair', '스완 (체어)', 'pilates', '{back}', '{glutes}', '체어'),
  ('pi_swanbarrel', '스완 (바렐)', 'pilates', '{back}', '{glutes}', '바렐'),
  ('pi_sidestretch', '사이드 스트레치', 'pilates', '{abs}', '{}', '바렐')
on conflict (id) do nothing;
insert into public.exercises (id, name, category, muscles, muscles2, equipment) values
  ('p001', '풋워크 V 포지션', 'pilates', '{quads,glutes}', '{calves,adductors}', '리포머'),
  ('p002', '풋워크 발끝 (토즈)', 'pilates', '{quads,glutes}', '{calves}', '리포머'),
  ('p003', '풋워크 발 아치 (프리헨사일)', 'pilates', '{quads,glutes}', '{hamstrings,calves}', '리포머'),
  ('p004', '풋워크 발뒤꿈치 (힐즈)', 'pilates', '{glutes,hamstrings}', '{quads}', '리포머'),
  ('p005', '풋워크 와이드 (세컨드 포지션)', 'pilates', '{quads,glutes}', '{adductors}', '리포머'),
  ('p006', '풋워크 텐던 스트레치', 'pilates', '{calves}', '{quads}', '리포머'),
  ('p007', '싱글 레그 풋워크 토즈', 'pilates', '{quads,glutes}', '{calves,abs}', '리포머'),
  ('p008', '싱글 레그 풋워크 힐', 'pilates', '{glutes,hamstrings}', '{quads,abs}', '리포머'),
  ('p009', '러닝 (리포머)', 'pilates', '{calves}', '{quads,hamstrings}', '리포머'),
  ('p010', '리포머 브릿지', 'pilates', '{glutes,hamstrings}', '{abs}', '리포머'),
  ('p011', '싱글 레그 리포머 브릿지', 'pilates', '{glutes,hamstrings}', '{abs}', '리포머'),
  ('p012', '스트랩 브릿지', 'pilates', '{hamstrings,glutes}', '{abs}', '리포머'),
  ('p013', '스트랩 프로그', 'pilates', '{adductors,glutes}', '{quads,abs}', '리포머'),
  ('p014', '스트랩 레그 서클', 'pilates', '{adductors,glutes}', '{hamstrings,abs}', '리포머'),
  ('p015', '스트랩 오프닝', 'pilates', '{adductors}', '{glutes,abs}', '리포머'),
  ('p016', '스트랩 레그 로워', 'pilates', '{abs}', '{hamstrings,adductors}', '리포머'),
  ('p017', '스트랩 클램', 'pilates', '{glutes}', '{}', '리포머'),
  ('p018', '사이드 라잉 풋워크', 'pilates', '{glutes,quads}', '{hamstrings}', '리포머'),
  ('p019', '사이드 라잉 레그 리프트 (리포머)', 'pilates', '{glutes}', '{abs}', '리포머'),
  ('p020', '사이드 라잉 레그 서클 (리포머)', 'pilates', '{glutes}', '{adductors,abs}', '리포머'),
  ('p021', '엎드려 풋워크', 'pilates', '{glutes,quads}', '{hamstrings}', '리포머'),
  ('p022', '엎드려 힙 익스텐션', 'pilates', '{glutes,hamstrings}', '{back}', '리포머'),
  ('p023', '햄스트링 컬 (리포머)', 'pilates', '{hamstrings}', '{glutes}', '리포머'),
  ('p024', '스트랩 헌드레드', 'pilates', '{abs}', '{shoulders}', '리포머'),
  ('p025', '코디네이션', 'pilates', '{abs}', '{triceps,adductors}', '리포머'),
  ('p026', '스트랩 앱 컬', 'pilates', '{abs}', '{}', '리포머'),
  ('p027', '스트랩 오블리크', 'pilates', '{abs}', '{shoulders}', '리포머'),
  ('p028', '숏 스파인', 'pilates', '{abs,hamstrings}', '{glutes}', '리포머'),
  ('p029', '롱 스파인', 'pilates', '{abs,hamstrings}', '{glutes,back}', '리포머'),
  ('p030', '오버헤드 (리포머)', 'pilates', '{abs}', '{shoulders,back}', '리포머'),
  ('p031', '숏박스 라운드 백', 'pilates', '{abs}', '{}', '리포머'),
  ('p032', '숏박스 플랫 백', 'pilates', '{abs,back}', '{}', '리포머'),
  ('p033', '숏박스 사이드', 'pilates', '{abs}', '{back}', '리포머'),
  ('p034', '숏박스 트위스트', 'pilates', '{abs}', '{back}', '리포머'),
  ('p035', '숏박스 어라운드 더 월드', 'pilates', '{abs}', '{back}', '리포머'),
  ('p036', '숏박스 트리', 'pilates', '{abs}', '{hamstrings,quads}', '리포머'),
  ('p037', '클라임 어 트리', 'pilates', '{abs}', '{hamstrings}', '리포머'),
  ('p038', '숏박스 오블리크 컬', 'pilates', '{abs}', '{}', '리포머'),
  ('p039', '숏박스 매직 서클', 'pilates', '{abs}', '{chest,shoulders}', '리포머'),
  ('p040', '스토막 마사지 라운드', 'pilates', '{abs,quads}', '{glutes,calves}', '리포머'),
  ('p041', '스토막 마사지 핸즈 백', 'pilates', '{quads,back}', '{abs,glutes}', '리포머'),
  ('p042', '니 스트레치 라운드 백', 'pilates', '{abs,quads}', '{glutes,shoulders}', '리포머'),
  ('p043', '니 스트레치 플랫 백', 'pilates', '{glutes,quads}', '{abs,back}', '리포머'),
  ('p044', '니 스트레치 니즈 오프', 'pilates', '{abs,quads}', '{shoulders,glutes}', '리포머'),
  ('p045', '백스트로크', 'pilates', '{abs}', '{triceps,shoulders}', '리포머'),
  ('p046', '티저 (롱박스)', 'pilates', '{abs}', '{quads,shoulders}', '리포머'),
  ('p047', '스완 (롱박스)', 'pilates', '{back}', '{glutes,hamstrings}', '리포머'),
  ('p048', '롱박스 백 익스텐션', 'pilates', '{back}', '{glutes}', '리포머'),
  ('p049', '풀링 스트랩', 'pilates', '{back}', '{shoulders,triceps}', '리포머'),
  ('p050', 'T 풀', 'pilates', '{back,shoulders}', '{triceps}', '리포머'),
  ('p051', '그래스호퍼', 'pilates', '{back,glutes}', '{hamstrings}', '리포머'),
  ('p052', '호스백 (리포머)', 'pilates', '{adductors,abs}', '{glutes,shoulders}', '리포머'),
  ('p053', '엎드려 바이셉스', 'pilates', '{biceps}', '{back}', '리포머'),
  ('p054', '엎드려 트라이셉스', 'pilates', '{triceps}', '{back}', '리포머'),
  ('p055', '누워서 암 프레스', 'pilates', '{back}', '{triceps,abs}', '리포머'),
  ('p056', '누워서 암 서클', 'pilates', '{back,shoulders}', '{chest}', '리포머'),
  ('p057', '누워서 트라이셉스', 'pilates', '{triceps}', '{}', '리포머'),
  ('p058', '앉아서 암 풀', 'pilates', '{back}', '{shoulders}', '리포머'),
  ('p059', '앉아서 바이셉스', 'pilates', '{biceps}', '{forearms}', '리포머'),
  ('p060', '앉아서 트라이셉스', 'pilates', '{triceps}', '{}', '리포머'),
  ('p061', '앉아서 체스트 익스팬션', 'pilates', '{back}', '{shoulders,triceps}', '리포머'),
  ('p062', '앉아서 암 오프닝', 'pilates', '{back,shoulders}', '{}', '리포머'),
  ('p063', '앉아서 스파인 트위스트 (리포머)', 'pilates', '{abs}', '{back}', '리포머'),
  ('p064', '로잉 백 (인투 스터넘)', 'pilates', '{abs,back}', '{biceps,shoulders}', '리포머'),
  ('p065', '로잉 프론트 (프롬 체스트)', 'pilates', '{shoulders}', '{triceps,abs}', '리포머'),
  ('p066', '허그 어 트리', 'pilates', '{chest}', '{shoulders,biceps}', '리포머'),
  ('p067', '앉아서 설루트', 'pilates', '{shoulders}', '{triceps}', '리포머'),
  ('p068', '무릎 꿇고 체스트 익스팬션', 'pilates', '{back}', '{triceps,abs}', '리포머'),
  ('p069', '무릎 꿇고 허그', 'pilates', '{chest}', '{shoulders,abs}', '리포머'),
  ('p070', '무릎 꿇고 바이셉스', 'pilates', '{biceps}', '{abs}', '리포머'),
  ('p071', '무릎 꿇고 트라이셉스', 'pilates', '{triceps}', '{abs}', '리포머'),
  ('p072', '무릎 꿇고 암 서클', 'pilates', '{shoulders}', '{chest,abs}', '리포머'),
  ('p073', '무릎 꿇고 트위스트', 'pilates', '{abs}', '{back}', '리포머'),
  ('p074', '무릎 꿇고 사이드 벤드', 'pilates', '{abs}', '{back}', '리포머'),
  ('p075', '싸이 스트레치 (리포머)', 'pilates', '{quads}', '{glutes,abs}', '리포머'),
  ('p076', '다운 스트레치', 'pilates', '{back,shoulders}', '{abs,glutes}', '리포머'),
  ('p077', '업 스트레치', 'pilates', '{abs,shoulders}', '{hamstrings}', '리포머'),
  ('p078', '싱글 레그 엘리펀트', 'pilates', '{hamstrings,abs}', '{glutes,shoulders}', '리포머'),
  ('p079', '캐리지 프론트 플랭크', 'pilates', '{abs}', '{shoulders}', '리포머'),
  ('p080', '캐리지 사이드 플랭크', 'pilates', '{abs,shoulders}', '{glutes}', '리포머'),
  ('p081', '리포머 마운틴 클라이머', 'pilates', '{abs}', '{quads,shoulders}', '리포머'),
  ('p082', '컨트롤 푸시업', 'pilates', '{chest,triceps}', '{abs,shoulders}', '리포머'),
  ('p083', '밸런스 컨트롤 오프', 'pilates', '{abs,shoulders}', '{glutes}', '리포머'),
  ('p084', '스네이크 / 트위스트', 'pilates', '{abs,shoulders}', '{hamstrings}', '리포머'),
  ('p085', '스타 (리포머)', 'pilates', '{abs,glutes}', '{shoulders}', '리포머'),
  ('p086', '네발 자세 레그 익스텐션', 'pilates', '{glutes}', '{hamstrings,abs}', '리포머'),
  ('p087', '캐리지 버드독', 'pilates', '{abs,glutes}', '{back,shoulders}', '리포머'),
  ('p088', '캣 카멜 (리포머)', 'pilates', '{abs}', '{back}', '리포머'),
  ('p089', '스탠딩 런지', 'pilates', '{glutes,quads}', '{hamstrings}', '리포머'),
  ('p090', '박스 런지', 'pilates', '{glutes,quads}', '{hamstrings,abs}', '리포머'),
  ('p091', '박스 스텝 업', 'pilates', '{quads,glutes}', '{calves}', '리포머'),
  ('p092', '캐리지 스쿼트', 'pilates', '{quads,glutes}', '{hamstrings}', '리포머'),
  ('p093', '사이드 스플릿', 'pilates', '{adductors,glutes}', '{quads}', '리포머'),
  ('p094', '사이드 스플릿 스쿼트', 'pilates', '{quads,glutes}', '{adductors}', '리포머'),
  ('p095', '프론트 스플릿', 'pilates', '{glutes,quads}', '{hamstrings,adductors}', '리포머'),
  ('p096', '러시안 스플릿', 'pilates', '{quads,glutes}', '{hamstrings,adductors}', '리포머'),
  ('p097', '스탠딩 레그 풀', 'pilates', '{glutes,hamstrings}', '{abs}', '리포머'),
  ('p098', '스탠딩 내전근', 'pilates', '{adductors}', '{abs}', '리포머'),
  ('p099', '스탠딩 외전근', 'pilates', '{glutes}', '{abs}', '리포머'),
  ('p100', '스탠딩 암 풀', 'pilates', '{back}', '{shoulders,abs}', '리포머'),
  ('p101', '스탠딩 로테이션', 'pilates', '{abs}', '{shoulders}', '리포머'),
  ('p102', '머메이드 (리포머)', 'pilates', '{abs}', '{back,shoulders}', '리포머'),
  ('p103', '트위스트 머메이드', 'pilates', '{abs}', '{back,shoulders}', '리포머'),
  ('p104', '바 햄스트링 스트레치', 'pilates', '{hamstrings}', '{}', '리포머'),
  ('p105', '바 종아리 스트레치', 'pilates', '{calves}', '{}', '리포머'),
  ('p106', '고관절 굴곡근 스트레치', 'pilates', '{quads}', '{glutes}', '리포머'),
  ('p107', '스트랩 가슴 스트레치', 'pilates', '{chest}', '{shoulders}', '리포머'),
  ('p108', '소프트 랜딩 (점프보드)', 'pilates', '{quads,glutes}', '{calves}', '리포머'),
  ('p109', '패럴렐 점프 (점프보드)', 'pilates', '{quads,glutes}', '{calves,abs}', '리포머'),
  ('p110', 'V 포지션 점프 (점프보드)', 'pilates', '{adductors,glutes}', '{calves,abs}', '리포머'),
  ('p111', '세컨드 포지션 점프 (점프보드)', 'pilates', '{adductors,glutes}', '{quads}', '리포머'),
  ('p112', '러닝 점프 (점프보드)', 'pilates', '{quads,glutes}', '{calves}', '리포머'),
  ('p113', '싱글 레그 점프 (점프보드)', 'pilates', '{glutes,quads}', '{calves}', '리포머'),
  ('p114', '턱 점프 (점프보드)', 'pilates', '{quads,glutes}', '{abs}', '리포머'),
  ('p115', '시저 점프 (점프보드)', 'pilates', '{quads,hamstrings}', '{abs}', '리포머'),
  ('p116', '사이드 라잉 점프 (점프보드)', 'pilates', '{glutes,quads}', '{abs}', '리포머'),
  ('p117', '힐 점프 (점프보드)', 'pilates', '{hamstrings,glutes}', '{abs}', '리포머'),
  ('p118', '스키 점프 (점프보드)', 'pilates', '{abs,adductors}', '{glutes}', '리포머'),
  ('p119', '포인트 점프 (점프보드)', 'pilates', '{calves,quads}', '{glutes}', '리포머'),
  ('p120', '브리딩', 'pilates', '{abs}', '{}', '캐딜락'),
  ('p121', '롤링 인/아웃', 'pilates', '{abs}', '{back}', '캐딜락'),
  ('p122', '롤링 스토막 마사지', 'pilates', '{abs,quads}', '{glutes}', '캐딜락'),
  ('p123', '숄더 롤다운', 'pilates', '{abs}', '{back}', '캐딜락'),
  ('p124', '타워', 'pilates', '{abs,hamstrings}', '{glutes,back}', '캐딜락'),
  ('p125', '몽키', 'pilates', '{hamstrings}', '{abs,back}', '캐딜락'),
  ('p126', '티저 (캐딜락)', 'pilates', '{abs}', '{back,adductors}', '캐딜락'),
  ('p127', '스완 (캐딜락)', 'pilates', '{back}', '{glutes,hamstrings}', '캐딜락'),
  ('p128', '머메이드 (캐딜락)', 'pilates', '{abs}', '{back}', '캐딜락'),
  ('p129', '시티드 푸시스루', 'pilates', '{back}', '{triceps,abs}', '캐딜락'),
  ('p130', '리버스 푸시스루', 'pilates', '{back}', '{triceps,abs}', '캐딜락'),
  ('p131', '체스트 익스팬션 (캐딜락)', 'pilates', '{back}', '{shoulders,triceps}', '캐딜락'),
  ('p132', '싸이 스트레치 (캐딜락)', 'pilates', '{quads}', '{glutes,abs}', '캐딜락'),
  ('p133', '서서 스쿼트 (바)', 'pilates', '{quads,glutes}', '{hamstrings}', '캐딜락'),
  ('p134', '집업', 'pilates', '{shoulders}', '{back,biceps}', '캐딜락'),
  ('p135', '레그 스트레치 프론트 (캐딜락)', 'pilates', '{hamstrings}', '{glutes,abs}', '캐딜락'),
  ('p136', '레그 스프링 서클', 'pilates', '{adductors,glutes}', '{hamstrings,abs}', '캐딜락'),
  ('p137', '레그 스프링 워킹', 'pilates', '{hamstrings,glutes}', '{abs}', '캐딜락'),
  ('p138', '레그 스프링 프로그', 'pilates', '{adductors,glutes}', '{quads,abs}', '캐딜락'),
  ('p139', '레그 스프링 비트', 'pilates', '{adductors,glutes}', '{abs}', '캐딜락'),
  ('p140', '레그 스프링 바이시클', 'pilates', '{hamstrings,glutes}', '{quads,abs}', '캐딜락'),
  ('p141', '레그 스프링 매지션', 'pilates', '{glutes,hamstrings}', '{adductors,abs}', '캐딜락'),
  ('p142', '레그 스프링 에어플레인', 'pilates', '{glutes,hamstrings}', '{abs,back}', '캐딜락'),
  ('p143', '사이드 레그 스프링 전방/후방', 'pilates', '{glutes}', '{hamstrings,abs}', '캐딜락'),
  ('p144', '사이드 레그 스프링 서클', 'pilates', '{glutes}', '{adductors,abs}', '캐딜락'),
  ('p145', '암 스프링 프레스 다운', 'pilates', '{back}', '{triceps,abs}', '캐딜락'),
  ('p146', '암 스프링 서클', 'pilates', '{shoulders,back}', '{abs}', '캐딜락'),
  ('p147', '암 스프링 플라잉 이글', 'pilates', '{back,shoulders}', '{}', '캐딜락'),
  ('p148', '암 스프링 삼두근', 'pilates', '{triceps}', '{shoulders}', '캐딜락'),
  ('p149', '하프 행잉', 'pilates', '{back}', '{glutes,hamstrings}', '캐딜락'),
  ('p150', '행잉 스프레드 이글', 'pilates', '{back}', '{glutes,shoulders}', '캐딜락'),
  ('p151', '행잉 풀업 (트위스트)', 'pilates', '{back,biceps}', '{abs}', '캐딜락'),
  ('p152', '플라잉 스쿼럴', 'pilates', '{back,shoulders}', '{glutes}', '캐딜락'),
  ('p153', '몽키 온 어 스틱', 'pilates', '{back}', '{abs,shoulders}', '캐딜락'),
  ('p154', '푸시 다운 (체어)', 'pilates', '{abs}', '{triceps,shoulders}', '체어'),
  ('p155', '펌핑 (워셔우먼)', 'pilates', '{abs}', '{hamstrings,shoulders}', '체어'),
  ('p156', '프로그 (체어)', 'pilates', '{quads,glutes}', '{adductors}', '체어'),
  ('p157', '스파인 스트레치 포워드 (체어)', 'pilates', '{abs}', '{back}', '체어'),
  ('p158', '머메이드 (체어)', 'pilates', '{abs}', '{back,shoulders}', '체어'),
  ('p159', '마운틴 클라임 (체어)', 'pilates', '{quads,glutes}', '{hamstrings,calves}', '체어'),
  ('p160', '풀업 (체어)', 'pilates', '{abs,shoulders}', '{triceps}', '체어'),
  ('p161', '고잉 업 프론트', 'pilates', '{quads,glutes}', '{calves,abs}', '체어'),
  ('p162', '플라잉 이글 (체어)', 'pilates', '{back}', '{shoulders,glutes}', '체어'),
  ('p163', '스타 (체어)', 'pilates', '{abs,shoulders}', '{glutes}', '체어'),
  ('p164', '레그 스트레치 프론트 (바렐)', 'pilates', '{hamstrings}', '{glutes}', '바렐'),
  ('p165', '레그 스트레치 사이드 (바렐)', 'pilates', '{adductors}', '{abs}', '바렐'),
  ('p166', '레그 스트레치 백 (바렐)', 'pilates', '{quads}', '{glutes}', '바렐'),
  ('p167', '숏박스 라운드 (바렐)', 'pilates', '{abs}', '{}', '바렐'),
  ('p168', '숏박스 트위스트 (바렐)', 'pilates', '{abs}', '{back}', '바렐'),
  ('p169', '숏박스 어라운드 더 월드 (바렐)', 'pilates', '{abs}', '{back}', '바렐'),
  ('p170', '스파인 스트레치 (바렐)', 'pilates', '{back}', '{chest}', '바렐'),
  ('p171', '사이드 싯업 (바렐)', 'pilates', '{abs}', '{back}', '바렐'),
  ('p172', '호스백 (바렐)', 'pilates', '{adductors,abs}', '{back}', '바렐'),
  ('p173', '백벤드 (바렐)', 'pilates', '{back}', '{glutes,shoulders}', '바렐'),
  ('p174', '백 워크오버', 'pilates', '{back,shoulders}', '{glutes,abs}', '바렐'),
  ('p175', '핸드스탠드 (바렐)', 'pilates', '{shoulders}', '{triceps,abs}', '바렐'),
  ('p176', '점핑 오프 더 스토막', 'pilates', '{back,glutes}', '{hamstrings}', '바렐'),
  ('p177', '흉곽 호흡', 'pilates', '{abs}', '{}', '매트'),
  ('p178', '펠빅 틸트', 'pilates', '{abs}', '{glutes}', '매트'),
  ('p179', '힐 슬라이드', 'pilates', '{abs}', '{hamstrings}', '매트'),
  ('p180', '테이블탑', 'pilates', '{abs}', '{quads}', '매트'),
  ('p181', '니 오프닝', 'pilates', '{abs}', '{adductors}', '매트'),
  ('p182', '발끝 터치', 'pilates', '{abs}', '{}', '매트'),
  ('p183', '데드버그 (매트)', 'pilates', '{abs}', '{}', '매트'),
  ('p184', '조절된 마칭', 'pilates', '{abs}', '{quads}', '매트'),
  ('p185', '체스트 리프트', 'pilates', '{abs}', '{}', '매트'),
  ('p186', '체스트 리프트 회전', 'pilates', '{abs}', '{}', '매트'),
  ('p187', '펠빅 컬', 'pilates', '{glutes,hamstrings}', '{abs}', '매트'),
  ('p188', '브릿지 마칭', 'pilates', '{glutes}', '{hamstrings,abs}', '매트'),
  ('p189', '브릿지 외전', 'pilates', '{glutes}', '{hamstrings,adductors}', '매트'),
  ('p190', '브릿지 발뒤꿈치 들기', 'pilates', '{glutes,calves}', '{hamstrings}', '매트'),
  ('p191', '싱글 레그 브릿지', 'pilates', '{glutes,hamstrings}', '{abs}', '매트'),
  ('p192', '숄더 브릿지', 'pilates', '{glutes,hamstrings}', '{abs,back}', '매트'),
  ('p193', '하이 브릿지', 'pilates', '{glutes,back}', '{shoulders,triceps}', '매트'),
  ('p194', '싱글 레그 서클', 'pilates', '{abs}', '{adductors,glutes}', '매트'),
  ('p195', '롤링 라이크 어 볼', 'pilates', '{abs}', '{}', '매트'),
  ('p196', '싱글 레그 스트레치', 'pilates', '{abs}', '{quads}', '매트'),
  ('p197', '더블 레그 스트레치', 'pilates', '{abs}', '{quads}', '매트'),
  ('p198', '싱글 스트레이트 레그 스트레치', 'pilates', '{abs}', '{hamstrings}', '매트'),
  ('p199', '더블 스트레이트 레그 스트레치', 'pilates', '{abs}', '{quads,adductors}', '매트'),
  ('p200', '크리스 크로스', 'pilates', '{abs}', '{}', '매트'),
  ('p201', '스파인 스트레치 포워드', 'pilates', '{abs}', '{hamstrings,back}', '매트'),
  ('p202', '오픈 레그 로커', 'pilates', '{abs}', '{hamstrings}', '매트'),
  ('p203', '코크스크루', 'pilates', '{abs}', '{adductors,glutes}', '매트'),
  ('p204', '쏘우', 'pilates', '{abs}', '{hamstrings,back}', '매트'),
  ('p205', '스핑크스 (베이비 스완)', 'pilates', '{back}', '{glutes}', '매트'),
  ('p206', '스완 (매트)', 'pilates', '{back}', '{glutes,hamstrings}', '매트'),
  ('p207', '스완 다이브', 'pilates', '{back,glutes}', '{hamstrings}', '매트'),
  ('p208', '싱글 레그 킥', 'pilates', '{hamstrings}', '{glutes,back}', '매트'),
  ('p209', '더블 레그 킥', 'pilates', '{hamstrings,back}', '{glutes}', '매트'),
  ('p210', '넥 롤', 'pilates', '{back}', '{}', '매트'),
  ('p211', '넥 풀', 'pilates', '{abs}', '{back,hamstrings}', '매트'),
  ('p212', '시저스', 'pilates', '{abs}', '{hamstrings,quads}', '매트'),
  ('p213', '바이시클 (매트)', 'pilates', '{abs}', '{hamstrings,quads}', '매트'),
  ('p214', '스파인 트위스트', 'pilates', '{abs}', '{back}', '매트'),
  ('p215', '롤오버', 'pilates', '{abs}', '{back,hamstrings}', '매트'),
  ('p216', '잭나이프', 'pilates', '{abs}', '{back,glutes}', '매트'),
  ('p217', '컨트롤 밸런스', 'pilates', '{abs}', '{glutes,hamstrings}', '매트'),
  ('p218', '사이드 킥 전방/후방', 'pilates', '{glutes}', '{hamstrings,abs}', '매트'),
  ('p219', '사이드 킥 업/다운', 'pilates', '{glutes}', '{adductors}', '매트'),
  ('p220', '사이드 킥 서클', 'pilates', '{glutes}', '{adductors,abs}', '매트'),
  ('p221', '사이드 킥 바이시클', 'pilates', '{glutes}', '{hamstrings,quads}', '매트'),
  ('p222', '사이드 킥 허벅지 안쪽', 'pilates', '{adductors}', '{abs}', '매트'),
  ('p223', '사이드 킥 핫 포테이토', 'pilates', '{glutes}', '{abs}', '매트'),
  ('p224', '사이드 킥 닐링', 'pilates', '{glutes,abs}', '{shoulders}', '매트'),
  ('p225', '티저', 'pilates', '{abs}', '{quads}', '매트'),
  ('p226', '티저 트위스트', 'pilates', '{abs}', '{quads}', '매트'),
  ('p227', '힙 서클 (힙 트위스트)', 'pilates', '{abs}', '{quads,shoulders}', '매트'),
  ('p228', '스위밍', 'pilates', '{back,glutes}', '{hamstrings,shoulders}', '매트'),
  ('p229', '레그 풀 프론트', 'pilates', '{abs,shoulders}', '{glutes}', '매트'),
  ('p230', '레그 풀 백', 'pilates', '{glutes,triceps}', '{hamstrings,shoulders}', '매트'),
  ('p231', '사이드 벤드', 'pilates', '{abs,shoulders}', '{back}', '매트'),
  ('p232', '부메랑', 'pilates', '{abs}', '{back,triceps}', '매트'),
  ('p233', '씰', 'pilates', '{abs}', '{}', '매트'),
  ('p234', '크랩', 'pilates', '{abs}', '{}', '매트'),
  ('p235', '로킹', 'pilates', '{back,glutes}', '{quads,chest}', '매트'),
  ('p236', '필라테스 푸시업', 'pilates', '{chest,triceps}', '{abs,shoulders}', '매트'),
  ('p237', '밸런스 포인트', 'pilates', '{abs}', '{quads}', '매트'),
  ('p238', '앉아서 롤다운', 'pilates', '{abs}', '{back}', '매트'),
  ('p239', '서서 롤다운', 'pilates', '{abs}', '{back,hamstrings}', '매트'),
  ('p240', '캣 카우 (캣 스트레치)', 'pilates', '{back}', '{abs}', '매트'),
  ('p241', '버드독 (매트)', 'pilates', '{abs,glutes}', '{back,shoulders}', '매트'),
  ('p242', '클램 (클램쉘)', 'pilates', '{glutes}', '{}', '매트'),
  ('p243', '사이드 레그 리프트', 'pilates', '{glutes}', '{abs}', '매트'),
  ('p244', '네발 자세 둔근 킥', 'pilates', '{glutes}', '{hamstrings,abs}', '매트'),
  ('p245', '백 익스텐션', 'pilates', '{back}', '{glutes}', '매트'),
  ('p246', '흉추 신전 (T자 팔)', 'pilates', '{back}', '{shoulders}', '매트'),
  ('p247', '엎드려 다리 들어올리기', 'pilates', '{glutes,hamstrings}', '{back}', '매트'),
  ('p248', '프론트 플랭크', 'pilates', '{abs}', '{shoulders,glutes}', '매트'),
  ('p249', '플랭크 다리 들어올리기', 'pilates', '{abs,glutes}', '{shoulders}', '매트'),
  ('p250', '플랭크 어깨 탭', 'pilates', '{abs,shoulders}', '{}', '매트'),
  ('p251', '플랭크 잭', 'pilates', '{abs}', '{shoulders,glutes}', '매트'),
  ('p252', '사이드 플랭크 (매트)', 'pilates', '{abs}', '{glutes,shoulders}', '매트'),
  ('p253', '사이드 플랭크 골반 딥', 'pilates', '{abs}', '{glutes,shoulders}', '매트'),
  ('p254', '사이드 플랭크 스레드', 'pilates', '{abs}', '{shoulders,back}', '매트'),
  ('p255', '스타 (매트)', 'pilates', '{abs,glutes}', '{shoulders}', '매트'),
  ('p256', '스쿼트 (맨몸)', 'pilates', '{quads,glutes}', '{hamstrings}', '매트'),
  ('p257', '카프 레이즈 (맨몸)', 'pilates', '{calves}', '{}', '매트'),
  ('p258', '한 다리 균형', 'pilates', '{glutes}', '{calves,abs}', '매트'),
  ('p259', '머메이드 (매트)', 'pilates', '{abs}', '{back}', '매트'),
  ('p260', '스레드 더 니들', 'pilates', '{back}', '{shoulders}', '매트'),
  ('p261', '오픈북 (가슴 열기)', 'pilates', '{back}', '{chest}', '매트'),
  ('p262', '앉아서 흉추 회전', 'pilates', '{back,abs}', '{}', '매트'),
  ('p263', '무릎 좌우로 넘기기', 'pilates', '{abs}', '{back}', '매트'),
  ('p264', '휴식 자세 (차일드 포즈)', 'pilates', '{back}', '{}', '매트'),
  ('p265', '누워서 햄스트링 스트레치', 'pilates', '{hamstrings}', '{}', '매트'),
  ('p266', '누워서 팔 뻗기', 'pilates', '{shoulders}', '{abs}', '매트'),
  ('p267', '서서 팔 돌리기', 'pilates', '{shoulders}', '{}', '매트'),
  ('p268', '넥 스트레치', 'pilates', '{back}', '{}', '매트'),
  ('p269', '발목 돌리기 / 펴고 당기기', 'pilates', '{calves}', '{}', '매트'),
  ('p270', '벽 기대 앉기 (월 싯)', 'pilates', '{quads,glutes}', '{abs}', '매트'),
  ('p271', '월 스쿼트', 'pilates', '{quads,glutes}', '{hamstrings}', '매트'),
  ('p272', '월 스쿼트 점프', 'pilates', '{quads,glutes}', '{calves}', '매트'),
  ('p273', '월 브릿지', 'pilates', '{glutes,hamstrings}', '{abs}', '매트'),
  ('p274', '월 브릿지 마칭', 'pilates', '{glutes,hamstrings}', '{abs}', '매트'),
  ('p275', '월 카프 레이즈', 'pilates', '{calves}', '{}', '매트'),
  ('p276', '월 마칭', 'pilates', '{abs}', '{quads,glutes}', '매트'),
  ('p277', '월 레그 서클', 'pilates', '{abs}', '{adductors,glutes}', '매트'),
  ('p278', '월 다리 슬라이드', 'pilates', '{abs}', '{hamstrings}', '매트'),
  ('p279', '월 헌드레드', 'pilates', '{abs}', '{}', '매트'),
  ('p280', '월 롤다운', 'pilates', '{abs}', '{back,hamstrings}', '매트'),
  ('p281', '월 엔젤', 'pilates', '{back,shoulders}', '{}', '매트'),
  ('p282', '월 가슴 열기', 'pilates', '{chest}', '{shoulders}', '매트'),
  ('p283', '월 푸시업', 'pilates', '{chest,triceps}', '{shoulders,abs}', '매트'),
  ('p284', '월 마운틴 클라이머', 'pilates', '{abs}', '{shoulders,quads}', '매트'),
  ('p285', '월 티저', 'pilates', '{abs}', '{quads}', '매트'),
  ('p286', '월 시저스', 'pilates', '{abs}', '{hamstrings}', '매트'),
  ('p287', '월 머메이드', 'pilates', '{abs}', '{back}', '매트'),
  ('p288', '월 컨트롤 밸런스', 'pilates', '{abs}', '{glutes,hamstrings}', '매트'),
  ('p289', '월 핸드스탠드', 'pilates', '{shoulders}', '{triceps,abs}', '매트'),
  ('p290', '월 종아리 스트레치', 'pilates', '{calves}', '{}', '매트'),
  ('p291', '매직 서클 암 프레스', 'pilates', '{chest}', '{shoulders,abs}', '소도구'),
  ('p292', '매직 서클 체스트 프레스', 'pilates', '{chest}', '{shoulders,triceps}', '소도구'),
  ('p293', '매직 서클 오버헤드 프레스', 'pilates', '{shoulders}', '{chest,abs}', '소도구'),
  ('p294', '매직 서클 내전근', 'pilates', '{adductors}', '{abs}', '소도구'),
  ('p295', '매직 서클 사이드 라잉 내전근', 'pilates', '{adductors}', '{glutes,abs}', '소도구'),
  ('p296', '매직 서클 외전근', 'pilates', '{glutes}', '{abs}', '소도구'),
  ('p297', '매직 서클 누워서 레그 프레스', 'pilates', '{adductors}', '{abs}', '소도구'),
  ('p298', '매직 서클 스탠딩 스퀴즈', 'pilates', '{adductors}', '{glutes}', '소도구'),
  ('p299', '매직 서클 스쿼트', 'pilates', '{quads,adductors}', '{glutes}', '소도구'),
  ('p300', '매직 서클 브릿지', 'pilates', '{glutes,adductors}', '{hamstrings}', '소도구'),
  ('p301', '매직 서클 싱글 레그 브릿지', 'pilates', '{glutes,hamstrings}', '{adductors}', '소도구'),
  ('p302', '매직 서클 하이 브릿지', 'pilates', '{glutes,adductors}', '{back,shoulders}', '소도구'),
  ('p303', '매직 서클 앱 컬', 'pilates', '{abs}', '{adductors}', '소도구'),
  ('p304', '매직 서클 헌드레드', 'pilates', '{abs}', '{adductors}', '소도구'),
  ('p305', '매직 서클 롤업', 'pilates', '{abs}', '{adductors}', '소도구'),
  ('p306', '매직 서클 롤오버', 'pilates', '{abs}', '{adductors}', '소도구'),
  ('p307', '매직 서클 티저', 'pilates', '{abs}', '{chest,shoulders}', '소도구'),
  ('p308', '매직 서클 앉아서 트위스트', 'pilates', '{abs}', '{chest,back}', '소도구'),
  ('p309', '매직 서클 머메이드 트위스트', 'pilates', '{abs}', '{chest,back}', '소도구'),
  ('p310', '매직 서클 컨트롤 밸런스', 'pilates', '{abs}', '{adductors,glutes}', '소도구'),
  ('p311', '미니볼 브릿지', 'pilates', '{glutes,adductors}', '{hamstrings}', '소도구'),
  ('p312', '미니볼 앱 컬', 'pilates', '{abs}', '{}', '소도구'),
  ('p313', '미니볼 앉아서 스퀴즈', 'pilates', '{adductors}', '{abs,back}', '소도구'),
  ('p314', '미니볼 앉아서 트위스트', 'pilates', '{abs}', '{back}', '소도구'),
  ('p315', '미니볼 테이블탑', 'pilates', '{abs}', '{quads}', '소도구'),
  ('p316', '미니볼 헌드레드', 'pilates', '{abs}', '{adductors}', '소도구'),
  ('p317', '미니볼 하프 롤백', 'pilates', '{abs}', '{}', '소도구'),
  ('p318', '미니볼 스완 프렙', 'pilates', '{back}', '{glutes}', '소도구'),
  ('p319', '미니볼 사이드 레그 리프트', 'pilates', '{glutes}', '{abs}', '소도구'),
  ('p320', '짐볼 브릿지', 'pilates', '{hamstrings,glutes}', '{abs}', '소도구'),
  ('p321', '짐볼 싱글 레그 브릿지', 'pilates', '{hamstrings,glutes}', '{abs}', '소도구'),
  ('p322', '짐볼 헌드레드', 'pilates', '{abs}', '{glutes,hamstrings}', '소도구'),
  ('p323', '짐볼 복부 컬', 'pilates', '{abs}', '{}', '소도구'),
  ('p324', '짐볼 복사근 컬', 'pilates', '{abs}', '{}', '소도구'),
  ('p325', '짐볼 롤다운', 'pilates', '{abs}', '{}', '소도구'),
  ('p326', '짐볼 롤아웃', 'pilates', '{abs}', '{back,shoulders}', '소도구'),
  ('p327', '짐볼 벽 스쿼트', 'pilates', '{quads,glutes}', '{hamstrings}', '소도구'),
  ('p328', '짐볼 플랭크', 'pilates', '{abs}', '{shoulders,glutes}', '소도구'),
  ('p329', '짐볼 플랭크 다리 들기', 'pilates', '{abs,glutes}', '{shoulders}', '소도구'),
  ('p330', '짐볼 사이드 플랭크', 'pilates', '{abs}', '{glutes,shoulders}', '소도구'),
  ('p331', '짐볼 니 턱', 'pilates', '{abs}', '{quads,shoulders}', '소도구'),
  ('p332', '짐볼 파이크', 'pilates', '{abs}', '{shoulders}', '소도구'),
  ('p333', '짐볼 트위스트 잭나이프', 'pilates', '{abs}', '{shoulders}', '소도구'),
  ('p334', '짐볼 푸시업', 'pilates', '{chest,triceps}', '{abs,shoulders}', '소도구'),
  ('p335', '짐볼 등 신전', 'pilates', '{back}', '{glutes,hamstrings}', '소도구'),
  ('p336', '짐볼 흉추 스트레치', 'pilates', '{back}', '{chest}', '소도구'),
  ('p337', '짐볼 머메이드', 'pilates', '{abs}', '{back}', '소도구'),
  ('p338', '밴드 시티드 로우 (매트)', 'pilates', '{back}', '{biceps}', '소도구'),
  ('p339', '밴드 로우 + 회전', 'pilates', '{back}', '{abs,biceps}', '소도구'),
  ('p340', '밴드 랫 풀', 'pilates', '{back}', '{shoulders}', '소도구'),
  ('p341', '밴드 랫 풀 + 회전', 'pilates', '{back}', '{abs}', '소도구'),
  ('p342', '밴드 오버헤드 풀', 'pilates', '{back,shoulders}', '{}', '소도구'),
  ('p343', '밴드 체스트 오프닝', 'pilates', '{back,shoulders}', '{}', '소도구'),
  ('p344', '밴드 체스트 프레스 (앉아서)', 'pilates', '{chest}', '{triceps,shoulders}', '소도구'),
  ('p345', '밴드 체스트 플라이', 'pilates', '{chest}', '{shoulders}', '소도구'),
  ('p346', '밴드 어깨 외회전', 'pilates', '{shoulders}', '{back}', '소도구'),
  ('p347', '밴드 바이셉스 컬', 'pilates', '{biceps}', '{forearms}', '소도구'),
  ('p348', '밴드 트라이셉스 익스텐션', 'pilates', '{triceps}', '{shoulders}', '소도구'),
  ('p349', '밴드 레그 프레스', 'pilates', '{quads,glutes}', '{hamstrings}', '소도구'),
  ('p350', '밴드 레그 프레스 업', 'pilates', '{hamstrings,glutes}', '{quads}', '소도구'),
  ('p351', '밴드 레그 서클', 'pilates', '{adductors,glutes}', '{abs}', '소도구'),
  ('p352', '밴드 브릿지', 'pilates', '{glutes}', '{hamstrings}', '소도구'),
  ('p353', '밴드 싱글 레그 브릿지', 'pilates', '{glutes,hamstrings}', '{abs}', '소도구'),
  ('p354', '밴드 클램', 'pilates', '{glutes}', '{}', '소도구'),
  ('p355', '밴드 사이드 킥', 'pilates', '{glutes}', '{hamstrings,abs}', '소도구'),
  ('p356', '밴드 사이드 킥 닐링', 'pilates', '{glutes,abs}', '{shoulders}', '소도구'),
  ('p357', '밴드 사이드 스텝', 'pilates', '{glutes}', '{quads}', '소도구'),
  ('p358', '밴드 롤업', 'pilates', '{abs}', '{back}', '소도구'),
  ('p359', '밴드 롤오버', 'pilates', '{abs}', '{back,hamstrings}', '소도구'),
  ('p360', '밴드 티저', 'pilates', '{abs}', '{back,quads}', '소도구'),
  ('p361', '밴드 티저 로우', 'pilates', '{abs,back}', '{biceps}', '소도구'),
  ('p362', '밴드 스위밍', 'pilates', '{back,glutes}', '{hamstrings,shoulders}', '소도구'),
  ('p363', '밴드 머메이드', 'pilates', '{abs}', '{back,shoulders}', '소도구'),
  ('p364', '밴드 컨트롤 밸런스', 'pilates', '{abs}', '{glutes,hamstrings}', '소도구'),
  ('p365', '폼롤러 호흡', 'pilates', '{abs}', '{chest}', '소도구'),
  ('p366', '폼롤러 스노우 엔젤', 'pilates', '{chest,shoulders}', '{back}', '소도구'),
  ('p367', '폼롤러 마칭', 'pilates', '{abs}', '{quads}', '소도구'),
  ('p368', '폼롤러 헌드레드', 'pilates', '{abs}', '{shoulders}', '소도구'),
  ('p369', '폼롤러 롤업', 'pilates', '{abs}', '{back}', '소도구'),
  ('p370', '폼롤러 티저', 'pilates', '{abs}', '{quads}', '소도구'),
  ('p371', '폼롤러 브릿지', 'pilates', '{glutes,hamstrings}', '{abs}', '소도구'),
  ('p372', '폼롤러 싱글 레그 브릿지', 'pilates', '{hamstrings,glutes}', '{abs}', '소도구'),
  ('p373', '폼롤러 햄스트링 컬', 'pilates', '{hamstrings}', '{glutes,abs}', '소도구'),
  ('p374', '폼롤러 플랭크', 'pilates', '{abs}', '{shoulders,glutes}', '소도구'),
  ('p375', '폼롤러 파이크', 'pilates', '{abs}', '{shoulders}', '소도구'),
  ('p376', '폼롤러 푸시업', 'pilates', '{chest,triceps}', '{abs,shoulders}', '소도구'),
  ('p377', '폼롤러 스타', 'pilates', '{abs}', '{glutes,shoulders}', '소도구'),
  ('p378', '폼롤러 스완', 'pilates', '{back}', '{shoulders}', '소도구'),
  ('p379', '폼롤러 흉추 신전', 'pilates', '{back}', '{}', '소도구'),
  ('p380', '폼롤러 벽 스쿼트', 'pilates', '{quads,glutes}', '{back}', '소도구'),
  ('p381', '폼롤러 서서 균형 잡기', 'pilates', '{calves,glutes}', '{abs}', '소도구'),
  ('p382', '폼롤러 대퇴사두 이완', 'pilates', '{quads}', '{}', '소도구'),
  ('p383', '폼롤러 햄스트링 이완', 'pilates', '{hamstrings}', '{glutes}', '소도구'),
  ('p384', '폼롤러 종아리 이완', 'pilates', '{calves}', '{}', '소도구'),
  ('p385', '폼롤러 허벅지 바깥 이완', 'pilates', '{glutes}', '{quads}', '소도구'),
  ('p386', '폼롤러 둔근 이완', 'pilates', '{glutes}', '{}', '소도구'),
  ('p387', '블록 브릿지', 'pilates', '{glutes,adductors}', '{hamstrings}', '소도구'),
  ('p388', '블록 지지 브릿지 (휴식)', 'pilates', '{glutes}', '{abs}', '소도구'),
  ('p389', '블록 싱글 레그 브릿지', 'pilates', '{glutes,hamstrings}', '{abs}', '소도구'),
  ('p390', '블록 하이 브릿지 (한 다리)', 'pilates', '{glutes,hamstrings}', '{back,shoulders}', '소도구'),
  ('p391', '블록 헌드레드', 'pilates', '{abs}', '{adductors}', '소도구'),
  ('p392', '블록 티저', 'pilates', '{abs}', '{adductors,shoulders}', '소도구'),
  ('p393', '블록 플랭크', 'pilates', '{abs,adductors}', '{shoulders}', '소도구'),
  ('p394', '블록 데피싯 푸시업', 'pilates', '{chest,triceps}', '{shoulders,abs}', '소도구'),
  ('p395', '블록 경추 정렬', 'pilates', '{back}', '{}', '소도구'),
  ('p396', '의자 앉아서 마칭', 'pilates', '{quads}', '{abs}', '소도구'),
  ('p397', '의자 앉아서 무릎 펴기', 'pilates', '{quads}', '{}', '소도구'),
  ('p398', '의자 앉아서 뒤꿈치·발끝 들기', 'pilates', '{calves}', '{}', '소도구'),
  ('p399', '의자 트위스트', 'pilates', '{abs}', '{back}', '소도구'),
  ('p400', '의자 팔 올리기', 'pilates', '{shoulders}', '{back}', '소도구'),
  ('p401', '의자 가슴 열기', 'pilates', '{back}', '{chest}', '소도구'),
  ('p402', '의자 사이드 벤드', 'pilates', '{abs}', '{back}', '소도구'),
  ('p403', '의자 앉았다 일어서기', 'pilates', '{quads,glutes}', '{hamstrings}', '소도구'),
  ('p404', '의자 잡고 뒤꿈치 들기', 'pilates', '{calves}', '{}', '소도구'),
  ('p405', '의자 잡고 옆으로 다리 들기', 'pilates', '{glutes}', '{}', '소도구'),
  ('p406', '의자 잡고 뒤로 다리 들기', 'pilates', '{glutes,hamstrings}', '{}', '소도구'),
  ('p407', '의자 잡고 한 발 균형', 'pilates', '{glutes}', '{calves,abs}', '소도구')
on conflict (id) do nothing;
create or replace function public.exercise_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then new.created_by := auth.uid(); new.created_at := now();
  else new.created_by := old.created_by; new.created_at := old.created_at; end if;
  return new;
end $$;
drop trigger if exists exercises_stamp on public.exercises;
create trigger exercises_stamp before insert or update on public.exercises for each row execute function public.exercise_stamp();

-- ───────── 5. 수업 패키지 (강사가 회원에게 개설: 수업 수 · 1회당 기한 · 소진 기한) ─────────
create table if not exists public.packages (
  id text primary key,
  trainer_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  member_id text not null references public.members(id) on delete cascade,
  total int not null check (total between 1 and 500),
  per_days int not null default 7 check (per_days between 1 and 365),
  starts_on date not null default current_date,
  expires_on date not null,
  note text not null default '',
  created_at timestamptz not null default now()
);
create index if not exists packages_member_idx on public.packages(member_id, trainer_id);
create or replace function public.owner_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    if auth.uid() is not null and not public.is_master() then new.trainer_id := auth.uid(); end if;
    new.created_at := now();
  else
    new.trainer_id := old.trainer_id; new.created_at := old.created_at;
    -- 초대 코드로 기록을 합칠 때(claim_member)만 회원을 바꿀 수 있음. 여기서 막으면 옛 회원 기록과 함께 패키지가 지워짐
    if coalesce(current_setting('app.admin', true), '') <> '1' then new.member_id := old.member_id; end if;
  end if;
  return new;
end $$;
drop trigger if exists packages_stamp on public.packages;
create trigger packages_stamp before insert or update on public.packages for each row execute function public.owner_stamp();

-- ───────── 6. 일정 (수업 · 보강). 과제는 7절 ─────────
-- 상태: planned(예정·시간 지나면 완료) / noshow(노쇼) / canceled(취소)
-- 세션 소진 = 수업(lesson) 중 취소되지 않았고 끝나는 시각이 지난 것의 수. 삭제하거나 취소하면 자동으로 돌아옴.
create table if not exists public.schedules (
  id text primary key,
  trainer_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  member_id text not null references public.members(id) on delete cascade,
  kind text not null default 'lesson' check (kind in ('lesson', 'bonus')),
  starts_at timestamptz not null,
  minutes int not null default 50 check (minutes between 10 and 600),
  status text not null default 'planned' check (status in ('planned', 'noshow', 'canceled')),
  package_id text references public.packages(id) on delete set null,
  plan jsonb not null default '[]'::jsonb,   -- 미리 적어 둔 운동 (운동 기록 entries와 같은 모양)
  note text not null default '',
  cancel_reason text not null default '',
  updated_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);
create index if not exists schedules_trainer_idx on public.schedules(trainer_id, starts_at);
create index if not exists schedules_member_idx on public.schedules(member_id, starts_at);

-- 수업은 그 강사·회원의 패키지에 자동으로 붙음: 기한 안이고 자리가 남은 가장 오래된 패키지, 없으면 가장 최근 패키지
create or replace function public.pick_package(tid uuid, mid text, at timestamptz, skip text default null) returns text
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select p.id from public.packages p where p.trainer_id = tid and p.member_id = mid and (at at time zone 'Asia/Seoul')::date <= p.expires_on
       and p.total > (select count(*) from public.schedules s where s.package_id = p.id and s.kind = 'lesson' and s.status <> 'canceled' and s.id is distinct from skip)
     order by p.starts_on, p.created_at limit 1),
    (select p.id from public.packages p where p.trainer_id = tid and p.member_id = mid order by p.created_at desc limit 1));
$$;
create or replace function public.schedule_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    if auth.uid() is not null and not public.is_master() then new.trainer_id := auth.uid(); end if;
    new.created_at := now();
  else
    new.trainer_id := old.trainer_id; new.created_at := old.created_at;
    if coalesce(current_setting('app.admin', true), '') <> '1' then new.member_id := old.member_id; end if;
    -- 노쇼는 수업 시작 시각이 지난 뒤에만
    if new.status = 'noshow' and old.status <> 'noshow' and new.starts_at > now() then raise exception 'noshow_future'; end if;
    -- 지난 수업은 취소 대신 삭제(취소 요청 승인은 예외)
    if new.status = 'canceled' and old.status <> 'canceled' and old.starts_at <= now() and coalesce(current_setting('app.admin', true), '') <> '1' then raise exception 'past_cancel'; end if;
  end if;
  if new.kind = 'lesson' and (new.package_id is null or (tg_op = 'UPDATE' and new.starts_at <> old.starts_at and new.package_id = old.package_id)) then
    new.package_id := public.pick_package(new.trainer_id, new.member_id, new.starts_at, new.id);
  end if;
  if new.kind = 'bonus' then new.package_id := null; end if;
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists schedules_stamp on public.schedules;
create trigger schedules_stamp before insert or update on public.schedules for each row execute function public.schedule_stamp();

-- ───────── 7. 회원 요청 (수업 일정 요청 · 취소 요청) ─────────
create table if not exists public.requests (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('book', 'cancel')),
  member_id text not null references public.members(id) on delete cascade,
  trainer_id uuid not null references public.profiles(id) on delete cascade,
  schedule_id text references public.schedules(id) on delete cascade,  -- 취소 요청 대상
  want_at timestamptz,                                                   -- 수업 일정 요청: 원하는 시각
  minutes int not null default 50,
  reason text not null default '',
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  decided_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists requests_trainer_idx on public.requests(trainer_id, status);
create unique index if not exists requests_one_cancel on public.requests(schedule_id) where kind = 'cancel' and status = 'pending';

-- 강사가 승인 또는 거절. 수업 일정 요청은 승인할 때 시각을 바꿀 수 있음
create or replace function public.decide_request(rid uuid, ok boolean, at timestamptz default null, mins int default null) returns text
language plpgsql security definer set search_path = public as $$
declare r public.requests; sid text;
begin
  select * into r from public.requests where id = rid for update;
  if r.id is null or r.status <> 'pending' then raise exception 'not_pending'; end if;
  if not ((r.trainer_id = auth.uid() and public.is_active_trainer()) or public.is_master()) then raise exception 'not_allowed'; end if;
  perform set_config('app.admin', '1', true);
  update public.requests set status = case when ok then 'approved' else 'rejected' end, decided_at = now() where id = rid;
  if ok and r.kind = 'book' then
    sid := 'rq' || replace(r.id::text, '-', '');
    insert into public.schedules (id, trainer_id, member_id, kind, starts_at, minutes, note)
      values (sid, r.trainer_id, r.member_id, 'lesson', coalesce(at, r.want_at), coalesce(mins, r.minutes), r.reason);
  elsif ok and r.kind = 'cancel' then
    update public.schedules set status = 'canceled', cancel_reason = r.reason where id = r.schedule_id;
    sid := r.schedule_id;
  end if;
  perform public.notify_member(r.member_id, 'decided',
    case when r.kind = 'book' then '수업 일정 요청' else '취소 요청' end || case when ok then ' 승인' else ' 거절' end,
    case when ok and r.kind = 'book' then to_char(coalesce(at, r.want_at) at time zone 'Asia/Seoul', 'MM.DD HH24:MI') || ' 수업이 잡혔어요.'
         when ok then '수업이 취소됐어요. 세션은 소진되지 않아요.' else '강사가 요청을 거절했어요.' end, coalesce(sid, r.schedule_id));
  perform set_config('app.admin', '', true);
  return sid;
end $$;

-- ───────── 8. 과제 ─────────
-- 도장(앱이 계산): 기한 안 제출 = 제출 완료, 기한 뒤 제출 = 지연 제출, 기한이 지나도 안 함 = 미제출
create table if not exists public.assignments (
  id text primary key,
  trainer_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  member_id text not null references public.members(id) on delete cascade,
  title text not null default '',
  items jsonb not null default '[]'::jsonb,   -- [{exId, name, muscle, cat, sets:[{w, r, rir}]}]
  due_on date not null,
  note text not null default '',
  done_at timestamptz,
  photos jsonb not null default '[]'::jsonb,
  member_note text not null default '',
  updated_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);
create index if not exists assignments_member_idx on public.assignments(member_id, due_on);
-- 자율학습: 회원이 스스로 만든 과제(self = true, trainer_id = 만든 회원 본인). 강사는 보기만, 제출 때 알림
alter table public.assignments add column if not exists self boolean not null default false;
create or replace function public.assignment_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    if auth.uid() is not null and not public.is_master() then new.trainer_id := auth.uid(); end if;
    -- 회원 본인이 만들면 언제나 자율학습, 강사·마스터가 만들면 언제나 강사 과제
    if auth.uid() is not null then new.self := public.is_member_owner(new.member_id) and not public.is_linked_trainer(new.member_id); end if;
    new.created_at := now(); new.done_at := null; new.photos := '[]'::jsonb; new.member_note := '';
  elsif coalesce(current_setting('app.admin', true), '') <> '1' then
    new.trainer_id := old.trainer_id; new.member_id := old.member_id; new.created_at := old.created_at; new.self := old.self;
    new.done_at := old.done_at; new.photos := old.photos; new.member_note := old.member_note;
  end if;
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists assignments_stamp on public.assignments;
create trigger assignments_stamp before insert or update on public.assignments for each row execute function public.assignment_stamp();

-- 회원이 완료 체크 + 인증 사진으로 제출. 과제 운동은 회원 운동 기록에 자동으로 들어감(다시 입력하지 않게)
create or replace function public.submit_assignment(aid text, pics jsonb default '[]'::jsonb, memo text default '') returns timestamptz
language plpgsql security definer set search_path = public as $$
declare a public.assignments; t timestamptz := now(); d date := (now() at time zone 'Asia/Seoul')::date;
begin
  select * into a from public.assignments where id = aid for update;
  if a.id is null or not public.is_member_owner(a.member_id) then raise exception 'not_allowed'; end if;
  if a.done_at is not null then raise exception 'already_done'; end if;
  perform set_config('app.admin', '1', true);
  update public.assignments set done_at = t, photos = coalesce(pics, '[]'::jsonb), member_note = coalesce(memo, '') where id = aid;
  insert into public.sessions (id, member_id, date, time, entries, note, assignment_id, created_by)
    values ('as_' || aid, a.member_id, d, to_char(t at time zone 'Asia/Seoul', 'HH24:MI'),
      (select coalesce(jsonb_agg(jsonb_build_object('id', 'as' || n, 'kind', 'strength') || (x - 'id')), '[]'::jsonb) from jsonb_array_elements(a.items) with ordinality as e(x, n)),
      case when a.self then '자율학습: ' else '과제: ' end || coalesce(nullif(a.title, ''), case when a.self then '자율학습' else '운동 과제' end), aid, auth.uid())
    on conflict (id) do nothing;
  if a.self then
    -- 자율학습은 연결된 강사 모두에게 제출 알림
    perform public.notify_user(t2.trainer_id, 'submitted', '자율학습 제출',
      coalesce(nullif((select name from public.members where id = a.member_id), ''), '회원') || ' 회원이 자율학습을 마쳤어요. ' || coalesce(nullif(a.title, ''), '자율학습'), aid)
      from public.member_trainers t2 where t2.member_id = a.member_id;
  else
    perform public.notify_user(a.trainer_id, 'submitted', '과제 제출',
      coalesce(nullif((select name from public.members where id = a.member_id), ''), '회원') || ' 회원이 ' || case when d > a.due_on then '기한이 지나 ' else '' end || '과제를 제출했어요.', aid);
  end if;
  perform set_config('app.admin', '', true);
  return t;
end $$;

-- ───────── 9. 알림 ─────────
create table if not exists public.notifications (
  id bigserial primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  kind text not null default '',
  title text not null default '',
  body text not null default '',
  ref text,
  read boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists notifications_user_idx on public.notifications(user_id, created_at desc);

create or replace function public.notify_user(uid uuid, k text, t text, b text, r text) returns void
language sql security definer set search_path = public as $$
  insert into public.notifications (user_id, kind, title, body, ref) select uid, k, t, b, r where uid is not null and uid is distinct from auth.uid();
$$;
create or replace function public.notify_member(mid text, k text, t text, b text, r text) returns void
language sql security definer set search_path = public as $$
  select public.notify_user((select user_id from public.members where id = mid), k, t, b, r);
$$;
create or replace function public.notify_trainers(mid text, k text, t text, b text, r text) returns void
language sql security definer set search_path = public as $$
  select public.notify_user(trainer_id, k, t, b, r) from public.member_trainers where member_id = mid;
$$;
create or replace function public.tname(tid uuid) returns text
language sql stable security definer set search_path = public as $$
  select coalesce(nullif(p.tprofile->>'nickname', ''), nullif(p.display_name, ''), '강사') from public.profiles p where p.id = tid;
$$;
create or replace function public.mname(mid text) returns text
language sql stable security definer set search_path = public as $$
  select coalesce(nullif(name, ''), '회원') from public.members where id = mid;
$$;
create or replace function public.kst(t timestamptz) returns text
language sql immutable as $$ select to_char(t at time zone 'Asia/Seoul', 'MM.DD HH24:MI'); $$;

-- 일정이 생기거나 바뀌면 회원에게 알림 (요청 승인으로 생긴 일정은 위에서 따로 알림)
create or replace function public.schedule_notify() returns trigger
language plpgsql security definer set search_path = public as $$
declare k text;
begin
  if coalesce(current_setting('app.admin', true), '') = '1' then return coalesce(new, old); end if;
  if tg_op = 'INSERT' then
    if coalesce(current_setting('app.bulk', true), '') = '1' then return new; end if;
    k := case when new.kind = 'bonus' then '보강' else '수업' end;
    perform public.notify_member(new.member_id, 'schedule', '새 ' || k || ' 일정', public.tname(new.trainer_id) || ' 강사 · ' || public.kst(new.starts_at), new.id);
  elsif tg_op = 'UPDATE' then
    if new.status = 'canceled' and old.status <> 'canceled' then
      perform public.notify_member(new.member_id, 'schedule', '일정 취소', public.kst(new.starts_at) || ' 일정이 취소됐어요.', new.id);
    elsif new.starts_at <> old.starts_at or new.minutes <> old.minutes then
      perform public.notify_member(new.member_id, 'schedule', '일정 변경', public.kst(old.starts_at) || ' → ' || public.kst(new.starts_at), new.id);
    end if;
  elsif tg_op = 'DELETE' and old.starts_at > now() and old.status = 'planned' then
    perform public.notify_member(old.member_id, 'schedule', '일정 취소', public.kst(old.starts_at) || ' 일정이 취소됐어요.', old.id);
  end if;
  return coalesce(new, old);
end $$;
drop trigger if exists schedules_notify on public.schedules;
create trigger schedules_notify after insert or update or delete on public.schedules for each row execute function public.schedule_notify();

-- 여러 날짜를 한꺼번에 잡기: 한 번에 저장하고 알림은 한 개만
create or replace function public.bulk_schedule(rows jsonb) returns int
language plpgsql security definer set search_path = public as $$
declare x jsonb; n int := 0; mid text;
begin
  if not public.is_active_trainer() then raise exception 'not_allowed'; end if;
  perform set_config('app.bulk', '1', true);
  for x in select * from jsonb_array_elements(rows) loop
    mid := x->>'member_id';
    if not (public.is_linked_trainer(mid) or public.is_master()) then raise exception 'not_allowed'; end if;
    insert into public.schedules (id, trainer_id, member_id, kind, starts_at, minutes, note)
      values (x->>'id', auth.uid(), mid, coalesce(x->>'kind', 'lesson'), (x->>'starts_at')::timestamptz, coalesce((x->>'minutes')::int, 50), coalesce(x->>'note', ''));
    n := n + 1;
  end loop;
  perform set_config('app.bulk', '', true);
  if n > 0 then perform public.notify_member(mid, 'schedule', '새 일정 ' || n || '개', public.tname(auth.uid()) || ' 강사가 일정을 한꺼번에 잡았어요.', null); end if;
  return n;
end $$;

create or replace function public.request_notify() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.notify_user(new.trainer_id, 'request',
    case when new.kind = 'book' then '수업 일정 요청' else '취소 요청' end,
    public.mname(new.member_id) || ' 회원 · ' || case when new.kind = 'book' then public.kst(new.want_at)
      else public.kst((select starts_at from public.schedules where id = new.schedule_id)) end
      || case when new.reason <> '' then ' · ' || new.reason else '' end, new.id::text);
  return new;
end $$;
drop trigger if exists requests_notify on public.requests;
create trigger requests_notify after insert on public.requests for each row execute function public.request_notify();
create or replace function public.request_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.created_by := auth.uid(); new.created_at := now(); new.status := 'pending'; new.decided_at := null;
  if new.kind = 'cancel' then
    select s.trainer_id, s.member_id into new.trainer_id, new.member_id from public.schedules s where s.id = new.schedule_id and s.status = 'planned' and s.starts_at > now();
    if new.trainer_id is null then raise exception 'not_allowed'; end if;
  elsif new.want_at is null then raise exception 'need_time';
  end if;
  return new;
end $$;
drop trigger if exists requests_stamp on public.requests;
create trigger requests_stamp before insert on public.requests for each row execute function public.request_stamp();

create or replace function public.assignment_notify() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.self then return new; end if;  -- 자율학습은 만들 때 알림 없음
  perform public.notify_member(new.member_id, 'assignment', '새 과제', public.tname(new.trainer_id) || ' 강사 · 기한 ' || to_char(new.due_on, 'MM.DD'), new.id);
  return new;
end $$;
drop trigger if exists assignments_notify on public.assignments;
create trigger assignments_notify after insert on public.assignments for each row execute function public.assignment_notify();

create or replace function public.read_notifications(upto bigint default null) returns void
language sql security definer set search_path = public as $$
  update public.notifications set read = true where user_id = auth.uid() and not read and (upto is null or id <= upto);
$$;

-- 알림을 하나씩(또는 고른 종류만) 읽음으로. 내 알림만 바뀜
create or replace function public.read_notes(ids bigint[]) returns void
language sql security definer set search_path = public as $$
  update public.notifications set read = true where user_id = auth.uid() and not read and id = any(ids);
$$;

-- 마스터: 구독 만료일·강사 등급 지정 (결제 연동 전 임시). p_plan이 null이면 등급은 그대로
drop function if exists public.set_subscription(uuid, date);
create or replace function public.set_subscription(uid uuid, until date, p_plan text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_master() then raise exception 'master_only'; end if;
  update public.profiles set sub_until = until, plan = coalesce(p_plan, plan) where id = uid;
end $$;

-- 강사 등급별 회원 수 한도 (null = 무제한)
create or replace function public.plan_limit(p text) returns int
language sql immutable as $$
  select case p when 'basic' then 15 when 'standard' then 30 when 'pro' then null else 0 end;
$$;
-- 강사가 회원을 새로 등록할 때 등급 한도 확인: 강사 회원 목록 전체(코드 입력 전 대기 포함). 마스터는 제한 없음
drop trigger if exists members_limit on public.members;
create or replace function public.member_limit_check() returns trigger
language plpgsql security definer set search_path = public as $$
declare pr public.profiles; lim int;
begin
  if new.trainer_id is null or new.user_id is not null then return new; end if;
  select * into pr from public.profiles where id = new.trainer_id;
  if pr.is_master then return new; end if;
  lim := public.plan_limit(pr.plan);
  if lim is not null and (select count(*) from public.member_trainers t where t.trainer_id = new.trainer_id) >= lim then
    raise exception 'member_limit';
  end if;
  return new;
end $$;
create trigger members_limit before insert on public.members for each row execute function public.member_limit_check();

-- 예전 회원 구독료 면제·구독 회원 전용 코드 규칙 정리 (2026-11-26 회원 무료로 바뀜)
drop function if exists public.member_fee_waived(uuid);
drop function if exists public.fee_status(uuid);
drop function if exists public.trainer_slots(uuid);
drop function if exists public.member_lock_check(text);
alter table public.members drop column if exists sub_only;

-- 구독 신청 (결제 연동 전): 마스터들에게 알림. 하루 한 번만
drop function if exists public.request_subscription();
create or replace function public.request_subscription(p_plan text default null) returns text
language plpgsql security definer set search_path = public as $$
declare me public.profiles; pname text := case p_plan when 'basic' then '베이직' when 'standard' then '스탠다드' when 'pro' then '프로' else null end;
begin
  select * into me from public.profiles where id = auth.uid();
  if me.id is null then raise exception 'not_signed_in'; end if;
  if exists (select 1 from public.notifications n where n.kind = 'subreq' and n.ref = me.id::text and n.created_at > now() - interval '1 day' and n.body like '%' || coalesce(pname, '') || '%') then return 'already'; end if;
  insert into public.notifications (user_id, kind, title, body, ref)
    select p.id, 'subreq', '구독 신청', coalesce(nullif(me.display_name, ''), '이름 없음') || ' ' || case when me.role = 'trainer' then '강사' else '회원' end || '가 ' || coalesce(pname || ' 등급 ', '') || '구독을 신청했어요.', me.id::text
    from public.profiles p where p.is_master and p.id <> me.id;
  return 'sent';
end $$;

-- ───────── 10. 접근 규칙 (Row Level Security) ─────────
grant usage on schema public to anon, authenticated;
grant select, insert, update, delete on all tables in schema public to authenticated;
grant usage, select on all sequences in schema public to authenticated;
revoke all on all tables in schema public from anon;

alter table public.profiles enable row level security;
drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated using (public.is_master() or public.connected(auth.uid(), id));
drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles for update to authenticated using (id = auth.uid() or public.is_master()) with check (id = auth.uid() or public.is_master());

alter table public.members enable row level security;
drop policy if exists members_select on public.members;
-- (user_id is null and trainer_id = 나): 방금 등록한 회원을 insert … returning으로 바로 받기 위해 (연결 행은 등록 직후 트리거가 만듦)
create policy members_select on public.members for select to authenticated using (user_id = auth.uid() or (user_id is null and trainer_id = auth.uid()) or public.can_access_member(id));
drop policy if exists members_insert on public.members;
create policy members_insert on public.members for insert to authenticated with check (
  (user_id = auth.uid() and trainer_id is null and not exists (select 1 from public.members m where m.user_id = auth.uid()))
  or (user_id is null and trainer_id = auth.uid() and public.is_active_trainer()));
drop policy if exists members_update on public.members;
create policy members_update on public.members for update to authenticated using (public.can_access_member(id)) with check (public.can_access_member(id));
drop policy if exists members_delete on public.members;
create policy members_delete on public.members for delete to authenticated using (
  public.is_master()
  or (user_id = auth.uid() and not exists (select 1 from public.member_trainers t where t.member_id = members.id))
  or (user_id is null and public.is_linked_trainer(id) and not exists (select 1 from public.member_trainers t where t.member_id = members.id and t.trainer_id <> auth.uid())));

alter table public.member_trainers enable row level security;
drop policy if exists member_trainers_select on public.member_trainers;
create policy member_trainers_select on public.member_trainers for select to authenticated using (public.can_access_member(member_id));
alter table public.member_aliases enable row level security;
drop policy if exists member_aliases_select on public.member_aliases;
create policy member_aliases_select on public.member_aliases for select to authenticated using (public.can_access_member(member_id));

alter table public.measurements enable row level security;
alter table public.sessions enable row level security;
do $$ declare t text; begin
  foreach t in array array['measurements', 'sessions'] loop
    execute format('drop policy if exists %1$s_select on public.%1$s', t);
    execute format('create policy %1$s_select on public.%1$s for select to authenticated using (public.can_access_member(member_id))', t);
    execute format('drop policy if exists %1$s_insert on public.%1$s', t);
    execute format('create policy %1$s_insert on public.%1$s for insert to authenticated with check (public.can_access_member(member_id))', t);
    execute format('drop policy if exists %1$s_update on public.%1$s', t);
    execute format('create policy %1$s_update on public.%1$s for update to authenticated using (public.can_edit_record(member_id, created_by, created_at)) with check (public.can_access_member(member_id))', t);
    execute format('drop policy if exists %1$s_delete on public.%1$s', t);
    execute format('create policy %1$s_delete on public.%1$s for delete to authenticated using (public.can_edit_record(member_id, created_by, created_at))', t);
  end loop;
end $$;

alter table public.meals enable row level security;
drop policy if exists meals_select on public.meals;
create policy meals_select on public.meals for select to authenticated using (public.can_access_member(member_id));
drop policy if exists meals_insert on public.meals;
create policy meals_insert on public.meals for insert to authenticated with check (public.is_member_owner(member_id));
drop policy if exists meals_update on public.meals;
create policy meals_update on public.meals for update to authenticated using (public.is_member_owner(member_id)) with check (public.is_member_owner(member_id));
drop policy if exists meals_delete on public.meals;
create policy meals_delete on public.meals for delete to authenticated using (public.is_member_owner(member_id));

alter table public.exercises enable row level security;
drop policy if exists exercises_select on public.exercises;
create policy exercises_select on public.exercises for select to authenticated using (created_by is null or public.is_master() or public.connected(auth.uid(), created_by));
drop policy if exists exercises_insert on public.exercises;
create policy exercises_insert on public.exercises for insert to authenticated with check (true);
drop policy if exists exercises_update on public.exercises;
create policy exercises_update on public.exercises for update to authenticated using (created_by = auth.uid() or public.is_master()) with check (true);
drop policy if exists exercises_delete on public.exercises;
create policy exercises_delete on public.exercises for delete to authenticated using (created_by = auth.uid() or public.is_master());

-- 패키지·일정·과제: 연결된 회원 것만 강사가 만들고 고침, 회원은 보기만
alter table public.packages enable row level security;
alter table public.schedules enable row level security;
alter table public.assignments enable row level security;
do $$ declare t text; begin
  foreach t in array array['packages', 'schedules', 'assignments'] loop
    execute format('drop policy if exists %1$s_select on public.%1$s', t);
    execute format('create policy %1$s_select on public.%1$s for select to authenticated using (public.can_access_member(member_id))', t);
    execute format('drop policy if exists %1$s_insert on public.%1$s', t);
    execute format('create policy %1$s_insert on public.%1$s for insert to authenticated with check (public.is_master() or (public.is_active_trainer() and public.is_linked_trainer(member_id)))', t);
    execute format('drop policy if exists %1$s_update on public.%1$s', t);
    execute format('create policy %1$s_update on public.%1$s for update to authenticated using (public.is_master() or (trainer_id = auth.uid() and public.is_active_trainer() and public.is_linked_trainer(member_id))) with check (public.is_master() or public.is_linked_trainer(member_id))', t);
    execute format('drop policy if exists %1$s_delete on public.%1$s', t);
    execute format('create policy %1$s_delete on public.%1$s for delete to authenticated using (public.is_master() or (trainer_id = auth.uid() and public.is_linked_trainer(member_id)))', t);
  end loop;
end $$;
-- 자율학습: 회원 본인은 자기 자율학습만 만들기·고치기(제출 전)·지우기. 강사는 회원 자율학습을 보기만(고치기·지우기 불가)
drop policy if exists assignments_self_insert on public.assignments;
create policy assignments_self_insert on public.assignments for insert to authenticated with check (self and public.is_member_owner(member_id));
drop policy if exists assignments_self_update on public.assignments;
create policy assignments_self_update on public.assignments for update to authenticated using (self and done_at is null and public.is_member_owner(member_id)) with check (self and public.is_member_owner(member_id));
drop policy if exists assignments_self_delete on public.assignments;
create policy assignments_self_delete on public.assignments for delete to authenticated using (self and public.is_member_owner(member_id));
drop policy if exists assignments_update on public.assignments;
create policy assignments_update on public.assignments for update to authenticated using (public.is_master() or (not self and trainer_id = auth.uid() and public.is_active_trainer() and public.is_linked_trainer(member_id))) with check (public.is_master() or public.is_linked_trainer(member_id));
drop policy if exists assignments_delete on public.assignments;
create policy assignments_delete on public.assignments for delete to authenticated using (public.is_master() or (not self and trainer_id = auth.uid() and public.is_linked_trainer(member_id)));

alter table public.requests enable row level security;
drop policy if exists requests_select on public.requests;
create policy requests_select on public.requests for select to authenticated using (public.is_master() or trainer_id = auth.uid() or public.is_member_owner(member_id));
drop policy if exists requests_insert on public.requests;
create policy requests_insert on public.requests for insert to authenticated with check (
  public.is_member_owner(member_id) and exists (select 1 from public.member_trainers t where t.member_id = requests.member_id and t.trainer_id = requests.trainer_id));
drop policy if exists requests_update on public.requests;
drop policy if exists requests_delete on public.requests;
create policy requests_delete on public.requests for delete to authenticated using (status = 'pending' and public.is_member_owner(member_id));

alter table public.notifications enable row level security;
drop policy if exists notifications_select on public.notifications;
create policy notifications_select on public.notifications for select to authenticated using (user_id = auth.uid());
drop policy if exists notifications_delete on public.notifications;
create policy notifications_delete on public.notifications for delete to authenticated using (user_id = auth.uid());

-- 함수 실행 권한: 로그인한 사람만
do $$ declare f text; begin
  foreach f in array array['claim_member(text)', 'unlink_trainer(text, uuid)', 'set_fav_exercises(text[])', 'decide_request(uuid, boolean, timestamptz, integer)',
    'submit_assignment(text, jsonb, text)', 'bulk_schedule(jsonb)', 'read_notifications(bigint)', 'read_notes(bigint[])', 'set_subscription(uuid, date, text)', 'request_subscription(text)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
  foreach f in array array['notify_user(uuid, text, text, text, text)', 'notify_member(text, text, text, text, text)', 'notify_trainers(text, text, text, text, text)'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
  end loop;
end $$;

-- ───────── 11. 사진·영상 저장소 ─────────
-- 경로: <회원 id>/<파일> (운동 기록·과제 인증 사진), lib/<운동 id>/<파일> (운동 시범). 파일 하나 최대 50MB
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('session-media', 'session-media', false, 52428800, array['image/*', 'video/*'])
on conflict (id) do nothing;
drop policy if exists session_media_select on storage.objects;
create policy session_media_select on storage.objects for select to authenticated
  using (bucket_id = 'session-media' and ((storage.foldername(name))[1] = 'lib' or public.can_access_member((storage.foldername(name))[1])));
drop policy if exists session_media_insert on storage.objects;
create policy session_media_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'session-media' and ((storage.foldername(name))[1] = 'lib' or public.can_access_member((storage.foldername(name))[1])));
drop policy if exists session_media_delete on storage.objects;
create policy session_media_delete on storage.objects for delete to authenticated
  using (bucket_id = 'session-media' and (((storage.foldername(name))[1] = 'lib' and (public.is_master() or not exists (
    select 1 from public.exercises e where e.id = (storage.foldername(name))[2] and e.created_by is distinct from auth.uid())))
    or ((storage.foldername(name))[1] <> 'lib' and public.can_access_member((storage.foldername(name))[1]))));

-- ───────── 12. 강사 구독 결제 (토스페이먼츠 자동결제, 2026-11-29) ─────────
-- 흐름: 강사가 카드 등록 → Edge Function(billing)이 빌링키 발급·첫 결제 → 매일 09시(KST) 정기 결제.
-- 결제·만료일·등급 변경은 서버 함수만 할 수 있고(service_role 전용), 앱은 상태를 읽기만 해요.
-- 주기: 결제일부터 한 달(예: 11.29 ~ 12.28), 다음 결제는 12.29 아침. profiles.sub_until은 결제일 당일까지 열어 두려고 paid_until + 1.
-- 결제 실패: 3일 동안 하루 한 번 다시 시도(sub_until을 하루씩 연장), 세 번 다 실패하면 기존 잠금(is_active_trainer)으로 막힘.
create table if not exists public.subscriptions (
  trainer_id uuid primary key references public.profiles(id) on delete cascade,
  customer_key text not null unique default ('cg_' || replace(gen_random_uuid()::text, '-', '')),  -- 토스 고객 키 (추측 불가 값)
  card text,                                  -- 화면 표시용: "신한 · 123*"
  auto_renew boolean not null default false,  -- 자동 결제 켜짐
  next_plan text check (next_plan in ('basic', 'standard', 'pro')),  -- 다음 결제일부터 바뀔 등급 (내리기)
  period_start date, paid_until date,         -- 지금 결제된 기간
  fail_count int not null default 0, last_error text,
  updated_at timestamptz not null default now()
);
create table if not exists public.billing_keys (   -- 빌링키: 앱에서는 절대 못 읽음
  trainer_id uuid primary key references public.profiles(id) on delete cascade,
  billing_key text not null,
  created_at timestamptz not null default now()
);
create table if not exists public.payments (
  id bigserial primary key,
  trainer_id uuid not null references public.profiles(id) on delete cascade,
  order_id text not null unique,
  kind text not null check (kind in ('first', 'renew', 'upgrade')),
  plan text not null, amount int not null,
  period_start date, period_end date,
  status text not null default 'pending' check (status in ('pending', 'done', 'failed', 'canceled')),
  payment_key text, receipt_url text, message text,
  created_at timestamptz not null default now(), done_at timestamptz
);
create index if not exists payments_trainer_idx on public.payments(trainer_id, id desc);
-- 같은 기간을 두 번 결제하지 않게 (동시에 두 번 눌러도)
create unique index if not exists payments_once on public.payments(trainer_id, period_start) where kind in ('first', 'renew') and status in ('pending', 'done');
create table if not exists public.billing_secrets (k text primary key, v text not null);  -- 정기 결제 호출 확인용 키
insert into public.billing_secrets (k, v) values ('cron_key', encode(gen_random_bytes(24), 'hex')) on conflict (k) do nothing;

alter table public.subscriptions enable row level security;
alter table public.billing_keys enable row level security;
alter table public.payments enable row level security;
alter table public.billing_secrets enable row level security;
drop policy if exists subscriptions_select on public.subscriptions;
create policy subscriptions_select on public.subscriptions for select to authenticated using (trainer_id = auth.uid() or public.is_master());
drop policy if exists payments_select on public.payments;
create policy payments_select on public.payments for select to authenticated using (trainer_id = auth.uid() or public.is_master());
revoke all on public.billing_keys, public.billing_secrets from anon, authenticated;
revoke insert, update, delete on public.subscriptions, public.payments from anon, authenticated;

create or replace function public.kst_today() returns date language sql stable as $$ select (now() at time zone 'Asia/Seoul')::date $$;
create or replace function public.plan_price(p text) returns int language sql immutable as $$
  select case p when 'basic' then 4500 when 'standard' then 7500 when 'pro' then 11900 end;
$$;
create or replace function public.plan_name(p text) returns text language sql immutable as $$
  select case p when 'basic' then '베이직' when 'standard' then '스탠다드' when 'pro' then '프로' else '' end;
$$;
-- 한 달 기간의 마지막 날 (11.29 시작 → 12.28)
create or replace function public.period_end_of(s date) returns date language sql immutable as $$ select ((s + interval '1 month')::date - 1) $$;

-- 강사: 토스 고객 키 (처음 부르면 만들어짐)
create or replace function public.billing_customer() returns text
language plpgsql security definer set search_path = public as $$
declare me public.profiles; k text;
begin
  select * into me from public.profiles where id = auth.uid();
  if me.id is null or me.role <> 'trainer' or me.is_master then raise exception 'not_billable'; end if;
  insert into public.subscriptions (trainer_id) values (me.id) on conflict (trainer_id) do nothing;
  select customer_key into k from public.subscriptions where trainer_id = me.id;
  return k;
end $$;

-- 등급 올리기 차액: (새 요금 - 지금 요금) × 남은 날 / 기간 날수, 10원 단위 버림, 100원 미만이면 0(바로 바꿔 줌)
create or replace function public.billing_upgrade_amount(uid uuid, p text) returns int
language plpgsql stable security definer set search_path = public as $$
declare pr public.profiles; s public.subscriptions; amt int;
begin
  select * into pr from public.profiles where id = uid;
  select * into s from public.subscriptions where trainer_id = uid;
  if s.paid_until is null or s.paid_until < public.kst_today() or s.period_start is null then raise exception 'not_paid'; end if;
  if public.plan_price(p) is null or public.plan_price(p) <= coalesce(public.plan_price(pr.plan), 0) then raise exception 'not_upgrade'; end if;
  amt := floor((public.plan_price(p) - coalesce(public.plan_price(pr.plan), 0))::numeric * (s.paid_until - public.kst_today() + 1) / (s.paid_until - s.period_start + 1) / 10) * 10;
  return case when amt < 100 then 0 else amt end;
end $$;
create or replace function public.billing_quote(p_plan text) returns int
language sql stable security definer set search_path = public as $$ select public.billing_upgrade_amount(auth.uid(), p_plan) $$;

-- 강사: 자동 결제 끄기(해지) · 다시 켜기. 해지해도 결제된 기간 끝까지 사용
create or replace function public.billing_set_auto(p_on boolean) returns void
language plpgsql security definer set search_path = public as $$
declare s public.subscriptions;
begin
  select * into s from public.subscriptions where trainer_id = auth.uid();
  if s.trainer_id is null then raise exception 'no_card'; end if;
  if p_on and not exists (select 1 from public.billing_keys where trainer_id = s.trainer_id) then raise exception 'no_card'; end if;
  if p_on and (s.paid_until is null or s.paid_until < public.kst_today()) then raise exception 'not_paid'; end if;
  update public.subscriptions set auto_renew = p_on, next_plan = case when p_on then next_plan else null end, updated_at = now() where trainer_id = s.trainer_id;
  if s.paid_until is not null and s.fail_count = 0 then
    perform set_config('app.admin', '1', true);
    update public.profiles set sub_until = s.paid_until + case when p_on then 1 else 0 end where id = s.trainer_id and sub_until >= s.paid_until;
  end if;
end $$;

-- 강사: 등급 내리기 예약 (다음 결제일부터). 지금 등급을 고르면 예약 취소
create or replace function public.billing_set_next_plan(p_plan text) returns void
language plpgsql security definer set search_path = public as $$
declare pr public.profiles; s public.subscriptions;
begin
  select * into pr from public.profiles where id = auth.uid();
  select * into s from public.subscriptions where trainer_id = auth.uid();
  if s.paid_until is null or s.paid_until < public.kst_today() or not s.auto_renew then raise exception 'not_paid'; end if;
  if public.plan_price(p_plan) is null then raise exception 'bad_plan'; end if;
  if public.plan_price(p_plan) > coalesce(public.plan_price(pr.plan), 0) then raise exception 'use_upgrade'; end if;
  update public.subscriptions set next_plan = case when p_plan = pr.plan then null else p_plan end, updated_at = now() where trainer_id = s.trainer_id;
end $$;

-- ↓ 여기부터는 Edge Function(service_role)만 부름
create or replace function public.billing_cron_ok(k text) returns boolean
language sql stable security definer set search_path = public as $$ select exists (select 1 from public.billing_secrets where billing_secrets.k = 'cron_key' and v = billing_cron_ok.k) $$;

create or replace function public.billing_save_key(uid uuid, ckey text, bkey text, p_card text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.subscriptions where trainer_id = uid and customer_key = ckey) then raise exception 'customer_mismatch'; end if;
  insert into public.billing_keys (trainer_id, billing_key) values (uid, bkey)
    on conflict (trainer_id) do update set billing_key = excluded.billing_key, created_at = now();
  update public.subscriptions set card = p_card, updated_at = now() where trainer_id = uid;
end $$;

-- 결제 주문 만들기. kind: auto(카드 등록 직후·다시 구독: 첫 결제 또는 밀린 결제) / first / renew / upgrade
-- 결과: {none} 결제할 것 없음, {free} 바로 바뀜, 또는 주문 {order_id, amount, order_name, customer_key, billing_key}
create or replace function public.billing_start(uid uuid, kind text, p_plan text default null) returns json
language plpgsql security definer set search_path = public as $$
declare pr public.profiles; s public.subscriptions; bk text; k text := kind; p text; ps date; pe date; amt int; oid text; today date := public.kst_today();
begin
  select * into pr from public.profiles where id = uid;
  if pr.id is null or pr.role <> 'trainer' or pr.is_master then raise exception 'not_billable'; end if;
  select * into s from public.subscriptions where trainer_id = uid;
  select billing_key into bk from public.billing_keys where trainer_id = uid;
  if bk is null then raise exception 'no_card'; end if;
  -- 오래 걸린 주문(10분 넘게 확인 안 됨)은 Edge Function이 토스에 물어본 뒤 정리
  if k = 'auto' then
    if s.paid_until is not null and s.paid_until >= today and s.fail_count = 0 then return json_build_object('none', true); end if;
    k := case when s.paid_until is not null and s.auto_renew and s.fail_count between 1 and 2 and s.paid_until >= today - 3 then 'renew' else 'first' end;
  end if;
  if k = 'first' then
    p := coalesce(p_plan, pr.plan, 'standard');
    if s.paid_until is not null and s.paid_until >= today and s.fail_count = 0 then raise exception 'already_paid'; end if;
    ps := today; pe := public.period_end_of(today); amt := public.plan_price(p);
  elsif k = 'renew' then
    p := coalesce(s.next_plan, pr.plan, 'standard');
    if s.paid_until is null or s.paid_until >= today then raise exception 'not_due'; end if;
    ps := s.paid_until + 1; pe := public.period_end_of(ps); amt := public.plan_price(p);
  elsif k = 'upgrade' then
    p := p_plan; amt := public.billing_upgrade_amount(uid, p); ps := today; pe := s.paid_until;
    if amt = 0 then
      perform set_config('app.admin', '1', true);
      update public.profiles set plan = p where id = uid;
      update public.subscriptions set next_plan = null, updated_at = now() where trainer_id = uid;
      return json_build_object('free', true);
    end if;
  else raise exception 'bad_kind'; end if;
  if amt is null then raise exception 'bad_plan'; end if;
  oid := 'cg' || to_char(now() at time zone 'Asia/Seoul', 'YYMMDD') || '_' || substr(md5(gen_random_uuid()::text), 1, 18);
  begin
    insert into public.payments (trainer_id, order_id, kind, plan, amount, period_start, period_end) values (uid, oid, k, p, amt, ps, pe);
  exception when unique_violation then raise exception 'busy'; end;
  return json_build_object('order_id', oid, 'amount', amt, 'customer_key', s.customer_key, 'billing_key', bk, 'kind', k,
    'order_name', 'Crack GYM 강사 구독 · ' || public.plan_name(p) || case when k = 'upgrade' then ' 등급 올리기 차액' else ' 1개월' end);
end $$;

-- 결제 결과 반영 (같은 주문을 두 번 보내도 한 번만)
create or replace function public.billing_finish(p_order text, p_ok boolean, p_key text default null, p_receipt text default null, p_msg text default null) returns json
language plpgsql security definer set search_path = public as $$
declare o public.payments; s public.subscriptions; n int;
begin
  select * into o from public.payments where order_id = p_order for update;
  if o.id is null then raise exception 'no_order'; end if;
  if o.status <> 'pending' then return json_build_object('ok', o.status = 'done', 'again', true); end if;
  perform set_config('app.admin', '1', true);
  update public.payments set status = case when p_ok then 'done' else 'failed' end, payment_key = p_key, receipt_url = p_receipt, message = p_msg, done_at = now() where id = o.id;
  if p_ok then
    if o.kind in ('first', 'renew') then
      update public.subscriptions set period_start = o.period_start, paid_until = o.period_end, auto_renew = true, fail_count = 0, last_error = null,
        next_plan = null, updated_at = now() where trainer_id = o.trainer_id;
      update public.profiles set plan = o.plan, sub_until = greatest(coalesce(sub_until, o.period_end + 1), o.period_end + 1) where id = o.trainer_id;
      if o.kind = 'renew' then perform public.notify_user(o.trainer_id, 'billing', '구독 결제 완료', public.plan_name(o.plan) || ' 등급 ' || to_char(o.amount, 'FM999,999') || '원이 결제됐어요. ' || to_char(o.period_end, 'FMMM.FMDD') || '까지 이용해요.', o.order_id); end if;
    else
      update public.profiles set plan = o.plan where id = o.trainer_id;
      update public.subscriptions set next_plan = null, updated_at = now() where trainer_id = o.trainer_id;
    end if;
  elsif o.kind = 'renew' then
    update public.subscriptions set fail_count = fail_count + 1, last_error = p_msg, updated_at = now() where trainer_id = o.trainer_id returning * into s;
    n := least(s.fail_count, 2);
    update public.profiles set sub_until = greatest(coalesce(sub_until, s.paid_until), s.paid_until + 1 + n) where id = o.trainer_id;
    perform public.notify_user(o.trainer_id, 'billing', '구독 결제 실패',
      case when s.fail_count >= 3 then '결제가 세 번 안 돼서 구독이 멈췄어요. 사람 아이콘 › 내 구독에서 카드를 바꿔 주세요.'
        else '결제가 안 됐어요' || coalesce(' (' || p_msg || ')', '') || '. 내일 다시 시도해요. 사람 아이콘 › 내 구독에서 카드를 바꿀 수 있어요.' end, o.order_id);
  end if;
  return json_build_object('ok', p_ok);
end $$;

-- 오늘 정기 결제할 강사: 자동 결제 켜짐, 결제 기간 끝남, 실패 3번 미만, 오늘 이미 실패한 적 없음
create or replace function public.billing_due() returns setof uuid
language sql stable security definer set search_path = public as $$
  select s.trainer_id from public.subscriptions s join public.profiles p on p.id = s.trainer_id
  where s.auto_renew and s.paid_until < public.kst_today() and s.fail_count < 3 and not p.is_master and p.role = 'trainer'
    and exists (select 1 from public.billing_keys b where b.trainer_id = s.trainer_id)
    and not exists (select 1 from public.payments x where x.trainer_id = s.trainer_id and x.kind = 'renew' and x.status in ('failed', 'pending') and (x.created_at at time zone 'Asia/Seoul')::date = public.kst_today());
$$;
-- 확인이 안 된 채 10분 넘은 주문 (네트워크 끊김 등)
create or replace function public.billing_stale() returns setof text
language sql stable security definer set search_path = public as $$
  select order_id from public.payments where status = 'pending' and created_at < now() - interval '10 minutes';
$$;

-- 환불(청약철회): 첫 결제 후 7일 안, 회원을 한 명도 연결하지 않았으면 그 기간 결제(첫 결제 + 등급 올리기) 전액
create or replace function public.billing_refundable(uid uuid) returns setof public.payments
language plpgsql stable security definer set search_path = public as $$
declare f public.payments;
begin
  select * into f from public.payments where trainer_id = uid and kind = 'first' and status = 'done' order by id desc limit 1;
  if f.id is null or f.done_at < now() - interval '7 days' or f.period_end < public.kst_today()
    or exists (select 1 from public.payments x where x.trainer_id = uid and x.kind = 'renew' and x.status = 'done' and x.id > f.id)
    or exists (select 1 from public.member_trainers t where t.trainer_id = uid) then raise exception 'no_refund'; end if;
  return query select * from public.payments x where x.trainer_id = uid and x.status = 'done' and x.id >= f.id order by x.id;
end $$;
create or replace function public.refund_ok() returns boolean
language plpgsql stable security definer set search_path = public as $$
begin perform public.billing_refundable(auth.uid()); return true; exception when others then return false; end $$;
create or replace function public.billing_refunded(uid uuid, p_orders text[]) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform set_config('app.admin', '1', true);
  update public.payments set status = 'canceled', message = '7일 안 환불' where trainer_id = uid and order_id = any(p_orders) and status = 'done';
  update public.subscriptions set auto_renew = false, paid_until = public.kst_today() - 1, period_start = null, next_plan = null, fail_count = 0, updated_at = now() where trainer_id = uid;
  update public.profiles set sub_until = public.kst_today() - 1 where id = uid;
end $$;

-- 정기 결제 예약 (Supabase에서 한 번만): select public.billing_schedule('https://<프로젝트>.supabase.co/functions/v1/billing');
-- 매일 09:00 KST(00:00 UTC)에 Edge Function을 부름. pg_cron · pg_net 확장이 필요해요(Supabase 대시보드 › Database › Extensions).
create or replace function public.billing_schedule(fn_url text) returns text
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from pg_extension where extname = 'pg_cron') or not exists (select 1 from pg_extension where extname = 'pg_net') then
    raise exception 'pg_cron, pg_net 확장을 먼저 켜 주세요';
  end if;
  execute format($f$select cron.schedule('crackgym-billing', '0 0 * * *', %L)$f$,
    format($c$select net.http_post(url := %L, headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-key', (select v from public.billing_secrets where k = 'cron_key')), body := '{"action":"cron"}'::jsonb, timeout_milliseconds := 300000)$c$, fn_url));
  return 'ok';
end $$;

do $$ declare f text; begin
  foreach f in array array['billing_customer()', 'billing_quote(text)', 'billing_set_auto(boolean)', 'billing_set_next_plan(text)', 'refund_ok()'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
  foreach f in array array['billing_upgrade_amount(uuid, text)', 'billing_cron_ok(text)', 'billing_save_key(uuid, text, text, text)', 'billing_start(uuid, text, text)',
    'billing_finish(text, boolean, text, text, text)', 'billing_due()', 'billing_stale()', 'billing_refundable(uuid)', 'billing_refunded(uuid, text[])', 'billing_schedule(text)'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
    execute format('grant execute on function public.%s to service_role', f);
  end loop;
end $$;

-- ───────── 13. 마스터 지정 (한 번만, 직접 실행) ─────────
-- 앱에서 가입한 뒤 아래 줄의 이메일을 바꿔 SQL Editor에서 실행하세요.
--   update public.profiles set is_master = true, role = 'trainer' where id = (select id from auth.users where email = '내이메일@example.com');

-- ───────── 13. 강사 찾기 · 문의 채팅 · 상담 요청 (2026-11-30) ─────────
-- 강사 프로필(tprofile)에 regions(["서울 강남구", "경기"] = 시·도 전체), services(["diet", ...]), listed(찾기에 보이기) 추가.
-- 회원은 지역·서비스로 강사를 찾아 1:1 문의(채팅)를 열거나, 상담 요청서를 보내 조건이 맞는 강사들에게 한꺼번에 보냄.
-- 강사 등급별 1주(월~일, 한국 시간)에 받는 상담 요청서: 베이직 5 · 스탠다드 10 · 프로 무제한. 직접 문의는 세지 않음.

-- 등급별 주간 상담 요청 한도 (null = 무제한)
create or replace function public.consult_limit(p text) returns int
language sql immutable as $$
  select case p when 'basic' then 5 when 'standard' then 10 when 'pro' then null else 0 end;
$$;
-- 이번 주 월요일 0시 (한국 시간)
create or replace function public.kst_week_start() returns timestamptz
language sql stable as $$ select (date_trunc('week', now() at time zone 'Asia/Seoul')) at time zone 'Asia/Seoul'; $$;

-- ── 신고 · 차단 · 부적절한 말 막기 (2026-12-31, 애플 심사 1.2 이용자 간 대화 필수) ──
-- 차단: 서로 채팅·상담 요청·강사 찾기에서 만나지 않음(수업·일정 연결은 그대로). 신고: 마스터에게 알림, 마스터가 이용 제한 또는 넘어가기.
create table if not exists public.user_blocks (
  blocker uuid not null references public.profiles(id) on delete cascade,
  blocked uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker, blocked)
);
create table if not exists public.user_reports (
  id bigserial primary key,
  reporter uuid references public.profiles(id) on delete set null,
  target uuid not null references public.profiles(id) on delete cascade,
  kind text not null check (kind in ('chat', 'profile', 'consult')),
  reason text not null check (reason in ('abuse', 'sexual', 'spam', 'fraud', 'etc')),
  detail text not null default '' check (char_length(detail) <= 500),
  evidence text not null default '',   -- 신고할 때의 내용 복사(최근 메시지 20개, 강사 소개, 상담 요청서)
  status text not null default 'open' check (status in ('open', 'dismissed', 'banned')),
  created_at timestamptz not null default now(),
  decided_at timestamptz
);
create index if not exists user_reports_status_idx on public.user_reports(status, created_at desc);
create table if not exists public.user_bans (   -- 이용 제한: 채팅·상담 요청·강사 찾기를 못 씀(내 기록은 그대로)
  user_id uuid primary key references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.user_blocks enable row level security;
alter table public.user_reports enable row level security;
alter table public.user_bans enable row level security;
revoke all on public.user_blocks, public.user_reports, public.user_bans from anon, authenticated;   -- 아래 함수로만

create or replace function public.is_banned(uid uuid) returns boolean
language sql stable security definer set search_path = public as $$ select exists (select 1 from public.user_bans where user_id = uid); $$;
create or replace function public.blocked_between(a uuid, b uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.user_blocks where (blocker = a and blocked = b) or (blocker = b and blocked = a));
$$;
-- 심한 욕설·성적 권유만 막음. '다시 발목', '시발점', '해 보지'처럼 평범한 말은 걸리지 않게 좁게 잡음
create or replace function public.has_bad_words(t text) returns boolean
language sql immutable as $$
  select lower(coalesce(t, '')) ~ '((^|[^가-힣])시발(?![점역택])|씨발(?![목가바뒤등])|씨팔|ㅅㅂ|ㅆㅂ|좆|개새끼|(^|[^가-힣])병신|ㅂㅅ|씹새|쌍년|걸레년|니애미|느금마|조건만남|성매매|야동|섹파|(^|[^a-z])(fuck|bitch|cunt|nigger|whore)([^a-z]|$|ing|er))';
$$;

-- 찾기에 보이는 강사: 구독 중(마스터 포함) + 찾기에 보이기 켬
create or replace function public.listed_trainer(p public.profiles) returns boolean
language sql stable as $$
  select (p.role = 'trainer' or p.is_master) and (p.is_master or p.sub_until >= public.kst_today()) and coalesce((p.tprofile->>'listed')::boolean, false)
    and not public.is_banned(p.id);
$$;
-- 강사 활동 지역이 검색 지역에 맞는지. sido만 주면 그 시·도의 모든 구역, 강사가 시·도 전체("경기")를 고르면 그 안 모든 구역에 맞음
create or replace function public.region_match(regions jsonb, sido text, sigungu text) returns boolean
language sql immutable as $$
  select coalesce(sido, '') = '' or exists (select 1 from jsonb_array_elements_text(coalesce(regions, '[]'::jsonb)) r(v)
    where r.v = sido or (coalesce(sigungu, '') = '' and r.v like sido || ' %') or r.v = sido || ' ' || sigungu);
$$;
create or replace function public.service_match(services jsonb, want text[]) returns boolean
language sql immutable as $$
  select coalesce(cardinality(want), 0) = 0 or exists (select 1 from jsonb_array_elements_text(coalesce(services, '[]'::jsonb)) s(v) where s.v = any(want));
$$;

-- 강사 찾기: 공개해도 되는 프로필만 돌려줌 (실명·연락처·등급 없음)
drop function if exists public.find_trainers(text, text, text);
create or replace function public.find_trainers(sido text default null, sigungu text default null, service text default null)
returns table (id uuid, name text, nickname text, philosophy text, career text, certs text, regions jsonb, services jsonb)
language sql stable security definer set search_path = public as $$
  select p.id, public.tname(p.id), coalesce(p.tprofile->>'nickname', ''), coalesce(p.tprofile->>'philosophy', ''), coalesce(p.tprofile->>'career', ''), coalesce(p.tprofile->>'certs', ''),
    coalesce(p.tprofile->'regions', '[]'::jsonb), coalesce(p.tprofile->'services', '[]'::jsonb)
  from public.profiles p
  where auth.uid() is not null and p.id <> auth.uid() and public.listed_trainer(p) and not public.blocked_between(auth.uid(), p.id)
    and public.region_match(p.tprofile->'regions', sido, sigungu)
    and public.service_match(p.tprofile->'services', case when coalesce(service, '') = '' then null else array[service] end)
  order by public.tname(p.id), p.id
  limit 100;
$$;

-- 상담 요청서 (회원 1명 → 조건 맞는 강사 여럿)
create table if not exists public.consults (
  id uuid primary key default gen_random_uuid(),
  member_uid uuid not null references public.profiles(id) on delete cascade,
  sido text not null default '',
  sigungu text not null default '',
  services text[] not null default '{}',
  memo text not null default '' check (char_length(memo) <= 500),
  created_at timestamptz not null default now()
);
create table if not exists public.consult_targets (
  consult_id uuid not null references public.consults(id) on delete cascade,
  trainer_id uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'accepted', 'declined')),
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  primary key (consult_id, trainer_id)
);
create index if not exists consult_targets_trainer_idx on public.consult_targets(trainer_id, created_at desc);

-- 1:1 채팅방 (회원 계정 ↔ 강사, 한 쌍에 하나)
create table if not exists public.chat_rooms (
  id uuid primary key default gen_random_uuid(),
  trainer_id uuid not null references public.profiles(id) on delete cascade,
  member_uid uuid not null references public.profiles(id) on delete cascade,
  consult_id uuid references public.consults(id) on delete set null,
  created_at timestamptz not null default now(),
  last_at timestamptz not null default now(),
  trainer_read timestamptz not null default now(),
  member_read timestamptz not null default now(),
  unique (trainer_id, member_uid)
);
create table if not exists public.chat_messages (
  id bigserial primary key,
  room_id uuid not null references public.chat_rooms(id) on delete cascade,
  sender uuid references public.profiles(id) on delete set null,
  body text not null check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now()
);
create index if not exists chat_messages_room_idx on public.chat_messages(room_id, id);

create or replace function public.in_room(rid uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.chat_rooms r where r.id = rid and auth.uid() in (r.trainer_id, r.member_uid));
$$;
create or replace function public.pname(uid uuid) returns text
language sql stable security definer set search_path = public as $$
  select coalesce(nullif(p.display_name, ''), '회원') from public.profiles p where p.id = uid;
$$;

-- 회원이 강사에게 문의: 채팅방을 열고(이미 있으면 그 방) 방 id를 돌려줌
create or replace function public.open_chat(tid uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare me public.profiles; t public.profiles; rid uuid;
begin
  select * into me from public.profiles where id = auth.uid();
  if me.id is null then raise exception 'not_signed_in'; end if;
  if me.role <> 'member' or me.is_master then raise exception 'member_only'; end if;
  if public.is_banned(me.id) then raise exception 'chat_banned'; end if;
  if public.blocked_between(me.id, tid) then raise exception 'chat_blocked'; end if;
  select id into rid from public.chat_rooms where trainer_id = tid and member_uid = me.id;
  if rid is not null then return rid; end if;
  select * into t from public.profiles where id = tid;
  if t.id is null or not (public.listed_trainer(t) or exists (select 1 from public.member_trainers mt join public.members m on m.id = mt.member_id where mt.trainer_id = tid and m.user_id = me.id)) then
    raise exception 'trainer_not_found';
  end if;
  insert into public.chat_rooms (trainer_id, member_uid) values (tid, me.id) returning id into rid;
  return rid;
end $$;

-- 메시지 보내기 (상대가 아직 안 읽은 채팅 알림이 있으면 알림은 한 번만)
create or replace function public.send_chat(rid uuid, msg text) returns bigint
language plpgsql security definer set search_path = public as $$
declare r public.chat_rooms; other uuid; mid bigint; first boolean;
begin
  select * into r from public.chat_rooms where id = rid;
  if r.id is null or auth.uid() not in (r.trainer_id, r.member_uid) then raise exception 'not_in_room'; end if;
  msg := btrim(coalesce(msg, ''));
  if msg = '' then raise exception 'empty_message'; end if;
  if char_length(msg) > 1000 then msg := left(msg, 1000); end if;
  if public.is_banned(auth.uid()) then raise exception 'chat_banned'; end if;
  if public.blocked_between(r.trainer_id, r.member_uid) then raise exception 'chat_blocked'; end if;
  if public.has_bad_words(msg) then raise exception 'bad_words'; end if;
  first := not exists (select 1 from public.chat_messages where room_id = rid);
  insert into public.chat_messages (room_id, sender, body) values (rid, auth.uid(), msg) returning id into mid;
  if auth.uid() = r.trainer_id then
    update public.chat_rooms set last_at = now(), trainer_read = now() where id = rid; other := r.member_uid;
  else
    update public.chat_rooms set last_at = now(), member_read = now() where id = rid; other := r.trainer_id;
  end if;
  if not exists (select 1 from public.notifications n where n.user_id = other and n.kind = 'chat' and n.ref = rid::text and not n.read) then
    perform public.notify_user(other, 'chat', case when first and auth.uid() = r.member_uid then '새 문의' else '새 메시지' end,
      case when auth.uid() = r.trainer_id then public.tname(auth.uid()) || ' 강사: ' else public.pname(auth.uid()) || ' 회원: ' end || left(msg, 60), rid::text);
  end if;
  return mid;
end $$;

create or replace function public.read_chat(rid uuid) returns void
language sql security definer set search_path = public as $$
  update public.chat_rooms set trainer_read = case when trainer_id = auth.uid() then now() else trainer_read end,
    member_read = case when member_uid = auth.uid() then now() else member_read end
  where id = rid and auth.uid() in (trainer_id, member_uid);
  update public.notifications set read = true where user_id = auth.uid() and kind = 'chat' and ref = rid::text;
$$;

-- 내 채팅 목록: 상대 이름 · 마지막 메시지 · 안 읽은 수
drop function if exists public.my_chats();
create or replace function public.my_chats()
returns table (id uuid, trainer_id uuid, member_uid uuid, other_name text, last_body text, last_at timestamptz, unread int, from_consult boolean)
language sql stable security definer set search_path = public as $$
  select r.id, r.trainer_id, r.member_uid,
    case when r.trainer_id = auth.uid() then public.pname(r.member_uid) else public.tname(r.trainer_id) end,
    coalesce((select m.body from public.chat_messages m where m.room_id = r.id order by m.id desc limit 1), ''),
    r.last_at,
    (select count(*)::int from public.chat_messages m where m.room_id = r.id and m.sender is distinct from auth.uid()
      and m.created_at > case when r.trainer_id = auth.uid() then r.trainer_read else r.member_read end),
    r.consult_id is not null
  from public.chat_rooms r where auth.uid() in (r.trainer_id, r.member_uid)
    and (r.member_uid = auth.uid() or exists (select 1 from public.chat_messages m where m.room_id = r.id))   -- 강사에겐 첫 메시지가 온 방만
    and not exists (select 1 from public.user_blocks b where b.blocker = auth.uid() and b.blocked in (r.trainer_id, r.member_uid))   -- 내가 차단한 사람의 방은 숨김
  order by r.last_at desc;
$$;

-- 상담 요청 보내기: 회원은 하루 한 번. 지역·서비스가 맞고 이번 주 한도가 남은 강사에게만 감
drop function if exists public.send_consult(text, text, text[], text);
create or replace function public.send_consult(sido text, sigungu text, services text[], memo text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me public.profiles; cid uuid; matched int := 0; sent int := 0; t public.profiles; lim int;
begin
  select * into me from public.profiles where id = auth.uid();
  if me.id is null then raise exception 'not_signed_in'; end if;
  if me.role <> 'member' or me.is_master then raise exception 'member_only'; end if;
  if coalesce(sido, '') = '' then raise exception 'region_required'; end if;
  if public.is_banned(me.id) then raise exception 'chat_banned'; end if;
  if public.has_bad_words(memo) then raise exception 'bad_words'; end if;
  if exists (select 1 from public.consults c where c.member_uid = me.id and (c.created_at at time zone 'Asia/Seoul')::date = public.kst_today()) then
    raise exception 'consult_daily';
  end if;
  insert into public.consults (member_uid, sido, sigungu, services, memo)
    values (me.id, sido, coalesce(sigungu, ''), coalesce(services, '{}'), left(btrim(coalesce(memo, '')), 500)) returning id into cid;
  for t in select p.* from public.profiles p where p.id <> me.id and public.listed_trainer(p) and not public.blocked_between(me.id, p.id)
      and public.region_match(p.tprofile->'regions', sido, sigungu) and public.service_match(p.tprofile->'services', services)
      order by random() loop
    matched := matched + 1;
    lim := case when t.is_master then null else public.consult_limit(t.plan) end;
    if lim is not null and (select count(*) from public.consult_targets ct where ct.trainer_id = t.id and ct.created_at >= public.kst_week_start()) >= lim then continue; end if;
    insert into public.consult_targets (consult_id, trainer_id) values (cid, t.id);
    perform public.notify_user(t.id, 'consult', '새 상담 요청', coalesce(nullif(me.display_name, ''), '회원') || ' 회원 · ' || btrim(sido || ' ' || coalesce(sigungu, '')), cid::text);
    sent := sent + 1;
  end loop;
  if sent = 0 then delete from public.consults where id = cid; end if;   -- 아무에게도 안 갔으면 오늘 횟수에 안 셈
  return jsonb_build_object('sent', sent, 'matched', matched);
end $$;

-- 강사가 받은 상담 요청서 (이번 주 받은 수·한도 포함)
drop function if exists public.consult_inbox();
create or replace function public.consult_inbox()
returns table (consult_id uuid, member_uid uuid, member_name text, sido text, sigungu text, services text[], memo text, status text, created_at timestamptz, room_id uuid)
language sql stable security definer set search_path = public as $$
  select c.id, c.member_uid, public.pname(c.member_uid), c.sido, c.sigungu, c.services, c.memo, ct.status, ct.created_at,
    (select r.id from public.chat_rooms r where r.trainer_id = ct.trainer_id and r.member_uid = c.member_uid)
  from public.consult_targets ct join public.consults c on c.id = ct.consult_id
  where ct.trainer_id = auth.uid() and not public.blocked_between(auth.uid(), c.member_uid)
  order by ct.created_at desc limit 100;
$$;
create or replace function public.consult_quota() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('used', (select count(*) from public.consult_targets ct where ct.trainer_id = p.id and ct.created_at >= public.kst_week_start()),
    'limit', case when p.is_master then null else public.consult_limit(p.plan) end)
  from public.profiles p where p.id = auth.uid();
$$;
-- 회원이 보낸 상담 요청서 (보낸 강사 수 · 상담 시작한 강사 수)
drop function if exists public.my_consults();
create or replace function public.my_consults()
returns table (id uuid, sido text, sigungu text, services text[], memo text, created_at timestamptz, sent int, accepted int)
language sql stable security definer set search_path = public as $$
  select c.id, c.sido, c.sigungu, c.services, c.memo, c.created_at,
    (select count(*)::int from public.consult_targets ct where ct.consult_id = c.id),
    (select count(*)::int from public.consult_targets ct where ct.consult_id = c.id and ct.status = 'accepted')
  from public.consults c where c.member_uid = auth.uid() order by c.created_at desc limit 30;
$$;

-- 강사가 상담 요청서에 답함: 상담 시작이면 채팅방을 열고 요청 내용을 첫 메시지로
create or replace function public.decide_consult(cid uuid, ok boolean) returns uuid
language plpgsql security definer set search_path = public as $$
declare ct public.consult_targets; c public.consults; rid uuid; snames text;
begin
  select * into ct from public.consult_targets where consult_id = cid and trainer_id = auth.uid();
  if ct.consult_id is null then raise exception 'not_found'; end if;
  if not public.is_active_trainer() then raise exception 'trainer_inactive'; end if;
  select * into c from public.consults where id = cid;
  if not ok then
    update public.consult_targets set status = 'declined', decided_at = now() where consult_id = cid and trainer_id = auth.uid() and status = 'pending';
    return null;
  end if;
  if public.is_banned(auth.uid()) then raise exception 'chat_banned'; end if;
  if public.blocked_between(auth.uid(), c.member_uid) then raise exception 'chat_blocked'; end if;
  update public.consult_targets set status = 'accepted', decided_at = coalesce(decided_at, now()) where consult_id = cid and trainer_id = auth.uid();
  select id into rid from public.chat_rooms where trainer_id = auth.uid() and member_uid = c.member_uid;
  if rid is null then
    insert into public.chat_rooms (trainer_id, member_uid, consult_id) values (auth.uid(), c.member_uid, cid) returning id into rid;
    insert into public.chat_messages (room_id, sender, body) values (rid, c.member_uid,
      '[상담 요청] ' || btrim(c.sido || ' ' || c.sigungu) || case when cardinality(c.services) > 0 then ' · ' || array_length(c.services, 1) || '개 서비스' else '' end
      || case when c.memo <> '' then E'\n' || c.memo else '' end);
    perform public.notify_user(c.member_uid, 'chat', '상담 시작', public.tname(auth.uid()) || ' 강사가 상담 요청에 답했어요. 채팅으로 이야기해 보세요.', rid::text);
  end if;
  return rid;
end $$;

-- 차단 · 신고 함수
create or replace function public.block_user(uid uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  if uid = auth.uid() or not exists (select 1 from public.profiles where id = uid) then raise exception 'not_found'; end if;
  insert into public.user_blocks (blocker, blocked) values (auth.uid(), uid) on conflict do nothing;
  update public.notifications n set read = true where n.user_id = auth.uid() and n.kind = 'chat'
    and n.ref in (select r.id::text from public.chat_rooms r where auth.uid() in (r.trainer_id, r.member_uid) and uid in (r.trainer_id, r.member_uid));
end $$;
create or replace function public.unblock_user(uid uuid) returns void
language sql security definer set search_path = public as $$ delete from public.user_blocks where blocker = auth.uid() and blocked = uid; $$;
drop function if exists public.my_blocks();
create or replace function public.my_blocks() returns table (id uuid, name text, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select p.id, case when p.role = 'trainer' or p.is_master then public.tname(p.id) else public.pname(p.id) end, b.created_at
  from public.user_blocks b join public.profiles p on p.id = b.blocked where b.blocker = auth.uid() order by b.created_at desc;
$$;
-- 만난 적 있는 사람만 신고: 같은 채팅방, 찾기에 보이거나 나와 연결된 강사, 나에게 온 상담 요청서
create or replace function public.report_user(uid uuid, p_kind text, p_reason text, p_detail text default '') returns void
language plpgsql security definer set search_path = public as $$
declare ev text; t public.profiles; rid uuid; m uuid;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  select * into t from public.profiles where id = uid;
  if t.id is null or uid = auth.uid() then raise exception 'not_found'; end if;
  if (select count(*) from public.user_reports where reporter = auth.uid() and created_at > now() - interval '1 day') >= 20 then raise exception 'too many'; end if;
  if p_kind = 'chat' then
    select r.id into rid from public.chat_rooms r where auth.uid() in (r.trainer_id, r.member_uid) and uid in (r.trainer_id, r.member_uid);
    if rid is null then raise exception 'not_found'; end if;
    select string_agg(case when x.sender = uid then '상대' else '신고자' end || ': ' || x.body, E'\n' order by x.id) into ev
      from (select * from public.chat_messages where room_id = rid order by id desc limit 20) x;
  elsif p_kind = 'profile' then
    if not (public.listed_trainer(t) or exists (select 1 from public.member_trainers mt join public.members mm on mm.id = mt.member_id where mt.trainer_id = uid and mm.user_id = auth.uid())) then raise exception 'not_found'; end if;
    ev := concat_ws(E'\n', t.tprofile->>'nickname', t.tprofile->>'philosophy', t.tprofile->>'career', t.tprofile->>'certs');
  elsif p_kind = 'consult' then
    select c.memo into ev from public.consult_targets ct join public.consults c on c.id = ct.consult_id where ct.trainer_id = auth.uid() and c.member_uid = uid order by c.created_at desc limit 1;
    if not found then raise exception 'not_found'; end if;
  else raise exception 'bad_action'; end if;
  if exists (select 1 from public.user_reports where reporter = auth.uid() and target = uid and kind = p_kind and status = 'open') then raise exception 'already_reported'; end if;
  insert into public.user_reports (reporter, target, kind, reason, detail, evidence) values (auth.uid(), uid, p_kind, p_reason, left(btrim(coalesce(p_detail, '')), 500), coalesce(ev, ''));
  for m in select id from public.profiles where is_master loop perform public.notify_user(m, 'report', '새 신고', '이용자 신고가 들어왔어요. 마스터 탭에서 확인해 주세요.', null); end loop;
end $$;
drop function if exists public.reported_users();
create or replace function public.reported_users()
returns table (id bigint, target uuid, target_name text, target_role text, reporter_name text, kind text, reason text, detail text, evidence text, status text, banned boolean, created_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_master() then raise exception 'master_only'; end if;
  return query select r.id, r.target, public.pname(r.target), (select p.role from public.profiles p where p.id = r.target), coalesce(public.pname(r.reporter), '탈퇴한 이용자'), r.kind, r.reason, r.detail, r.evidence, r.status,
    public.is_banned(r.target), r.created_at from public.user_reports r where r.status = 'open' or public.is_banned(r.target) order by (r.status = 'open') desc, r.created_at desc limit 100;
end $$;
-- 마스터: ban = 채팅·강사 찾기 이용 제한, dismiss = 문제 없음, unban = 제한 풀기
create or replace function public.moderate_user(p_id bigint, act text) returns void
language plpgsql security definer set search_path = public as $$
declare t uuid;
begin
  if not public.is_master() then raise exception 'master_only'; end if;
  select target into t from public.user_reports where id = p_id;
  if t is null then raise exception 'not_found'; end if;
  if act = 'ban' then
    if (select is_master from public.profiles where id = t) then raise exception 'not_allowed'; end if;
    insert into public.user_bans (user_id) values (t) on conflict do nothing;
    update public.user_reports set status = 'banned', decided_at = now() where target = t and status = 'open';
    perform public.notify_user(t, 'etc', '이용 제한', '신고를 확인한 결과 채팅과 강사 찾기를 쓸 수 없게 됐어요. 문의: 홈 아래쪽 이메일', null);
  elsif act = 'dismiss' then update public.user_reports set status = 'dismissed', decided_at = now() where id = p_id and status = 'open';
  elsif act = 'unban' then
    delete from public.user_bans where user_id = t;
    update public.user_reports set status = 'dismissed', decided_at = now() where target = t and status = 'banned';
  else raise exception 'bad_action'; end if;
end $$;
-- 다른 사람에게 보이는 이름·강사 소개에도 부적절한 말을 막음 (바꿀 때만)
create or replace function public.profile_words() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if (new.display_name is distinct from old.display_name and public.has_bad_words(new.display_name))
    or (new.tprofile is distinct from old.tprofile and public.has_bad_words(concat_ws(E'\n', new.tprofile->>'nickname', new.tprofile->>'philosophy', new.tprofile->>'career', new.tprofile->>'certs'))) then
    raise exception 'bad_words';
  end if;
  return new;
end $$;
drop trigger if exists profiles_words on public.profiles;
create trigger profiles_words before update on public.profiles for each row execute function public.profile_words();

-- 접근 규칙: 채팅 메시지는 방 참여자만 읽음. 쓰기·방 만들기·요청서는 위 함수로만
grant select, insert, update, delete on public.consults, public.consult_targets, public.chat_rooms, public.chat_messages to authenticated;
grant usage, select on sequence public.chat_messages_id_seq to authenticated;
alter table public.consults enable row level security;
alter table public.consult_targets enable row level security;
alter table public.chat_rooms enable row level security;
alter table public.chat_messages enable row level security;
drop policy if exists consults_select on public.consults;
create policy consults_select on public.consults for select to authenticated using (member_uid = auth.uid());
drop policy if exists consult_targets_select on public.consult_targets;
create policy consult_targets_select on public.consult_targets for select to authenticated using (trainer_id = auth.uid());
drop policy if exists chat_rooms_select on public.chat_rooms;
create policy chat_rooms_select on public.chat_rooms for select to authenticated using (auth.uid() in (trainer_id, member_uid));
drop policy if exists chat_messages_select on public.chat_messages;
create policy chat_messages_select on public.chat_messages for select to authenticated using (public.in_room(room_id));
do $$ declare f text; begin
  foreach f in array array['find_trainers(text, text, text)', 'open_chat(uuid)', 'send_chat(uuid, text)', 'read_chat(uuid)', 'my_chats()',
    'send_consult(text, text, text[], text)', 'consult_inbox()', 'consult_quota()', 'my_consults()', 'decide_consult(uuid, boolean)',
    'block_user(uuid)', 'unblock_user(uuid)', 'my_blocks()', 'report_user(uuid, text, text, text)', 'reported_users()', 'moderate_user(bigint, text)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

do $$ declare f text; begin   -- 안에서만 쓰는 함수: 앱에서 직접 못 부름
  foreach f in array array['is_banned(uuid)', 'blocked_between(uuid, uuid)', 'profile_words()'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
  end loop;
end $$;

-- ───────── 14. 앱 안에서 계정 삭제 (2026-11-30, 애플·구글 스토어 필수) ─────────
-- 본인만, 마스터는 못 지움. 결제 기록은 전자상거래법에 따라 5년 보관하려고 계정과 떼어 payments_archive에 옮김(앱에서는 못 읽음).
-- 강사: 연결된 회원에게 알리고, 앞으로의 일정·대기 요청을 지우고, 계정 없는 회원 기록 중 다른 강사가 없는 것은 지움.
-- 회원: 연결된 강사가 없으면 내 기록을 모두 지우고, 있으면 계정 연결만 끊어 강사의 회원 기록으로 남김(강사에게 알림).
create table if not exists public.payments_archive (
  id bigint primary key, trainer_id uuid, email text, order_id text, kind text, plan text, amount int,
  period_start date, period_end date, status text, payment_key text, receipt_url text,
  created_at timestamptz, done_at timestamptz, archived_at timestamptz not null default now()
);
alter table public.payments_archive enable row level security;
revoke all on public.payments_archive from anon, authenticated;

create or replace function public.delete_my_account() returns void
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); me public.profiles; r record; nm text;
begin
  if uid is null then raise exception 'not_signed_in'; end if;
  select * into me from public.profiles where id = uid;
  if me.is_master then raise exception 'master_cannot_delete'; end if;
  perform set_config('app.admin', '1', true);
  insert into public.payments_archive (id, trainer_id, email, order_id, kind, plan, amount, period_start, period_end, status, payment_key, receipt_url, created_at, done_at)
    select p.id, p.trainer_id, (select email from auth.users where id = uid), p.order_id, p.kind, p.plan, p.amount, p.period_start, p.period_end, p.status, p.payment_key, p.receipt_url, p.created_at, p.done_at
    from public.payments p where p.trainer_id = uid on conflict (id) do nothing;
  -- 강사로서 연결된 회원 정리
  nm := public.tname(uid);
  for r in select t.member_id from public.member_trainers t where t.trainer_id = uid loop
    perform public.notify_member(r.member_id, 'unlink', '강사 연결 끊김', nm || ' 강사가 계정을 삭제해서 연결이 끊겼어요. 지금까지의 기록은 그대로 남아요.', r.member_id);
    delete from public.schedules where member_id = r.member_id and trainer_id = uid and starts_at > now();
    delete from public.requests where member_id = r.member_id and trainer_id = uid and status = 'pending';
  end loop;
  delete from public.member_trainers where trainer_id = uid;
  delete from public.members m where m.user_id is null and m.trainer_id = uid and not exists (select 1 from public.member_trainers t where t.member_id = m.id);
  -- 회원 본인 기록
  for r in select m.id from public.members m where m.user_id = uid loop
    if exists (select 1 from public.member_trainers t where t.member_id = r.id) then
      perform public.notify_trainers(r.id, 'unlink', '회원 계정 삭제', public.mname(r.id) || ' 회원이 앱 계정을 삭제했어요. 회원 기록은 강사님 목록에 그대로 남아요.', r.id);
      update public.members set user_id = null, updated_at = now() where id = r.id;
    else
      delete from public.members where id = r.id;
    end if;
  end loop;
  delete from auth.users where id = uid;   -- 프로필·알림·구독·채팅 등은 연결된 표에서 함께 지워짐
  perform set_config('app.admin', '', true);
end $$;
revoke all on function public.delete_my_account() from public, anon;
grant execute on function public.delete_my_account() to authenticated;

-- ───────── 15. 푸시 알림 (스토어 앱, 2026-11-30) ─────────
-- 앱이 Firebase 메시징 기기 토큰을 save_push_token()으로 저장 → 알림(notifications)이 생기면 트리거가 Edge Function(push)을 부름 → FCM으로 휴대폰에 보냄.
-- 켜기(Supabase에서 한 번만, pg_net 확장 필요): select public.push_setup('https://<프로젝트>.supabase.co/functions/v1/push');
-- 설정 전이나 pg_net이 없으면 아무것도 하지 않음(앱 안 알림은 그대로).
create table if not exists public.push_tokens (
  token text primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  platform text not null default '',
  updated_at timestamptz not null default now()
);
create index if not exists push_tokens_user_idx on public.push_tokens(user_id);
alter table public.push_tokens enable row level security;
revoke all on public.push_tokens from anon, authenticated;
create table if not exists public.push_config (k text primary key, v text not null);
alter table public.push_config enable row level security;
revoke all on public.push_config from anon, authenticated;
insert into public.push_config (k, v) values ('key', encode(gen_random_bytes(24), 'hex')) on conflict (k) do nothing;

-- 한 기기 토큰은 지금 로그인한 사람 한 명에게만
create or replace function public.save_push_token(tok text, plat text default '') returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  if coalesce(length(tok), 0) not between 20 and 4096 then raise exception 'bad_token'; end if;
  insert into public.push_tokens (token, user_id, platform, updated_at) values (tok, auth.uid(), left(coalesce(plat, ''), 16), now())
  on conflict (token) do update set user_id = excluded.user_id, platform = excluded.platform, updated_at = now();
end $$;
create or replace function public.drop_push_token(tok text) returns void
language sql security definer set search_path = public as $$
  delete from public.push_tokens where token = tok and user_id = auth.uid();
$$;
create or replace function public.push_setup(fn_url text) returns text
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from pg_extension where extname = 'pg_net') then raise exception 'pg_net 확장을 먼저 켜 주세요'; end if;
  insert into public.push_config (k, v) values ('url', fn_url) on conflict (k) do update set v = excluded.v;
  return 'ok';
end $$;
create or replace function public.push_key_ok(k text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.push_config where push_config.k = 'key' and v = push_key_ok.k);
$$;
create or replace function public.notification_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare u text; k text;
begin
  select v into u from public.push_config where push_config.k = 'url';
  if u is null or not exists (select 1 from public.push_tokens where user_id = new.user_id)
     or not exists (select 1 from pg_extension where extname = 'pg_net') then return new; end if;
  select v into k from public.push_config where push_config.k = 'key';
  begin
    execute 'select net.http_post(url := $1, headers := $2, body := $3, timeout_milliseconds := 10000)'
      using u, jsonb_build_object('Content-Type', 'application/json', 'x-push-key', k), jsonb_build_object('id', new.id);
  exception when others then null;   -- 푸시가 안 돼도 알림 저장은 그대로
  end;
  return new;
end $$;
drop trigger if exists notifications_push on public.notifications;
create trigger notifications_push after insert on public.notifications for each row execute function public.notification_push();
do $$ declare f text; begin
  foreach f in array array['save_push_token(text, text)', 'drop_push_token(text)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
  foreach f in array array['push_setup(text)', 'push_key_ok(text)', 'notification_push()'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
  end loop;
  execute 'grant execute on function public.push_key_ok(text) to service_role';
end $$;

-- ═══ 휴대폰 홈 화면 위젯 (2027-01-01) ═══
-- 위젯은 앱이 꺼져 있을 때도 혼자 새로고침해야 해서, 앱 로그인 대신 '위젯 열쇠'로 자기 일정만 읽어요(쓰기 불가).
-- 열쇠는 휴대폰이 만들고 서버에는 해시만 저장. 로그아웃하면 지우고, 60일 동안 앱을 열지 않으면 저절로 끊김.
create table if not exists public.widget_tokens (
  hash text primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  hide boolean not null default false,       -- 강사: 위젯에서 회원 이름 가리기
  updated_at timestamptz not null default now()
);
create index if not exists widget_tokens_user_idx on public.widget_tokens(user_id);
alter table public.widget_tokens enable row level security;
revoke all on public.widget_tokens from anon, authenticated;

create or replace function public.widget_hash(tok text) returns text
language sql immutable set search_path = public as $$ select encode(sha256(convert_to(tok, 'UTF8')), 'hex') $$;

create or replace function public.save_widget_token(tok text, p_hide boolean default false) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  if coalesce(length(tok), 0) not between 40 and 200 then raise exception 'bad_token'; end if;
  delete from public.widget_tokens where user_id = auth.uid() and updated_at < now() - interval '60 days';
  insert into public.widget_tokens (hash, user_id, hide, updated_at) values (public.widget_hash(tok), auth.uid(), coalesce(p_hide, false), now())
  on conflict (hash) do update set user_id = excluded.user_id, hide = excluded.hide, updated_at = now();
end $$;
create or replace function public.drop_widget_token(tok text) returns void
language sql security definer set search_path = public as $$
  delete from public.widget_tokens where hash = public.widget_hash(tok) and user_id = auth.uid();
$$;

-- 위젯에 보일 것만: 일정(이번 달 앞뒤), 안 끝낸 과제, 남은 수업(회원) 또는 곧 끝나는 회원(강사). 수업 메모·연락처·몸 기록은 넣지 않음. 열쇠가 없거나 끊겼으면 null
create or replace function public.widget_feed(tok text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare t public.widget_tokens; p public.profiles; mem boolean; today date := public.kst_today(); d0 timestamptz; d1 timestamptz; out jsonb;
begin
  select * into t from public.widget_tokens where hash = public.widget_hash(coalesce(tok, '')) and updated_at > now() - interval '60 days';
  if not found then return null; end if;
  select * into p from public.profiles where id = t.user_id;
  mem := p.role = 'member' and not p.is_master;
  out := jsonb_build_object('v', 1, 'role', case when mem then 'member' else 'trainer' end, 'at', floor(extract(epoch from now()) * 1000)::bigint, 'lock', false, 'sch', '[]'::jsonb, 'asg', '[]'::jsonb, 'pk', null, 'low', '[]'::jsonb);
  if not mem and not p.is_master and coalesce(p.sub_until < today, true) then return out || '{"lock":true}'::jsonb; end if;
  d0 := (date_trunc('month', today) - interval '7 days') at time zone 'Asia/Seoul'; d1 := (today + 63)::timestamp at time zone 'Asia/Seoul';
  out := out || jsonb_build_object('sch', (
    select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 's', floor(extract(epoch from s.starts_at) * 1000)::bigint, 'm', s.minutes, 'k', s.kind,
      'who', case when mem then coalesce(nullif(tp.tprofile->>'nickname', ''), nullif(tp.display_name, ''), '담당') || ' 강사' when t.hide then left(m.name, 1) || '○○' else m.name end,
      'plan', (select coalesce(string_agg(y.n, ', ' order by y.i), '') from (select coalesce(x.name, e.j->>'name') n, e.i from jsonb_array_elements(case when jsonb_typeof(s.plan) = 'array' then s.plan else '[]'::jsonb end) with ordinality e(j, i) left join public.exercises x on x.id = e.j->>'exId' order by e.i limit 3) y where y.n <> '')
    ) order by s.starts_at, s.id), '[]'::jsonb)
    from public.schedules s join public.members m on m.id = s.member_id left join public.profiles tp on tp.id = s.trainer_id
    where s.status <> 'canceled' and s.starts_at >= d0 and s.starts_at < d1 and case when mem then m.user_id = p.id else s.trainer_id = p.id end));
  out := out || jsonb_build_object('asg', (
    select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'due', to_char(q.due_on, 'YYYY-MM-DD'), 'title', q.title, 'who', q.who,
      'items', (select coalesce(jsonb_agg(jsonb_build_object('n', coalesce(x.name, e.j->>'name', '운동'), 'c', case when jsonb_typeof(e.j->'sets') = 'array' then jsonb_array_length(e.j->'sets') else 0 end) order by e.i), '[]'::jsonb) from jsonb_array_elements(case when jsonb_typeof(q.items) = 'array' then q.items else '[]'::jsonb end) with ordinality e(j, i) left join public.exercises x on x.id = e.j->>'exId' where e.i <= 8)
    ) order by q.due_on, q.id), '[]'::jsonb)
    from (select a.*, case when mem then '' when t.hide then left(m.name, 1) || '○○' else m.name end who from public.assignments a join public.members m on m.id = a.member_id
      where a.done_at is null and a.due_on >= today - 30 and a.due_on < today + 63 and case when mem then m.user_id = p.id else a.trainer_id = p.id and not a.self end order by a.due_on, a.id limit 200) q));
  -- 남은 수업: 앱의 pkgStats와 같은 계산. 아직 안 끝난 수업의 끝나는 시각(ends)을 함께 보내, 위젯이 시간이 지나면 스스로 줄임
  if mem then
    out := out || jsonb_build_object('pk', (
      select case when count(*) = 0 then null else jsonb_build_object('total', sum(k.total), 'used', sum(k.used), 'exp', to_char(min(k.expires_on), 'YYYY-MM-DD'),
        'ends', (select coalesce(jsonb_agg(floor(extract(epoch from s.starts_at + s.minutes * interval '1 minute') * 1000)::bigint order by s.starts_at), '[]'::jsonb) from public.schedules s where s.package_id = any(array_agg(k.id)) and s.kind = 'lesson' and s.status <> 'canceled' and s.starts_at + s.minutes * interval '1 minute' > now())) end
      from (select pk.id, pk.total, pk.expires_on, (select count(*) from public.schedules s where s.package_id = pk.id and s.kind = 'lesson' and s.status <> 'canceled' and s.starts_at + s.minutes * interval '1 minute' <= now()) used
        from public.packages pk join public.members m on m.id = pk.member_id where m.user_id = p.id and pk.expires_on >= today) k where k.used < k.total));
  else
    out := out || jsonb_build_object('low', (
      select coalesce(jsonb_agg(jsonb_build_object('who', case when t.hide then left(z.name, 1) || '○○' else z.name end, 'left', z.lft, 'exp', to_char(z.ex, 'YYYY-MM-DD')) order by z.lft, z.ex, z.name), '[]'::jsonb)
      from (select m.name, sum(k.total - k.used) lft, max(k.expires_on) ex
        from (select pk.member_id, pk.total, pk.expires_on, (select count(*) from public.schedules s where s.package_id = pk.id and s.kind = 'lesson' and s.status <> 'canceled' and s.starts_at + s.minutes * interval '1 minute' <= now()) used
          from public.packages pk where pk.trainer_id = p.id and pk.expires_on >= today) k join public.members m on m.id = k.member_id
        where k.used < k.total and m.user_id is distinct from p.id group by m.id, m.name) z where z.lft <= 2 or z.ex <= today + 7));
  end if;
  return out;
end $$;
do $$ declare f text; begin
  foreach f in array array['save_widget_token(text, boolean)', 'drop_widget_token(text)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
  revoke all on function public.widget_hash(text) from public, anon, authenticated;
  revoke all on function public.widget_feed(text) from public;
  grant execute on function public.widget_feed(text) to anon, authenticated;
end $$;

-- ═══ 회원이 직접 입력한 음식 공유 (2026-12-28) ═══
-- 회원이 '공유'를 켜고 직접 입력하면 여기 쌓이고, 2명 이상이 쓴 음식만 다른 회원 검색에 나와요.
-- 올린 사람은 아무에게도 보이지 않아요. 표는 직접 못 읽고, 아래 함수로만 씀.
create table if not exists public.shared_foods (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 40),
  name_key text not null,                   -- 띄어쓰기 없앤 소문자 이름 (검색·중복 확인)
  unit text not null default '1회' check (char_length(unit) <= 30),
  kcal numeric not null check (kcal >= 0 and kcal <= 5000),
  carb numeric not null default 0 check (carb >= 0 and carb <= 1000),
  protein numeric not null default 0 check (protein >= 0 and protein <= 1000),
  fat numeric not null default 0 check (fat >= 0 and fat <= 1000),
  hidden boolean not null default false,    -- 신고 3건 이상이면 자동으로 숨김, 마스터가 지우거나 되살림
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists shared_foods_key_idx on public.shared_foods(name_key);
create table if not exists public.shared_food_uses (
  food_id uuid not null references public.shared_foods(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (food_id, user_id)
);
create table if not exists public.shared_food_reports (
  food_id uuid not null references public.shared_foods(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (food_id, user_id)
);
alter table public.shared_foods enable row level security;
alter table public.shared_food_uses enable row level security;
alter table public.shared_food_reports enable row level security;
-- 정책 없음 = 직접 읽기·쓰기 불가. 아래 함수만 사용

create or replace function public.food_key(n text) returns text
language sql immutable as $$ select lower(regexp_replace(coalesce(n, ''), '\s', '', 'g')) $$;

-- 공유하기: 같은 이름·같은 값(열량 ±1kcal, 탄단지 ±0.5g)이 있으면 그 음식에 '쓴 사람'만 더함
create or replace function public.share_food(p_name text, p_unit text, p_kcal numeric, p_carb numeric, p_protein numeric, p_fat numeric) returns uuid
language plpgsql security definer set search_path = public as $$
declare fid uuid; k text := public.food_key(p_name);
begin
  if auth.uid() is null or (select role from public.profiles where id = auth.uid()) <> 'member' then raise exception 'member_only'; end if;
  if k = '' then raise exception 'name_required'; end if;
  if (select count(*) from public.shared_foods where created_by = auth.uid() and created_at > now() - interval '1 day') >= 30 then raise exception 'too_many'; end if;
  select id into fid from public.shared_foods
   where name_key = k and not hidden and abs(kcal - p_kcal) <= 1 and abs(carb - coalesce(p_carb, 0)) <= 0.5
     and abs(protein - coalesce(p_protein, 0)) <= 0.5 and abs(fat - coalesce(p_fat, 0)) <= 0.5
   order by created_at limit 1;
  if fid is null then
    insert into public.shared_foods(name, name_key, unit, kcal, carb, protein, fat, created_by)
    values (left(btrim(p_name), 40), k, coalesce(nullif(left(btrim(coalesce(p_unit, '')), 30), ''), '1회'), round(p_kcal, 1), round(coalesce(p_carb, 0), 1), round(coalesce(p_protein, 0), 1), round(coalesce(p_fat, 0), 1), auth.uid())
    returning id into fid;
  end if;
  insert into public.shared_food_uses(food_id, user_id) values (fid, auth.uid()) on conflict do nothing;
  return fid;
end $$;

-- 다른 회원이 올린 음식을 골라 쓰면 '쓴 사람'에 더함
create or replace function public.use_shared_food(fid uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or (select role from public.profiles where id = auth.uid()) <> 'member' then raise exception 'member_only'; end if;
  insert into public.shared_food_uses(food_id, user_id) select id, auth.uid() from public.shared_foods where id = fid and not hidden on conflict do nothing;
end $$;

-- 검색: 2명 이상 쓴 음식만 (올린 사람 정보는 돌려주지 않음)
create or replace function public.search_shared_foods(q text)
returns table(id uuid, name text, unit text, kcal numeric, carb numeric, protein numeric, fat numeric, users int)
language sql stable security definer set search_path = public as $$
  select f.id, f.name, f.unit, f.kcal, f.carb, f.protein, f.fat, u.n::int
  from public.shared_foods f
  join lateral (select count(*) n from public.shared_food_uses where food_id = f.id) u on true
  where auth.uid() is not null and not f.hidden and public.food_key(q) <> ''
    and f.name_key like '%' || replace(replace(public.food_key(q), '%', ''), '_', '\_') || '%' and u.n >= 2
  order by u.n desc, f.name limit 8;
$$;

-- 신고: 한 사람 한 번, 3명이 신고하면 자동으로 숨김
create or replace function public.report_shared_food(fid uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'login_required'; end if;
  insert into public.shared_food_reports(food_id, user_id) select id, auth.uid() from public.shared_foods where id = fid on conflict do nothing;
  update public.shared_foods set hidden = true where id = fid and (select count(*) from public.shared_food_reports where food_id = fid) >= 3;
end $$;

-- 마스터: 신고된 음식 목록, 지우기·되살리기
create or replace function public.reported_shared_foods()
returns table(id uuid, name text, unit text, kcal numeric, carb numeric, protein numeric, fat numeric, users int, reports int, hidden boolean)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_master() then raise exception 'master_only'; end if;
  return query select f.id, f.name, f.unit, f.kcal, f.carb, f.protein, f.fat,
    (select count(*) from public.shared_food_uses where food_id = f.id)::int,
    (select count(*) from public.shared_food_reports where food_id = f.id)::int, f.hidden
  from public.shared_foods f where exists (select 1 from public.shared_food_reports where food_id = f.id)
  order by 9 desc, f.name;
end $$;
create or replace function public.moderate_shared_food(fid uuid, act text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_master() then raise exception 'master_only'; end if;
  if act = 'delete' then delete from public.shared_foods where id = fid;
  elsif act = 'restore' then update public.shared_foods set hidden = false where id = fid; delete from public.shared_food_reports where food_id = fid;
  else raise exception 'bad_action'; end if;
end $$;
do $$ declare f text; begin
  foreach f in array array['share_food(text, text, numeric, numeric, numeric, numeric)', 'use_shared_food(uuid)', 'search_shared_foods(text)',
                           'report_shared_food(uuid)', 'reported_shared_foods()', 'moderate_shared_food(uuid, text)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;
