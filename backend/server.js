import { createServer } from 'node:http';
import { fileURLToPath } from 'node:url';
import { resolve } from 'node:path';

const DEFAULT_SEPAY_API_URL =
  'https://my.sepay.vn/userapi/transactions/list';
const TRANSACTION_CACHE_MS = 3000;
const RATE_LIMIT_WINDOW_MS = 60_000;
const RATE_LIMIT_MAX_REQUESTS = 120;
const ORDER_CODE_PATTERN = /^LV101[A-F0-9]{16}$/;

class SePayApiError extends Error {}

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
    response.setHeader('Access-Control-Allow-Methods', 'GET, OPTIONS');
    response.setHeader('Access-Control-Allow-Headers', 'Content-Type');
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
      request.method !== 'GET' ||
      requestUrl.pathname !== '/api/payments/status'
    ) {
      sendJson(response, 404, { error: 'Not found.' });
      return;
    }

    const orderCode = (requestUrl.searchParams.get('orderCode') || '').toUpperCase();
    const amountText = requestUrl.searchParams.get('amount') || '';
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
