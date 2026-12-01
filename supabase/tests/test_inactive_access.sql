\set ON_ERROR_STOP 1
-- inactive members stop seeing new data (run after stub_supabase.sql, 0001-0010)
-- People: S = Super Admin, A = Admin, A2 = Admin, U = Member (with account), V = Member (with account),
--         R = roster-only member (no login), Q = roster-only member (no login).
set client_min_messages = notice;

create or replace function public.t_as(p_user uuid) returns void language plpgsql as $$
begin
  perform set_config('role', 'authenticated', false);
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), false);
end $$;
create or replace function public.t_ok(p_sql text) returns void language plpgsql as $$
begin execute p_sql; raise notice 'OK (allowed): %', left(p_sql, 90); end $$;
create or replace function public.t_err(p_sql text, p_pattern text) returns void language plpgsql as $$
begin
  begin execute p_sql;
  exception when others then
    if sqlerrm ~* p_pattern then raise notice 'OK (blocked %): %', sqlerrm, left(p_sql, 80); return; end if;
    raise exception 'Unexpected error for [%]: %', p_sql, sqlerrm;
  end;
  raise exception 'Expected "%" but it succeeded: %', p_pattern, p_sql;
end $$;
create or replace function public.t_eq(p_sql text, p_expected text) returns void language plpgsql as $$
declare v text;
begin
  execute p_sql into v;
  if v is distinct from p_expected then raise exception 'Expected [%] got [%] for %', p_expected, v, p_sql; end if;
  raise notice 'OK = %: %', v, left(p_sql, 80);
end $$;
grant execute on function public.t_as(uuid), public.t_ok(text), public.t_err(text,text), public.t_eq(text,text) to authenticated;

insert into auth.users (id, email, raw_user_meta_data) values
  ('20000000-0000-0000-0000-000000000001', 's@x.com',  '{"full_name":"Super"}'),
  ('20000000-0000-0000-0000-000000000002', 'a@x.com',  '{"full_name":"AdminA"}'),
  ('20000000-0000-0000-0000-000000000003', 'a2@x.com', '{"full_name":"AdminB"}'),
  ('20000000-0000-0000-0000-000000000004', 'u@x.com',  '{"full_name":"UserU"}'),
  ('20000000-0000-0000-0000-000000000005', 'v@x.com',  '{"full_name":"UserV"}');

select public.t_as('20000000-0000-0000-0000-000000000001');
create temp table g as select (public.create_meal_group('Req Mess', 'Super'))::json as j;
grant select on g to authenticated;
do $$ declare u uuid; code text; gid uuid; begin
  select (j->>'invite_code'), (j->>'group_id')::uuid into code, gid from g;
  foreach u in array array['20000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-000000000003',
                           '20000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-000000000005']::uuid[] loop
    perform public.t_as(u); perform public.join_meal_group(code);
    perform public.t_as('20000000-0000-0000-0000-000000000001');
    if exists (select 1 from public.list_join_requests(gid)) then perform public.approve_join_request(gid, u); end if;
  end loop;
  perform public.change_member_role(gid, '20000000-0000-0000-0000-000000000002', 'ADMIN');
  perform public.change_member_role(gid, '20000000-0000-0000-0000-000000000003', 'MODERATOR');
end $$;

-- roster-only members + data for everyone (as the database owner)
reset role;
do $$ declare gid uuid; mu text; mv text; begin
  select (j->>'group_id')::uuid into gid from g;
  insert into public.members (group_id, id, name) values (gid, 'mem_R', 'Roster R'), (gid, 'mem_Q', 'Roster Q');
  select id into mu from public.members where group_id = gid and user_id = '20000000-0000-0000-0000-000000000004';
  select id into mv from public.members where group_id = gid and user_id = '20000000-0000-0000-0000-000000000005';
  create temp table ids (k text primary key, v text); grant select on ids to authenticated;
  insert into ids values ('U', mu), ('V', mv),
    ('S', (select id from public.members where group_id = gid and user_id = '20000000-0000-0000-0000-000000000001')),
    ('A', (select id from public.members where group_id = gid and user_id = '20000000-0000-0000-0000-000000000002')),
    ('A2',(select id from public.members where group_id = gid and user_id = '20000000-0000-0000-0000-000000000003'));
  insert into public.meals (group_id, member_id, date, breakfast, lunch, dinner) values (gid, mu, (now() at time zone 'Asia/Dhaka')::date + 2, true, true, true);
  insert into public.deposits (group_id, id, member_id, date, amount) values (gid, 'd_R', 'mem_R', '2026-09-01', 500), (gid, 'd_Q', 'mem_Q', '2026-09-01', 700), (gid, 'd_U', mu, '2026-09-01', 300);
  insert into public.guest_meals (group_id, id, host_member_id, date, lunch) values (gid, 'gm_Q', 'mem_Q', '2026-09-01', true);
end $$;
grant select on ids to authenticated;


create temp table t (k text primary key, v text); grant all on t to authenticated;
insert into t values ('gid', (select j->>'group_id' from g));
insert into t values ('d0', ((now() at time zone 'Asia/Dhaka')::date)::text), ('d2', ((now() at time zone 'Asia/Dhaka')::date + 2)::text),
                     ('d3', ((now() at time zone 'Asia/Dhaka')::date + 3)::text), ('dm1', ((now() at time zone 'Asia/Dhaka')::date - 1)::text);

-- ===== inactive member access =====
reset role;
create temp table gid1 as select (select v::uuid from t where k='gid') as g; grant select on gid1 to authenticated;
-- data for U's mess on several days (as the owner)
insert into public.meals (group_id, member_id, date, lunch) select g, (select v from ids where k='V'), (current_date + o), true from gid1, unnest(array[-12,-7,-3,0,3]) o;
insert into public.expenses (group_id, id, date, amount) select g, 'e_'||o, current_date + o, 100 from gid1, unnest(array[-12,-7,-3,0,3]) o;
insert into public.deposits (group_id, id, member_id, date, amount) select g, 'd_'||o, (select v from ids where k='V'), current_date + o, 50 from gid1, unnest(array[-3,0]) o;
-- the mess's "today" (Dhaka) can differ from current_date, so use it explicitly below
create temp table td as select public._mess_today() as d; grant select on td to authenticated;
delete from public.meals; delete from public.expenses; delete from public.deposits;
insert into public.meals (group_id, member_id, date, lunch) select g, (select v from ids where k='V'), (select d from td)+o, true from gid1, unnest(array[-12,-7,-3,0,3]) o;
insert into public.expenses (group_id, id, date, amount) select g, 'e_'||o, (select d from td)+o, 100 from gid1, unnest(array[-12,-7,-3,0,3]) o;
-- an old activity line (before) is visible, a new one is not
insert into public.activity_log (group_id, kind, action, summary) select g, 'other', 'x', 'old line' from gid1;
update public.activity_log set created_at = now() - interval '3 days' where summary = 'old line';

-- before inactive: U sees everything
select public.t_as('20000000-0000-0000-0000-000000000004');
select public.t_eq($$select count(*)::text from public.meals$$, '5');
select public.t_eq($$select count(*)::text from public.expenses$$, '5');

-- Moderator A2 makes U inactive (today)
select public.t_as('20000000-0000-0000-0000-000000000003');
select public.t_ok(format($$update public.members set status='INACTIVE' where id=%L$$, (select v from ids where k='U')));
reset role;
select public.t_eq($$select count(*)::text from public.member_inactive_periods where to_date is null$$, '1');
-- a new activity line written now (after inactive)
insert into public.activity_log (group_id, kind, action, summary) select g, 'other', 'x', 'new line' from gid1;

-- U: only days BEFORE today
select public.t_as('20000000-0000-0000-0000-000000000004');
select public.t_eq($$select count(*)::text from public.meals$$, '3');
select public.t_eq($$select string_agg((date - (select d from td))::text, ',' order by date) from public.meals$$, '-12,-7,-3');
select public.t_eq($$select count(*)::text from public.expenses$$, '3');
select public.t_eq(format($$select count(*)::text from public.list_activity(%L) where summary='old line'$$, (select g from gid1)), '1');
select public.t_eq(format($$select count(*)::text from public.list_activity(%L) where summary='new line'$$, (select g from gid1)), '0');
select public.t_eq($$select count(*)::text from public.activity_log where summary='new line'$$, '0');
-- V (still active) and the Super Admin see everything
select public.t_as('20000000-0000-0000-0000-000000000005');
select public.t_eq($$select count(*)::text from public.meals$$, '5');
select public.t_as('20000000-0000-0000-0000-000000000001');
select public.t_eq($$select count(*)::text from public.meals$$, '5');
select public.t_eq(format($$select count(*)::text from public.list_activity(%L) where summary='new line'$$, (select g from gid1)), '1');

-- Super Admin is never locked out
select public.t_as('20000000-0000-0000-0000-000000000002');
select public.t_ok(format($$update public.members set status='INACTIVE' where id=%L$$, (select v from ids where k='S')));
reset role;
select public.t_eq($$select count(*)::text from public.member_inactive_periods where user_id='20000000-0000-0000-0000-000000000001'$$, '0');
select public.t_as('20000000-0000-0000-0000-000000000002');
select public.t_ok(format($$update public.members set status='ACTIVE' where id=%L$$, (select v from ids where k='S')));

-- re-activate U today: sees new data from today on; simulate that the stretch was
-- (today-10 .. today-5) instead, then days inside it stay hidden for good
select public.t_ok(format($$update public.members set status='ACTIVE' where id=%L$$, (select v from ids where k='U')));
reset role;
select public.t_eq($$select (to_date = (select d from td))::text from public.member_inactive_periods where user_id='20000000-0000-0000-0000-000000000004'$$, 'true');
select public.t_as('20000000-0000-0000-0000-000000000004');
select public.t_eq($$select count(*)::text from public.meals$$, '5');   -- from today everything is visible again
reset role;
update public.member_inactive_periods set from_date = (select d from td) - 10, to_date = (select d from td) - 5 where user_id='20000000-0000-0000-0000-000000000004';
select public.t_as('20000000-0000-0000-0000-000000000004');
select public.t_eq($$select string_agg((date - (select d from td))::text, ',' order by date) from public.meals$$, '-12,-3,0,3');
select public.t_eq($$select count(*)::text from public.expenses where date = (select d from td) - 7$$, '0');
-- whole-month rows: hidden only when the entire month is inside a hidden stretch
reset role;
update public.member_inactive_periods set from_date = date '2026-12-01', to_date = date '2027-01-05' where user_id='20000000-0000-0000-0000-000000000004';
insert into public.settlements (group_id, month_key) select g, m from gid1, unnest(array['2026-11','2026-12','2027-01']) m;
select public.t_as('20000000-0000-0000-0000-000000000004');
select public.t_eq($$select string_agg(month_key, ',' order by month_key) from public.settlements$$, '2026-11,2027-01');
-- inactive people cannot read the hidden-periods table
select public.t_err($$select * from public.member_inactive_periods$$, 'permission denied');
\echo ALL INACTIVE-ACCESS TESTS PASSED
