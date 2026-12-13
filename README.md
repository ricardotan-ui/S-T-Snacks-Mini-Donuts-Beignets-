# S&T Snacks · Mini Donuts & Beignets

## Connect Supabase

The site uses Supabase for authentication, menu prices, and order storage. It
does not contain a database password or service-role key. The browser uses only
the project's public publishable/anon key; database access is restricted by
Row Level Security and the order RPC functions.

1. Create a Supabase project at [supabase.com](https://supabase.com/).
2. In the Supabase SQL Editor, run [`supabase/schema.sql`](./supabase/schema.sql).
   If the project is already set up, run the updated schema again to apply
   database-side checkout validation, payment authorization, order
   notifications, and admin product/order permissions.
3. Copy the project URL and public publishable/anon key from the project's API
   settings into [`supabase-config.js`](./supabase-config.js).
4. Serve this folder from a web server or static host and open the HTML page.
   Supabase Auth email confirmation settings control whether new users must
   confirm their email before signing in.
   The sign-up form can request another confirmation email if delivery is
   delayed. Delivery speed depends on the configured email provider; configure
   custom SMTP in Supabase for production email delivery.

Accounts created by the old browser-only version are not migrated. Customers
will need to create a new Supabase account.

The checkout sends product names and quantities only. The database looks up
current prices, calculates the total, and stores the order and item price
snapshots. Customer order records are not directly readable through the public
API. After an order is saved, customers can download a PNG e-receipt with the
order number, item quantities, and total. Payment selections are recorded as
pending or awaiting GCash confirmation; this integration does not process
payments.

## Order activity notices

The database trigger records a notice when an order is created or its
`payment_status` changes. Supabase Realtime delivers customer notices only to
the order's customer. Accounts with the trusted `app_metadata.role` value
`admin` also see the Order activity page and notices for all orders. The schema
adds the notifications table to the `supabase_realtime` publication.

To grant admin access, use the Supabase SQL Editor with the account's email:

```sql
update auth.users
set raw_app_meta_data = coalesce(raw_app_meta_data, '{}'::jsonb)
  || '{"role":"admin"}'::jsonb
where email = 'admin@example.com';
```

Replace the example email with the intended admin account, then have that
account sign out and back in to refresh its session. Do not assign the role in
user-editable metadata. To remove admin access, remove the `role` key from that
user's `raw_app_meta_data` in the SQL Editor.

Admins can add and edit products, archive or restore them, and enter pickup or
delivery orders from the Admin dashboard. Product archival keeps its SKU
available for historical order items; products are not permanently deleted.
Orders entered by an admin use the current active product prices, are saved
with an ASAP requested time, and are not linked to a customer login. Product
changes and admin order creation are enforced by row-level security and the
`admin_submit_order` database function.
