# S&T Snacks · Mini Donuts & Beignets

## Connect Supabase

The site uses Supabase for authentication, menu prices, and order storage. It
does not contain a database password or service-role key. The browser uses only
the project's public publishable/anon key; database access is restricted by
Row Level Security and the order RPC functions.

1. Create a Supabase project at [supabase.com](https://supabase.com/).
2. In the Supabase SQL Editor, run [`supabase/schema.sql`](./supabase/schema.sql).
   If the project is already set up, run the updated schema again to apply
   database-side checkout validation and payment authorization changes.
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
