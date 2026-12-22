-- فایل یکپارچه: بعد از supabase_setup.sql در SQL Editor اجرا شود (اجرای دوباره مشکلی ندارد)
begin;

-- بغل از راه دور 🫂
-- بعد از فایل‌های قبلی، توی Supabase → SQL Editor اجرا کن (چند بار اجرا کردنش مشکلی نداره).

create table if not exists public.chat_hug (
  who        text primary key,
  hold_until timestamptz,
  touched_at timestamptz,
  touch_seq  bigint not null default 0
);

alter table public.chat_hug enable row level security;
revoke all on public.chat_hug from anon, authenticated;

-- p_action: start = دست گذاشت ، hold = هنوز نگه داشته ، release = برداشت ، peek = فقط نگاه
create or replace function public.chat_hug_sync(
  p_secret text,
  p_gate_code text,
  p_me text,
  p_action text
) returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  o public.chat_hug%rowtype;
begin
  perform public.chat_check(p_secret, p_gate_code, p_me);

  if p_action = 'start' then
    insert into public.chat_hug as h (who, hold_until, touched_at, touch_seq)
    values (p_me, now() + interval '3 seconds', now(), 1)
    on conflict (who) do update
      set hold_until = excluded.hold_until,
          touched_at = excluded.touched_at,
          touch_seq  = h.touch_seq + 1;
  elsif p_action = 'hold' then
    update public.chat_hug set hold_until = now() + interval '3 seconds' where who = p_me;
  elsif p_action = 'release' then
    update public.chat_hug set hold_until = null where who = p_me;
  end if;

  select * into o from public.chat_hug where who <> p_me limit 1;

  return jsonb_build_object(
    'holding', coalesce(o.hold_until > now(), false),
    'seq', coalesce(o.touch_seq, 0),
    'age', extract(epoch from (now() - o.touched_at))
  );
end;
$$;

revoke all on function public.chat_hug_sync(text, text, text, text) from public, anon, authenticated;
grant execute on function public.chat_hug_sync(text, text, text, text) to anon;

create table if not exists public.chat_wheel (
  id         int primary key check (id = 1),
  rev        bigint not null default 0,
  stage      text not null default 'idle',   -- idle / time / done
  spinner    text,
  item       int,
  minutes    int,
  changed_at timestamptz not null default now()
);
insert into public.chat_wheel (id) values (1) on conflict (id) do nothing;

alter table public.chat_wheel enable row level security;
revoke all on public.chat_wheel from anon, authenticated;

create or replace function public.chat_wheel_sync(
  p_secret text,
  p_gate_code text,
  p_me text,
  p_action text
) returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  w public.chat_wheel%rowtype;
begin
  perform public.chat_check(p_secret, p_gate_code, p_me);

  if p_action = 'spin' then
    update public.chat_wheel
       set stage = 'time', spinner = p_me, minutes = null, rev = rev + 1, changed_at = now(),
           item = case when p_me = 'sama' then floor(random() * 6)::int
                       else (array[0,1,2,4,5])[1 + floor(random() * 5)::int] end
     where id = 1 and stage = 'idle';
  elsif p_action = 'time' then
    update public.chat_wheel
       set stage = 'done', minutes = 15 + 10 * floor(random() * 6)::int, rev = rev + 1, changed_at = now()
     where id = 1 and stage = 'time' and spinner <> p_me;
  elsif p_action = 'reset' then
    update public.chat_wheel
       set stage = 'idle', spinner = null, item = null, minutes = null, rev = rev + 1, changed_at = now()
     where id = 1 and stage <> 'idle';
  end if;

  select * into w from public.chat_wheel where id = 1;

  return jsonb_build_object(
    'rev', w.rev, 'stage', w.stage, 'spinner', w.spinner, 'item', w.item, 'minutes', w.minutes,
    'age', extract(epoch from (now() - w.changed_at))
  );
end;
$$;

revoke all on function public.chat_wheel_sync(text, text, text, text) from public, anon, authenticated;
grant execute on function public.chat_wheel_sync(text, text, text, text) to anon;

-- ================= کوپن عشقی + پنل مدیریت =================
create table if not exists public.chat_coupon (
  who text primary key,
  spent int not null default 0,
  started_at timestamptz not null default now()
);
alter table public.chat_coupon add column if not exists bonus int not null default 0;
create table if not exists public.chat_coupon_log (
  id bigint generated always as identity primary key,
  who text not null,
  no int not null,
  title text not null,
  reason text not null,
  request text not null,
  at timestamptz not null default now()
);
alter table public.chat_coupon_log enable row level security;
revoke all on public.chat_coupon_log from anon, authenticated;
insert into public.chat_coupon (who) values ('koorosh'), ('sama') on conflict (who) do nothing;
alter table public.chat_coupon enable row level security;
revoke all on public.chat_coupon from anon, authenticated;

-- حذف نسخه‌های قبلی تا تداخل پیش نیاد
drop function if exists public.chat_coupon_sync(text,text,text,text,int);
drop function if exists public.chat_coupon_sync(text,text,text,text,int,text,text);
drop function if exists public.chat_coupon_sync(text,text,text,text,int,text,text,text);
drop function if exists public.chat_admin_coupons(text,text,text,text,text,int,text,text,text);

create or replace function public._chat_coupon_left(c public.chat_coupon) returns int
language sql stable as $$
  select (3 + extract(year from age(now(), c.started_at)) * 12
            + extract(month from age(now(), c.started_at)) + c.bonus - c.spent)::int;
$$;

create function public.chat_coupon_sync(
  p_secret text, p_gate_code text, p_me text, p_action text default 'peek',
  p_spent int default null, p_title text default null, p_request text default null, p_reason text default null
) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_done boolean := false; v_no int;
begin
  perform public.chat_check(p_secret, p_gate_code, p_me);

  if p_action = 'spend_request' then
    if coalesce(trim(p_title), '') <> '' and coalesce(trim(p_request), '') <> ''
       and coalesce(trim(p_reason), '') <> '' then
      update public.chat_coupon c set spent = c.spent + 1
       where c.who = p_me and c.spent = p_spent and public._chat_coupon_left(c) > 0
       returning c.spent into v_no;
      v_done := found;
      if v_done then
        insert into public.chat_coupon_log (who, no, title, reason, request)
        values (p_me, v_no, left(trim(p_title), 80), left(trim(p_reason), 300), left(trim(p_request), 500));
      end if;
    end if;
  end if;

  return (
    select jsonb_object_agg(c.who, jsonb_build_object('spent', c.spent, 'left', public._chat_coupon_left(c)))
    from public.chat_coupon c
  ) || jsonb_build_object(
    'done', v_done,
    'log', coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'who', l.who, 'no', l.no,
             'title', l.title, 'reason', l.reason, 'request', l.request, 'at', l.at,
             'age', extract(epoch from (now() - l.at))) order by l.id desc)
           from (select * from public.chat_coupon_log order by id desc limit 50) l), '[]'::jsonb)
  );
end;
$$;

-- پنل مدیریت: فقط کوروش
create or replace function public.chat_admin_coupons(
  p_secret text, p_gate_code text, p_me text, p_action text default 'peek',
  p_target text default null, p_value int default null
) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform public.chat_check(p_secret, p_gate_code, p_me);
  if p_me <> 'koorosh' then raise exception 'forbidden'; end if;
  if p_action = 'set_left' then
    update public.chat_coupon c
       set bonus = c.bonus + least(greatest(coalesce(p_value, 0), 0), 99) - public._chat_coupon_left(c)
     where c.who = p_target;
  end if;
  return (select jsonb_object_agg(c.who, public._chat_coupon_left(c)) from public.chat_coupon c);
end;
$$;

revoke all on function public._chat_coupon_left(public.chat_coupon) from public, anon, authenticated;
revoke all on function public.chat_coupon_sync(text,text,text,text,int,text,text,text) from public, anon, authenticated;
revoke all on function public.chat_admin_coupons(text,text,text,text,text,int) from public, anon, authenticated;
grant execute on function public.chat_coupon_sync(text,text,text,text,int,text,text,text) to anon;
grant execute on function public.chat_admin_coupons(text,text,text,text,text,int) to anon;

notify pgrst, 'reload schema';
commit;
