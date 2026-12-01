import 'package:flutter_test/flutter_test.dart';

import 'package:nightpulse/staff_billing.dart';

void main() {
  group('BillingApi.extractOrderCodeFromQr', () {
    const orderCode = 'LV1010123456789ABCDEF';

    test('accepts a raw booking reference', () {
      expect(
        BillingApi.extractOrderCodeFromQr(orderCode.toLowerCase()),
        orderCode,
      );
    });

    test('extracts the reference from a customer ticket QR payload', () {
      const ticketPayload =
          'NIGHTRESERVE|LASVEGAS101|VIP-01|01/12/2026_21:30|0901234567|'
          'LV1010123456789ABCDEF';

      expect(BillingApi.extractOrderCodeFromQr(ticketPayload), orderCode);
    });

    test('rejects QR codes unrelated to a booking ticket', () {
      expect(BillingApi.extractOrderCodeFromQr('https://example.com'), isNull);
      expect(
        BillingApi.extractOrderCodeFromQr(
          'NIGHTRESERVE|OTHERCLUB|VIP-01|date_time|0901234567|$orderCode',
        ),
        isNull,
      );
    });
  });
}
