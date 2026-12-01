import 'package:flutter_test/flutter_test.dart';
import 'package:nightpulse/main.dart';

void main() {
  test('generates an order code accepted by the payment verifier', () {
    expect(
      SePayConfig.generateOrderCode(),
      matches(RegExp(r'^LV101[A-F0-9]{16}$')),
    );
  });

  test('applies configured demo discount to new combo and table prices', () {
    const basePrice = 100000;
    expect(DemoPricingConfig.effectiveDiscountPercent, 95);
    final discountedPrice = (basePrice *
            (100 - DemoPricingConfig.effectiveDiscountPercent) /
            100)
        .round();
    expect(discountedPrice, 5000);
    final table = ClubTable(
      id: 'TEST-01',
      name: 'Test',
      zone: 'Test',
      capacity: 1,
      minSpend: basePrice,
    );
    const combo = ComboItem(
      id: 'TEST-COMBO',
      name: 'Test combo',
      category: 'Test',
      price: basePrice,
      description: 'Test',
    );

    expect(table.minSpend, discountedPrice);
    expect(table.requiredDeposit, (discountedPrice * 0.3).round());
    expect(combo.price, discountedPrice);
  });
}
