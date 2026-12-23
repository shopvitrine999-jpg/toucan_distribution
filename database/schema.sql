-- TOUCAN DISTRIBUTION – PostgreSQL / Supabase schema (v2)
-- Safe & idempotent: can run on a fresh database or upgrade an existing v1 database.
create extension if not exists pgcrypto;

do $$ begin
  create type public.app_role as enum ('admin', 'driver');
exception when duplicate_object then null;
end $$;

do $$ begin
  create type public.customer_status as enum ('pending', 'approved', 'rejected');
exception when duplicate_object then null;
end $$;

do $$ begin
  create type public.trip_status as enum ('open', 'closed', 'cancelled');
exception when duplicate_object then null;
end $$;

do $$ begin
  create type public.sale_status as enum ('draft', 'confirmed', 'cancelled');
exception when duplicate_object then null;
end $$;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null default '',
  role public.app_role not null default 'driver',
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.products (
  id uuid primary key default gen_random_uuid(),
  sku text unique,
  name text not null,
  unit text not null default 'وحدة',
  unit_price numeric(12,3) not null default 0 check (unit_price >= 0),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

-- Ensure unit_price exists when upgrading from v1
alter table public.products
  add column if not exists unit_price numeric(12,3) not null default 0 check (unit_price >= 0);

create table if not exists public.trucks (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  plate_number text,
  driver_id uuid references public.profiles(id),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.customers (
  id uuid primary key default gen_random_uuid(),
  customer_code text unique,
  name text not null,
  phone text,
  business_type text,
  address text,
  area text,
  notes text,
  status public.customer_status not null default 'pending',
  created_by uuid not null references public.profiles(id),
  approved_by uuid references public.profiles(id),
  approved_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists customers_phone_idx on public.customers(phone);
create index if not exists customers_status_idx on public.customers(status);

create table if not exists public.trips (
  id uuid primary key default gen_random_uuid(),
  truck_id uuid not null references public.trucks(id),
  driver_id uuid not null references public.profiles(id),
  status public.trip_status not null default 'open',
  started_at timestamptz not null default now(),
  closed_at timestamptz,
  notes text
);
create index if not exists trips_driver_status_idx on public.trips(driver_id, status);

create table if not exists public.trip_loads (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.trips(id) on delete cascade,
  product_id uuid not null references public.products(id),
  quantity numeric(12,2) not null check (quantity > 0),
  unique(trip_id, product_id)
);

create table if not exists public.sales (
  id uuid primary key default gen_random_uuid(),
  trip_id uuid not null references public.trips(id),
  customer_id uuid not null references public.customers(id),
  driver_id uuid not null references public.profiles(id),
  status public.sale_status not null default 'draft',
  sold_at timestamptz not null default now(),
  total numeric(12,3) not null default 0 check (total >= 0),
  notes text
);
create index if not exists sales_trip_id_idx on public.sales(trip_id);
create index if not exists sales_status_idx on public.sales(status);

create table if not exists public.sale_items (
  id uuid primary key default gen_random_uuid(),
  sale_id uuid not null references public.sales(id) on delete cascade,
  product_id uuid not null references public.products(id),
  quantity numeric(12,2) not null check (quantity > 0),
  unit_price numeric(12,3) not null check (unit_price >= 0),
  line_total numeric(12,3) generated always as (quantity * unit_price) stored
);
create index if not exists sale_items_sale_id_idx on public.sale_items(sale_id);

create table if not exists public.payments (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references public.customers(id),
  sale_id uuid references public.sales(id),
  received_by uuid not null references public.profiles(id),
  amount numeric(12,3) not null check (amount > 0),
  method text not null default 'cash',
  received_at timestamptz not null default now(),
  notes text
);

create table if not exists public.stock_movements (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id),
  trip_id uuid references public.trips(id),
  truck_id uuid references public.trucks(id),
  movement_type text not null check (movement_type in
    ('warehouse_load','sale','customer_return','warehouse_return','damage','adjustment')),
  quantity numeric(12,2) not null check (quantity > 0),
  created_by uuid not null references public.profiles(id),
  created_at timestamptz not null default now(),
  notes text
);
create index if not exists stock_movements_trip_id_idx on public.stock_movements(trip_id);

create or replace function public.current_role()
returns public.app_role
language sql stable security definer
set search_path = public
as $$
  select role from public.profiles where id = auth.uid() and active = true
$$;

create or replace function public.is_admin()
returns boolean
language sql stable security definer
set search_path = public
as $$
  select coalesce(public.current_role() = 'admin', false)
$$;

-- Create a profile automatically when an auth user is registered.
create or replace function public.handle_new_user()
returns trigger
language plpgsql security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, full_name, role)
  values (new.id, coalesce(new.raw_user_meta_data->>'full_name',''), 'driver')
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
after insert on auth.users
for each row execute procedure public.handle_new_user();

-- Automatically recalculate sales.total when sale_items change.
create or replace function public.recalculate_sale_total()
returns trigger
language plpgsql security definer
set search_path = public
as $$
declare
  v_sale_id uuid;
begin
  v_sale_id := coalesce(new.sale_id, old.sale_id);

  update public.sales
  set total = coalesce((
    select sum(line_total)
    from public.sale_items
    where sale_id = v_sale_id
  ), 0)
  where id = v_sale_id;

  if tg_op = 'UPDATE' and old.sale_id is distinct from new.sale_id then
    update public.sales
    set total = coalesce((
      select sum(line_total)
      from public.sale_items
      where sale_id = old.sale_id
    ), 0)
    where id = old.sale_id;
  end if;

  return coalesce(new, old);
end;
$$;

drop trigger if exists trg_recalculate_sale_total on public.sale_items;
create trigger trg_recalculate_sale_total
after insert or update or delete on public.sale_items
for each row execute procedure public.recalculate_sale_total();

-- Automatically insert stock_movements ('sale') when a draft sale is confirmed.
create or replace function public.handle_sale_confirmation()
returns trigger
language plpgsql security definer
set search_path = public
as $$
declare
  v_truck_id uuid;
begin
  if old.status = 'draft' and new.status = 'confirmed' then
    select t.truck_id into v_truck_id
    from public.trips t
    where t.id = new.trip_id;

    insert into public.stock_movements (
      product_id,
      trip_id,
      truck_id,
      movement_type,
      quantity,
      created_by,
      notes
    )
    select
      si.product_id,
      new.trip_id,
      v_truck_id,
      'sale',
      si.quantity,
      coalesce(auth.uid(), new.driver_id),
      'تأكيد فاتورة بيع #' || left(new.id::text, 8)
    from public.sale_items si
    where si.sale_id = new.id;
  end if;

  return new;
end;
$$;

drop trigger if exists trg_handle_sale_confirmation on public.sales;
create trigger trg_handle_sale_confirmation
after update on public.sales
for each row execute procedure public.handle_sale_confirmation();

alter table public.profiles enable row level security;
alter table public.products enable row level security;
alter table public.trucks enable row level security;
alter table public.customers enable row level security;
alter table public.trips enable row level security;
alter table public.trip_loads enable row level security;
alter table public.sales enable row level security;
alter table public.sale_items enable row level security;
alter table public.payments enable row level security;
alter table public.stock_movements enable row level security;

-- Profiles
drop policy if exists "profile read self or admin" on public.profiles;
create policy "profile read self or admin" on public.profiles
for select to authenticated using (id = auth.uid() or public.is_admin());

drop policy if exists "admin manages profiles" on public.profiles;
create policy "admin manages profiles" on public.profiles
for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Master data
drop policy if exists "authenticated read products" on public.products;
create policy "authenticated read products" on public.products
for select to authenticated using (active or public.is_admin());

drop policy if exists "admin manages products" on public.products;
create policy "admin manages products" on public.products
for all to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists "authenticated read trucks" on public.trucks;
create policy "authenticated read trucks" on public.trucks
for select to authenticated using (public.is_admin() or driver_id = auth.uid());

drop policy if exists "admin manages trucks" on public.trucks;
create policy "admin manages trucks" on public.trucks
for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Customer onboarding: driver may create pending customer; only admin can approve/edit status.
drop policy if exists "read approved customers or own pending" on public.customers;
create policy "read approved customers or own pending" on public.customers
for select to authenticated using (
  public.is_admin() or status = 'approved' or created_by = auth.uid()
);

drop policy if exists "driver creates pending customer" on public.customers;
create policy "driver creates pending customer" on public.customers
for insert to authenticated with check (
  created_by = auth.uid() and status = 'pending' and approved_by is null
);

drop policy if exists "admin manages customers" on public.customers;
create policy "admin manages customers" on public.customers
for update to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists "admin deletes customers" on public.customers;
create policy "admin deletes customers" on public.customers
for delete to authenticated using (public.is_admin());

-- Trips and trip loads
drop policy if exists "driver reads own trips" on public.trips;
create policy "driver reads own trips" on public.trips
for select to authenticated using (public.is_admin() or driver_id = auth.uid());

drop policy if exists "driver creates own trips" on public.trips;
create policy "driver creates own trips" on public.trips
for insert to authenticated with check (driver_id = auth.uid() or public.is_admin());

drop policy if exists "driver updates own trips" on public.trips;
create policy "driver updates own trips" on public.trips
for update to authenticated using (public.is_admin() or driver_id = auth.uid())
with check (public.is_admin() or driver_id = auth.uid());

drop policy if exists "trip load read" on public.trip_loads;
create policy "trip load read" on public.trip_loads
for select to authenticated using (
  public.is_admin() or exists(select 1 from public.trips t where t.id = trip_id and t.driver_id = auth.uid())
);

drop policy if exists "trip load write" on public.trip_loads;
create policy "trip load write" on public.trip_loads
for all to authenticated using (
  public.is_admin() or exists(select 1 from public.trips t where t.id = trip_id and t.driver_id = auth.uid())
) with check (
  public.is_admin() or exists(select 1 from public.trips t where t.id = trip_id and t.driver_id = auth.uid())
);

-- Sales
drop policy if exists "read own sales or admin" on public.sales;
create policy "read own sales or admin" on public.sales
for select to authenticated using (public.is_admin() or driver_id = auth.uid());

drop policy if exists "driver creates own sales" on public.sales;
create policy "driver creates own sales" on public.sales
for insert to authenticated with check (
  public.is_admin() or (
    driver_id = auth.uid() and exists (
      select 1 from public.customers c where c.id = customer_id and c.status = 'approved'
    )
  )
);

-- Fixed RLS bug: drivers can transition their own draft sales to confirmed or cancelled
drop policy if exists "driver updates own draft sales" on public.sales;
create policy "driver updates own draft sales" on public.sales
for update to authenticated
using (public.is_admin() or (driver_id = auth.uid() and status = 'draft'))
with check (public.is_admin() or (driver_id = auth.uid() and status in ('draft', 'confirmed', 'cancelled')));

drop policy if exists "sale items read via sale" on public.sale_items;
create policy "sale items read via sale" on public.sale_items
for select to authenticated using (
  public.is_admin() or exists(select 1 from public.sales s where s.id = sale_id and s.driver_id = auth.uid())
);

drop policy if exists "sale items write via sale" on public.sale_items;
create policy "sale items write via sale" on public.sale_items
for all to authenticated using (
  public.is_admin() or exists(select 1 from public.sales s where s.id = sale_id and s.driver_id = auth.uid() and s.status = 'draft')
) with check (
  public.is_admin() or exists(select 1 from public.sales s where s.id = sale_id and s.driver_id = auth.uid() and s.status = 'draft')
);

-- Payments
drop policy if exists "read own payments or admin" on public.payments;
create policy "read own payments or admin" on public.payments
for select to authenticated using (public.is_admin() or received_by = auth.uid());

drop policy if exists "driver records own payments" on public.payments;
create policy "driver records own payments" on public.payments
for insert to authenticated with check (received_by = auth.uid() or public.is_admin());

-- Stock movements
drop policy if exists "read stock movements" on public.stock_movements;
create policy "read stock movements" on public.stock_movements
for select to authenticated using (
  public.is_admin() or created_by = auth.uid()
);

drop policy if exists "create stock movements" on public.stock_movements;
create policy "create stock movements" on public.stock_movements
for insert to authenticated with check (created_by = auth.uid() or public.is_admin());

grant usage on schema public to authenticated;
grant select, insert, update, delete on all tables in schema public to authenticated;
