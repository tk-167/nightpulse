import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createPaymentServer, hasMatchingTransaction } from './server.js';

test('matches only an incoming transaction with the reference and required amount', () => {
  const transactions = [
    { transaction_content: 'LV1010123456789ABCDEF', amount_in: 300000 },
    { transaction_content: 'LV101FEDCBA9876543210', amount_in: 100000 },
  ];

  assert.equal(
    hasMatchingTransaction(transactions, 'LV1010123456789ABCDEF', 300000),
    true,
  );
  assert.equal(
    hasMatchingTransaction(transactions, 'LV101FEDCBA9876543210', 300000),
    false,
  );
});

test('serves a paid status without exposing the upstream transaction', async (t) => {
  let upstreamCalls = 0;
  let server;
  server = createPaymentServer({
    env: {
      SEPAY_API_TOKEN: 'test-token',
      SEPAY_ACCOUNT_NUMBER: '4716072005',
    },
    fetchImpl: async (url, options) => {
      upstreamCalls += 1;
      assert.equal(url.searchParams.get('account_number'), '4716072005');
      assert.equal(options.headers.Authorization, 'Bearer test-token');
      return new Response(
        JSON.stringify({
          transactions: [
            {
              transaction_content: 'Thanh toan LV1010123456789ABCDEF',
              amount_in: '300000',
            },
          ],
        }),
        { status: 200 },
      );
    },
  });

  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise((resolve) => server.close(resolve)));

  const address = server.address();
  const response = await fetch(
    `http://127.0.0.1:${address.port}/api/payments/status?orderCode=LV1010123456789ABCDEF&amount=300000`,
  );
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { paid: true });
  assert.equal(upstreamCalls, 1);
});

test('rejects invalid payment references before calling SePay', async (t) => {
  let upstreamCalls = 0;
  let server;
  server = createPaymentServer({
    env: {
      SEPAY_API_TOKEN: 'test-token',
      SEPAY_ACCOUNT_NUMBER: '4716072005',
    },
    fetchImpl: async () => {
      upstreamCalls += 1;
      throw new Error('Should not be called for invalid input.');
    },
  });

  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise((resolve) => server.close(resolve)));

  const address = server.address();
  const response = await fetch(
    `http://127.0.0.1:${address.port}/api/payments/status?orderCode=invalid&amount=300000`,
  );
  assert.equal(response.status, 400);
  assert.equal(upstreamCalls, 0);
});

test('does not call SePay when the server token is missing', async (t) => {
  let upstreamCalls = 0;
  const server = createPaymentServer({
    env: {},
    fetchImpl: async () => {
      upstreamCalls += 1;
      throw new Error('Should not be called without server credentials.');
    },
  });

  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise((resolve) => server.close(resolve)));

  const address = server.address();
  const response = await fetch(
    `http://127.0.0.1:${address.port}/api/payments/status?orderCode=LV1010123456789ABCDEF&amount=300000`,
  );
  assert.equal(response.status, 503);
  assert.deepEqual(await response.json(), {
    error: 'Payment verification is not configured on the server.',
  });
  assert.equal(upstreamCalls, 0);
});
