-- 크랙짐 앱 심사용 계정 두 개에 가짜 예시 기록을 넣어요. 다시 실행하면 예시만 새로 만들어요.
-- 먼저 앱에서 강사 계정 하나, 회원 계정 하나를 가입하고 아래 이메일 두 개만 바꾸세요. 실제 회원 정보는 넣지 않아요.
-- 12월 4일에 만든 데모 회원(demo_m1~3)의 예시 기록도 새 예시로 바꿔요.
-- 이 두 계정이 만든 것만 지우고 넣으며, 다른 계정은 건드리지 않아요.
do $$
declare
  t_email text := '강사용_이메일';
  m_email text := '회원용_이메일';
  t uuid; m uuid; pre text := 'review-'; n int; i int; d date; today date := (now() at time zone 'Asia/Seoul')::date; rid uuid; kinds jsonb;
  names text[] := array['김하늘', '이준호', '박서연', '최민재', '정지우', '한도윤'];
begin
  select id into t from auth.users where lower(email) = lower(t_email);
  select id into m from auth.users where lower(email) = lower(m_email);
  if t is null or m is null then raise exception '두 계정을 먼저 앱에서 가입해 주세요 (강사 %, 회원 %)', t is not null, m is not null; end if;
  if not exists (select 1 from public.profiles where id = t and role = 'trainer' and not is_master) then raise exception '강사 이메일이 일반 강사 계정이 아니에요'; end if;
  if not exists (select 1 from public.profiles where id = m and role = 'member' and not is_master) then raise exception '회원 이메일이 회원 계정이 아니에요'; end if;
  -- 실수로 실제 계정을 적었으면 멈춤: 예시가 아닌 회원 기록이 있는 계정
  if exists (select 1 from public.members where (trainer_id = t or user_id = m) and id not like pre || '%' and id not like 'demo\_m%')
    or exists (select 1 from public.member_trainers where trainer_id = t and member_id not like pre || '%' and member_id not like 'demo\_m%') then raise exception '이미 실제 기록이 있는 계정이에요. 새로 만든 심사용 계정인지 확인해 주세요'; end if;
  perform set_config('app.admin', '1', true);

  delete from public.members where (id like pre || '%' or id like 'demo\_m%') and (trainer_id = t or user_id = m);
  delete from public.chat_rooms where trainer_id = t and member_uid = m;
  delete from public.notifications where user_id in (t, m);

  -- 강사: 심사 동안 잠기지 않게 1년, 강사 찾기에는 안 보이게(실제 회원이 문의하지 않도록)
  update public.profiles set sub_until = today + 365, plan = 'standard', tprofile = jsonb_build_object('nickname', '강민', 'philosophy', '무리하지 않고 꾸준히', 'career', '예시로 만든 소개예요.', 'certs', '', 'regions', '["서울 용산구"]'::jsonb, 'services', '["diet"]'::jsonb, 'listed', false) where id = t;

  for i in 1..6 loop
    insert into public.members (id, trainer_id, user_id, name, data) values (pre || 'm' || i, t, case when i = 1 then m end, names[i],
      jsonb_build_object('sex', case when i % 2 = 0 then 'M' else 'F' end, 'goal', (array['diet', 'lean', 'maintain'])[1 + i % 3], 'birth', '199' || i || '-05-12', 'restingHR', 60 + i, 'hrFormula', 'tanaka', 'zoneMethod', 'karvonen', 'activityMode', 'auto', 'activityManual', 1.55, 'meals', 4, 'memo', ''));
    insert into public.member_trainers (member_id, trainer_id) values (pre || 'm' || i, t) on conflict do nothing;
    insert into public.packages (id, trainer_id, member_id, total, per_days, starts_on, expires_on) values (pre || 'p' || i, t, pre || 'm' || i, 30, 7, today - 21, today + 189);
    for n in 0..2 loop
      insert into public.measurements (id, member_id, date, height_cm, weight_kg, smm_kg, body_fat_pct, created_by) values (pre || 'w' || i || '-' || n, pre || 'm' || i, today - 56 + n * 27, 160 + i * 2, 60 + i * 2 - n * 0.9, 24 + i + n * 0.3, 27 - i * 0.5 - n * 1.1, t);
    end loop;
  end loop;

  -- 일정: 지난 3주 ~ 앞으로 6주, 심사용 회원은 월·목
  for n in -21..42 loop
    d := today + n; if extract(isodow from d) = 7 then continue; end if;
    for i in 1..6 loop
      if (extract(isodow from d)::int + i) % 3 <> 2 then continue; end if;
      insert into public.schedules (id, trainer_id, member_id, kind, starts_at, minutes, status, package_id)
        values (pre || 's' || (n + 21) || '-' || i, t, pre || 'm' || i, 'lesson', (d + make_time(9 + i * 2, 0, 0)) at time zone 'Asia/Seoul', 50, 'planned', pre || 'p' || i);
    end loop;
  end loop;

  -- 심사용 회원의 운동 기록과 과제
  for n in 0..5 loop
    kinds := case when n % 2 = 0
      then '[{"id":"a","kind":"strength","exId":"squat","sets":[{"w":40,"r":10,"rir":2},{"w":45,"r":8,"rir":2},{"w":45,"r":8,"rir":1}]},{"id":"b","kind":"strength","exId":"hipthrust","sets":[{"w":60,"r":10,"rir":2},{"w":60,"r":10,"rir":1}]}]'::jsonb
      else '[{"id":"a","kind":"strength","exId":"latpull","sets":[{"w":30,"r":12,"rir":2},{"w":32.5,"r":10,"rir":1}]},{"id":"b","kind":"cardio","mode":"러닝","minutes":30,"avgHR":140}]'::jsonb end;
    insert into public.sessions (id, member_id, date, time, entries, trainer_ids, created_by) values (pre || 'x' || n, pre || 'm1', today - 1 - n * 3, '19:00', kinds, array[t], t);
  end loop;
  insert into public.assignments (id, trainer_id, member_id, title, items, due_on) values
    (pre || 'a1', t, pre || 'm1', '하체 홈트', '[{"id":"a","kind":"strength","exId":"squat","sets":[{"w":0,"r":15,"rir":2},{"w":0,"r":15,"rir":2}]}]', today + 7),
    (pre || 'a2', t, pre || 'm1', '가벼운 유산소', '[{"id":"a","kind":"cardio","mode":"걷기","minutes":30}]', today + 21);

  -- 채팅: 심사 담당자가 신고·차단을 바로 볼 수 있게
  insert into public.chat_rooms (trainer_id, member_uid) values (t, m) returning id into rid;
  insert into public.chat_messages (room_id, sender, body, created_at) values (rid, m, '안녕하세요, 다음 주 수업 시간을 바꿀 수 있을까요?', now() - interval '2 hours'), (rid, t, '네, 일정 탭에서 요청해 주시면 확인할게요.', now() - interval '1 hour');
  delete from public.notifications where user_id in (t, m);
  perform set_config('app.admin', '', true);
  raise notice '심사용 예시를 넣었어요. 회원 6명, 일정 %개', (select count(*) from public.schedules where trainer_id = t);
end $$;
