create table if not exists public.staff_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null,
  role text not null check (role in ('manager', 'staff')),
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.menu_items (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  category text not null default 'Khác',
  unit_price bigint not null check (unit_price >= 0),
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.club_tables (
  table_id text primary key,
  table_name text not null,
  zone text not null,
  is_active boolean not null default true
);

insert into public.club_tables (table_id, table_name, zone) values
  ('VIP-01', 'VIP 01', 'VIP'),
  ('VIP-02', 'VIP 02', 'VIP'),
  ('SF-01', 'SOFA 01', 'Sofa'),
  ('SF-02', 'SOFA 02', 'Sofa'),
  ('SF-03', 'SOFA 03', 'Sofa'),
  ('ST-01', 'STD 01', 'Standard'),
  ('ST-02', 'STD 02', 'Standard'),
  ('ST-03', 'STD 03', 'Standard'),
  ('ST-04', 'STD 04', 'Standard'),
  ('BAR-L1', 'L1', 'Bar Trái'),
  ('BAR-L2', 'L2', 'Bar Trái'),
  ('BAR-L3', 'L3', 'Bar Trái'),
  ('BAR-L4', 'L4', 'Bar Trái'),
  ('BAR-L5', 'L5', 'Bar Trái'),
  ('BAR-R1', 'R1', 'Bar Phải'),
  ('BAR-R2', 'R2', 'Bar Phải'),
  ('BAR-R3', 'R3', 'Bar Phải'),
  ('BAR-R4', 'R4', 'Bar Phải'),
  ('BAR-R5', 'R5', 'Bar Phải')
on conflict (table_id) do update
set table_name = excluded.table_name, zone = excluded.zone, is_active = true;

create table if not exists public.club_bookings (
  order_code text primary key,
  customer_token_hash text not null,
  customer_name text not null,
  phone text not null,
  table_id text not null,
  table_name text not null,
  table_zone text not null,
  booking_date date not null,
  booking_time text not null,
  deposit_amount bigint not null check (deposit_amount >= 0),
  preordered_items jsonb not null default '[]'::jsonb,
  status text not null default 'open' check (status in ('open', 'closed', 'cancelled')),
  created_at timestamptz not null default now()
);

create table if not exists public.club_bill_items (
  id uuid primary key default gen_random_uuid(),
  order_code text not null references public.club_bookings(order_code),
  menu_item_id uuid references public.menu_items(id) on delete set null,
  item_name text not null,
  unit_price bigint not null check (unit_price >= 0),
  quantity integer not null check (quantity > 0),
  added_by uuid not null references public.staff_profiles(user_id),
  created_at timestamptz not null default now(),
  voided_at timestamptz,
  voided_by uuid references public.staff_profiles(user_id)
);

create table if not exists public.club_bill_payments (
  id uuid primary key default gen_random_uuid(),
  order_code text not null references public.club_bookings(order_code),
  method text not null check (method in ('cash', 'sepay')),
  amount bigint not null check (amount > 0),
  reference text not null unique,
  status text not null default 'pending' check (status in ('pending', 'paid', 'expired')),
  recorded_by uuid references public.staff_profiles(user_id),
  created_at timestamptz not null default now(),
  paid_at timestamptz
);

create index if not exists club_bill_items_order_code_idx
  on public.club_bill_items(order_code, created_at);
create index if not exists club_bill_payments_order_code_idx
  on public.club_bill_payments(order_code, status);
create unique index if not exists one_open_booking_per_table_and_date
  on public.club_bookings(booking_date, table_id)
  where status = 'open';
create unique index if not exists one_pending_sepay_payment_per_booking
  on public.club_bill_payments(order_code)
  where method = 'sepay' and status = 'pending';

create or replace function public.has_staff_role(allowed_roles text[])
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.staff_profiles
    where user_id = auth.uid()
      and is_active
      and role = any (allowed_roles)
  );
$$;

alter table public.staff_profiles enable row level security;
alter table public.menu_items enable row level security;
alter table public.club_tables enable row level security;
alter table public.club_bookings enable row level security;
alter table public.club_bill_items enable row level security;
alter table public.club_bill_payments enable row level security;

revoke all on public.staff_profiles from anon, authenticated;
revoke all on public.menu_items from anon, authenticated;
revoke all on public.club_tables from anon, authenticated;
revoke all on public.club_bookings from anon, authenticated;
revoke all on public.club_bill_items from anon, authenticated;
revoke all on public.club_bill_payments from anon, authenticated;
revoke all on function public.has_staff_role(text[]) from public, anon;
grant execute on function public.has_staff_role(text[]) to authenticated;

drop policy if exists staff_profiles_self_read on public.staff_profiles;
create policy staff_profiles_self_read on public.staff_profiles
  for select to authenticated
  using (user_id = auth.uid());

drop policy if exists staff_menu_read on public.menu_items;
create policy staff_menu_read on public.menu_items
  for select to authenticated
  using (public.has_staff_role(array['manager', 'staff']));

drop policy if exists manager_menu_write on public.menu_items;
create policy manager_menu_write on public.menu_items
  for all to authenticated
  using (public.has_staff_role(array['manager']))
  with check (public.has_staff_role(array['manager']));

drop policy if exists staff_booking_read on public.club_bookings;
create policy staff_booking_read on public.club_bookings
  for select to authenticated
  using (public.has_staff_role(array['manager', 'staff']));

drop policy if exists staff_bill_items_access on public.club_bill_items;
create policy staff_bill_items_access on public.club_bill_items
  for all to authenticated
  using (public.has_staff_role(array['manager', 'staff']))
  with check (public.has_staff_role(array['manager', 'staff']));

drop policy if exists staff_bill_payments_access on public.club_bill_payments;
create policy staff_bill_payments_access on public.club_bill_payments
  for all to authenticated
  using (public.has_staff_role(array['manager', 'staff']))
  with check (public.has_staff_role(array['manager', 'staff']));
