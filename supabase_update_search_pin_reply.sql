-- =====================================================================
-- آپدیت چت: جست‌وجوی کل پیام‌ها، پین کردن، ریپلای
-- این فایل رو «بعد از» supabase_setup_secure.sql و supabase_update_edit_delete_reset.sql
-- توی Supabase → SQL Editor اجرا کن.
-- چند بار اجرا کردنش مشکلی ایجاد نمی‌کنه (idempotent) و پیام‌های قبلی پاک نمی‌شن.
-- =====================================================================

-- ستون‌های جدید
alter table public.chat_messages add column if not exists reply_to  bigint;
alter table public.chat_messages add column if not exists pinned_at timestamptz;

create index if not exists chat_messages_pinned_idx
  on public.chat_messages (pinned_at) where pinned_at is not null;

-- ---------------------------------------------------------------------
-- یکدست‌سازی متن فارسی برای جست‌وجو (ي→ی ، ك→ک ، ة→ه ، ارقام عربی/فارسی→انگلیسی ، نیم‌فاصله→فاصله)
-- طول متن تغییر نمی‌کنه (هر کاراکتر دقیقاً با یک کاراکتر عوض می‌شه)
-- ---------------------------------------------------------------------
create or replace function public.chat_norm(p text)
returns text
language sql
stable
set search_path = public
as $$
  select translate(
    lower(coalesce(p, '')),
    E'يكة٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹‌',
    E'یکه' || '01234567890123456789' || ' '
  );
$$;

-- ---------------------------------------------------------------------
-- chat_poll: مثل قبل + reply_to / pinned_at / خلاصه‌ی پیامِ ریپلای‌شده
-- پیام‌های پین‌شده همیشه توی بارگذاری اول میان (حتی قدیمی‌ها)
-- ---------------------------------------------------------------------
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
      select jsonb_agg(to_jsonb(x) order by x.rev)
      from (
        select m.id, m.sender,
               case when m.deleted then '' else m.body end as body,
               m.created_at, m.edited_at, m.deleted, m.rev,
               m.reply_to, m.pinned_at,
               (select r.sender from public.chat_messages r
                 where r.id = m.reply_to and not r.deleted) as reply_sender,
               (select left(r.body, 120) from public.chat_messages r
                 where r.id = m.reply_to and not r.deleted) as reply_snip
        from public.chat_messages m
        where case
                when coalesce(p_after, 0) = 0 then
                  not m.deleted
                  and (
                    m.pinned_at is not null
                    or m.id in (
                      select id from public.chat_messages
                      where not deleted
                      order by id desc
                      limit 200
                    )
                  )
                else m.rev > p_after
              end
        order by m.rev
      ) x
    ), '[]'::jsonb),
    'other_seen',
    coalesce((
      select last_seen_id
      from public.chat_state
      where reader <> p_me
      limit 1
    ), 0),
    'epoch',
    coalesce((select epoch from public.chat_secret where id = 1), 0)
  );
end;
$$;

-- ---------------------------------------------------------------------
-- ارسال پیام با ریپلای (پیام عادی همچنان با chat_send قبلی فرستاده می‌شه)
-- ---------------------------------------------------------------------
create or replace function public.chat_send_reply(
  p_secret text,
  p_gate_code text,
  p_me text,
  p_body text,
  p_reply_to bigint
) returns bigint
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_id bigint;
  v_reply bigint;
begin
  perform public.chat_check(p_secret, p_gate_code, p_me);

  if p_body is null or char_length(trim(p_body)) = 0 or char_length(p_body) > 2000 then
    raise exception 'invalid message';
  end if;

  if p_reply_to is not null and exists (
    select 1 from public.chat_messages where id = p_reply_to and not deleted
  ) then
    v_reply := p_reply_to;
  end if;

  insert into public.chat_messages (sender, body, reply_to)
  values (p_me, p_body, v_reply)
  returning id into v_id;

  return v_id;
end;
$$;

-- ---------------------------------------------------------------------
-- پین / برداشتن پین (هر دو نفر می‌تونن؛ برای هر دو نفر نمایش داده می‌شه). حداکثر ۱۰ پین
-- ---------------------------------------------------------------------
create or replace function public.chat_pin(
  p_secret text,
  p_gate_code text,
  p_me text,
  p_id bigint,
  p_pinned boolean
) returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  perform public.chat_check(p_secret, p_gate_code, p_me);

  if p_pinned
     and not exists (select 1 from public.chat_messages where id = p_id and pinned_at is not null)
     and (select count(*) from public.chat_messages where pinned_at is not null and not deleted) >= 10 then
    raise exception 'too many pins';
  end if;

  update public.chat_messages
     set pinned_at = case when p_pinned then coalesce(pinned_at, now()) else null end,
         rev = nextval('public.chat_rev_seq')
   where id = p_id
     and not deleted;

  if not found then
    raise exception 'not allowed';
  end if;
end;
$$;

-- ---------------------------------------------------------------------
-- جست‌وجو توی «همه‌ی» پیام‌ها (تا ۱۰۰ نتیجه‌ی جدیدتر)
-- ---------------------------------------------------------------------
create or replace function public.chat_search(
  p_secret text,
  p_gate_code text,
  p_me text,
  p_q text
) returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_q text;
begin
  perform public.chat_check(p_secret, p_gate_code, p_me);

  v_q := public.chat_norm(left(btrim(coalesce(p_q, '')), 100));
  if v_q = '' then
    return '[]'::jsonb;
  end if;

  return coalesce((
    select jsonb_agg(to_jsonb(x) order by x.id)
    from (
      select m.id, m.sender, m.body, m.created_at, m.edited_at,
             m.reply_to, m.pinned_at,
             (select r.sender from public.chat_messages r
               where r.id = m.reply_to and not r.deleted) as reply_sender,
             (select left(r.body, 120) from public.chat_messages r
               where r.id = m.reply_to and not r.deleted) as reply_snip
      from public.chat_messages m
      where not m.deleted
        and m.body <> '__ARROW__'
        and position(v_q in public.chat_norm(m.body)) > 0
      order by m.id desc
      limit 100
    ) x
  ), '[]'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------
-- chat_delete: مثل قبل، ولی پین پیام حذف‌شده هم برداشته می‌شه
-- ---------------------------------------------------------------------
create or replace function public.chat_delete(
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

  update public.chat_messages
     set deleted = true,
         body = '',
         pinned_at = null,
         rev = nextval('public.chat_rev_seq')
   where id = p_id
     and sender = p_me
     and not deleted;

  if not found then
    raise exception 'not allowed';
  end if;
end;
$$;

-- ---------------------------------------------------------------------
-- دسترسی‌ها: فقط کلاینت مرورگر (anon) می‌تونه این توابع رو صدا بزنه
-- ---------------------------------------------------------------------
revoke all on function public.chat_norm(text) from public, anon, authenticated;
revoke all on function public.chat_poll(text, text, bigint, text) from public, anon, authenticated;
revoke all on function public.chat_send_reply(text, text, text, text, bigint) from public, anon, authenticated;
revoke all on function public.chat_pin(text, text, text, bigint, boolean) from public, anon, authenticated;
revoke all on function public.chat_search(text, text, text, text) from public, anon, authenticated;
revoke all on function public.chat_delete(text, text, text, bigint) from public, anon, authenticated;

grant execute on function public.chat_poll(text, text, bigint, text) to anon;
grant execute on function public.chat_send_reply(text, text, text, text, bigint) to anon;
grant execute on function public.chat_pin(text, text, text, bigint, boolean) to anon;
grant execute on function public.chat_search(text, text, text, text) to anon;
grant execute on function public.chat_delete(text, text, text, bigint) to anon;
