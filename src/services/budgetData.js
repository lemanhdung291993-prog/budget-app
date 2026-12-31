import { supabase } from '../lib/supabase';

function transactionFromRow(row) {
  return {
    id: row.id,
    title: row.title,
    amount: Number(row.amount),
    category: row.category,
    account: row.account,
    note: row.note,
    date: row.transaction_date,
    time: row.transaction_time || '',
    recurrence: row.recurrence,
    icon: row.icon,
  };
}

function transactionToRow(transaction, userId) {
  return {
    user_id: userId,
    title: transaction.title,
    amount: transaction.amount,
    category: transaction.category,
    account: transaction.account,
    note: transaction.note || '',
    transaction_date: transaction.date,
    transaction_time: transaction.time || null,
    recurrence: transaction.recurrence || 'none',
    icon: transaction.icon || '●',
  };
}

async function loadNames(table, userId) {
  const { data, error } = await supabase
    .from(table)
    .select('name')
    .eq('user_id', userId)
    .order('name');
  if (error) throw error;
  return data.map(row => row.name);
}

async function loadCategories(userId) {
  const { data, error } = await supabase
    .from('categories')
    .select('name, icon')
    .eq('user_id', userId)
    .order('name');
  if (error) throw error;
  return {
    categories: data.map(row => row.name),
    categoryIcons: Object.fromEntries(data.map(row => [row.name, row.icon])),
  };
}

export async function loadBudget(userId) {
  const { data: rows, error } = await supabase
    .from('transactions')
    .select('*')
    .eq('user_id', userId)
    .order('transaction_date', { ascending: false });
  if (error) throw error;

  const [{ categories, categoryIcons }, accounts] = await Promise.all([
    loadCategories(userId),
    loadNames('accounts', userId),
  ]);

  return { transactions: rows.map(transactionFromRow), categories, categoryIcons, accounts };
}

export async function loadMonthlyBudget(userId, month) {
  const { data: exactBudget, error: exactError } = await supabase
    .from('monthly_budgets')
    .select('budget_amount, repeat_monthly, budget_month')
    .eq('user_id', userId)
    .eq('budget_month', `${month}-01`)
    .maybeSingle();
  if (exactError) throw exactError;
  if (exactBudget) {
    return {
      amount: Number(exactBudget.budget_amount),
      repeatMonthly: exactBudget.repeat_monthly,
      sourceMonth: exactBudget.budget_month.slice(0, 7),
    };
  }

  const { data: recurringBudget, error: recurringError } = await supabase
    .from('monthly_budgets')
    .select('budget_amount, repeat_monthly, budget_month')
    .eq('user_id', userId)
    .eq('repeat_monthly', true)
    .lt('budget_month', `${month}-01`)
    .order('budget_month', { ascending: false })
    .limit(1)
    .maybeSingle();
  if (recurringError) throw recurringError;
  return recurringBudget ? {
    amount: Number(recurringBudget.budget_amount),
    repeatMonthly: true,
    sourceMonth: recurringBudget.budget_month.slice(0, 7),
  } : null;
}

export async function saveMonthlyBudget(userId, month, amount, repeatMonthly) {
  const { error } = await supabase
    .from('monthly_budgets')
    .upsert({
      user_id: userId,
      budget_month: `${month}-01`,
      budget_amount: amount,
      repeat_monthly: repeatMonthly,
    }, { onConflict: 'user_id,budget_month' });
  if (error) throw error;
}

export async function deleteMonthlyBudget(userId, month) {
  const { error } = await supabase
    .from('monthly_budgets')
    .delete()
    .eq('user_id', userId)
    .eq('budget_month', `${month}-01`);
  if (error) throw error;
}

export async function saveTransactionRecord(transaction, userId) {
  const query = transaction.id
    ? supabase.from('transactions').update(transactionToRow(transaction, userId)).eq('id', transaction.id).eq('user_id', userId)
    : supabase.from('transactions').insert(transactionToRow(transaction, userId));
  const { data, error } = await query.select().single();
  if (error) throw error;
  return transactionFromRow(data);
}

export async function splitRecurringTransaction(transactionId, occurrenceDate, transaction) {
  const { error } = await supabase.rpc('split_monthly_transaction', {
    p_transaction_id: String(transactionId),
    p_occurrence_date: occurrenceDate,
    p_transaction: {
      title: transaction.title,
      amount: transaction.amount,
      category: transaction.category,
      account: transaction.account,
      note: transaction.note || '',
      date: transaction.date,
      time: transaction.time || null,
      recurrence: transaction.recurrence || 'none',
      icon: transaction.icon || '●',
    },
  });
  if (error) throw error;
}

export async function deleteTransactionRecord(id, userId) {
  const { error } = await supabase
    .from('transactions')
    .delete()
    .eq('id', id)
    .eq('user_id', userId);
  if (error) throw error;
}

export async function deleteMonthlyTransactionFromOccurrence(transactionId, occurrenceDate) {
  const { error } = await supabase.rpc('delete_monthly_transaction_from_occurrence', {
    p_transaction_id: String(transactionId),
    p_occurrence_date: occurrenceDate,
  });
  if (error) throw error;
}

export async function saveNames(table, previousNames, nextNames, userId) {
  const { error: upsertError } = await supabase
    .from(table)
    .upsert(nextNames.map(name => ({ user_id: userId, name })), { onConflict: 'user_id,name' });
  if (upsertError) throw upsertError;

  const removedNames = previousNames.filter(name => !nextNames.includes(name));
  for (const name of removedNames) {
    const { error } = await supabase
      .from(table)
      .delete()
      .eq('user_id', userId)
      .eq('name', name);
    if (error) throw error;
  }
}

export async function saveCategories(previousNames, nextNames, categoryIcons, userId) {
  const { error: upsertError } = await supabase
    .from('categories')
    .upsert(nextNames.map(name => ({
      user_id: userId,
      name,
      icon: categoryIcons[name] || 'CircleHelp',
    })), { onConflict: 'user_id,name' });
  if (upsertError) throw upsertError;

  const removedNames = previousNames.filter(name => !nextNames.includes(name));
  for (const name of removedNames) {
    const { error } = await supabase
      .from('categories')
      .delete()
      .eq('user_id', userId)
      .eq('name', name);
    if (error) throw error;
  }
}
