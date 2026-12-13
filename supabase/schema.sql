create table if not exists public.products (
  sku text primary key,
  name text not null unique,
  price numeric(10, 2) not null check (price >= 0),
  is_active boolean not null default true,
  sort_order integer not null default 0
);

insert into public.products (sku, name, price, sort_order)
values
  ('strawberry-glaze', 'Strawberry Glaze', 49.00, 1),
  ('choco-dip', 'Choco Dip', 39.00, 2),
  ('cinnamon-sugar', 'Cinnamon Sugar', 35.00, 3),
  ('classic-beignets', 'Classic Beignets', 40.00, 4),
  ('matcha-beignets', 'Matcha Beignets', 59.00, 5),
  ('dip-box', 'Dip Box', 149.00, 6),
  ('mineral-water', 'Mineral Water', 29.00, 7),
  ('softdrinks', 'Softdrinks', 29.00, 8)
on conflict (sku) do update
set name = excluded.name,
    price = excluded.price,
    sort_order = excluded.sort_order;

create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  order_number text not null unique default (
    'ST-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8))
  ),
  customer_id uuid references auth.users (id) on delete set null,
  customer_name text not null,
  phone text not null,
  fulfillment text not null check (fulfillment in ('pickup', 'delivery')),
  delivery_address text,
  requested_time text not null,
  notes text not null default '',
  total numeric(10, 2) not null check (total >= 0),
  payment_method text check (payment_method in ('cash', 'gcash')),
  payment_status text not null default 'pending'
    check (payment_status in ('pending', 'awaiting_confirmation', 'paid')),
  created_at timestamptz not null default now(),
  constraint delivery_address_required check (
    (fulfillment = 'delivery' and length(trim(coalesce(delivery_address, ''))) > 0)
    or (fulfillment = 'pickup' and delivery_address is null)
  )
);

create table if not exists public.order_notifications (
  id bigint generated always as identity primary key,
  order_id uuid not null references public.orders (id) on delete cascade,
  customer_id uuid references auth.users (id) on delete set null,
  order_number text not null,
  event_type text not null check (event_type in ('order_created', 'payment_status_changed')),
  payment_status text not null check (payment_status in ('pending', 'awaiting_confirmation', 'paid')),
  created_at timestamptz not null default now()
);

create table if not exists public.order_items (
  id bigint generated always as identity primary key,
  order_id uuid not null references public.orders (id) on delete cascade,
  product_sku text not null references public.products (sku),
  product_name text not null,
  unit_price numeric(10, 2) not null check (unit_price >= 0),
  quantity integer not null check (quantity between 1 and 99)
);

alter table public.products enable row level security;
alter table public.orders enable row level security;
alter table public.order_notifications enable row level security;
alter table public.order_items enable row level security;

drop policy if exists "Active products are visible to everyone" on public.products;
create policy "Active products are visible to everyone"
  on public.products for select
  to anon, authenticated
  using (is_active);

drop policy if exists "Admins can read all products" on public.products;
create policy "Admins can read all products"
  on public.products for select
  to authenticated
  using ((select auth.jwt() -> 'app_metadata' ->> 'role') = 'admin');

drop policy if exists "Admins can insert products" on public.products;
create policy "Admins can insert products"
  on public.products for insert
  to authenticated
  with check ((select auth.jwt() -> 'app_metadata' ->> 'role') = 'admin');

drop policy if exists "Admins can update products" on public.products;
create policy "Admins can update products"
  on public.products for update
  to authenticated
  using ((select auth.jwt() -> 'app_metadata' ->> 'role') = 'admin')
  with check ((select auth.jwt() -> 'app_metadata' ->> 'role') = 'admin');

revoke all on public.products, public.orders, public.order_items from anon, authenticated;
grant select on public.products to anon, authenticated;
grant insert, update on public.products to authenticated;

drop policy if exists "Customers and admins can read order notifications"
  on public.order_notifications;
create policy "Customers and admins can read order notifications"
  on public.order_notifications for select
  to authenticated
  using (
    customer_id = (select auth.uid())
    or (select auth.jwt() -> 'app_metadata' ->> 'role') = 'admin'
  );

revoke all on public.order_notifications from anon, authenticated;
grant select on public.order_notifications to authenticated;

create or replace function public.submit_order(
  p_customer_name text,
  p_phone text,
  p_fulfillment text,
  p_delivery_address text,
  p_requested_time text,
  p_notes text,
  p_items jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_item jsonb;
  v_name text;
  v_quantity integer;
  v_sku text;
  v_product_name text;
  v_price numeric(10, 2);
  v_total numeric(10, 2) := 0;
  v_lines jsonb := '[]'::jsonb;
  v_order_id uuid;
  v_order_number text;
begin
  if auth.uid() is null then
    raise exception 'Sign in to place an order.';
  end if;
  if length(trim(coalesce(p_customer_name, ''))) not between 1 and 120 then
    raise exception 'Enter a name between 1 and 120 characters.';
  end if;
  if length(regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g')) < 7 then
    raise exception 'Enter a valid phone number.';
  end if;
  if p_fulfillment is null or p_fulfillment not in ('pickup', 'delivery') then
    raise exception 'Choose pickup or delivery.';
  end if;
  if p_fulfillment = 'delivery'
     and length(trim(coalesce(p_delivery_address, ''))) not between 1 and 500 then
    raise exception 'Enter a delivery address.';
  end if;
  if p_fulfillment = 'pickup' and p_delivery_address is not null then
    raise exception 'Pickup orders cannot include a delivery address.';
  end if;
  if p_requested_time is null then
    raise exception 'Choose a valid requested time.';
  end if;
  if p_requested_time <> 'ASAP' then
    if p_requested_time !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' then
      raise exception 'Choose a valid requested time.';
    end if;
    if p_requested_time::timestamptz <= now() then
      raise exception 'Choose a future requested time.';
    end if;
  end if;
  if length(coalesce(p_notes, '')) > 1000 then
    raise exception 'Order notes must be 1000 characters or fewer.';
  end if;
  if jsonb_typeof(p_items) is distinct from 'array' then
    raise exception 'Your cart must contain between 1 and 50 items.';
  end if;
  if jsonb_array_length(p_items) not between 1 and 50 then
    raise exception 'Your cart must contain between 1 and 50 items.';
  end if;

  for v_item in
    select item.value from jsonb_array_elements(p_items) as item(value)
  loop
    if jsonb_typeof(v_item) is distinct from 'object'
       or jsonb_typeof(v_item -> 'name') is distinct from 'string'
       or jsonb_typeof(v_item -> 'quantity') is distinct from 'number'
       or (v_item ->> 'quantity') !~ '^[1-9][0-9]{0,1}$' then
      raise exception 'The cart contains an invalid item.';
    end if;

    v_name := trim(v_item ->> 'name');
    v_quantity := (v_item ->> 'quantity')::integer;
    if v_name = '' or v_quantity not between 1 and 99 then
      raise exception 'The cart contains an invalid item.';
    end if;

    select product.sku, product.name, product.price
      into v_sku, v_product_name, v_price
      from public.products as product
      where product.name = v_name and product.is_active;
    if not found then
      raise exception 'A product in your cart is no longer available.';
    end if;

    v_total := v_total + v_price * v_quantity;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'sku', v_sku,
      'name', v_product_name,
      'price', v_price,
      'quantity', v_quantity
    ));
  end loop;

  insert into public.orders (
    customer_id, customer_name, phone, fulfillment, delivery_address,
    requested_time, notes, total
  )
  values (
    auth.uid(),
    trim(p_customer_name),
    trim(p_phone),
    p_fulfillment,
    nullif(trim(coalesce(p_delivery_address, '')), ''),
    p_requested_time,
    trim(coalesce(p_notes, '')),
    v_total
  )
  returning id, order_number into v_order_id, v_order_number;

  for v_item in select item.value from jsonb_array_elements(v_lines) as item(value)
  loop
    insert into public.order_items (
      order_id, product_sku, product_name, unit_price, quantity
    )
    values (
      v_order_id,
      v_item ->> 'sku',
      v_item ->> 'name',
      (v_item ->> 'price')::numeric,
      (v_item ->> 'quantity')::integer
    );
  end loop;

  return jsonb_build_object(
    'id', v_order_id,
    'order_number', v_order_number,
    'total', v_total,
    'items', (
      select jsonb_agg(jsonb_build_object(
        'name', item.product_name,
        'price', item.unit_price,
        'quantity', item.quantity
      ) order by item.id)
      from public.order_items as item
      where item.order_id = v_order_id
    )
  );
end;
$$;

create or replace function public.admin_submit_order(
  p_customer_name text,
  p_phone text,
  p_fulfillment text,
  p_delivery_address text,
  p_notes text,
  p_items jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_item jsonb;
  v_name text;
  v_quantity integer;
  v_sku text;
  v_product_name text;
  v_price numeric(10, 2);
  v_total numeric(10, 2) := 0;
  v_lines jsonb := '[]'::jsonb;
  v_order_id uuid;
  v_order_number text;
begin
  if auth.uid() is null
     or (auth.jwt() -> 'app_metadata' ->> 'role') is distinct from 'admin' then
    raise exception 'Only admins can enter orders.';
  end if;
  if length(trim(coalesce(p_customer_name, ''))) not between 1 and 120 then
    raise exception 'Enter a name between 1 and 120 characters.';
  end if;
  if length(regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g')) < 7 then
    raise exception 'Enter a valid phone number.';
  end if;
  if p_fulfillment is null or p_fulfillment not in ('pickup', 'delivery') then
    raise exception 'Choose pickup or delivery.';
  end if;
  if p_fulfillment = 'delivery'
     and length(trim(coalesce(p_delivery_address, ''))) not between 1 and 500 then
    raise exception 'Enter a delivery address.';
  end if;
  if p_fulfillment = 'pickup' and p_delivery_address is not null then
    raise exception 'Pickup orders cannot include a delivery address.';
  end if;
  if length(coalesce(p_notes, '')) > 1000 then
    raise exception 'Order notes must be 1000 characters or fewer.';
  end if;
  if jsonb_typeof(p_items) is distinct from 'array' then
    raise exception 'Choose between 1 and 50 order items.';
  end if;
  if jsonb_array_length(p_items) not between 1 and 50 then
    raise exception 'Choose between 1 and 50 order items.';
  end if;

  for v_item in
    select item.value from jsonb_array_elements(p_items) as item(value)
  loop
    if jsonb_typeof(v_item) is distinct from 'object'
       or jsonb_typeof(v_item -> 'name') is distinct from 'string'
       or jsonb_typeof(v_item -> 'quantity') is distinct from 'number'
       or (v_item ->> 'quantity') !~ '^[1-9][0-9]{0,1}$' then
      raise exception 'The order contains an invalid item.';
    end if;

    v_name := trim(v_item ->> 'name');
    v_quantity := (v_item ->> 'quantity')::integer;
    if v_name = '' or v_quantity not between 1 and 99 then
      raise exception 'The order contains an invalid item.';
    end if;

    select product.sku, product.name, product.price
      into v_sku, v_product_name, v_price
      from public.products as product
      where product.name = v_name and product.is_active;
    if not found then
      raise exception 'A product in this order is no longer available.';
    end if;

    v_total := v_total + v_price * v_quantity;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'sku', v_sku,
      'name', v_product_name,
      'price', v_price,
      'quantity', v_quantity
    ));
  end loop;

  insert into public.orders (
    customer_id, customer_name, phone, fulfillment, delivery_address,
    requested_time, notes, total
  )
  values (
    null,
    trim(p_customer_name),
    trim(p_phone),
    p_fulfillment,
    nullif(trim(coalesce(p_delivery_address, '')), ''),
    'ASAP',
    trim(coalesce(p_notes, '')),
    v_total
  )
  returning id, order_number into v_order_id, v_order_number;

  for v_item in select item.value from jsonb_array_elements(v_lines) as item(value)
  loop
    insert into public.order_items (
      order_id, product_sku, product_name, unit_price, quantity
    )
    values (
      v_order_id,
      v_item ->> 'sku',
      v_item ->> 'name',
      (v_item ->> 'price')::numeric,
      (v_item ->> 'quantity')::integer
    );
  end loop;

  return jsonb_build_object(
    'id', v_order_id,
    'order_number', v_order_number,
    'total', v_total,
    'items', (
      select jsonb_agg(jsonb_build_object(
        'name', item.product_name,
        'price', item.unit_price,
        'quantity', item.quantity
      ) order by item.id)
      from public.order_items as item
      where item.order_id = v_order_id
    )
  );
end;
$$;

create or replace function public.notify_order_activity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    insert into public.order_notifications (
      order_id, customer_id, order_number, event_type, payment_status
    )
    values (
      new.id, new.customer_id, new.order_number, 'order_created', new.payment_status
    );
  elsif old.payment_status is distinct from new.payment_status then
    insert into public.order_notifications (
      order_id, customer_id, order_number, event_type, payment_status
    )
    values (
      new.id, new.customer_id, new.order_number, 'payment_status_changed', new.payment_status
    );
  end if;
  return new;
end;
$$;

revoke all on function public.notify_order_activity() from public, anon, authenticated;

drop trigger if exists order_activity_notification on public.orders;
create trigger order_activity_notification
  after insert or update of payment_status on public.orders
  for each row execute function public.notify_order_activity();

create or replace function public.set_order_payment(
  p_order_id uuid,
  p_method text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.orders%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Sign in to select a payment method.';
  end if;
  if p_method is null or p_method not in ('cash', 'gcash') then
    raise exception 'Choose a valid payment method.';
  end if;

  update public.orders as order_row
    set payment_method = p_method,
        payment_status = case
          when p_method = 'gcash' then 'awaiting_confirmation'
          else 'pending'
        end
    where order_row.id = p_order_id
      and order_row.customer_id = auth.uid()
      and (order_row.payment_method is null or order_row.payment_method = p_method)
  returning order_row.* into v_order;

  if not found then
    raise exception 'Order not found or a different payment method was already selected.';
  end if;

  return jsonb_build_object(
    'order_number', v_order.order_number,
    'payment_method', v_order.payment_method,
    'payment_status', v_order.payment_status
  );
end;
$$;

revoke all on function public.submit_order(text, text, text, text, text, text, jsonb)
  from public, anon, authenticated;
revoke all on function public.admin_submit_order(text, text, text, text, text, jsonb)
  from public, anon, authenticated;
revoke all on function public.set_order_payment(uuid, text)
  from public, anon, authenticated;
grant execute on function public.submit_order(text, text, text, text, text, text, jsonb)
  to authenticated;
grant execute on function public.admin_submit_order(text, text, text, text, text, jsonb)
  to authenticated;
grant execute on function public.set_order_payment(uuid, text)
  to authenticated;

do $$
begin
  if not exists (
    select 1
      from pg_publication_tables
      where pubname = 'supabase_realtime'
        and schemaname = 'public'
        and tablename = 'order_notifications'
  ) then
    if not exists (
      select 1 from pg_publication where pubname = 'supabase_realtime'
    ) then
      raise exception 'The supabase_realtime publication is missing.';
    end if;
    execute 'alter publication supabase_realtime add table public.order_notifications';
  end if;
end;
$$;
