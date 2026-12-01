-- =====================================================================
-- MealMate 0010 — Inactive members stop seeing new data
--
-- When an Admin / Moderator makes a member Inactive (Members page), that
-- person's account keeps working, but:
--   * everything dated from the day they became Inactive is hidden from them
--     (meals, guest meals, money, expenses, shopping, notices, requests,
--     notification lines, closed-month / settlement rows);
--   * what happened before that day stays visible;
--   * when they are made Active again they see new data from that day on,
--     but the days they were Inactive stay hidden for good.
--   * the push function stops sending them phone notifications.
-- The Super Admin is never hidden. Day = the mess's local day (Asia/Dhaka).
--
-- 1. member_inactive_periods: one row per Inactive stretch
--    (from_date = first hidden day, to_date = first visible day again, NULL = still Inactive).
-- 2. a trigger on members.status keeps that table up to date.
-- 3. restrictive RLS policies hide rows that fall inside a hidden stretch.
-- 4. list_activity() (the bell) skips hidden lines.
--
-- Safe to run more than once.
-- =====================================================================

create table if not exists public.member_inactive_periods (
  id         bigint generated always as identity primary key,
  group_id   uuid not null references public.meal_groups (id) on delete cascade,
  member_id  text not null,
  user_id    uuid not null references auth.users (id) on delete cascade,
  from_date  date not null,
  to_date    date,
  created_at timestamptz not null default now(),
  check (to_date is null or to_date >= from_date)
);
create index if not exists member_inactive_periods_user_idx on public.member_inactive_periods (group_id, user_id);
alter table public.member_inactive_periods enable row level security;
revoke all on public.member_inactive_periods from anon, authenticated;
-- no policies: only the trigger / helper functions below touch it

-- the mess's local "today" (also created in 0006; repeated so this file stands alone)
create or replace function public._mess_today()
returns date language sql stable as $$ select (now() at time zone 'Asia/Dhaka')::date $$;

-- ---------- keep the periods up to date ----------
create or replace function public._track_member_inactive()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'UPDATE' and new.status is distinct from old.status and new.user_id is not null then
    if new.status = 'INACTIVE' then
      -- the Super Admin is never locked out of the mess's data
      if not exists (select 1 from public.group_members gm
                      where gm.group_id = new.group_id and gm.user_id = new.user_id and gm.is_super_admin)
         and not exists (select 1 from public.member_inactive_periods p
                          where p.group_id = new.group_id and p.user_id = new.user_id and p.to_date is null) then
        insert into public.member_inactive_periods (group_id, member_id, user_id, from_date)
        values (new.group_id, new.id, new.user_id, public._mess_today());
      end if;
    elsif new.status = 'ACTIVE' then
      update public.member_inactive_periods
         set to_date = greatest(from_date, public._mess_today())
       where group_id = new.group_id and user_id = new.user_id and to_date is null;
    end if;
  end if;
  return new;
end;
$$;
drop trigger if exists members_track_inactive on public.members;
create trigger members_track_inactive after update of status on public.members
  for each row execute function public._track_member_inactive();

-- ---------- helpers used by the policies ----------
-- is this day hidden from the signed-in user in this mess?
create or replace function public._hidden_on(p_group uuid, p_day date)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.member_inactive_periods p
     where p.group_id = p_group and p.user_id = auth.uid()
       and p_day >= p.from_date and (p.to_date is null or p_day < p.to_date));
$$;
create or replace function public._hidden_ts(p_group uuid, p_ts timestamptz)
returns boolean language sql stable security definer set search_path = public as $$
  select public._hidden_on(p_group, (p_ts at time zone 'Asia/Dhaka')::date);
$$;
-- month rows (settlement, closed months, store carry forward) are hidden
-- only when the whole month lies inside a hidden stretch
create or replace function public._hidden_month(p_group uuid, p_key text)
returns boolean language plpgsql stable security definer set search_path = public as $$
declare v_first date;
begin
  begin v_first := (p_key || '-01')::date; exception when others then return false; end;
  return public._hidden_on(p_group, v_first)
     and public._hidden_on(p_group, (v_first + interval '1 month' - interval '1 day')::date);
end;
$$;
revoke all on function public._hidden_on(uuid, date), public._hidden_ts(uuid, timestamptz), public._hidden_month(uuid, text) from public, anon;
grant execute on function public._hidden_on(uuid, date), public._hidden_ts(uuid, timestamptz), public._hidden_month(uuid, text) to authenticated;

-- ---------- restrictive policies (AND-ed with the existing select policies) ----------
drop policy if exists hide_inactive_meals on public.meals;
create policy hide_inactive_meals on public.meals as restrictive for select to authenticated
  using (not public._hidden_on(group_id, date));
drop policy if exists hide_inactive_guest_meals on public.guest_meals;
create policy hide_inactive_guest_meals on public.guest_meals as restrictive for select to authenticated
  using (not public._hidden_on(group_id, date));
drop policy if exists hide_inactive_deposits on public.deposits;
create policy hide_inactive_deposits on public.deposits as restrictive for select to authenticated
  using (not public._hidden_on(group_id, date));
drop policy if exists hide_inactive_expenses on public.expenses;
create policy hide_inactive_expenses on public.expenses as restrictive for select to authenticated
  using (not public._hidden_on(group_id, date));
drop policy if exists hide_inactive_shopping_items on public.shopping_items;
create policy hide_inactive_shopping_items on public.shopping_items as restrictive for select to authenticated
  using (not public._hidden_ts(group_id, created_at));
drop policy if exists hide_inactive_activity on public.activity_log;
create policy hide_inactive_activity on public.activity_log as restrictive for select to authenticated
  using (not public._hidden_ts(group_id, created_at));
drop policy if exists hide_inactive_requests on public.meal_requests;
create policy hide_inactive_requests on public.meal_requests as restrictive for select to authenticated
  using (not public._hidden_ts(group_id, created_at));
drop policy if exists hide_inactive_notices on public.notices;
create policy hide_inactive_notices on public.notices as restrictive for select to authenticated
  using (not public._hidden_ts(group_id, created_at));
do $$ begin
  if to_regclass('public.shopping_lists') is not null then
    drop policy if exists hide_inactive_shopping_lists on public.shopping_lists;
    create policy hide_inactive_shopping_lists on public.shopping_lists as restrictive for select to authenticated
      using (not public._hidden_ts(group_id, created_at));
  end if;
end $$;
drop policy if exists hide_inactive_settlements on public.settlements;
create policy hide_inactive_settlements on public.settlements as restrictive for select to authenticated
  using (not public._hidden_month(group_id, month_key));
drop policy if exists hide_inactive_money_closed on public.money_closed_months;
create policy hide_inactive_money_closed on public.money_closed_months as restrictive for select to authenticated
  using (not public._hidden_month(group_id, month_key));
drop policy if exists hide_inactive_store_closed on public.store_closed_months;
create policy hide_inactive_store_closed on public.store_closed_months as restrictive for select to authenticated
  using (not public._hidden_month(group_id, month_key));
drop policy if exists hide_inactive_store_carry on public.store_carry_forward;
create policy hide_inactive_store_carry on public.store_carry_forward as restrictive for select to authenticated
  using (not public._hidden_month(group_id, month_key));

-- ---------- the notification bell ----------
create or replace function public.list_activity(p_group uuid, p_limit integer default 100)
returns setof public.activity_log
language plpgsql volatile security definer set search_path = public as $$
begin
  if p_group not in (select public.my_group_ids()) then raise exception 'FORBIDDEN'; end if;
  delete from public.activity_log where group_id = p_group and created_at < now() - interval '60 days';
  return query
    select * from public.activity_log
     where group_id = p_group and created_at >= now() - interval '60 days'
       and not public._hidden_ts(p_group, created_at)
     order by created_at desc, id desc
     limit greatest(1, least(coalesce(p_limit, 100), 200));
end;
$$;
