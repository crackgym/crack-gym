-- 신고 · 차단 추가분만 (schema.sql에서 뽑음, 다시 실행해도 안전). 기존 기록은 바꾸지 않아요.
begin;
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

create or replace function public.listed_trainer(p public.profiles) returns boolean
language sql stable as $$
  select (p.role = 'trainer' or p.is_master) and (p.is_master or p.sub_until >= public.kst_today()) and coalesce((p.tprofile->>'listed')::boolean, false)
    and not public.is_banned(p.id);
$$;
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

commit;
