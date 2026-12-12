create extension if not exists pgcrypto with schema extensions;

-- Tables
create table if not exists public.chat_secret (
  id int primary key default 1 check (id = 1),
  secret_hash text not null,
  koorosh_gate_hash text,
  sama_gate_hash text
);

alter table public.chat_secret
  add column if not exists koorosh_gate_hash text;
alter table public.chat_secret
  add column if not exists sama_gate_hash text;

create table if not exists public.chat_messages (
  id bigserial primary key,
  sender text not null check (sender in ('koorosh','sama')),
  body text not null check (char_length(body) between 1 and 2000),
  created_at timestamptz not null default now()
);

create table if not exists public.chat_state (
  reader text primary key check (reader in ('koorosh','sama')),
  last_seen_id bigint not null default 0
);

-- Hash the shared password and the two identity codes.
-- Change the shared password placeholder before running this script.
insert into public.chat_secret
  (id, secret_hash, koorosh_gate_hash, sama_gate_hash)
values
  (
    1,
    extensions.crypt('kooroshsama', extensions.gen_salt('bf')),
    extensions.crypt('Kyro', extensions.gen_salt('bf')),
    extensions.crypt('Sunny', extensions.gen_salt('bf'))
  )
on conflict (id) do update set
  secret_hash = excluded.secret_hash,
  koorosh_gate_hash = excluded.koorosh_gate_hash,
  sama_gate_hash = excluded.sama_gate_hash;

-- Remove older RPC overloads that do not check the identity code.
drop function if exists public.chat_send(text, text, text);
drop function if exists public.chat_poll(text, bigint, text);
drop function if exists public.chat_mark(text, text, bigint);
drop function if exists public.chat_check(text);

-- Lock direct table access. Access is only through the RPC functions below.
alter table public.chat_secret enable row level security;
alter table public.chat_messages enable row level security;
alter table public.chat_state enable row level security;

revoke all on public.chat_secret from anon, authenticated;
revoke all on public.chat_messages from anon, authenticated;
revoke all on public.chat_state from anon, authenticated;

do $$
begin
  if to_regclass('public.chat_messages_id_seq') is not null then
    revoke all on sequence public.chat_messages_id_seq from anon, authenticated;
  end if;
end $$;

-- Verify both the shared password and the identity-specific code.
create or replace function public.chat_check(
  p_secret text,
  p_gate_code text,
  p_me text
) returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_secret_hash text;
  v_gate_hash text;
begin
  if p_me not in ('koorosh', 'sama') or p_secret is null or p_gate_code is null then
    perform pg_sleep(1);
    raise exception 'forbidden';
  end if;

  select secret_hash,
         case when p_me = 'koorosh' then koorosh_gate_hash
              when p_me = 'sama' then sama_gate_hash
         end
    into v_secret_hash, v_gate_hash
  from public.chat_secret
  where id = 1;

  if v_secret_hash is null
     or v_gate_hash is null
     or v_secret_hash <> extensions.crypt(p_secret, v_secret_hash)
     or v_gate_hash <> extensions.crypt(p_gate_code, v_gate_hash) then
    perform pg_sleep(1);
    raise exception 'forbidden';
  end if;
end;
$$;

-- Send a message
create or replace function public.chat_send(
  p_secret text,
  p_gate_code text,
  p_sender text,
  p_body text
) returns bigint
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  new_id bigint;
begin
  perform public.chat_check(p_secret, p_gate_code, p_sender);

  if p_body is null or char_length(trim(p_body)) = 0
     or char_length(p_body) > 2000 then
    raise exception 'invalid message';
  end if;

  insert into public.chat_messages (sender, body)
  values (p_sender, p_body)
  returning id into new_id;

  return new_id;
end;
$$;

-- Fetch messages newer than p_after and the other person's read position
create or replace function public.chat_poll(
  p_secret text,
  p_gate_code text,
  p_after bigint,
  p_me text
) returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  perform public.chat_check(p_secret, p_gate_code, p_me);

  return jsonb_build_object(
    'messages',
    coalesce((
      select jsonb_agg(to_jsonb(x) order by x.id)
      from (
        select id, sender, body, created_at
        from public.chat_messages
        where id > coalesce(p_after, 0)
        order by id desc
        limit 100
      ) x
    ), '[]'::jsonb),
    'other_seen',
    coalesce((
      select last_seen_id
      from public.chat_state
      where reader <> p_me
      limit 1
    ), 0)
  );
end;
$$;

-- Update read status
create or replace function public.chat_mark(
  p_secret text,
  p_gate_code text,
  p_me text,
  p_id bigint
) returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  perform public.chat_check(p_secret, p_gate_code, p_me);

  if p_id is null or p_id < 0 then
    raise exception 'invalid message id';
  end if;

  insert into public.chat_state (reader, last_seen_id)
  values (p_me, p_id)
  on conflict (reader) do update
    set last_seen_id = greatest(public.chat_state.last_seen_id, excluded.last_seen_id);
end;
$$;

-- Only anonymous browser clients may call these RPCs.
revoke all on function public.chat_check(text, text, text) from public, anon, authenticated;
revoke all on function public.chat_send(text, text, text, text) from public, anon, authenticated;
revoke all on function public.chat_poll(text, text, bigint, text) from public, anon, authenticated;
revoke all on function public.chat_mark(text, text, text, bigint) from public, anon, authenticated;

grant execute on function public.chat_send(text, text, text, text) to anon;
grant execute on function public.chat_poll(text, text, bigint, text) to anon;
grant execute on function public.chat_mark(text, text, text, bigint) to anon;

-- NOTE: Do not put a service_role / secret API key in the website.
