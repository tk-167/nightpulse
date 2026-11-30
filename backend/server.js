import { timingSafeEqual } from 'node:crypto';
import { createServer } from 'node:http';
import { fileURLToPath } from 'node:url';
import { resolve } from 'node:path';

const ORDER_CODE_PATTERN = /^LV101[A-F0-9]{16}$/;
const RATE_LIMIT_WINDOW_MS = 60_000;
const RATE_LIMIT_MAX_REQUESTS = 120;
const MAX_REQUEST_BODY_BYTES = 16_384;
const ADMIN_PAGE = `<!doctype html>
<html lang="vi">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Duyệt đặt cọc NightPulse</title>
  <style>
    body{font:16px system-ui,sans-serif;max-width:900px;margin:32px auto;padding:0 16px;background:#10151d;color:#eef3f8}
    input,button{font:inherit;padding:10px;border-radius:8px;border:1px solid #536273}
    input{width:min(520px,90%);background:#17212c;color:#fff}
    button{cursor:pointer;background:#087f8c;color:white;border:0;margin:4px}
    button.reject{background:#713c46}
    .card{background:#19232e;border:1px solid #354454;border-radius:10px;padding:16px;margin:12px 0}
    .muted{color:#afbdca;white-space:pre-wrap}
  </style>
</head>
<body>
  <h1>Yêu cầu xác nhận tiền cọc</h1>
  <p>Đối chiếu giao dịch trong ứng dụng ngân hàng trước khi duyệt.</p>
  <input id="token" type="password" autocomplete="off" placeholder="MANUAL_APPROVAL_TOKEN">
  <button id="refresh">Tải yêu cầu</button>
  <p id="message" class="muted"></p>
  <main id="requests"></main>
  <script>
    const tokenInput = document.getElementById('token');
    const message = document.getElementById('message');
    const requests = document.getElementById('requests');
    function element(tag, text, className) {
      const node = document.createElement(tag);
      node.textContent = text;
      if (className) node.className = className;
      return node;
    }
    async function api(path, method) {
      const response = await fetch(path, {
        method: method || 'GET',
        headers: { Authorization: 'Bearer ' + tokenInput.value.trim() }
      });
      const payload = await response.json();
      if (!response.ok) throw new Error(payload.error || 'Yêu cầu thất bại.');
      return payload;
    }
    async function loadRequests() {
      message.textContent = 'Đang tải...';
      requests.replaceChildren();
      try {
        const payload = await api('/api/admin/manual-payments');
        message.textContent = payload.requests.length
          ? 'Kiểm tra nội dung chuyển khoản và số tiền trong app ngân hàng trước khi duyệt.'
          : 'Hiện không có yêu cầu đang chờ.';
        for (const item of payload.requests) {
          const card = element('section', '', 'card');
          card.append(
            element('strong', item.orderCode),
            element('p', 'Bàn: ' + item.tableName + ' (' + item.tableZone + ')'),
            element('p', 'Ngày/giờ: ' + item.bookingDate + ' • ' + item.bookingTime),
            element('p', 'Khách: ' + item.customerName + ' • ' + item.phone),
            element('p', 'Tiền cọc cần đối chiếu: ' + item.amount.toLocaleString('vi-VN') + 'đ'),
            element('p', 'Gửi lúc: ' + item.createdAt, 'muted')
          );
          const approve = element('button', 'Đã kiểm tra — duyệt');
          approve.addEventListener('click', () => update(item.orderCode, 'approve'));
          const reject = element('button', 'Từ chối', 'reject');
          reject.addEventListener('click', () => update(item.orderCode, 'reject'));
          card.append(approve, reject);
          requests.append(card);
        }
      } catch (error) {
        message.textContent = error.message;
      }
    }
    async function update(orderCode, action) {
      if (action === 'approve' && !window.confirm('Bạn đã xác nhận giao dịch vào đúng tài khoản và đủ tiền?')) return;
      try {
        await api('/api/admin/manual-payments/' + encodeURIComponent(orderCode) + '/' + action, 'POST');
        await loadRequests();
      } catch (error) {
        message.textContent = error.message;
      }
    }
    document.getElementById('refresh').addEventListener('click', loadRequests);
  </script>
</body>
</html>`;

class RequestError extends Error {
  constructor(statusCode, message) {
    super(message);
    this.statusCode = statusCode;
  }
}

async function readJsonBody(request) {
  const chunks = [];
  let totalBytes = 0;
  for await (const chunk of request) {
    totalBytes += chunk.length;
    if (totalBytes > MAX_REQUEST_BODY_BYTES) {
      throw new RequestError(413, 'Request body is too large.');
    }
    chunks.push(chunk);
  }

  try {
    return JSON.parse(Buffer.concat(chunks).toString('utf8'));
  } catch (error) {
    if (error instanceof SyntaxError) {
      throw new RequestError(400, 'Invalid JSON body.');
    }
    throw error;
  }
}

function isValidText(value, maxLength) {
  return typeof value === 'string' && value.trim().length > 0 && value.length <= maxLength;
}

function isValidManualRequest(payload) {
  return (
    payload &&
    typeof payload === 'object' &&
    ORDER_CODE_PATTERN.test(String(payload.orderCode || '').toUpperCase()) &&
    Number.isSafeInteger(payload.amount) &&
    payload.amount > 0 &&
    payload.amount <= 1_000_000_000 &&
    isValidText(payload.tableId, 80) &&
    isValidText(payload.tableName, 100) &&
    isValidText(payload.tableZone, 100) &&
    isValidText(payload.customerName, 120) &&
    isValidText(payload.phone, 30) &&
    isValidText(payload.bookingDate, 20) &&
    isValidText(payload.bookingTime, 10)
  );
}

function hasValidAdminToken(request, expectedToken) {
  if (!expectedToken) return false;
  const authorization = request.headers.authorization || '';
  if (!authorization.startsWith('Bearer ')) return false;

  const provided = Buffer.from(authorization.slice(7));
  const expected = Buffer.from(expectedToken);
  return provided.length === expected.length && timingSafeEqual(provided, expected);
}

export function createPaymentServer({
  env = process.env,
  now = Date.now,
} = {}) {
  const requestCounts = new Map();
  const manualRequests = new Map();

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
    if (entry.count >= RATE_LIMIT_MAX_REQUESTS) return true;
    entry.count += 1;
    return false;
  }

  return createServer(async (request, response) => {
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
    response.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
    response.setHeader(
      'Access-Control-Allow-Headers',
      'Authorization, Content-Type',
    );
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
    if (request.method === 'GET' && requestUrl.pathname === '/admin') {
      response.writeHead(200, {
        'Cache-Control': 'no-store',
        'Content-Security-Policy': "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'",
        'Content-Type': 'text/html; charset=utf-8',
        'X-Content-Type-Options': 'nosniff',
      });
      response.end(ADMIN_PAGE);
      return;
    }

    const ipAddress = request.socket.remoteAddress || 'unknown';
    const isPublicPaymentRoute =
      requestUrl.pathname === '/api/manual-payments' ||
      requestUrl.pathname === '/api/manual-payments/status';
    if (isPublicPaymentRoute && isRateLimited(ipAddress)) {
      sendJson(response, 429, { error: 'Too many requests. Try again.' });
      return;
    }

    if (request.method === 'POST' && requestUrl.pathname === '/api/manual-payments') {
      try {
        const payload = await readJsonBody(request);
        if (!isValidManualRequest(payload)) {
          sendJson(response, 400, { error: 'Invalid manual payment request.' });
          return;
        }

        const orderCode = payload.orderCode.toUpperCase();
        const existing = manualRequests.get(orderCode);
        if (existing) {
          sendJson(response, 200, { status: existing.status });
          return;
        }
        if (manualRequests.size >= 1000) {
          sendJson(response, 503, { error: 'Manual approval queue is full.' });
          return;
        }

        manualRequests.set(orderCode, {
          orderCode,
          amount: payload.amount,
          tableId: payload.tableId.trim(),
          tableName: payload.tableName.trim(),
          tableZone: payload.tableZone.trim(),
          customerName: payload.customerName.trim(),
          phone: payload.phone.trim(),
          bookingDate: payload.bookingDate.trim(),
          bookingTime: payload.bookingTime.trim(),
          createdAt: new Date(now()).toISOString(),
          status: 'pending',
        });
        sendJson(response, 201, { status: 'pending' });
      } catch (error) {
        if (error instanceof RequestError) {
          sendJson(response, error.statusCode, { error: error.message });
          return;
        }
        console.error('Manual payment request failed:', error);
        sendJson(response, 500, { error: 'Could not create manual payment request.' });
      }
      return;
    }

    if (request.method === 'GET' && requestUrl.pathname === '/api/manual-payments/status') {
      const orderCode = (requestUrl.searchParams.get('orderCode') || '').toUpperCase();
      if (!ORDER_CODE_PATTERN.test(orderCode)) {
        sendJson(response, 400, { error: 'Invalid payment reference.' });
        return;
      }
      const item = manualRequests.get(orderCode);
      if (!item) {
        sendJson(response, 404, { error: 'Manual payment request was not found.' });
        return;
      }
      sendJson(response, 200, { status: item.status });
      return;
    }

    if (requestUrl.pathname.startsWith('/api/admin/manual-payments')) {
      if (!hasValidAdminToken(request, env.MANUAL_APPROVAL_TOKEN)) {
        sendJson(response, env.MANUAL_APPROVAL_TOKEN ? 401 : 503, {
          error: env.MANUAL_APPROVAL_TOKEN
            ? 'Invalid staff approval token.'
            : 'Manual approval is not configured on the server.',
        });
        return;
      }

      if (
        request.method === 'GET' &&
        requestUrl.pathname === '/api/admin/manual-payments'
      ) {
        const requests = [...manualRequests.values()]
          .filter((item) => item.status === 'pending')
          .sort((a, b) => a.createdAt.localeCompare(b.createdAt))
          .map(({ orderCode, amount, tableName, tableZone, customerName, phone, bookingDate, bookingTime, createdAt }) => ({
            orderCode,
            amount,
            tableName,
            tableZone,
            customerName,
            phone,
            bookingDate,
            bookingTime,
            createdAt,
          }));
        sendJson(response, 200, { requests });
        return;
      }

      const actionMatch = requestUrl.pathname.match(
        /^\/api\/admin\/manual-payments\/(LV101[A-F0-9]{16})\/(approve|reject)$/,
      );
      if (request.method === 'POST' && actionMatch) {
        const [, orderCode, action] = actionMatch;
        const item = manualRequests.get(orderCode);
        if (!item) {
          sendJson(response, 404, { error: 'Manual payment request was not found.' });
          return;
        }
        if (item.status !== 'pending') {
          sendJson(response, 409, { error: 'Manual payment request is no longer pending.' });
          return;
        }
        item.status = action === 'approve' ? 'approved' : 'rejected';
        item.resolvedAt = new Date(now()).toISOString();
        sendJson(response, 200, { status: item.status });
        return;
      }
    }

    sendJson(response, 404, { error: 'Not found.' });
  });
}

if (
  process.argv[1] &&
  fileURLToPath(import.meta.url) === resolve(process.argv[1])
) {
  const port = Number(process.env.PORT || 8787);
  const server = createPaymentServer();
  server.listen(port, '0.0.0.0', () => {
    console.log(`NightPulse manual payment service listening on port ${port}.`);
  });
}
