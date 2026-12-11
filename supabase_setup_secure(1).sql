-- ============================================================
-- چت کوروش و سما — نسخه تقویت‌شده Supabase
-- Supabase → SQL Editor → New query → کل فایل را اجرا کن.
-- قبل از اجرا، رمز مشترک را در مقدار CHANGE-ME... عوض کن.
-- کدهای هویتی اولیه: کوروش = Kyro ، سما = Sunny
-- ============================================================

create extension if not exists pgcrypto with schema extensions;

create table if not exists public.chat_secret (
  id int primary key default 1 check (id = 1),
  secret_hash text not null
);

create table if not exists public.chat_identity_codes (
  identity text primary key check (identity in ('koorosh','sama')),
  code_hash text not null
);

create table if not exists public.chat_messages (
  id bigserial primary key,
  sender text not null check (sender in ('koorosh','sama')),
  body text not null check (char_length(body) between 1 and 2000 and length(btrim(body)) > 0),
  created_at timestamptz not null default now()
);

create table if not exists public.chat_state (
  reader text primary key check (reader in ('koorosh','sama')),
  last_seen_id bigint not null default 0 check (last_seen_id >= 0)
);

-- محدودکننده‌ی ساده‌ی سرعت ارسال برای هر هویت
create table if not exists public.chat_send_limits (
  sender text primary key check (sender in ('koorosh','sama')),
  last_sent_at timestamptz not null
);

create index if not exists chat_messages_id_idx on public.chat_messages (id);
create index if not exists chat_messages_sender_created_idx on public.chat_messages (sender, created_at desc);

alter table public.chat_secret enable row level security;
alter table public.chat_identity_codes enable row level security;
alter table public.chat_messages enable row level security;
alter table public.chat_state enable row level security;
alter table public.chat_send_limits enable row level security;

revoke all on public.chat_secret, public.chat_identity_codes, public.chat_messages,
  public.chat_state, public.chat_send_limits from public, anon, authenticated;
revoke all on sequence public.chat_messages_id_seq from public, anon, authenticated;

-- رمز مشترک خودتان را جایگزین کن؛ از رمز طولانی و غیرقابل حدس استفاده کن.
insert into public.chat_secret (id, secret_hash)
values (1, extensions.crypt('CHANGE-ME-TO-A-LONG-SECRET', extensions.gen_salt('bf', 12)))
on conflict (id) do update set secret_hash = excluded.secret_hash;

-- کدهای مرحله‌ی اول؛ برای تغییرشان همین دو مقدار را عوض کن و فایل را دوباره اجرا کن.
insert into public.chat_identity_codes (identity, code_hash) values
  ('koorosh', extensions.crypt('Kyro', extensions.gen_salt('bf', 12))),
  ('sama', extensions.crypt('Sunny', extensions.gen_salt('bf', 12)))
on conflict (identity) do update set code_hash = excluded.code_hash;

-- حذف امضاهای قبلی تا اجرای مجدد فایل با نسخه‌ی قبلی تداخل نداشته باشد.
drop function if exists public.chat_send(text, text, text);
drop function if exists public.chat_poll(text, bigint, text);
drop function if exists public.chat_mark(text, text, bigint);
drop function if exists public.chat_check(text);
drop function if exists public.chat_send(text, text, text, text);
drop function if exists public.chat_poll(text, text, bigint, text);
drop function if exists public.chat_mark(text, text, text, bigint);

create or replace function public.chat_check(
  p_secret text, p_gate_code text, p_identity text
) returns void
language plpgsql
security definer
set search_path = pg_catalog, public, extensions
as $$
declare
  valid_secret boolean;
  valid_identity boolean;
begin
  if p_identity not in ('koorosh','sama') or p_secret is null or p_gate_code is null then
    perform pg_sleep(1);
    raise exception 'forbidden';
  end if;

  select exists (
    select 1 from public.chat_secret
    where id = 1 and secret_hash = extensions.crypt(p_secret, secret_hash)
  ) into valid_secret;

  select exists (
    select 1 from public.chat_identity_codes
    where identity = p_identity and code_hash = extensions.crypt(p_gate_code, code_hash)
  ) into valid_identity;

  if not valid_secret or not valid_identity then
    perform pg_sleep(1);
    raise exception 'forbidden';
  end if;
end;
$$;

create or replace function public.chat_send(
  p_secret text, p_gate_code text, p_sender text, p_body text
) returns bigint
language plpgsql
security definer
set search_path = pg_catalog, public, extensions
as $$
declare
  new_id bigint;
  last_sent timestamptz;
  clean_body text;
begin
  if p_sender not in ('koorosh','sama') then raise exception 'forbidden'; end if;
  perform public.chat_check(p_secret, p_gate_code, p_sender);

  clean_body := btrim(coalesce(p_body, ''));
  if char_length(clean_body) < 1 or char_length(clean_body) > 2000 then
    raise exception 'invalid message';
  end if;

  -- قفل تراکنشی جلوی ارسال هم‌زمان برای دور زدن محدودیت را می‌گیرد.
  perform pg_advisory_xact_lock(hashtext('chat_send:' || p_sender));
  select last_sent_at into last_sent from public.chat_send_limits where sender = p_sender;
  if last_sent is not null and clock_timestamp() - last_sent < interval '700 milliseconds' then
    raise exception 'rate limited';
  end if;

  insert into public.chat_send_limits (sender, last_sent_at)
  values (p_sender, clock_timestamp())
  on conflict (sender) do update set last_sent_at = excluded.last_sent_at;

  insert into public.chat_messages (sender, body)
  values (p_sender, clean_body)
  returning id into new_id;
  return new_id;
end;
$$;

create or replace function public.chat_poll(
  p_secret text, p_gate_code text, p_after bigint, p_me text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, extensions
as $$
begin
  if p_me not in ('koorosh','sama') then raise exception 'forbidden'; end if;
  perform public.chat_check(p_secret, p_gate_code, p_me);
  if coalesce(p_after, 0) < 0 then raise exception 'invalid cursor'; end if;

  return jsonb_build_object(
    'messages', coalesce((
      select jsonb_agg(to_jsonb(x) order by x.id)
      from (
        select id, sender, body, created_at
        from public.chat_messages
        where id > coalesce(p_after, 0)
        order by id desc
        limit 100
      ) x
    ), '[]'::jsonb),
    'other_seen', coalesce((
      select last_seen_id from public.chat_state where reader <> p_me limit 1
    ), 0)
  );
end;
$$;

create or replace function public.chat_mark(
  p_secret text, p_gate_code text, p_me text, p_id bigint
) returns void
language plpgsql
security definer
set search_path = pg_catalog, public, extensions
as $$
declare
  max_id bigint;
begin
  if p_me not in ('koorosh','sama') or p_id is null or p_id < 0 then
    raise exception 'forbidden';
  end if;
  perform public.chat_check(p_secret, p_gate_code, p_me);
  select coalesce(max(id), 0) into max_id from public.chat_messages;
  if p_id > max_id then raise exception 'invalid message id'; end if;

  insert into public.chat_state (reader, last_seen_id)
  values (p_me, p_id)
  on conflict (reader) do update
    set last_seen_id = greatest(public.chat_state.last_seen_id, excluded.last_seen_id);
end;
$$;

-- توابع فقط برای نقش anon قابل فراخوانی‌اند؛ PUBLIC و authenticated دسترسی ندارند.
revoke all on function public.chat_check(text, text, text) from public, anon, authenticated;
revoke all on function public.chat_send(text, text, text, text) from public, anon, authenticated;
revoke all on function public.chat_poll(text, text, bigint, text) from public, anon, authenticated;
revoke all on function public.chat_mark(text, text, text, bigint) from public, anon, authenticated;

grant execute on function public.chat_send(text, text, text, text) to anon;
grant execute on function public.chat_poll(text, text, bigint, text) to anon;
grant execute on function public.chat_mark(text, text, text, bigint) to anon;

-- پاک کردن تاریخچه در صورت نیاز (دستی و اختیاری):
-- truncate table public.chat_messages restart identity;
