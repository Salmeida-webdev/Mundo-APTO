-- Additive changes for SDR distribution, sale forecasts and production goals.
alter table public.crm_leads add column if not exists sdr_id uuid references public.crm_users(id);
alter table public.crm_leads add column if not exists urgent boolean not null default false;
create index if not exists crm_leads_sdr_active_idx on public.crm_leads(sdr_id, urgent desc) where deleted_at is null;
alter table public.crm_sales add column if not exists expected_payment_date date;

-- Preserve explicit assignments. Legacy leads are assigned automatically only
-- when there is exactly one active SDR. Otherwise management can distribute them.
update public.crm_leads l set sdr_id = u.id
from public.crm_users u
where l.sdr_id is null and l.deleted_at is null and u.id = l.sdr_updated_by
  and u.role = 'SDR' and u.active and u.deleted_at is null;
update public.crm_leads l set sdr_id = u.id
from public.crm_users u
where l.sdr_id is null and l.deleted_at is null and u.id = l.created_by
  and u.role = 'SDR' and u.active and u.deleted_at is null;
update public.crm_leads
set sdr_id = (select id from public.crm_users where role = 'SDR' and active and deleted_at is null limit 1)
where sdr_id is null and deleted_at is null
  and (select count(*) from public.crm_users where role = 'SDR' and active and deleted_at is null) = 1;

alter table public.crm_production_goals drop constraint if exists crm_production_goals_metric_check;
alter table public.crm_production_goals add constraint crm_production_goals_metric_check
  check (metric in ('prospections','visits','sales','appointments','folders'));

-- Retain the existing set of phases, including historical values.
do $$
declare old_expr text;
begin
  select pg_get_expr(conbin, conrelid) into old_expr from pg_constraint
    where conrelid = 'public.crm_sales'::regclass and conname = 'crm_sales_repass_status_check';
  if old_expr is null then raise exception 'Missing existing repass status constraint'; end if;
  alter table public.crm_sales drop constraint crm_sales_repass_status_check;
  execute format('alter table public.crm_sales add constraint crm_sales_repass_status_check check ((%s) or repass_status in (%L,%L,%L,%L))',
    old_expr, 'PENDÊNCIA PARA CONTABILIZAÇÃO', 'ASSINATURA DO CLIENTE SOLICITADA',
    'ASSINATURA DO CLIENTE COLETADA', 'FILA DE CONTABILIZAÇÃO');
end $$;

create or replace function public.crm_save_operation_goal(
  p_broker_id uuid,
  p_metric text,
  p_cycle text,
  p_starts_on date,
  p_ends_on date,
  p_target_count integer,
  p_actor_id uuid
)
returns public.crm_production_goals
language plpgsql
security invoker
set search_path = public
as $$
declare
  v_previous public.crm_production_goals%rowtype;
  v_saved public.crm_production_goals%rowtype;
  v_key text;
begin
  if p_broker_id is null or p_actor_id is null then raise exception 'invalid_goal_owner'; end if;
  if p_metric not in ('prospections','visits','sales','appointments','folders') then raise exception 'invalid_goal_metric'; end if;
  if p_cycle not in ('weekly','monthly') then raise exception 'invalid_goal_cycle'; end if;
  if p_target_count is null or p_target_count < 1 or p_target_count > 1000000 then raise exception 'invalid_goal_target'; end if;
  if p_cycle = 'weekly' and (extract(isodow from p_starts_on) <> 1 or p_ends_on <> p_starts_on + 6) then raise exception 'invalid_week_range'; end if;
  if p_cycle = 'monthly' and (extract(day from p_starts_on) <> 1 or p_ends_on <> (date_trunc('month', p_starts_on::timestamp) + interval '1 month - 1 day')::date) then raise exception 'invalid_month_range'; end if;

  v_key := p_broker_id::text || ':' || p_metric || ':' || p_cycle || ':' || p_starts_on::text;
  perform pg_advisory_xact_lock(hashtextextended(v_key, 0));

  select * into v_previous
  from public.crm_production_goals
  where broker_id = p_broker_id and metric = p_metric and cycle = p_cycle
    and starts_on = p_starts_on and ends_on = p_ends_on and is_current = true
  for update;

  if found then
    update public.crm_production_goals set is_current = false where id = v_previous.id;
    insert into public.crm_production_goals (broker_id, metric, cycle, starts_on, ends_on, target_count, revision, supersedes_id, is_current, created_by)
    values (p_broker_id, p_metric, p_cycle, p_starts_on, p_ends_on, p_target_count, v_previous.revision + 1, v_previous.id, true, p_actor_id)
    returning * into v_saved;
  else
    insert into public.crm_production_goals (broker_id, metric, cycle, starts_on, ends_on, target_count, revision, supersedes_id, is_current, created_by)
    values (p_broker_id, p_metric, p_cycle, p_starts_on, p_ends_on, p_target_count, 1, null, true, p_actor_id)
    returning * into v_saved;
  end if;
  return v_saved;
end;
$$;


create or replace function public.crm_delete_operation_goal(
  p_broker_id uuid,
  p_metric text,
  p_cycle text,
  p_starts_on date,
  p_ends_on date
)
returns jsonb
language plpgsql
security invoker
set search_path = public
as $$
declare
  v_deleted integer := 0;
begin
  if p_broker_id is null or p_metric not in ('prospections','visits','sales','appointments','folders')
    or p_cycle not in ('weekly','monthly') or p_starts_on is null or p_ends_on < p_starts_on then
    raise exception 'invalid_operation_goal';
  end if;

  update public.crm_production_goals
     set supersedes_id = null
   where broker_id = p_broker_id and metric = p_metric and cycle = p_cycle
     and starts_on = p_starts_on and ends_on = p_ends_on;

  delete from public.crm_production_goals
   where broker_id = p_broker_id and metric = p_metric and cycle = p_cycle
     and starts_on = p_starts_on and ends_on = p_ends_on;
  get diagnostics v_deleted = row_count;

  return jsonb_build_object('ok', true, 'deletedCount', v_deleted);
end;
$$;

