import { createHash, randomBytes, randomUUID, timingSafeEqual } from 'node:crypto';
import { createServer } from 'node:http';
import { fileURLToPath } from 'node:url';
import { resolve } from 'node:path';

const DEFAULT_SEPAY_API_URL =
  'https://my.sepay.vn/userapi/transactions/list';
const TRANSACTION_CACHE_MS = 3000;
const RATE_LIMIT_WINDOW_MS = 60_000;
const RATE_LIMIT_MAX_REQUESTS = 120;
const ORDER_CODE_PATTERN = /^LV101(?:[A-F0-9]{16}|[A-Z0-9]{4,5}[0-9]{4})$/;

class SePayApiError extends Error {}
class ApiError extends Error {
  constructor(statusCode, message) {
    super(message);
    this.statusCode = statusCode;
  }
}

function hashAccessToken(token) {
  return createHash('sha256').update(token).digest('hex');
}

function createBillPaymentReference() {
  return `LV101${randomBytes(8).toString('hex').toUpperCase()}`;
}

export function hasMatchingTransaction(transactions, orderCode, expectedAmount) {
  const normalizedOrderCode = orderCode.toUpperCase();

  return transactions.some((transaction) => {
    if (!transaction || typeof transaction !== 'object') {
      return false;
    }

    const content = String(transaction.transaction_content ?? '').toUpperCase();
    const amountIn = Number(transaction.amount_in ?? 0);
    return (
      content.includes(normalizedOrderCode) &&
      Number.isFinite(amountIn) &&
      amountIn >= expectedAmount
    );
  });
}

export function createPaymentServer({
  env = process.env,
  fetchImpl = globalThis.fetch,
  now = Date.now,
} = {}) {
  let cachedTransactions;
  let cacheExpiresAt = 0;
  let transactionsRequest;
  const requestCounts = new Map();

  async function getTransactions() {
    if (cachedTransactions && now() < cacheExpiresAt) {
      return cachedTransactions;
    }
    if (transactionsRequest) {
      return transactionsRequest;
    }

    transactionsRequest = (async () => {
      const apiUrl = new URL(env.SEPAY_API_URL || DEFAULT_SEPAY_API_URL);
      if (apiUrl.protocol !== 'https:') {
        throw new SePayApiError('SePay API URL must use HTTPS.');
      }

      apiUrl.searchParams.set('account_number', env.SEPAY_ACCOUNT_NUMBER);
      apiUrl.searchParams.set('limit', '15');

      const response = await fetchImpl(apiUrl, {
        headers: {
          Accept: 'application/json',
          Authorization: `Bearer ${env.SEPAY_API_TOKEN}`,
        },
        signal: AbortSignal.timeout(8000),
      });
      if (!response.ok) {
        throw new SePayApiError(`SePay returned HTTP ${response.status}.`);
      }

      let payload;
      try {
        payload = await response.json();
      } catch (error) {
        if (error instanceof SyntaxError) {
          throw new SePayApiError('SePay returned invalid JSON.');
        }
        throw error;
      }

      if (!payload || !Array.isArray(payload.transactions)) {
        throw new SePayApiError('SePay response has no transactions list.');
      }
      return payload.transactions;
    })();

    try {
      cachedTransactions = await transactionsRequest;
      cacheExpiresAt = now() + TRANSACTION_CACHE_MS;
      return cachedTransactions;
    } finally {
      transactionsRequest = undefined;
    }
  }

  function setCorsHeaders(request, response) {
    const origin = request.headers.origin;
    const allowedOrigins = (env.CORS_ORIGINS || '*')
      .split(',')
      .map((value) => value.trim());

    if (!origin || allowedOrigins.includes('*')) {
      response.setHeader('Access-Control-Allow-Origin', '*');
    } else if (allowedOrigins.includes(origin)) {
      response.setHeader('Access-Control-Allow-Origin', origin);
      response.setHeader('Vary', 'Origin');
    }
    response.setHeader(
      'Access-Control-Allow-Methods',
      'GET, POST, PATCH, OPTIONS',
    );
    response.setHeader(
      'Access-Control-Allow-Headers',
      'Content-Type, Authorization, X-Booking-Token',
    );
  }

  function sendJson(response, statusCode, payload) {
    response.writeHead(statusCode, {
      'Cache-Control': 'no-store',
      'Content-Type': 'application/json; charset=utf-8',
    });
    response.end(JSON.stringify(payload));
  }

  function isRateLimited(ipAddress) {
    const currentWindow = Math.floor(now() / RATE_LIMIT_WINDOW_MS);
    const entry = requestCounts.get(ipAddress);
    if (!entry || entry.window !== currentWindow) {
      requestCounts.set(ipAddress, { window: currentWindow, count: 1 });
      return false;
    }
    if (entry.count >= RATE_LIMIT_MAX_REQUESTS) {
      return true;
    }
    entry.count += 1;
    return false;
  }

  function supabaseConfig() {
    const baseUrl = String(env.SUPABASE_URL || '').trim().replace(/\/+$/, '');
    const anonKey = String(env.SUPABASE_ANON_KEY || '').trim();
    const serviceRoleKey = String(env.SUPABASE_SERVICE_ROLE_KEY || '').trim();
    if (!baseUrl || !anonKey || !serviceRoleKey) {
      throw new ApiError(503, 'Staff billing is not configured on the server.');
    }
    let parsedBaseUrl;
    try {
      parsedBaseUrl = new URL(baseUrl);
    } catch {
      throw new ApiError(503, 'Supabase URL is invalid.');
    }
    if (
      parsedBaseUrl.protocol !== 'https:' &&
      !['localhost', '127.0.0.1'].includes(parsedBaseUrl.hostname)
    ) {
      throw new ApiError(503, 'Supabase must use HTTPS outside local development.');
    }
    return { baseUrl, anonKey, serviceRoleKey };
  }

  async function readJsonBody(request) {
    const chunks = [];
    let size = 0;
    for await (const chunk of request) {
      size += chunk.length;
      if (size > 64 * 1024) {
        throw new ApiError(413, 'Request body is too large.');
      }
      chunks.push(chunk);
    }
    try {
      const body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
      if (!body || typeof body !== 'object' || Array.isArray(body)) {
        throw new Error('Expected an object.');
      }
      return body;
    } catch {
      throw new ApiError(400, 'Request body must be valid JSON.');
    }
  }

  async function supabaseRest(resource, { method = 'GET', query = {}, body, prefer } = {}) {
    const { baseUrl, serviceRoleKey } = supabaseConfig();
    const url = new URL(`/rest/v1/${resource}`, `${baseUrl}/`);
    for (const [key, value] of Object.entries(query)) {
      url.searchParams.set(key, String(value));
    }
    const headers = {
      apikey: serviceRoleKey,
      Authorization: `Bearer ${serviceRoleKey}`,
      Accept: 'application/json',
    };
    if (body !== undefined) {
      headers['Content-Type'] = 'application/json';
    }
    if (prefer) {
      headers.Prefer = prefer;
    }
    const response = await fetchImpl(url, {
      method,
      headers,
      ...(body === undefined ? {} : { body: JSON.stringify(body) }),
      signal: AbortSignal.timeout(8000),
    });
    const responseText = await response.text();
    if (!response.ok) {
      console.error(`Supabase request to ${resource} failed: HTTP ${response.status}.`);
      if (response.status === 409 && resource === 'club_bookings') {
        throw new ApiError(409, 'This table is already booked for that date.');
      }
      throw new ApiError(502, 'The account or billing service is temporarily unavailable.');
    }
    if (!responseText) {
      return null;
    }
    try {
      return JSON.parse(responseText);
    } catch {
      throw new ApiError(502, 'Supabase returned an invalid response.');
    }
  }

  async function authenticateStaff(request, managerOnly = false) {
    const authorization = request.headers.authorization || '';
    const accessToken = authorization.match(/^Bearer\s+(.+)$/i)?.[1];
    if (!accessToken) {
      throw new ApiError(401, 'Please sign in with a staff account.');
    }
    const { baseUrl, anonKey } = supabaseConfig();
    const response = await fetchImpl(new URL('/auth/v1/user', `${baseUrl}/`), {
      headers: {
        apikey: anonKey,
        Authorization: `Bearer ${accessToken}`,
      },
      signal: AbortSignal.timeout(8000),
    });
    if (response.status === 401 || response.status === 403) {
      throw new ApiError(401, 'Staff session has expired. Please sign in again.');
    }
    if (!response.ok) {
      throw new ApiError(502, 'Could not validate the staff session.');
    }
    const user = await response.json();
    const profiles = await supabaseRest('staff_profiles', {
      query: {
        select: 'user_id,full_name,role,is_active',
        user_id: `eq.${user.id}`,
        is_active: 'eq.true',
        limit: '1',
      },
    });
    const profile = profiles?.[0];
    if (!profile || (managerOnly && profile.role !== 'manager')) {
      throw new ApiError(403, 'This action requires an active manager account.');
    }
    return { user, profile };
  }

  function validateOrderCode(orderCode) {
    const value = String(orderCode || '').toUpperCase();
    if (!ORDER_CODE_PATTERN.test(value)) {
      throw new ApiError(400, 'Invalid booking reference.');
    }
    return value;
  }

  async function getBooking(orderCode) {
    const rows = await supabaseRest('club_bookings', {
      query: {
        select: '*',
        order_code: `eq.${orderCode}`,
        limit: '1',
      },
    });
    return rows?.[0] || null;
  }

  async function getBill(orderCode) {
    const booking = await getBooking(orderCode);
    if (!booking) {
      throw new ApiError(404, 'Booking not found.');
    }
    const [billItems, payments] = await Promise.all([
      supabaseRest('club_bill_items', {
        query: {
          select: 'id,item_name,unit_price,quantity,created_at,voided_at',
          order_code: `eq.${orderCode}`,
          order: 'created_at.asc',
        },
      }),
      supabaseRest('club_bill_payments', {
        query: {
          select: 'id,method,amount,reference,status,created_at,paid_at',
          order_code: `eq.${orderCode}`,
          order: 'created_at.asc',
        },
      }),
    ]);
    const preorderedItems = Array.isArray(booking.preordered_items)
      ? booking.preordered_items
      : [];
    const activeItems = (billItems || []).filter((item) => !item.voided_at);
    const lines = [
      ...preorderedItems.map((item, index) => ({
        id: `preorder-${index}`,
        itemName: item.item_name,
        unitPrice: Number(item.unit_price),
        quantity: Number(item.quantity),
        source: 'preorder',
      })),
      ...activeItems.map((item) => ({
        id: item.id,
        itemName: item.item_name,
        unitPrice: Number(item.unit_price),
        quantity: Number(item.quantity),
        source: 'staff',
      })),
    ];
    const totalAmount = lines.reduce(
      (total, item) => total + item.unitPrice * item.quantity,
      0,
    );
    const depositAmount = Number(booking.deposit_amount);
    const paidAmount =
      depositAmount +
      (payments || []).reduce(
        (total, payment) =>
          total + (payment.status === 'paid' ? Number(payment.amount) : 0),
        0,
      );
    return {
      booking: {
        orderCode: booking.order_code,
        customerName: booking.customer_name,
        phone: booking.phone,
        tableId: booking.table_id,
        tableName: booking.table_name,
        tableZone: booking.table_zone,
        bookingDate: booking.booking_date,
        bookingTime: booking.booking_time,
        status: booking.status,
      },
      items: lines,
      payments: payments || [],
      depositAmount,
      totalAmount,
      paidAmount,
      balanceDue: Math.max(totalAmount - paidAmount, 0),
      surplus: Math.max(paidAmount - totalAmount, 0),
    };
  }

  async function requireCustomerToken(request, orderCode) {
    const token = request.headers['x-booking-token'] || '';
    if (!/^[a-f0-9]{64}$/i.test(token)) {
      throw new ApiError(404, 'Bill not found.');
    }
    const booking = await getBooking(orderCode);
    if (
      !booking ||
      !timingSafeEqual(
        Buffer.from(hashAccessToken(token), 'hex'),
        Buffer.from(booking.customer_token_hash, 'hex'),
      )
    ) {
      throw new ApiError(404, 'Bill not found.');
    }
    return booking;
  }

  function validateMenuItem(item) {
    const name = String(item.name || '').trim();
    const category = String(item.category || 'Khác').trim();
    const unitPrice = Number(item.unitPrice);
    if (
      !name ||
      name.length > 100 ||
      category.length > 60 ||
      !Number.isSafeInteger(unitPrice) ||
      unitPrice < 0 ||
      unitPrice > 1_000_000_000
    ) {
      throw new ApiError(400, 'Invalid menu item.');
    }
    return { name, category: category || 'Khác', unit_price: unitPrice };
  }

  function applyDemoPriceDiscount(amount) {
    const discountPercent =
      env.DEMO_PRICE_DISCOUNT_PERCENT === undefined
        ? 95
        : Number(env.DEMO_PRICE_DISCOUNT_PERCENT);
    if (
      !Number.isInteger(discountPercent) ||
      discountPercent < 0 ||
      discountPercent > 100
    ) {
      throw new ApiError(503, 'Demo price discount configuration is invalid.');
    }
    return Math.round((amount * (100 - discountPercent)) / 100);
  }

  async function handleBillingApi(request, response, requestUrl) {
    const { pathname } = requestUrl;
    const method = request.method;

    if (method === 'GET' && pathname === '/api/bookings/availability') {
      const tableId = String(requestUrl.searchParams.get('tableId') || '').trim();
      const bookingDate = String(requestUrl.searchParams.get('date') || '');
      const parsedDate = new Date(`${bookingDate}T00:00:00.000Z`);
      if (
        !tableId ||
        !/^\d{4}-\d{2}-\d{2}$/.test(bookingDate) ||
        !Number.isFinite(parsedDate.getTime()) ||
        parsedDate.toISOString().slice(0, 10) !== bookingDate
      ) {
        throw new ApiError(400, 'Invalid table or date.');
      }
      const tables = await supabaseRest('club_tables', {
        query: {
          select: 'table_id',
          table_id: `eq.${tableId}`,
          is_active: 'eq.true',
          limit: '1',
        },
      });
      if (!tables?.length) {
        throw new ApiError(404, 'Table not found.');
      }
      const bookings = await supabaseRest('club_bookings', {
        query: {
          select: 'order_code',
          table_id: `eq.${tableId}`,
          booking_date: `eq.${bookingDate}`,
          status: 'eq.open',
          limit: '1',
        },
      });
      sendJson(response, 200, { available: !bookings?.length });
      return true;
    }

    if (method === 'POST' && pathname === '/api/bookings/confirm') {
      const body = await readJsonBody(request);
      const orderCode = validateOrderCode(body.orderCode);
      const accessToken = String(body.accessToken || '');
      const depositAmount = Number(body.depositAmount);
      if (
        !/^[a-f0-9]{64}$/i.test(accessToken) ||
        !Number.isSafeInteger(depositAmount) ||
        depositAmount <= 0 ||
        depositAmount > 1_000_000_000
      ) {
        throw new ApiError(400, 'Invalid booking details.');
      }
      const tokenHash = hashAccessToken(accessToken);
      const preorderedItems = body.preorderedItems;
      if (
        !Array.isArray(preorderedItems) ||
        preorderedItems.length > 50 ||
        preorderedItems.some((item) => {
          const unitPrice = Number(item?.unitPrice);
          const quantity = Number(item?.quantity);
          return (
            typeof item?.itemName !== 'string' ||
            !item.itemName.trim() ||
            item.itemName.length > 100 ||
            !Number.isSafeInteger(unitPrice) ||
            unitPrice < 0 ||
            !Number.isSafeInteger(quantity) ||
            quantity < 1 ||
            quantity > 100
          );
        })
      ) {
        throw new ApiError(400, 'Invalid preordered items.');
      }
      const booking = {
        order_code: orderCode,
        customer_token_hash: tokenHash,
        customer_name: String(body.customerName || '').trim(),
        phone: String(body.phone || '').trim(),
        table_id: String(body.tableId || '').trim(),
        table_name: String(body.tableName || '').trim(),
        table_zone: String(body.tableZone || '').trim(),
        booking_date: String(body.bookingDate || ''),
        booking_time: String(body.bookingTime || ''),
        deposit_amount: depositAmount,
        preordered_items: preorderedItems.map((item) => ({
          item_name: item.itemName.trim(),
          unit_price: Number(item.unitPrice),
          quantity: Number(item.quantity),
        })),
      };
      const bookingDate = new Date(`${booking.booking_date}T00:00:00.000Z`);
      const [bookingHour, bookingMinute] = booking.booking_time
        .split(':')
        .map(Number);
      const isWithinOperatingHours =
        bookingHour >= 19 ||
        bookingHour < 3 ||
        (bookingHour === 3 && bookingMinute === 0);
      if (
        !booking.customer_name ||
        booking.customer_name.length > 100 ||
        !/^[+0-9\s()-]{9,20}$/.test(booking.phone) ||
        !booking.table_id ||
        booking.table_id.length > 30 ||
        !booking.table_name ||
        booking.table_name.length > 100 ||
        !booking.table_zone ||
        booking.table_zone.length > 50 ||
        !/^\d{4}-\d{2}-\d{2}$/.test(booking.booking_date) ||
        !Number.isFinite(bookingDate.getTime()) ||
        bookingDate.toISOString().slice(0, 10) !== booking.booking_date ||
        !/^\d{2}:\d{2}$/.test(booking.booking_time) ||
        bookingHour > 23 ||
        bookingMinute > 59 ||
        !isWithinOperatingHours
      ) {
        throw new ApiError(400, 'Invalid booking details.');
      }
      const tables = await supabaseRest('club_tables', {
        query: {
          select: 'table_id,table_name,zone',
          table_id: `eq.${booking.table_id}`,
          is_active: 'eq.true',
          limit: '1',
        },
      });
      const table = tables?.[0];
      if (!table) {
        throw new ApiError(400, 'The selected table is not available.');
      }
      booking.table_name = table.table_name;
      booking.table_zone = table.zone;
      const existing = await getBooking(orderCode);
      if (existing) {
        if (existing.customer_token_hash !== tokenHash) {
          throw new ApiError(409, 'This booking reference is already in use.');
        }
        sendJson(response, 200, { ok: true });
        return true;
      }
      const transactions = await getTransactions();
      if (!hasMatchingTransaction(transactions, orderCode, depositAmount)) {
        throw new ApiError(402, 'The deposit has not been confirmed yet.');
      }
      await supabaseRest('club_bookings', {
        method: 'POST',
        body: booking,
        prefer: 'return=minimal',
      });
      sendJson(response, 201, { ok: true });
      return true;
    }

    const customerBillMatch = pathname.match(
      /^\/api\/customer\/bills\/([^/]+)(?:\/(sepay-intent|sepay-confirm|table|cancel))?$/,
    );
    if (customerBillMatch) {
      const orderCode = validateOrderCode(decodeURIComponent(customerBillMatch[1]));
      await requireCustomerToken(request, orderCode);
      const action = customerBillMatch[2];
      if (method === 'GET' && !action) {
        sendJson(response, 200, await getBill(orderCode));
        return true;
      }
      if (method === 'POST' && action === 'sepay-intent') {
        const bill = await getBill(orderCode);
        if (bill.booking.status !== 'open') {
          throw new ApiError(409, 'This booking is no longer open for payment.');
        }
        if (bill.balanceDue <= 0) {
          throw new ApiError(409, 'There is no remaining amount to pay.');
        }
        const pendingPayments = await supabaseRest('club_bill_payments', {
          query: {
            select: 'id,amount,reference',
            order_code: `eq.${orderCode}`,
            method: 'eq.sepay',
            status: 'eq.pending',
          },
        });
        const currentPayment = pendingPayments?.find(
          (payment) => Number(payment.amount) === bill.balanceDue,
        );
        if (currentPayment) {
          sendJson(response, 200, {
            reference: currentPayment.reference,
            amount: bill.balanceDue,
          });
          return true;
        }
        if (pendingPayments?.length) {
          await supabaseRest('club_bill_payments', {
            method: 'PATCH',
            query: {
              order_code: `eq.${orderCode}`,
              method: 'eq.sepay',
              status: 'eq.pending',
            },
            body: { status: 'expired' },
            prefer: 'return=minimal',
          });
        }
        const reference = createBillPaymentReference();
        await supabaseRest('club_bill_payments', {
          method: 'POST',
          body: {
            order_code: orderCode,
            method: 'sepay',
            amount: bill.balanceDue,
            reference,
          },
          prefer: 'return=minimal',
        });
        sendJson(response, 201, {
          reference,
          amount: bill.balanceDue,
        });
        return true;
      }
      if (method === 'POST' && action === 'sepay-confirm') {
        const body = await readJsonBody(request);
        const reference = String(body.reference || '').toUpperCase();
        const rows = await supabaseRest('club_bill_payments', {
          query: {
            select: 'id,amount,status',
            order_code: `eq.${orderCode}`,
            reference: `eq.${reference}`,
            method: 'eq.sepay',
            limit: '1',
          },
        });
        const payment = rows?.[0];
        if (!payment) {
          throw new ApiError(404, 'Payment reference not found.');
        }
        if (payment.status === 'expired') {
          throw new ApiError(409, 'This payment request has expired. Create a new QR code.');
        }
        if (payment.status !== 'paid') {
          const transactions = await getTransactions();
          if (!hasMatchingTransaction(transactions, reference, Number(payment.amount))) {
            sendJson(response, 200, { paid: false });
            return true;
          }
          await supabaseRest('club_bill_payments', {
            method: 'PATCH',
            query: { id: `eq.${payment.id}` },
            body: { status: 'paid', paid_at: new Date().toISOString() },
            prefer: 'return=minimal',
          });
        }
        const bill = await getBill(orderCode);
        if (bill.balanceDue === 0) {
          await supabaseRest('club_bookings', {
            method: 'PATCH',
            query: { order_code: `eq.${orderCode}` },
            body: { status: 'closed' },
            prefer: 'return=minimal',
          });
          bill.booking.status = 'closed';
        }
        sendJson(response, 200, { paid: true, bill });
        return true;
      }
      if (method === 'POST' && action === 'table') {
        const body = await readJsonBody(request);
        const tableId = String(body.tableId || '').trim();
        if (!tableId || booking.status !== 'open') {
          throw new ApiError(409, 'This booking can no longer change tables.');
        }
        const tables = await supabaseRest('club_tables', {
          query: {
            select: 'table_id,table_name,zone',
            table_id: `eq.${tableId}`,
            is_active: 'eq.true',
            limit: '1',
          },
        });
        const newTable = tables?.[0];
        if (!newTable || newTable.table_id === booking.table_id) {
          throw new ApiError(400, 'Invalid replacement table.');
        }
        const oldIsBar = String(booking.table_zone).startsWith('Bar');
        const newIsBar = String(newTable.zone).startsWith('Bar');
        if (
          (oldIsBar && !newIsBar) ||
          (!oldIsBar && newIsBar) ||
          (!oldIsBar && booking.table_zone !== newTable.zone)
        ) {
          throw new ApiError(400, 'Replacement table must be in the same tier.');
        }
        const conflicts = await supabaseRest('club_bookings', {
          query: {
            select: 'order_code',
            booking_date: `eq.${booking.booking_date}`,
            table_id: `eq.${newTable.table_id}`,
            status: 'eq.open',
            order_code: `neq.${orderCode}`,
            limit: '1',
          },
        });
        if (conflicts?.length) {
          throw new ApiError(409, 'This table is already booked for that date.');
        }
        await supabaseRest('club_bookings', {
          method: 'PATCH',
          query: { order_code: `eq.${orderCode}` },
          body: {
            table_id: newTable.table_id,
            table_name: newTable.table_name,
            table_zone: newTable.zone,
          },
          prefer: 'return=minimal',
        });
        sendJson(response, 200, await getBill(orderCode));
        return true;
      }
      if (method === 'POST' && action === 'cancel') {
        if (booking.status === 'cancelled') {
          sendJson(response, 200, { cancelled: true });
          return true;
        }
        if (booking.status !== 'open') {
          throw new ApiError(409, 'This booking can no longer be cancelled.');
        }
        const [servedItems, payments] = await Promise.all([
          supabaseRest('club_bill_items', {
            query: {
              select: 'id',
              order_code: `eq.${orderCode}`,
              voided_at: 'is.null',
              limit: '1',
            },
          }),
          supabaseRest('club_bill_payments', {
            query: {
              select: 'id',
              order_code: `eq.${orderCode}`,
              status: 'neq.expired',
              limit: '1',
            },
          }),
        ]);
        if (servedItems?.length || payments?.length) {
          throw new ApiError(409, 'A bill already exists; ask staff to settle it.');
        }
        await supabaseRest('club_bookings', {
          method: 'PATCH',
          query: { order_code: `eq.${orderCode}` },
          body: { status: 'cancelled' },
          prefer: 'return=minimal',
        });
        sendJson(response, 200, { cancelled: true });
        return true;
      }
      throw new ApiError(405, 'Method not allowed.');
    }

    if (pathname.startsWith('/api/staff/')) {
      const menuItemId = pathname.match(/^\/api\/staff\/menu\/([^/]+)$/)?.[1];
      const managerOnly =
        (method === 'POST' &&
          (pathname === '/api/staff/menu' || pathname === '/api/staff/users')) ||
        (method === 'PATCH' && menuItemId !== undefined);
      const { user, profile } = await authenticateStaff(request, managerOnly);
      if (method === 'GET' && pathname === '/api/staff/menu') {
        const menu = await supabaseRest('menu_items', {
          query: {
            select: 'id,name,category,unit_price,is_active',
            is_active: 'eq.true',
            order: 'category.asc,name.asc',
          },
        });
        sendJson(response, 200, {
          menu: (menu || []).map((item) => ({
            ...item,
            catalog_unit_price: Number(item.unit_price),
            unit_price: applyDemoPriceDiscount(Number(item.unit_price)),
          })),
          staff: profile,
        });
        return true;
      }
      if (method === 'POST' && pathname === '/api/staff/menu') {
        const body = validateMenuItem(await readJsonBody(request));
        const rows = await supabaseRest('menu_items', {
          method: 'POST',
          body,
          prefer: 'return=representation',
        });
        sendJson(response, 201, { item: rows?.[0] });
        return true;
      }
      if (method === 'PATCH' && menuItemId !== undefined) {
        if (
          !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(
            menuItemId,
          )
        ) {
          throw new ApiError(400, 'Invalid menu item ID.');
        }
        const body = validateMenuItem(await readJsonBody(request));
        const rows = await supabaseRest('menu_items', {
          method: 'PATCH',
          query: { id: `eq.${menuItemId}` },
          body,
          prefer: 'return=representation',
        });
        if (!rows?.length) {
          throw new ApiError(404, 'Menu item not found.');
        }
        sendJson(response, 200, { item: rows[0] });
        return true;
      }
      if (method === 'POST' && pathname === '/api/staff/users') {
        const body = await readJsonBody(request);
        const email = String(body.email || '').trim().toLowerCase();
        const password = String(body.password || '');
        const fullName = String(body.fullName || '').trim();
        const role = body.role === 'manager' ? 'manager' : 'staff';
        if (
          !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) ||
          password.length < 8 ||
          password.length > 128 ||
          !fullName ||
          fullName.length > 100
        ) {
          throw new ApiError(400, 'Provide a valid email, name, and password (at least 8 characters).');
        }
        const { baseUrl, serviceRoleKey } = supabaseConfig();
        const authResponse = await fetchImpl(
          new URL('/auth/v1/admin/users', `${baseUrl}/`),
          {
            method: 'POST',
            headers: {
              apikey: serviceRoleKey,
              Authorization: `Bearer ${serviceRoleKey}`,
              'Content-Type': 'application/json',
            },
            body: JSON.stringify({
              email,
              password,
              email_confirm: true,
              user_metadata: { full_name: fullName },
            }),
            signal: AbortSignal.timeout(8000),
          },
        );
        let authUser;
        try {
          authUser = await authResponse.json();
        } catch {
          throw new ApiError(502, 'Supabase Auth returned an invalid response.');
        }
        if (!authResponse.ok || !authUser?.id) {
          throw new ApiError(
            authResponse.status === 422 ? 409 : 502,
            authResponse.status === 422
              ? 'An account with this email already exists.'
              : 'Could not create the staff account.',
          );
        }
        try {
          await supabaseRest('staff_profiles', {
            method: 'POST',
            body: {
              user_id: authUser.id,
              full_name: fullName,
              role,
            },
            prefer: 'return=minimal',
          });
        } catch (error) {
          try {
            const rollbackResponse = await fetchImpl(
              new URL(`/auth/v1/admin/users/${authUser.id}`, `${baseUrl}/`),
              {
                method: 'DELETE',
                headers: {
                  apikey: serviceRoleKey,
                  Authorization: `Bearer ${serviceRoleKey}`,
                },
                signal: AbortSignal.timeout(8000),
              },
            );
            if (!rollbackResponse.ok) {
              console.error(
                `Could not roll back unprofiled auth user ${authUser.id}: HTTP ${rollbackResponse.status}.`,
              );
            }
          } catch (rollbackError) {
            console.error('Could not roll back the new auth user:', rollbackError);
          }
          throw error;
        }
        sendJson(response, 201, {
          staff: { userId: authUser.id, fullName, email, role },
        });
        return true;
      }

      const staffBookingMatch = pathname.match(
        /^\/api\/staff\/bookings\/([^/]+)(?:\/(items|cash|close))?$/,
      );
      if (staffBookingMatch) {
        const orderCode = validateOrderCode(decodeURIComponent(staffBookingMatch[1]));
        const action = staffBookingMatch[2];
        const booking = await getBooking(orderCode);
        if (!booking) {
          throw new ApiError(404, 'Booking not found.');
        }
        if (method === 'GET' && !action) {
          sendJson(response, 200, await getBill(orderCode));
          return true;
        }
        if (method === 'POST' && action === 'items') {
          if (booking.status === 'closed') {
            throw new ApiError(409, 'This bill has already been closed.');
          }
          const body = await readJsonBody(request);
          const quantity = Number(body.quantity);
          if (!Number.isSafeInteger(quantity) || quantity < 1 || quantity > 100) {
            throw new ApiError(400, 'Quantity must be between 1 and 100.');
          }
          const menuRows = await supabaseRest('menu_items', {
            query: {
              select: 'id,name,unit_price',
              id: `eq.${String(body.menuItemId || '')}`,
              is_active: 'eq.true',
              limit: '1',
            },
          });
          const menuItem = menuRows?.[0];
          if (!menuItem) {
            throw new ApiError(404, 'Menu item not found.');
          }
          await supabaseRest('club_bill_items', {
            method: 'POST',
            body: {
              order_code: orderCode,
              menu_item_id: menuItem.id,
              item_name: menuItem.name,
              unit_price: applyDemoPriceDiscount(Number(menuItem.unit_price)),
              quantity,
              added_by: user.id,
            },
            prefer: 'return=minimal',
          });
          sendJson(response, 201, await getBill(orderCode));
          return true;
        }
        if (method === 'POST' && action === 'cash') {
          if (booking.status === 'closed') {
            throw new ApiError(409, 'This bill has already been closed.');
          }
          const bill = await getBill(orderCode);
          if (bill.balanceDue <= 0) {
            throw new ApiError(409, 'There is no remaining amount to collect.');
          }
          await supabaseRest('club_bill_payments', {
            method: 'POST',
            body: {
              order_code: orderCode,
              method: 'cash',
              amount: bill.balanceDue,
              reference: `CASH-${randomUUID()}`,
              status: 'paid',
              recorded_by: user.id,
              paid_at: new Date().toISOString(),
            },
            prefer: 'return=minimal',
          });
          await supabaseRest('club_bookings', {
            method: 'PATCH',
            query: { order_code: `eq.${orderCode}` },
            body: { status: 'closed' },
            prefer: 'return=minimal',
          });
          sendJson(response, 200, await getBill(orderCode));
          return true;
        }
        if (method === 'POST' && action === 'close') {
          if (booking.status === 'closed') {
            sendJson(response, 200, await getBill(orderCode));
            return true;
          }
          const bill = await getBill(orderCode);
          if (bill.balanceDue > 0) {
            throw new ApiError(409, 'Collect the remaining amount before closing this bill.');
          }
          await supabaseRest('club_bookings', {
            method: 'PATCH',
            query: { order_code: `eq.${orderCode}` },
            body: { status: 'closed' },
            prefer: 'return=minimal',
          });
          sendJson(response, 200, await getBill(orderCode));
          return true;
        }
      }
      throw new ApiError(404, 'Staff endpoint not found.');
    }

    return false;
  }

  return createServer(async (request, response) => {
    setCorsHeaders(request, response);
    if (request.method === 'OPTIONS') {
      response.writeHead(204);
      response.end();
      return;
    }

    const requestUrl = new URL(request.url || '/', 'http://localhost');
    if (request.method === 'GET' && requestUrl.pathname === '/health') {
      sendJson(response, 200, { ok: true });
      return;
    }
    if (
      /^\/api\/(bookings|customer|staff)\//.test(requestUrl.pathname) &&
      isRateLimited(request.socket.remoteAddress || 'unknown')
    ) {
      sendJson(response, 429, { error: 'Too many requests. Try again shortly.' });
      return;
    }
    try {
      if (await handleBillingApi(request, response, requestUrl)) {
        return;
      }
    } catch (error) {
      if (error instanceof ApiError) {
        sendJson(response, error.statusCode, { error: error.message });
        return;
      }
      if (
        error instanceof SePayApiError ||
        error instanceof TypeError ||
        (error instanceof Error &&
          ['AbortError', 'TimeoutError'].includes(error.name))
      ) {
        console.error('Billing request failed:', error.message);
        sendJson(response, 502, {
          error: 'Could not complete the request right now. Please retry.',
        });
        return;
      }
      console.error('Unexpected billing request error:', error);
      sendJson(response, 500, { error: 'Internal billing service error.' });
      return;
    }
    const isPaymentStatusRoute =
      requestUrl.pathname === '/api/payments/status' ||
      requestUrl.pathname === '/api/payments/verify';
    if (request.method !== 'GET' || !isPaymentStatusRoute) {
      sendJson(response, 404, { error: 'Not found.' });
      return;
    }

    const orderCode = (requestUrl.searchParams.get('orderCode') || '').toUpperCase();
    const amountText =
      requestUrl.searchParams.get('amount') ||
      requestUrl.searchParams.get('expectedAmount') ||
      '';
    const amount = Number(amountText);
    if (
      !ORDER_CODE_PATTERN.test(orderCode) ||
      !/^\d+$/.test(amountText) ||
      !Number.isSafeInteger(amount) ||
      amount <= 0 ||
      amount > 1_000_000_000
    ) {
      sendJson(response, 400, { error: 'Invalid payment reference or amount.' });
      return;
    }

    if (!env.SEPAY_API_TOKEN || !env.SEPAY_ACCOUNT_NUMBER) {
      sendJson(response, 503, {
        error: 'Payment verification is not configured on the server.',
      });
      return;
    }

    const ipAddress = request.socket.remoteAddress || 'unknown';
    if (isRateLimited(ipAddress)) {
      sendJson(response, 429, { error: 'Too many payment checks. Try again.' });
      return;
    }

    try {
      const transactions = await getTransactions();
      sendJson(response, 200, {
        paid: hasMatchingTransaction(transactions, orderCode, amount),
      });
    } catch (error) {
      if (
        error instanceof SePayApiError ||
        error instanceof TypeError ||
        (error instanceof Error &&
          ['AbortError', 'TimeoutError'].includes(error.name))
      ) {
        console.error('SePay verification request failed:', error.message);
        sendJson(response, 502, {
          error: 'Could not verify the payment right now. Please retry.',
        });
        return;
      }

      console.error('Unexpected payment verification error:', error);
      sendJson(response, 500, { error: 'Internal payment verification error.' });
    }
  });
}

if (
  process.argv[1] &&
  fileURLToPath(import.meta.url) === resolve(process.argv[1])
) {
  const port = Number(process.env.PORT || 8787);
  const server = createPaymentServer();
  server.listen(port, '0.0.0.0', () => {
    console.log(`NightPulse payment verifier listening on port ${port}.`);
  });
}
