import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:nightpulse/main.dart';

void main() {
  test(
    'swaps to an available same-tier table and preserves booking details',
    () async {
      final directory = await Directory.systemTemp.createTemp();
      Hive.init(directory.path);
      await Hive.openBox('nightreserve_box');
      addTearDown(() async {
        await Hive.close();
        await directory.delete(recursive: true);
      });

      final provider = NightReserveProvider();
      addTearDown(provider.dispose);
      await provider.register(
        fullName: 'Test Guest',
        phone: '0901234567',
        password: 'password',
      );

      final bookingDate = DateTime(2030, 1, 15);
      await provider.bookTableWithDeposit(
        tableId: 'VIP-01',
        bookingDate: bookingDate,
        bookingTime: '21:30',
        orderCode: 'TEST-ORDER',
        preOrderedItems: const ['Test combo x1'],
      );
      final original = provider.currentUserBookings.single;

      expect(
        provider.getAvailableSameTierTables(original).map((table) => table.id),
        contains('VIP-02'),
      );
      expect(
        await provider.swapBookingTable(
          oldBookingKey: original.bookingKey,
          newTableId: 'ST-01',
        ),
        isFalse,
      );

      expect(
        await provider.swapBookingTable(
          oldBookingKey: original.bookingKey,
          newTableId: 'VIP-02',
        ),
        isTrue,
      );

      final swapped = provider.currentUserBookings.single;
      expect(swapped.tableId, 'VIP-02');
      expect(swapped.depositPaid, original.depositPaid);
      expect(swapped.orderCode, original.orderCode);
      expect(swapped.preOrderedItems, original.preOrderedItems);
      expect(swapped.preOrderedBillItems, original.preOrderedBillItems);
      expect(swapped.billAccessToken, original.billAccessToken);
      expect(swapped.bookingTime, original.bookingTime);
      expect(
        Hive.box('nightreserve_box').get('date_bookings'),
        contains(swapped.bookingKey),
      );
    },
  );
}
