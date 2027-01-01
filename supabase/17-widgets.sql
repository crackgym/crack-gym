-- 홈 화면 위젯 추가분만 (schema.sql에서 뽑음, 다시 실행해도 안전). 기존 기록은 바꾸지 않아요.
begin;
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
commit;
