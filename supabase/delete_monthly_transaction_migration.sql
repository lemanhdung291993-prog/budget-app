-- Deleting a generated monthly occurrence preserves prior months and removes this month forward.
create or replace function public.delete_monthly_transaction_from_occurrence(
  p_transaction_id text,
  p_occurrence_date date
)
returns void
language plpgsql
security invoker
set search_path = public
as $$
declare
  original_transaction public.transactions%rowtype;
  occurrence_month date;
  month_start date;
  occurrence_day integer;
  expected_date date;
begin
  if auth.uid() is null then
    raise exception 'Authentication is required to delete a recurring transaction';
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

  if p_occurrence_date is null then
    raise exception 'The occurrence date is required';
  end if;

  occurrence_month := date_trunc('month', p_occurrence_date)::date;
  if occurrence_month < date_trunc('month', original_transaction.transaction_date)::date then
    raise exception 'The selected date is before this recurring series starts';
  end if;

  occurrence_day := least(
    extract(day from original_transaction.transaction_date)::integer,
    extract(day from (occurrence_month + interval '1 month - 1 day'))::integer
  );
  expected_date := make_date(
    extract(year from occurrence_month)::integer,
    extract(month from occurrence_month)::integer,
    occurrence_day
  );
  if p_occurrence_date <> expected_date then
    raise exception 'The selected date is not an occurrence in this monthly series';
  end if;

  if occurrence_month = date_trunc('month', original_transaction.transaction_date)::date then
    -- There are no earlier occurrences, so remove the original occurrence and its future series.
    delete from public.transactions
    where id = original_transaction.id
      and user_id = auth.uid();
    return;
  end if;

  -- Keep the original occurrence as a one-time transaction before stopping the series.
  update public.transactions
  set recurrence = 'none'
  where id = original_transaction.id
    and user_id = auth.uid();

  -- Save every occurrence before the selected month as a one-time transaction.
  month_start := (
    date_trunc('month', original_transaction.transaction_date) + interval '1 month'
  )::date;
  while month_start < occurrence_month loop
    occurrence_day := least(
      extract(day from original_transaction.transaction_date)::integer,
      extract(day from (month_start + interval '1 month - 1 day'))::integer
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
      make_date(
        extract(year from month_start)::integer,
        extract(month from month_start)::integer,
        occurrence_day
      ),
      original_transaction.transaction_time,
      'none',
      original_transaction.icon
    );

    month_start := (month_start + interval '1 month')::date;
  end loop;

  -- The original row is now a one-time transaction; no row remains to generate later months.
end;
$$;

revoke all on function public.delete_monthly_transaction_from_occurrence(text, date) from public;
grant execute on function public.delete_monthly_transaction_from_occurrence(text, date) to authenticated;
