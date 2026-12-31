-- Store an optional time for each transaction.
alter table public.transactions
  add column if not exists transaction_time time;

-- Split a recurring series when one generated occurrence is edited:
-- materialize earlier occurrences, then start the edited series at the selected month.
create or replace function public.split_monthly_transaction(
  p_transaction_id text,
  p_occurrence_date date,
  p_transaction jsonb
)
returns void
language plpgsql
security invoker
set search_path = public
as $$
declare
  original_transaction public.transactions%rowtype;
  month_start date;
  occurrence_day integer;
  generated_date date;
begin
  -- Require an authenticated owner and lock the series while it is being split.
  if auth.uid() is null then
    raise exception 'Authentication is required to edit a recurring transaction';
  end if;

  select *
  into original_transaction
  from public.transactions
  where id::text = p_transaction_id
    and user_id = auth.uid()
    and recurrence = 'monthly'
  for update;

  if not found then
    raise exception 'The recurring transaction could not be found';
  end if;

  if p_occurrence_date is null
     or date_trunc('month', p_occurrence_date) <= date_trunc('month', original_transaction.transaction_date) then
    raise exception 'The selected date is not a generated monthly occurrence';
  end if;

  if nullif(p_transaction->>'date', '') is null
     or nullif(p_transaction->>'title', '') is null
     or nullif(p_transaction->>'account', '') is null
     or nullif(p_transaction->>'category', '') is null
     or nullif(p_transaction->>'amount', '') is null then
    raise exception 'The edited transaction is missing required fields';
  end if;

  -- Stop the original series; the earlier months are copied below as one-time rows.
  update public.transactions
  set recurrence = 'none'
  where id = original_transaction.id
    and user_id = auth.uid();

  month_start := (date_trunc('month', original_transaction.transaction_date) + interval '1 month')::date;
  while month_start < date_trunc('month', p_occurrence_date)::date loop
    -- Keep the original day when possible; clamp it for shorter months (e.g. Jan 31 -> Feb 28).
    occurrence_day := least(
      extract(day from original_transaction.transaction_date)::integer,
      extract(day from (month_start + interval '1 month - 1 day'))::integer
    );
    generated_date := make_date(
      extract(year from month_start)::integer,
      extract(month from month_start)::integer,
      occurrence_day
    );

    insert into public.transactions (
      user_id,
      title,
      amount,
      category,
      account,
      note,
      transaction_date,
      transaction_time,
      recurrence,
      icon
    ) values (
      original_transaction.user_id,
      original_transaction.title,
      original_transaction.amount,
      original_transaction.category,
      original_transaction.account,
      original_transaction.note,
      generated_date,
      original_transaction.transaction_time,
      'none',
      original_transaction.icon
    );

    month_start := (month_start + interval '1 month')::date;
  end loop;

  -- Insert the edited occurrence; it continues monthly only if Repeat is still enabled.
  insert into public.transactions (
    user_id,
    title,
    amount,
    category,
    account,
    note,
    transaction_date,
    transaction_time,
    recurrence,
    icon
  ) values (
    auth.uid(),
    p_transaction->>'title',
    (p_transaction->>'amount')::numeric,
    p_transaction->>'category',
    p_transaction->>'account',
    coalesce(p_transaction->>'note', ''),
    (p_transaction->>'date')::date,
    nullif(p_transaction->>'time', '')::time,
    coalesce(nullif(p_transaction->>'recurrence', ''), 'none'),
    coalesce(nullif(p_transaction->>'icon', ''), '●')
  );
end;
$$;

-- Only signed-in users may invoke this function; row ownership is checked above.
revoke all on function public.split_monthly_transaction(text, date, jsonb) from public;
grant execute on function public.split_monthly_transaction(text, date, jsonb) to authenticated;
