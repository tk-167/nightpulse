import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { test } from 'node:test';
import { createPaymentServer, hasMatchingTransaction } from './server.js';

const ORDER_CODE = 'LV1010123456789ABCDEF';

async function startServer(t, options = {}) {
  const server = createPaymentServer(options);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise((resolve) => server.close(resolve)));
  const address = server.address();
  return `http://127.0.0.1:${address.port}`;
}

test('matches only an incoming transaction with the reference and required amount', () => {
  const transactions = [
    { transaction_content: `Thanh toan ${ORDER_CODE}`, amount_in: '12000' },
    { transaction_content: 'Different reference', amount_in: 100000 },
  ];

  assert.equal(hasMatchingTransaction(transactions, ORDER_CODE, 12000), true);
  assert.equal(hasMatchingTransaction(transactions, ORDER_CODE, 12001), false);
  assert.equal(hasMatchingTransaction(transactions, 'LV101FEDCBA9876543210', 1), false);
});

test('returns only the payment status and queries the configured SePay account', async (t) => {
  let upstreamCalls = 0;
  const baseUrl = await startServer(t, {
    env: {
      SEPAY_API_TOKEN: 'test-token',
      SEPAY_ACCOUNT_NUMBER: '0905278153',
    },
    fetchImpl: async (url, options) => {
      upstreamCalls += 1;
      assert.equal(url.searchParams.get('account_number'), '0905278153');
      assert.equal(url.searchParams.get('limit'), '15');
      assert.equal(options.headers.Authorization, 'Bearer test-token');
      return new Response(
        JSON.stringify({
          transactions: [
            {
              transaction_content: `Thanh toan ${ORDER_CODE}`,
              amount_in: '12000',
            },
          ],
        }),
        { status: 200 },
      );
    },
  });

  const response = await fetch(
    `${baseUrl}/api/payments/status?orderCode=${ORDER_CODE}&amount=12000`,
  );
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { paid: true });
  assert.equal(upstreamCalls, 1);
});

test('supports the legacy app route and order code for an active payment dialog', async (t) => {
  const legacyOrderCode = 'LV101VIP014321';
  const baseUrl = await startServer(t, {
    env: {
      SEPAY_API_TOKEN: 'test-token',
      SEPAY_ACCOUNT_NUMBER: '0905278153',
    },
    fetchImpl: async () => new Response(
      JSON.stringify({
        transactions: [
          {
            transaction_content: `Thanh toan ${legacyOrderCode}`,
            amount_in: '12000',
          },
        ],
      }),
      { status: 200 },
    ),
  });

  const response = await fetch(
    `${baseUrl}/api/payments/verify?orderCode=${legacyOrderCode}&expectedAmount=12000&accountNumber=0905278153`,
  );
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { paid: true });
});

test('rejects invalid payment references before calling SePay', async (t) => {
  let upstreamCalls = 0;
  const baseUrl = await startServer(t, {
    env: {
      SEPAY_API_TOKEN: 'test-token',
      SEPAY_ACCOUNT_NUMBER: '0905278153',
    },
    fetchImpl: async () => {
      upstreamCalls += 1;
      throw new Error('Should not be called for invalid input.');
    },
  });

  const response = await fetch(
    `${baseUrl}/api/payments/status?orderCode=invalid&amount=12000`,
  );
  assert.equal(response.status, 400);
  assert.equal(upstreamCalls, 0);
});

test('does not call SePay when the server token is missing', async (t) => {
  let upstreamCalls = 0;
  const baseUrl = await startServer(t, {
    env: {},
    fetchImpl: async () => {
      upstreamCalls += 1;
      throw new Error('Should not be called without server credentials.');
    },
  });

  const response = await fetch(
    `${baseUrl}/api/payments/status?orderCode=${ORDER_CODE}&amount=12000`,
  );
  assert.equal(response.status, 503);
  assert.deepEqual(await response.json(), {
    error: 'Payment verification is not configured on the server.',
  });
  assert.equal(upstreamCalls, 0);
});

test('requires a staff access token before exposing staff data', async (t) => {
  const baseUrl = await startServer(t, { env: {} });

  const response = await fetch(`${baseUrl}/api/staff/menu`);
  assert.equal(response.status, 401);
  assert.deepEqual(await response.json(), {
    error: 'Please sign in with a staff account.',
  });
});

test('allows managers to edit menu items but blocks regular staff', async (t) => {
  const menuItemId = '123e4567-e89b-12d3-a456-426614174000';
  let role = 'manager';
  let updateCalls = 0;
  const baseUrl = await startServer(t, {
    env: {
      SUPABASE_URL: 'https://project.supabase.test',
      SUPABASE_ANON_KEY: 'public-key',
      SUPABASE_SERVICE_ROLE_KEY: 'server-only-key',
    },
    fetchImpl: async (url, options) => {
      if (url.pathname === '/auth/v1/user') {
        return new Response(JSON.stringify({ id: 'staff-user-id' }), {
          status: 200,
        });
      }
      if (url.pathname === '/rest/v1/staff_profiles') {
        return new Response(
          JSON.stringify([{
            user_id: 'staff-user-id',
            full_name: 'Test Staff',
            role,
            is_active: true,
          }]),
          { status: 200 },
        );
      }
      if (
        url.pathname === '/rest/v1/menu_items' &&
        options.method === 'PATCH'
      ) {
        updateCalls += 1;
        assert.equal(url.searchParams.get('id'), `eq.${menuItemId}`);
        assert.equal(options.headers.Authorization, 'Bearer server-only-key');
        assert.deepEqual(JSON.parse(options.body), {
          name: 'Updated Dish',
          category: 'Đồ ăn',
          unit_price: 125000,
        });
        return new Response(JSON.stringify([{
          id: menuItemId,
          name: 'Updated Dish',
          category: 'Đồ ăn',
          unit_price: 125000,
          is_active: true,
        }]), { status: 200 });
      }
      throw new Error(`Unexpected upstream request: ${url}`);
    },
  });

  const request = () => fetch(`${baseUrl}/api/staff/menu/${menuItemId}`, {
    method: 'PATCH',
    headers: {
      Authorization: 'Bearer test-access-token',
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({
      name: 'Updated Dish',
      category: 'Đồ ăn',
      unitPrice: 125000,
    }),
  });

  const managerResponse = await request();
  assert.equal(managerResponse.status, 200);
  assert.equal((await managerResponse.json()).item.name, 'Updated Dish');

  role = 'staff';
  const staffResponse = await request();
  assert.equal(staffResponse.status, 403);
  assert.equal(updateCalls, 1);
});

test('returns both catalog and discounted menu prices for manager editing', async (t) => {
  const baseUrl = await startServer(t, {
    env: {
      SUPABASE_URL: 'https://project.supabase.test',
      SUPABASE_ANON_KEY: 'public-key',
      SUPABASE_SERVICE_ROLE_KEY: 'server-only-key',
      DEMO_PRICE_DISCOUNT_PERCENT: '95',
    },
    fetchImpl: async (url) => {
      if (url.pathname === '/auth/v1/user') {
        return new Response(JSON.stringify({ id: 'manager-user-id' }), {
          status: 200,
        });
      }
      if (url.pathname === '/rest/v1/staff_profiles') {
        return new Response(JSON.stringify([{
          user_id: 'manager-user-id',
          full_name: 'Test Manager',
          role: 'manager',
          is_active: true,
        }]), { status: 200 });
      }
      if (url.pathname === '/rest/v1/menu_items') {
        return new Response(JSON.stringify([{
          id: '123e4567-e89b-12d3-a456-426614174000',
          name: 'Dish',
          category: 'Đồ ăn',
          unit_price: 100000,
          is_active: true,
        }]), { status: 200 });
      }
      throw new Error(`Unexpected upstream request: ${url}`);
    },
  });

  const response = await fetch(`${baseUrl}/api/staff/menu`, {
    headers: { Authorization: 'Bearer test-access-token' },
  });
  assert.equal(response.status, 200);
  const data = await response.json();
  assert.equal(data.menu[0].catalog_unit_price, 100000);
  assert.equal(data.menu[0].unit_price, 5000);
});

test('does not reveal a customer bill without its private booking token', async (t) => {
  const baseUrl = await startServer(t, { env: {} });

  const response = await fetch(
    `${baseUrl}/api/customer/bills/${ORDER_CODE}`,
  );
  assert.equal(response.status, 404);
  assert.deepEqual(await response.json(), { error: 'Bill not found.' });
});

test('syncs a booking only after the backend confirms its deposit', async (t) => {
  const accessToken = 'a'.repeat(64);
  const calls = [];
  const baseUrl = await startServer(t, {
    env: {
      SEPAY_API_TOKEN: 'test-token',
      SEPAY_ACCOUNT_NUMBER: '0905278153',
      SEPAY_API_URL: 'https://sepay.test/transactions',
      SUPABASE_URL: 'https://project.supabase.test',
      SUPABASE_ANON_KEY: 'public-key',
      SUPABASE_SERVICE_ROLE_KEY: 'server-only-key',
    },
    fetchImpl: async (url, options) => {
      calls.push({ url: String(url), options });
      if (String(url).startsWith('https://sepay.test/')) {
        return new Response(
          JSON.stringify({
            transactions: [
              {
                transaction_content: `Thanh toan ${ORDER_CODE}`,
                amount_in: '150000',
              },
            ],
          }),
          { status: 200 },
        );
      }
      if (String(url).includes('/rest/v1/club_tables?')) {
        return new Response(
          JSON.stringify([
            { table_id: 'VIP-01', table_name: 'VIP 01', zone: 'VIP' },
          ]),
          { status: 200 },
        );
      }
      if (String(url).includes('/rest/v1/club_bookings?')) {
        return new Response('[]', { status: 200 });
      }
      if (String(url).includes('/rest/v1/club_bookings')) {
        assert.equal(
          options.headers.Authorization,
          'Bearer server-only-key',
        );
        return new Response(null, { status: 201 });
      }
      throw new Error(`Unexpected upstream request: ${url}`);
    },
  });

  const response = await fetch(`${baseUrl}/api/bookings/confirm`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      orderCode: ORDER_CODE,
      accessToken,
      customerName: 'Nguyễn An',
      phone: '0901234567',
      tableId: 'VIP-01',
      tableName: 'VIP 01',
      tableZone: 'VIP',
      bookingDate: '2026-12-01',
      bookingTime: '03:00',
      depositAmount: 150000,
      preorderedItems: [],
    }),
  });
  assert.equal(response.status, 201);
  assert.deepEqual(await response.json(), { ok: true });
  assert.equal(calls.length, 4);
  const insertCall = calls.find(
    ({ url, options }) =>
      url.includes('/rest/v1/club_bookings') && options.method === 'POST',
  );
  const storedBooking = JSON.parse(insertCall.options.body);
  assert.equal(
    storedBooking.customer_token_hash,
    createHash('sha256').update(accessToken).digest('hex'),
  );
  assert.equal('accessToken' in storedBooking, false);
  assert.equal(storedBooking.table_name, 'VIP 01');
});

test('rejects booking times outside the overnight operating window', async (t) => {
  const baseUrl = await startServer(t, { env: {} });
  const response = await fetch(`${baseUrl}/api/bookings/confirm`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      orderCode: ORDER_CODE,
      accessToken: 'a'.repeat(64),
      customerName: 'Nguyễn An',
      phone: '0901234567',
      tableId: 'VIP-01',
      tableName: 'VIP 01',
      tableZone: 'VIP',
      bookingDate: '2026-12-01',
      bookingTime: '03:01',
      depositAmount: 150000,
      preorderedItems: [],
    }),
  });
  assert.equal(response.status, 400);
});

test('does not claim table availability when Supabase is not configured', async (t) => {
  const baseUrl = await startServer(t, { env: {} });
  const response = await fetch(
    `${baseUrl}/api/bookings/availability?tableId=VIP-01&date=2030-01-15`,
  );
  assert.equal(response.status, 503);
  assert.deepEqual(await response.json(), {
    error: 'Staff billing is not configured on the server.',
  });
});
