import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createPaymentServer } from './server.js';

const ORDER_CODE = 'LV1010123456789ABCDEF';
const STAFF_TOKEN = 'staff-test-token';

function createRequest(overrides = {}) {
  return {
    orderCode: ORDER_CODE,
    amount: 12_000,
    tableId: 'BAR-L2',
    tableName: 'L2',
    tableZone: 'Bar Trái',
    customerName: 'Demo Guest',
    phone: '0900000000',
    bookingDate: '01/12/2026',
    bookingTime: '21:30',
    ...overrides,
  };
}

async function startServer(t, options = {}) {
  const server = createPaymentServer(options);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise((resolve) => server.close(resolve)));
  const address = server.address();
  return `http://127.0.0.1:${address.port}`;
}

test('creates a pending request and returns its status without staff approval', async (t) => {
  const baseUrl = await startServer(t, {
    env: { MANUAL_APPROVAL_TOKEN: STAFF_TOKEN },
  });

  const created = await fetch(`${baseUrl}/api/manual-payments`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(createRequest()),
  });
  assert.equal(created.status, 201);
  assert.deepEqual(await created.json(), { status: 'pending' });

  const status = await fetch(
    `${baseUrl}/api/manual-payments/status?orderCode=${ORDER_CODE}`,
  );
  assert.equal(status.status, 200);
  assert.deepEqual(await status.json(), { status: 'pending' });
});

test('only an authorized staff member can approve a pending request', async (t) => {
  const baseUrl = await startServer(t, {
    env: { MANUAL_APPROVAL_TOKEN: STAFF_TOKEN },
  });
  await fetch(`${baseUrl}/api/manual-payments`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(createRequest()),
  });

  const unauthorized = await fetch(
    `${baseUrl}/api/admin/manual-payments/${ORDER_CODE}/approve`,
    { method: 'POST' },
  );
  assert.equal(unauthorized.status, 401);

  const list = await fetch(`${baseUrl}/api/admin/manual-payments`, {
    headers: { Authorization: `Bearer ${STAFF_TOKEN}` },
  });
  assert.equal(list.status, 200);
  const { requests } = await list.json();
  assert.equal(requests.length, 1);
  assert.equal(requests[0].orderCode, ORDER_CODE);
  assert.equal(requests[0].amount, 12_000);

  const approved = await fetch(
    `${baseUrl}/api/admin/manual-payments/${ORDER_CODE}/approve`,
    {
      method: 'POST',
      headers: { Authorization: `Bearer ${STAFF_TOKEN}` },
    },
  );
  assert.equal(approved.status, 200);
  assert.deepEqual(await approved.json(), { status: 'approved' });

  const status = await fetch(
    `${baseUrl}/api/manual-payments/status?orderCode=${ORDER_CODE}`,
  );
  assert.deepEqual(await status.json(), { status: 'approved' });
});

test('rejects invalid requests and unknown status codes', async (t) => {
  const baseUrl = await startServer(t, {
    env: { MANUAL_APPROVAL_TOKEN: STAFF_TOKEN },
  });

  const invalidRequest = await fetch(`${baseUrl}/api/manual-payments`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(createRequest({ amount: -1 })),
  });
  assert.equal(invalidRequest.status, 400);

  const unknownStatus = await fetch(
    `${baseUrl}/api/manual-payments/status?orderCode=${ORDER_CODE}`,
  );
  assert.equal(unknownStatus.status, 404);
});

test('does not expose the staff queue when approval is not configured', async (t) => {
  const baseUrl = await startServer(t, { env: {} });

  const response = await fetch(`${baseUrl}/api/admin/manual-payments`);
  assert.equal(response.status, 503);
  assert.deepEqual(await response.json(), {
    error: 'Manual approval is not configured on the server.',
  });
});
