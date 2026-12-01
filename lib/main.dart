import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import 'staff_billing.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Hive.initFlutter();
  final box = await Hive.openBox('nightreserve_box');

  if (box.get('is_reset_datetime_v3') != true) {
    await box.clear();
    await box.put('is_reset_datetime_v3', true);
  }

  runApp(
    ChangeNotifierProvider(
      create: (_) => NightReserveProvider(),
      child: const NightReserveApp(),
    ),
  );
}

// ==========================================
// BẢNG MÀU THƯƠNG HIỆU LAS VEGAS 101
// ==========================================
class VegasColors {
  static const Color bgDark = Color(0xFF0B0F14);
  static const Color surfaceDark = Color(0xFF131A22);
  static const Color electricBlue = Color(0xFF007BFF);
  static const Color cyanGlow = Color(0xFF00E5FF);
  static const Color warmGold = Color(0xFFFFB84D);
  static const Color badgeFabric = Color(0xFFDCDAD5);
  static const Color badgeInk = Color(0xFF1A222B);
}

// ==========================================
// CẤU HÌNH TÀI KHOẢN & BACKEND ĐỐI SOÁT THANH TOÁN
// ==========================================
class PaymentAppOption {
  final String id;
  final String name;
  final String shortName;
  final Color brandColor;

  const PaymentAppOption({
    required this.id,
    required this.name,
    required this.shortName,
    required this.brandColor,
  });
}

class SePayConfig {
  static const String bankId = 'MB'; // MB Bank
  static const String accountNo = '0905278153';
  static const String accountName = 'NGO TUAN KIET';

  // Truyền qua --dart-define=PAYMENT_API_BASE_URL=https://<dia-chi-dich-vu>.onrender.com khi build APK
  static const String backendBaseUrl = String.fromEnvironment(
    'PAYMENT_API_BASE_URL',
    defaultValue: '',
  );

  static const List<PaymentAppOption> supportedApps = [
    PaymentAppOption(
      id: 'tcb',
      name: 'Techcombank Mobile',
      shortName: 'TCB',
      brandColor: Color(0xFFE31837),
    ),
    PaymentAppOption(
      id: 'mb',
      name: 'MB Bank',
      shortName: 'MB',
      brandColor: Color(0xFF141ED2),
    ),
    PaymentAppOption(
      id: 'vcb',
      name: 'VCB Digibank (Vietcombank)',
      shortName: 'VCB',
      brandColor: Color(0xFF006B3F),
    ),
    PaymentAppOption(
      id: 'bidv',
      name: 'BIDV SmartBanking',
      shortName: 'BIDV',
      brandColor: Color(0xFF00529C),
    ),
    PaymentAppOption(
      id: 'icb',
      name: 'VietinBank iPay',
      shortName: 'CTG',
      brandColor: Color(0xFF005993),
    ),
    PaymentAppOption(
      id: 'acb',
      name: 'ACB ONE',
      shortName: 'ACB',
      brandColor: Color(0xFF0066B3),
    ),
    PaymentAppOption(
      id: 'tpb',
      name: 'TPBank Mobile',
      shortName: 'TPB',
      brandColor: Color(0xFF6B2D90),
    ),
    PaymentAppOption(
      id: 'vpb',
      name: 'VPBank NEO',
      shortName: 'VPB',
      brandColor: Color(0xFF009A44),
    ),
    PaymentAppOption(
      id: 'momo',
      name: 'Ví điện tử MoMo',
      shortName: 'MOMO',
      brandColor: Color(0xFFA50064),
    ),
    PaymentAppOption(
      id: 'zalopay',
      name: 'Ví điện tử ZaloPay',
      shortName: 'ZALO',
      brandColor: Color(0xFF0068FF),
    ),
  ];

  static String generateOrderCode() {
    const characters = '0123456789ABCDEF';
    final random = Random.secure();
    final suffix = List.generate(
      16,
      (_) => characters[random.nextInt(characters.length)],
    ).join();
    return 'LV101$suffix';
  }

  static String buildQrImageUrl({
    required int amount,
    required String orderCode,
  }) {
    final encodedInfo = Uri.encodeComponent(orderCode);
    final encodedName = Uri.encodeComponent(accountName);
    return 'https://img.vietqr.io/image/$bankId-$accountNo-compact2.png'
        '?amount=$amount&addInfo=$encodedInfo&accountName=$encodedName';
  }

  static Uri buildAppDeepLink({
    required String appId,
    required int amount,
    required String orderCode,
  }) {
    return Uri.https('dl.vietqr.io', '/pay', {
      'app': appId,
      'ba': '$accountNo@$bankId',
      'am': amount.toString(),
      'tn': orderCode,
      'bn': accountName,
    });
  }

  /// Kiểm tra giao dịch thông qua backend Render để bảo mật token SePay
  static Future<bool> checkTransactionPaid({
    required String orderCode,
    required int expectedAmount,
  }) async {
    if (backendBaseUrl.trim().isEmpty) {
      return false;
    }

    try {
      final cleanBase = backendBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
      final uri = Uri.parse('$cleanBase/api/payments/status').replace(
        queryParameters: {
          'orderCode': orderCode,
          'amount': expectedAmount.toString(),
        },
      );

      final response = await http
          .get(uri, headers: {'Content-Type': 'application/json'})
          .timeout(const Duration(seconds: 8));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        return data['paid'] == true || data['verified'] == true;
      }
    } catch (_) {
      // Bỏ qua lỗi mạng tạm thời, vòng lặp sẽ thử lại ở nhịp kế tiếp
    }
    return false;
  }
}

// ==========================================
// CẤU HÌNH & DỊCH VỤ TÀI KHOẢN SUPABASE
// ==========================================
class SupabaseConfig {
  static const String projectUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: '',
  );
  static const String anonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: '',
  );

  static bool get isConfigured =>
      projectUrl.trim().isNotEmpty && anonKey.trim().isNotEmpty;

  static String hashPassword(String rawPassword) {
    return sha256.convert(utf8.encode(rawPassword)).toString();
  }
}

class SupabaseAccountService {
  static Map<String, String> _headers() {
    final key = SupabaseConfig.anonKey.trim();
    return {
      'apikey': key,
      'Authorization': 'Bearer $key',
      'Content-Type': 'application/json',
    };
  }

  static Uri _usersUri([Map<String, String>? query]) {
    final base = SupabaseConfig.projectUrl.trim().replaceAll(
      RegExp(r'/+$'),
      '',
    );
    return Uri.parse('$base/rest/v1/club_users')
        .replace(queryParameters: query);
  }

  static Future<Map<String, dynamic>?> getUserByPhone(String phone) async {
    if (!SupabaseConfig.isConfigured) {
      return null;
    }

    final response = await http
        .get(
          _usersUri({'phone': 'eq.$phone', 'select': '*'}),
          headers: _headers(),
        )
        .timeout(const Duration(seconds: 8));

    if (response.statusCode != 200) {
      throw StateError(
        'Không thể tìm tài khoản trên Supabase (${response.statusCode}).',
      );
    }

    final users = jsonDecode(response.body) as List<dynamic>;
    if (users.isEmpty) {
      return null;
    }
    return Map<String, dynamic>.from(users.first as Map);
  }

  static Future<bool> createUser({
    required String phone,
    required String fullName,
    required String passwordHash,
    int totalSpent = 0,
  }) async {
    if (!SupabaseConfig.isConfigured) {
      return false;
    }

    final response = await http
        .post(
          _usersUri(),
          headers: {..._headers(), 'Prefer': 'return=representation'},
          body: jsonEncode({
            'phone': phone,
            'full_name': fullName,
            'password_hash': passwordHash,
            'total_spent': totalSpent,
          }),
        )
        .timeout(const Duration(seconds: 8));

    return response.statusCode == 201 || response.statusCode == 200;
  }

  static Future<void> updateTotalSpent({
    required String phone,
    required int totalSpent,
  }) async {
    if (!SupabaseConfig.isConfigured) {
      return;
    }

    final response = await http
        .patch(
          _usersUri({'phone': 'eq.$phone'}),
          headers: _headers(),
          body: jsonEncode({
            'total_spent': totalSpent,
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          }),
        )
        .timeout(const Duration(seconds: 8));

    if (response.statusCode != 204 && response.statusCode != 200) {
      throw StateError(
        'Không thể cập nhật chi tiêu trên Supabase (${response.statusCode}).',
      );
    }
  }
}

// ==========================================
// 1. MODELS, HẠNG THÀNH VIÊN, COMBO & SỰ KIỆN DJ
// ==========================================
class DemoPricingConfig {
  static const int discountPercent = int.fromEnvironment(
    'DEMO_PRICE_DISCOUNT_PERCENT',
    defaultValue: 95,
  );

  static int get effectiveDiscountPercent {
    if (discountPercent < 0) {
      return 0;
    }
    if (discountPercent > 100) {
      return 100;
    }
    return discountPercent;
  }

  static bool get isEnabled => effectiveDiscountPercent > 0;

  static int applyDiscount(int amount) {
    return (amount * (100 - effectiveDiscountPercent) / 100).round();
  }
}

class MembershipTier {
  final String name;
  final Color color;
  final IconData icon;
  final int minSpendRequired;
  final int? nextTierThreshold;
  final int discountPercent;
  final String perk;

  MembershipTier({
    required this.name,
    required this.color,
    required this.icon,
    required this.minSpendRequired,
    this.nextTierThreshold,
    required this.discountPercent,
    required this.perk,
  });
}

class ComboItem {
  final String id;
  final String name;
  final String category;
  final int _basePrice;
  final String description;

  int get price => DemoPricingConfig.applyDiscount(_basePrice);

  const ComboItem({
    required this.id,
    required this.name,
    required this.category,
    required int price,
    required this.description,
  }) : _basePrice = price;
}

class ClubEventItem {
  final String id;
  final String title;
  final String djLineup;
  final String timeSlot;
  final String promoBadge;
  final String description;
  final int dayOffset;

  const ClubEventItem({
    required this.id,
    required this.title,
    required this.djLineup,
    required this.timeSlot,
    required this.promoBadge,
    required this.description,
    required this.dayOffset,
  });
}

class UserAccount {
  final String phone;
  final String fullName;
  final String password;
  int totalSpent;

  UserAccount({
    required this.phone,
    required this.fullName,
    required this.password,
    this.totalSpent = 0,
  });

  MembershipTier get membershipTier {
    if (totalSpent >= 50000000) {
      return MembershipTier(
        name: 'KIM CƯƠNG',
        color: const Color(0xFF00F5FF),
        icon: Icons.diamond,
        minSpendRequired: 50000000,
        nextTierThreshold: null,
        discountPercent: 20,
        perk: 'Giảm 20% tổng bill + Tặng 1 chai Champagne mỗi lần đặt bàn VIP',
      );
    } else if (totalSpent >= 30000000) {
      return MembershipTier(
        name: 'BẠCH KIM',
        color: const Color(0xFFE0E7FF),
        icon: Icons.workspace_premium,
        minSpendRequired: 30000000,
        nextTierThreshold: 50000000,
        discountPercent: 15,
        perk: 'Giảm 15% tổng bill + Ưu tiên giữ bàn đẹp cuối tuần',
      );
    } else if (totalSpent >= 15000000) {
      return MembershipTier(
        name: 'VÀNG',
        color: const Color(0xFFFFD700),
        icon: Icons.military_tech,
        minSpendRequired: 15000000,
        nextTierThreshold: 30000000,
        discountPercent: 10,
        perk: 'Giảm 10% tổng bill + Tặng 1 tháp Cocktail chào mừng',
      );
    } else if (totalSpent >= 5000000) {
      return MembershipTier(
        name: 'BẠC',
        color: const Color(0xFFCBD5E1),
        icon: Icons.stars,
        minSpendRequired: 5000000,
        nextTierThreshold: 15000000,
        discountPercent: 5,
        perk: 'Giảm 5% tổng bill + Miễn phí đĩa trái cây theo mùa',
      );
    } else {
      return MembershipTier(
        name: 'ĐỒNG',
        color: const Color(0xFFF59E0B),
        icon: Icons.shield,
        minSpendRequired: 0,
        nextTierThreshold: 5000000,
        discountPercent: 0,
        perk: 'Tích lũy chi tiêu để mở khóa ưu đãi giảm giá & quà tặng VIP',
      );
    }
  }

  Map<String, dynamic> toMap() => {
    'phone': phone,
    'fullName': fullName,
    'password': password,
    'totalSpent': totalSpent,
  };

  factory UserAccount.fromMap(Map<String, dynamic> map) => UserAccount(
    phone: map['phone'] ?? '',
    fullName: map['fullName'] ?? '',
    password: map['password'] ?? '',
    totalSpent: map['totalSpent'] ?? 0,
  );
}

class ClubTable {
  final String id;
  final String name;
  final String zone;
  final int capacity;
  final int _baseMinSpend;

  int get minSpend => DemoPricingConfig.applyDiscount(_baseMinSpend);
  ClubTable({
    required this.id,
    required this.name,
    required this.zone,
    required this.capacity,
    required int minSpend,
  }) : _baseMinSpend = minSpend;

  int get requiredDeposit => (minSpend * 0.3).round();
}

class TableBooking {
  final String bookingKey;
  final String tableId;
  final String tableName;
  final String tableZone;
  final String bookedByPhone;
  final String customerName;
  final String bookingDate;
  final String bookingTime;
  final int depositPaid;
  final String orderCode;
  final List<String> preOrderedItems;
  final List<Map<String, dynamic>> preOrderedBillItems;
  final String billAccessToken;

  TableBooking({
    required this.bookingKey,
    required this.tableId,
    required this.tableName,
    required this.tableZone,
    required this.bookedByPhone,
    required this.customerName,
    required this.bookingDate,
    required this.bookingTime,
    required this.depositPaid,
    this.orderCode = '',
    this.preOrderedItems = const [],
    this.preOrderedBillItems = const [],
    this.billAccessToken = '',
  });

  Map<String, dynamic> toMap() => {
    'bookingKey': bookingKey,
    'tableId': tableId,
    'tableName': tableName,
    'tableZone': tableZone,
    'phone': bookedByPhone,
    'customerName': customerName,
    'bookingDate': bookingDate,
    'bookingTime': bookingTime,
    'depositPaid': depositPaid,
    'orderCode': orderCode,
    'preOrderedItems': preOrderedItems,
    'preOrderedBillItems': preOrderedBillItems,
    'billAccessToken': billAccessToken,
  };

  factory TableBooking.fromMap(Map<String, dynamic> map) => TableBooking(
    bookingKey: map['bookingKey'] ?? '',
    tableId: map['tableId'] ?? '',
    tableName: map['tableName'] ?? '',
    tableZone: map['tableZone'] ?? '',
    bookedByPhone: map['phone'] ?? '',
    customerName: map['customerName'] ?? '',
    bookingDate: map['bookingDate'] ?? '',
    bookingTime: map['bookingTime'] ?? '',
    depositPaid: map['depositPaid'] ?? 0,
    orderCode: map['orderCode'] ?? '',
    preOrderedItems: List<String>.from(map['preOrderedItems'] ?? const []),
    preOrderedBillItems: List<Map<String, dynamic>>.from(
      (map['preOrderedBillItems'] as List? ?? const []).map(
        (item) => Map<String, dynamic>.from(item as Map),
      ),
    ),
    billAccessToken: map['billAccessToken'] ?? '',
  );
}

// ==========================================
// 2. STATE MANAGEMENT & HIVE SYNC
// ==========================================
class NightReserveProvider extends ChangeNotifier {
  final Box _box = Hive.box('nightreserve_box');
  final BillingApi billingApi = BillingApi(
    backendBaseUrl: SePayConfig.backendBaseUrl,
    supabaseUrl: SupabaseConfig.projectUrl,
    supabaseAnonKey: SupabaseConfig.anonKey,
  );
  String? _lastBookingSyncError;
  String? get lastBookingSyncError => _lastBookingSyncError;

  UserAccount? _currentUser;
  UserAccount? get currentUser => _currentUser;

  int _currentTabIndex = 0;
  int get currentTabIndex => _currentTabIndex;

  void setTabIndex(int index) {
    _currentTabIndex = index;
    notifyListeners();
  }

  String? _selectedTableId;
  String? get selectedTableId => _selectedTableId;

  DateTime _selectedDate = DateTime.now();
  DateTime get selectedDate => _selectedDate;

  final List<ComboItem> _combos = const [
    ComboItem(
      id: 'CMB-VIP1',
      name: 'Royal Champagne Tower',
      category: 'Champagne',
      price: 3800000,
      description:
          'Tháp sâm panh + trái cây tươi + khô tổng hợp phục vụ bàn VIP',
    ),
    ComboItem(
      id: 'CMB-WHISKY',
      name: 'Single Malt Highland Set',
      category: 'Rượu mạnh',
      price: 2600000,
      description: 'Chai whisky 12 năm + 6 lon mixer + đĩa trái cây lớn',
    ),
    ComboItem(
      id: 'CMB-COCKTAIL',
      name: 'Vegas Neon Cocktail Tower 3L',
      category: 'Cocktail',
      price: 950000,
      description:
          'Tháp cocktail trái cây nhiệt đới mát lạnh cho nhóm 4-6 khách',
    ),
    ComboItem(
      id: 'CMB-SNACK',
      name: 'Party Tapas & Platter',
      category: 'Món nhắm',
      price: 550000,
      description: 'Khoai tây lắc phô mai, cánh gà chiên bơ tỏi, bò lúc lắc',
    ),
  ];

  List<ComboItem> get combos => _combos;

  final List<ClubEventItem> _events = const [
    ClubEventItem(
      id: 'EV-01',
      title: 'ELECTRIC NEON NIGHT',
      djLineup: 'DJ Kiet Mix • MC Hype BMT',
      timeSlot: '21:00 - 02:00',
      promoBadge: 'Tặng 1 tháp Welcome trước 22h',
      description: 'Đêm nhạc Vinahouse & EDM bùng nổ ánh sáng laser tại sàn chính Las Vegas 101.',
      dayOffset: 0,
    ),
    ClubEventItem(
      id: 'EV-02',
      title: 'HIGHLAND GROOVE & BASS',
      djLineup: 'DJ Minz • Guest Producer',
      timeSlot: '21:30 - 02:30',
      promoBadge: 'Ưu đãi nhóm từ 6 khách',
      description:
          'Set nhạc sâu lắng kết hợp drop mạnh mẽ, phù hợp cho bàn Sofa & VIP.',
      dayOffset: 1,
    ),
    ClubEventItem(
      id: 'EV-03',
      title: 'LAS VEGAS VIP WEEKEND',
      djLineup: 'Resident DJ Crew • Percussion Live',
      timeSlot: '20:30 - 03:00',
      promoBadge: 'Đặc quyền hạng Vàng trở lên',
      description: 'Trình diễn trống điện tử trực tiếp cùng dàn âm thanh tiêu chuẩn club.',
      dayOffset: 2,
    ),
  ];

  List<ClubEventItem> get events => _events;

  final List<ClubTable> _tables = [
    ClubTable(
      id: 'VIP-01',
      name: 'VIP 01',
      zone: 'VIP',
      capacity: 10,
      minSpend: 5000000,
    ),
    ClubTable(
      id: 'VIP-02',
      name: 'VIP 02',
      zone: 'VIP',
      capacity: 10,
      minSpend: 5000000,
    ),
    ClubTable(
      id: 'SF-01',
      name: 'SOFA 01',
      zone: 'Sofa',
      capacity: 6,
      minSpend: 3000000,
    ),
    ClubTable(
      id: 'SF-02',
      name: 'SOFA 02',
      zone: 'Sofa',
      capacity: 6,
      minSpend: 3000000,
    ),
    ClubTable(
      id: 'SF-03',
      name: 'SOFA 03',
      zone: 'Sofa',
      capacity: 6,
      minSpend: 3000000,
    ),
    ClubTable(
      id: 'ST-01',
      name: 'STD 01',
      zone: 'Standard',
      capacity: 4,
      minSpend: 1500000,
    ),
    ClubTable(
      id: 'ST-02',
      name: 'STD 02',
      zone: 'Standard',
      capacity: 4,
      minSpend: 1500000,
    ),
    ClubTable(
      id: 'ST-03',
      name: 'STD 03',
      zone: 'Standard',
      capacity: 4,
      minSpend: 1500000,
    ),
    ClubTable(
      id: 'ST-04',
      name: 'STD 04',
      zone: 'Standard',
      capacity: 4,
      minSpend: 1500000,
    ),
    ClubTable(
      id: 'BAR-L1',
      name: 'L1',
      zone: 'Bar Trái',
      capacity: 1,
      minSpend: 400000,
    ),
    ClubTable(
      id: 'BAR-L2',
      name: 'L2',
      zone: 'Bar Trái',
      capacity: 1,
      minSpend: 400000,
    ),
    ClubTable(
      id: 'BAR-L3',
      name: 'L3',
      zone: 'Bar Trái',
      capacity: 1,
      minSpend: 400000,
    ),
    ClubTable(
      id: 'BAR-L4',
      name: 'L4',
      zone: 'Bar Trái',
      capacity: 1,
      minSpend: 400000,
    ),
    ClubTable(
      id: 'BAR-L5',
      name: 'L5',
      zone: 'Bar Trái',
      capacity: 1,
      minSpend: 400000,
    ),
    ClubTable(
      id: 'BAR-R1',
      name: 'R1',
      zone: 'Bar Phải',
      capacity: 1,
      minSpend: 400000,
    ),
    ClubTable(
      id: 'BAR-R2',
      name: 'R2',
      zone: 'Bar Phải',
      capacity: 1,
      minSpend: 400000,
    ),
    ClubTable(
      id: 'BAR-R3',
      name: 'R3',
      zone: 'Bar Phải',
      capacity: 1,
      minSpend: 400000,
    ),
    ClubTable(
      id: 'BAR-R4',
      name: 'R4',
      zone: 'Bar Phải',
      capacity: 1,
      minSpend: 400000,
    ),
    ClubTable(
      id: 'BAR-R5',
      name: 'R5',
      zone: 'Bar Phải',
      capacity: 1,
      minSpend: 400000,
    ),
  ];

  final Map<String, TableBooking> _bookingsByKey = {};

  NightReserveProvider() {
    _initDataFromHive();
  }

  @override
  void dispose() {
    billingApi.close();
    super.dispose();
  }

  String formatDateKey(DateTime date) => DateFormat('yyyy-MM-dd').format(date);
  String formatDateDisplay(DateTime date) =>
      DateFormat('dd/MM/yyyy').format(date);
  String makeBookingKey(DateTime date, String tableId) =>
      '${formatDateKey(date)}_$tableId';

  void _initDataFromHive() {
    final savedSession = _box.get('current_user');
    if (savedSession != null) {
      final sessionUser = UserAccount.fromMap(
        Map<String, dynamic>.from(savedSession),
      );
      final usersMap = Map<String, dynamic>.from(
        _box.get('users', defaultValue: {}),
      );
      if (usersMap.containsKey(sessionUser.phone)) {
        _currentUser = UserAccount.fromMap(
          Map<String, dynamic>.from(usersMap[sessionUser.phone]),
        );
      } else {
        _currentUser = sessionUser;
      }
    }

    final todayKey = formatDateKey(DateTime.now());
    final todayDisplay = formatDateDisplay(DateTime.now());
    _bookingsByKey['${todayKey}_VIP-02'] = TableBooking(
      bookingKey: '${todayKey}_VIP-02',
      tableId: 'VIP-02',
      tableName: 'VIP 02',
      tableZone: 'VIP',
      bookedByPhone: '0900000000',
      customerName: 'Khách đặt trước',
      bookingDate: todayDisplay,
      bookingTime: '22:00',
      depositPaid: 1500000,
    );
    _bookingsByKey['${todayKey}_ST-02'] = TableBooking(
      bookingKey: '${todayKey}_ST-02',
      tableId: 'ST-02',
      tableName: 'STD 02',
      tableZone: 'Standard',
      bookedByPhone: '0900000000',
      customerName: 'Khách đặt trước',
      bookingDate: todayDisplay,
      bookingTime: '21:30',
      depositPaid: 450000,
    );

    final savedBookings = Map<String, dynamic>.from(
      _box.get('date_bookings', defaultValue: {}),
    );
    savedBookings.forEach((key, value) {
      _bookingsByKey[key] = TableBooking.fromMap(
        Map<String, dynamic>.from(value),
      );
    });
  }

  Future<void> _syncBookingsToHive() async {
    final mapToSave = <String, dynamic>{};
    _bookingsByKey.forEach((key, booking) {
      if (booking.bookedByPhone != '0900000000') {
        mapToSave[key] = booking.toMap();
      }
    });
    await _box.put('date_bookings', mapToSave);
  }

  Future<void> _syncCurrentUserToHive() async {
    if (_currentUser == null) {
      return;
    }
    final usersMap = Map<String, dynamic>.from(
      _box.get('users', defaultValue: {}),
    );
    usersMap[_currentUser!.phone] = _currentUser!.toMap();
    await _box.put('users', usersMap);
    await _box.put('current_user', _currentUser!.toMap());
    await SupabaseAccountService.updateTotalSpent(
      phone: _currentUser!.phone,
      totalSpent: _currentUser!.totalSpent,
    );
  }

  void setSelectedDate(DateTime date) {
    _selectedDate = DateTime(date.year, date.month, date.day);
    if (_selectedTableId != null &&
        isTableBookedOnDate(_selectedTableId!, _selectedDate)) {
      _selectedTableId = null;
    }
    notifyListeners();
  }

  bool isTableBookedOnDate(String tableId, DateTime date) {
    return _bookingsByKey.containsKey(makeBookingKey(date, tableId));
  }

  Future<String?> register({
    required String fullName,
    required String phone,
    required String password,
  }) async {
    final usersMap = Map<String, dynamic>.from(
      _box.get('users', defaultValue: {}),
    );
    if (usersMap.containsKey(phone)) {
      return 'Số điện thoại này đã được đăng ký!';
    }

    if (SupabaseConfig.isConfigured) {
      final cloudUser = await SupabaseAccountService.getUserByPhone(phone);
      if (cloudUser != null) {
        return 'Số điện thoại này đã được đăng ký!';
      }

      final created = await SupabaseAccountService.createUser(
        phone: phone,
        fullName: fullName,
        passwordHash: SupabaseConfig.hashPassword(password),
      );
      if (!created) {
        return 'Không thể tạo tài khoản trên Supabase. Vui lòng thử lại!';
      }
    }

    final newUser = UserAccount(
      phone: phone,
      fullName: fullName,
      password: SupabaseConfig.hashPassword(password),
      totalSpent: 0,
    );
    _currentUser = newUser;
    _currentTabIndex = 0;
    await _syncCurrentUserToHive();
    notifyListeners();
    return null;
  }

  Future<String?> login({
    required String phone,
    required String password,
  }) async {
    final usersMap = Map<String, dynamic>.from(
      _box.get('users', defaultValue: {}),
    );
    if (SupabaseConfig.isConfigured) {
      final cloudUser = await SupabaseAccountService.getUserByPhone(phone);
      if (cloudUser != null) {
        final cloudPasswordHash = cloudUser['password_hash'];
        if (cloudPasswordHash is! String ||
            cloudPasswordHash != SupabaseConfig.hashPassword(password)) {
          return 'Mật khẩu không chính xác!';
        }

        final localTotalSpent = cloudUser['total_spent'];
        _currentUser = UserAccount(
          phone: phone,
          fullName: cloudUser['full_name'] is String
              ? cloudUser['full_name'] as String
              : '',
          password: cloudPasswordHash,
          totalSpent: localTotalSpent is int
              ? localTotalSpent
              : int.tryParse('$localTotalSpent') ?? 0,
        );
        _currentTabIndex = 0;
        await _syncCurrentUserToHive();
        notifyListeners();
        return null;
      }
    }

    if (!usersMap.containsKey(phone)) {
      return 'Tài khoản không tồn tại. Vui lòng đăng ký!';
    }

    final userData = Map<String, dynamic>.from(usersMap[phone]);
    final savedPassword = userData['password'] as String? ?? '';
    if (savedPassword != password &&
        savedPassword != SupabaseConfig.hashPassword(password)) {
      return 'Mật khẩu không chính xác!';
    }

    _currentUser = UserAccount.fromMap(userData);
    _currentTabIndex = 0;
    await _box.put('current_user', _currentUser!.toMap());
    notifyListeners();
    return null;
  }

  Future<void> logout() async {
    _currentUser = null;
    _selectedTableId = null;
    _currentTabIndex = 0;
    await _box.delete('current_user');
    notifyListeners();
  }

  List<ClubTable> get tables => _tables;

  ClubTable? get selectedTable {
    if (_selectedTableId == null) {
      return null;
    }
    try {
      return _tables.firstWhere((t) => t.id == _selectedTableId);
    } catch (_) {
      return null;
    }
  }

  List<TableBooking> get currentUserBookings {
    if (_currentUser == null) {
      return [];
    }
    final list = _bookingsByKey.values
        .where((b) => b.bookedByPhone == _currentUser!.phone)
        .toList();
    list.sort((a, b) => a.bookingKey.compareTo(b.bookingKey));
    return list;
  }

  void selectTable(String tableId) {
    if (isTableBookedOnDate(tableId, _selectedDate)) {
      return;
    }
    _selectedTableId = (_selectedTableId == tableId) ? null : tableId;
    notifyListeners();
  }

  Future<bool> bookTableWithDeposit({
    required String tableId,
    required DateTime bookingDate,
    required String bookingTime,
    String orderCode = '',
    List<String> preOrderedItems = const [],
    List<Map<String, dynamic>> preOrderedBillItems = const [],
  }) async {
    if (_currentUser == null) {
      return false;
    }
    final key = makeBookingKey(bookingDate, tableId);
    if (_bookingsByKey.containsKey(key)) {
      return false;
    }

    final table = _tables.firstWhere((t) => t.id == tableId);
    final deposit = table.requiredDeposit;

    final booking = TableBooking(
      bookingKey: key,
      tableId: table.id,
      tableName: table.name,
      tableZone: table.zone,
      bookedByPhone: _currentUser!.phone,
      customerName: _currentUser!.fullName,
      bookingDate: formatDateDisplay(bookingDate),
      bookingTime: bookingTime,
      depositPaid: deposit,
      orderCode: orderCode,
      preOrderedItems: preOrderedItems,
      preOrderedBillItems: preOrderedBillItems,
      billAccessToken: BillingApi.generateCustomerToken(),
    );
    _bookingsByKey[key] = booking;

    _selectedDate = DateTime(
      bookingDate.year,
      bookingDate.month,
      bookingDate.day,
    );
    _selectedTableId = null;

    _currentUser!.totalSpent += deposit;
    await _syncCurrentUserToHive();
    await _syncBookingsToHive();
    _lastBookingSyncError = null;
    if (BillingApi.supportsCloudBooking(booking.orderCode)) {
      try {
        await billingApi.confirmBooking(
          orderCode: booking.orderCode,
          accessToken: booking.billAccessToken,
          customerName: booking.customerName,
          phone: booking.bookedByPhone,
          tableId: booking.tableId,
          tableName: booking.tableName,
          tableZone: booking.tableZone,
          bookingDate: formatDateKey(bookingDate),
          bookingTime: booking.bookingTime,
          depositAmount: booking.depositPaid,
          preorderedItems: booking.preOrderedBillItems,
        );
      } on BillingException catch (error) {
        _lastBookingSyncError = error.message;
      } on TimeoutException {
        _lastBookingSyncError =
            'Đồng bộ bill quá thời gian. Hãy báo nhân viên kiểm tra.';
      } on http.ClientException {
        _lastBookingSyncError =
            'Không kết nối được bill cloud. Hãy báo nhân viên kiểm tra.';
      } on FormatException {
        _lastBookingSyncError = 'Dữ liệu bill cloud không hợp lệ.';
      }
    }
    notifyListeners();
    return true;
  }

  Future<bool> cancelBooking(String bookingKey) async {
    final booking = _bookingsByKey[bookingKey];
    if (booking == null) {
      return false;
    }
    if (BillingApi.supportsCloudBooking(booking.orderCode) &&
        booking.billAccessToken.isNotEmpty) {
      try {
        await billingApi.cancelCustomerBooking(
          orderCode: booking.orderCode,
          accessToken: booking.billAccessToken,
        );
      } on BillingException catch (error) {
        _lastBookingSyncError = error.message;
        return false;
      } on TimeoutException {
        _lastBookingSyncError = 'Không kết nối được để hủy vé cloud.';
        return false;
      } on http.ClientException {
        _lastBookingSyncError = 'Không kết nối được để hủy vé cloud.';
        return false;
      } on FormatException {
        _lastBookingSyncError = 'Phản hồi hủy vé cloud không hợp lệ.';
        return false;
      }
    }
    _bookingsByKey.remove(bookingKey);
    await _syncBookingsToHive();
    notifyListeners();
    return true;
  }

  DateTime? _parseBookingDate(String dateStr) {
    try {
      return DateFormat('dd/MM/yyyy').parseStrict(dateStr);
    } on FormatException {
      return null;
    }
  }

  bool isSameTierZone(ClubTable currentTable, ClubTable candidate) {
    if (currentTable.id == candidate.id) {
      return false;
    }
    final isCurrentBar = currentTable.zone.startsWith('Bar');
    final isCandidateBar = candidate.zone.startsWith('Bar');
    if (isCurrentBar && isCandidateBar) {
      return true;
    }
    return currentTable.zone == candidate.zone;
  }

  List<ClubTable> getAvailableSameTierTables(TableBooking booking) {
    final parsedDate = _parseBookingDate(booking.bookingDate);
    if (parsedDate == null) {
      return [];
    }

    final currentTable = _tables.where((table) => table.id == booking.tableId);
    if (currentTable.isEmpty) {
      return [];
    }
    final bookedTable = currentTable.first;

    return _tables.where((candidate) {
      return isSameTierZone(bookedTable, candidate) &&
          !isTableBookedOnDate(candidate.id, parsedDate);
    }).toList();
  }

  Future<bool> swapBookingTable({
    required String oldBookingKey,
    required String newTableId,
  }) async {
    final oldBooking = _bookingsByKey[oldBookingKey];
    if (oldBooking == null ||
        _currentUser == null ||
        oldBooking.bookedByPhone != _currentUser!.phone) {
      return false;
    }

    final parsedDate = _parseBookingDate(oldBooking.bookingDate);
    if (parsedDate == null) {
      return false;
    }

    final currentTable = _tables.where(
      (table) => table.id == oldBooking.tableId,
    );
    final newTable = _tables.where((table) => table.id == newTableId);
    if (currentTable.isEmpty || newTable.isEmpty) {
      return false;
    }

    final candidate = newTable.first;
    final newKey = makeBookingKey(parsedDate, candidate.id);
    if (!isSameTierZone(currentTable.first, candidate) ||
        _bookingsByKey.containsKey(newKey)) {
      return false;
    }

    if (BillingApi.supportsCloudBooking(oldBooking.orderCode) &&
        oldBooking.billAccessToken.isNotEmpty) {
      try {
        await billingApi.swapCustomerBooking(
          orderCode: oldBooking.orderCode,
          accessToken: oldBooking.billAccessToken,
          tableId: candidate.id,
        );
      } on BillingException catch (error) {
        _lastBookingSyncError = error.message;
        return false;
      } on TimeoutException {
        _lastBookingSyncError = 'Không kết nối được để đổi bàn cloud.';
        return false;
      } on http.ClientException {
        _lastBookingSyncError = 'Không kết nối được để đổi bàn cloud.';
        return false;
      } on FormatException {
        _lastBookingSyncError = 'Phản hồi đổi bàn cloud không hợp lệ.';
        return false;
      }
    }

    _bookingsByKey.remove(oldBookingKey);
    _bookingsByKey[newKey] = TableBooking(
      bookingKey: newKey,
      tableId: candidate.id,
      tableName: candidate.name,
      tableZone: candidate.zone,
      bookedByPhone: oldBooking.bookedByPhone,
      customerName: oldBooking.customerName,
      bookingDate: oldBooking.bookingDate,
      bookingTime: oldBooking.bookingTime,
      depositPaid: oldBooking.depositPaid,
      orderCode: oldBooking.orderCode,
      preOrderedItems: oldBooking.preOrderedItems,
      preOrderedBillItems: oldBooking.preOrderedBillItems,
      billAccessToken: oldBooking.billAccessToken,
    );

    if (_selectedTableId == candidate.id) {
      _selectedTableId = null;
    }

    await _syncBookingsToHive();
    notifyListeners();
    return true;
  }
}

// ==========================================
// WIDGET LOGO NHÃN VẢI LAS VEGAS 101
// ==========================================
class LasVegasLogoBadge extends StatelessWidget {
  final bool compact;
  const LasVegasLogoBadge({super.key, this.compact = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 14 : 24,
        vertical: compact ? 8 : 14,
      ),
      decoration: BoxDecoration(
        color: VegasColors.badgeFabric,
        borderRadius: BorderRadius.circular(4),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.5),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 18,
          vertical: compact ? 6 : 10,
        ),
        decoration: BoxDecoration(
          border: Border.all(
            color: VegasColors.badgeInk.withOpacity(0.6),
            width: 1.2,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'LAS VEGAS',
              style: TextStyle(
                color: VegasColors.badgeInk,
                fontSize: compact ? 15 : 22,
                fontWeight: FontWeight.w900,
                letterSpacing: 3,
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: compact ? 18 : 28,
                  height: 1.8,
                  color: VegasColors.badgeInk,
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    '101',
                    style: TextStyle(
                      color: VegasColors.badgeInk,
                      fontSize: compact ? 15 : 22,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 2,
                    ),
                  ),
                ),
                Container(
                  width: compact ? 18 : 28,
                  height: 1.8,
                  color: VegasColors.badgeInk,
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              'NIGHTCLUB & LOUNGE',
              style: TextStyle(
                color: VegasColors.badgeInk.withOpacity(0.85),
                fontSize: compact ? 7.5 : 9.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 2.5,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ==========================================
// 3. APP & THEME CONFIGURATION
// ==========================================
class NightReserveApp extends StatelessWidget {
  const NightReserveApp({super.key});

  @override
  Widget build(BuildContext context) {
    final currentUser = context.watch<NightReserveProvider>().currentUser;

    return MaterialApp(
      title: 'Las Vegas 101 • NightReserve',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: VegasColors.bgDark,
        primaryColor: VegasColors.electricBlue,
        colorScheme: const ColorScheme.dark(
          primary: VegasColors.electricBlue,
          secondary: VegasColors.cyanGlow,
          surface: VegasColors.surfaceDark,
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: VegasColors.electricBlue,
            foregroundColor: Colors.white,
          ),
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: VegasColors.bgDark,
          elevation: 0,
        ),
      ),
      home: currentUser == null ? const AuthScreen() : const MainScreen(),
    );
  }
}

// ==========================================
// 4. MÀN HÌNH ĐĂNG NHẬP / ĐĂNG KÝ
// ==========================================
class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  bool _isLoginMode = true;
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _passwordController = TextEditingController();

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }

    final provider = context.read<NightReserveProvider>();
    String? errorMessage;

    try {
      if (_isLoginMode) {
        errorMessage = await provider.login(
          phone: _phoneController.text.trim(),
          password: _passwordController.text.trim(),
        );
      } else {
        errorMessage = await provider.register(
          fullName: _nameController.text.trim(),
          phone: _phoneController.text.trim(),
          password: _passwordController.text.trim(),
        );
      }
    } on TimeoutException {
      errorMessage = 'Kết nối Supabase quá thời gian. Vui lòng thử lại!';
    } on http.ClientException {
      errorMessage = 'Không thể kết nối Supabase. Vui lòng kiểm tra mạng!';
    } on StateError {
      errorMessage = 'Không thể đồng bộ tài khoản với Supabase!';
    } on FormatException {
      errorMessage = 'Dữ liệu tài khoản từ Supabase không hợp lệ!';
    }

    if (errorMessage != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(errorMessage),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment.topCenter,
            radius: 1.1,
            colors: [Color(0xFF1A2533), VegasColors.bgDark],
          ),
        ),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: VegasColors.surfaceDark,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: VegasColors.electricBlue.withOpacity(0.6),
                  width: 1.5,
                ),
                boxShadow: [
                  BoxShadow(
                    color: VegasColors.electricBlue.withOpacity(0.18),
                    blurRadius: 20,
                  ),
                ],
              ),
              child: Form(
                key: _formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const LasVegasLogoBadge(),
                    const SizedBox(height: 16),
                    const Text(
                      '101 Trần Phú, BMT, Đắk Lắk • 0947.099.999',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: VegasColors.warmGold,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _isLoginMode
                          ? 'Đăng nhập hệ thống đặt bàn VIP'
                          : 'Đăng ký thẻ thành viên mới',
                      style: const TextStyle(
                        color: Colors.white60,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 22),
                    if (!_isLoginMode) ...[
                      TextFormField(
                        controller: _nameController,
                        decoration: const InputDecoration(
                          labelText: 'Họ và tên',
                          prefixIcon: Icon(
                            Icons.person_outline,
                            color: VegasColors.cyanGlow,
                          ),
                          border: OutlineInputBorder(),
                        ),
                        validator: (val) => (val == null || val.trim().isEmpty)
                            ? 'Vui lòng nhập họ tên'
                            : null,
                      ),
                      const SizedBox(height: 16),
                    ],
                    TextFormField(
                      controller: _phoneController,
                      keyboardType: TextInputType.phone,
                      decoration: const InputDecoration(
                        labelText: 'Số điện thoại',
                        prefixIcon: Icon(
                          Icons.phone_android,
                          color: VegasColors.cyanGlow,
                        ),
                        border: OutlineInputBorder(),
                      ),
                      validator: (val) => (val == null || val.trim().length < 9)
                          ? 'Số điện thoại không hợp lệ'
                          : null,
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _passwordController,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'Mật khẩu',
                        prefixIcon: Icon(
                          Icons.lock_outline,
                          color: VegasColors.cyanGlow,
                        ),
                        border: OutlineInputBorder(),
                      ),
                      validator: (val) => (val == null || val.length < 4)
                          ? 'Mật khẩu tối thiểu 4 ký tự'
                          : null,
                    ),
                    const SizedBox(height: 24),
                    SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: _submit,
                        child: Text(
                          _isLoginMode ? 'ĐĂNG NHẬP' : 'ĐĂNG KÝ NGAY',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                            letterSpacing: 1,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextButton(
                      onPressed: () {
                        setState(() {
                          _isLoginMode = !_isLoginMode;
                          _formKey.currentState?.reset();
                        });
                      },
                      child: Text(
                        _isLoginMode
                            ? 'Chưa có tài khoản? Đăng ký ngay'
                            : 'Đã có tài khoản? Quay lại Đăng nhập',
                        style: const TextStyle(color: VegasColors.cyanGlow),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => StaffLoginScreen(
                            api: context
                                .read<NightReserveProvider>()
                                .billingApi,
                          ),
                        ),
                      ),
                      icon: const Icon(Icons.badge_outlined, size: 18),
                      label: const Text('Đăng nhập nhân viên'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ==========================================
// 5. MÀN HÌNH CHÍNH (4 TABS: SƠ ĐỒ, SỰ KIỆN, VÉ, HỒ SƠ)
// ==========================================
class MainScreen extends StatelessWidget {
  const MainScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<NightReserveProvider>();
    final screens = const [
      FloorPlanScreen(),
      EventsScheduleScreen(),
      MyTicketsScreen(),
      ProfileScreen(),
    ];

    return Scaffold(
      body: screens[provider.currentTabIndex],
      bottomNavigationBar: BottomNavigationBar(
        type: BottomNavigationBarType.fixed,
        currentIndex: provider.currentTabIndex,
        backgroundColor: VegasColors.surfaceDark,
        selectedItemColor: VegasColors.cyanGlow,
        unselectedItemColor: Colors.grey,
        onTap: (index) => provider.setTabIndex(index),
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.map_outlined),
            label: 'Sơ đồ bàn',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.celebration_outlined),
            label: 'Sự kiện / DJ',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.qr_code_2),
            label: 'Vé đặt bàn',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.person_outline),
            label: 'Cá nhân',
          ),
        ],
      ),
    );
  }
}

// ==========================================
// 6. LỊCH SỰ KIỆN / DJ THEO NGÀY & ĐẶT BÀN NHANH
// ==========================================
class EventsScheduleScreen extends StatelessWidget {
  const EventsScheduleScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<NightReserveProvider>();
    final now = DateTime.now();
    final baseDate = DateTime(now.year, now.month, now.day);

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: const Row(
          children: [
            Icon(Icons.nightlife, color: VegasColors.warmGold, size: 22),
            SizedBox(width: 8),
            Text(
              'Lịch Sự Kiện & Line-up DJ',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
          ],
        ),
      ),
      body: ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: provider.events.length,
        itemBuilder: (context, index) {
          final event = provider.events[index];
          final eventDate = baseDate.add(Duration(days: event.dayOffset));
          final dateLabel = DateFormat('dd/MM/yyyy').format(eventDate);

          return Container(
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: VegasColors.surfaceDark,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: VegasColors.electricBlue.withOpacity(0.65),
                width: 1.3,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: VegasColors.cyanGlow.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: VegasColors.cyanGlow.withOpacity(0.5),
                        ),
                      ),
                      child: Text(
                        '$dateLabel • ${event.timeSlot}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.bold,
                          color: VegasColors.cyanGlow,
                        ),
                      ),
                    ),
                    Flexible(
                      child: Text(
                        event.promoBadge,
                        textAlign: TextAlign.right,
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: VegasColors.warmGold,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  event.title,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                    color: Colors.white,
                    letterSpacing: 0.6,
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    const Icon(
                      Icons.headphones,
                      size: 15,
                      color: VegasColors.warmGold,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        event.djLineup,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: VegasColors.warmGold,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  event.description,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: Colors.white70,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    icon: const Icon(Icons.event_seat, size: 18),
                    label: Text('ĐẶT BÀN ĐÊM $dateLabel'),
                    onPressed: () {
                      provider.setSelectedDate(eventDate);
                      provider.setTabIndex(0);
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

// ==========================================
// 7. MÀN HÌNH SƠ ĐỒ BÀN + GỌI COMBO + ĐỐI SOÁT TỰ ĐỘNG
// ==========================================
class FloorPlanScreen extends StatelessWidget {
  const FloorPlanScreen({super.key});

  String _formatCurrency(int amount) {
    return NumberFormat.currency(locale: 'vi_VN', symbol: 'đ').format(amount);
  }

  Future<void> _pickFloorDate(
    BuildContext context,
    NightReserveProvider provider,
  ) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: provider.selectedDate,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 60)),
      builder: (context, child) {
        return Theme(
          data: ThemeData.dark().copyWith(
            colorScheme: const ColorScheme.dark(
              primary: VegasColors.cyanGlow,
              onPrimary: Colors.black,
              surface: VegasColors.surfaceDark,
              onSurface: Colors.white,
            ),
          ),
          child: child!,
        );
      },
    );
    if (picked != null) {
      provider.setSelectedDate(picked);
    }
  }

  String _getDateChipLabel(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = today.add(const Duration(days: 1));
    final target = DateTime(date.year, date.month, date.day);

    if (target == today) {
      return 'Hôm nay (${DateFormat('dd/MM').format(date)})';
    }
    if (target == tomorrow) {
      return 'Ngày mai (${DateFormat('dd/MM').format(date)})';
    }
    return DateFormat('dd/MM/yyyy').format(date);
  }

  void _showBankPickerSheet(
    BuildContext context, {
    required int amount,
    required String orderCode,
  }) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: VegasColors.surfaceDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        side: BorderSide(color: VegasColors.cyanGlow, width: 1.2),
      ),
      builder: (sheetCtx) {
        return DraggableScrollableSheet(
          initialChildSize: 0.65,
          minChildSize: 0.45,
          maxChildSize: 0.85,
          expand: false,
          builder: (_, scrollController) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 42,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Chọn Ngân hàng hoặc Ví điện tử',
                    style: TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.bold,
                      color: VegasColors.cyanGlow,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Số tiền cọc: ${_formatCurrency(amount)} • STK: ${SePayConfig.accountNo} (${SePayConfig.bankId})',
                    style: const TextStyle(
                      fontSize: 12,
                      color: VegasColors.warmGold,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: ListView.separated(
                      controller: scrollController,
                      itemCount: SePayConfig.supportedApps.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, index) {
                        final app = SePayConfig.supportedApps[index];
                        return InkWell(
                          onTap: () async {
                            Navigator.pop(sheetCtx);
                            await Clipboard.setData(
                              const ClipboardData(text: SePayConfig.accountNo),
                            );

                            final deepLink = SePayConfig.buildAppDeepLink(
                              appId: app.id,
                              amount: amount,
                              orderCode: orderCode,
                            );

                            final launched = await launchUrl(
                              deepLink,
                              mode: LaunchMode.externalApplication,
                            );

                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  backgroundColor: VegasColors.surfaceDark,
                                  content: Text(
                                    launched
                                        ? 'Đang mở ${app.name}... Sau khi chuyển xong app sẽ tự động xuất vé!'
                                        : 'Đã sao chép STK ${SePayConfig.accountNo} (${SePayConfig.bankId}). Hãy chuyển khoản đúng nội dung $orderCode!',
                                    style: const TextStyle(color: Colors.white),
                                  ),
                                ),
                              );
                            }
                          },
                          borderRadius: BorderRadius.circular(12),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black26,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: app.brandColor.withOpacity(0.55),
                              ),
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 40,
                                  height: 40,
                                  decoration: BoxDecoration(
                                    color: app.brandColor,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Center(
                                    child: Text(
                                      app.shortName,
                                      style: const TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w900,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        app.name,
                                        style: const TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.white,
                                        ),
                                      ),
                                      const Text(
                                        'Tự động xác nhận & xuất vé ngay khi chuyển xong',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: Colors.white54,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const Icon(
                                  Icons.arrow_forward_ios,
                                  size: 15,
                                  color: VegasColors.cyanGlow,
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<NightReserveProvider>();
    final user = provider.currentUser!;
    final tier = user.membershipTier;
    final currentDate = provider.selectedDate;

    final vipTables = provider.tables.where((t) => t.zone == 'VIP').toList();
    final sofaTables = provider.tables.where((t) => t.zone == 'Sofa').toList();
    final stdTables = provider.tables
        .where((t) => t.zone == 'Standard')
        .toList();
    final leftBarSeats = provider.tables
        .where((t) => t.zone == 'Bar Trái')
        .toList();
    final rightBarSeats = provider.tables
        .where((t) => t.zone == 'Bar Phải')
        .toList();
    final selected = provider.selectedTable;

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 62,
        titleSpacing: 14,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Las Vegas 101',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 18,
                color: VegasColors.cyanGlow,
                shadows: [
                  Shadow(color: VegasColors.electricBlue, blurRadius: 10),
                ],
              ),
            ),
            Row(
              children: [
                Flexible(
                  child: Text(
                    'Xin chào, ${user.fullName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: Colors.white70,
                    ),
                  ),
                ),
                Text(
                  ' • ${tier.name}',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.bold,
                    color: tier.color,
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          Center(
            child: Container(
              margin: const EdgeInsets.only(right: 12),
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                color: VegasColors.surfaceDark,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: VegasColors.warmGold.withOpacity(0.55),
                ),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.phone, size: 11, color: VegasColors.warmGold),
                  SizedBox(width: 4),
                  Text(
                    '0947099999',
                    style: TextStyle(
                      fontSize: 11,
                      color: VegasColors.warmGold,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            margin: const EdgeInsets.fromLTRB(12, 2, 12, 6),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: VegasColors.surfaceDark,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: VegasColors.cyanGlow.withOpacity(0.45)),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.calendar_month,
                  size: 18,
                  color: VegasColors.cyanGlow,
                ),
                const SizedBox(width: 8),
                const Text(
                  'Ngày đặt:',
                  style: TextStyle(fontSize: 12, color: Colors.white70),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _getDateChipLabel(currentDate),
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: VegasColors.warmGold,
                    ),
                  ),
                ),
                InkWell(
                  onTap: () => _pickFloorDate(context, provider),
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: VegasColors.electricBlue.withOpacity(0.25),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: VegasColors.cyanGlow),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.edit_calendar,
                          size: 13,
                          color: VegasColors.cyanGlow,
                        ),
                        SizedBox(width: 4),
                        Text(
                          'Đổi ngày',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.bold,
                            color: VegasColors.cyanGlow,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _buildLegendItem(VegasColors.cyanGlow, 'Còn trống'),
                _buildLegendItem(VegasColors.warmGold, 'Đang chọn'),
                _buildLegendItem(Colors.grey.shade800, 'Đã đặt'),
              ],
            ),
          ),

          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(10),
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: VegasColors.surfaceDark,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: VegasColors.electricBlue,
                    width: 1.5,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: VegasColors.electricBlue.withOpacity(0.2),
                      blurRadius: 14,
                    ),
                  ],
                ),
                child: Column(
                  children: [
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0xFF4A3518), Color(0xFF131A22)],
                        ),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: VegasColors.electricBlue,
                          width: 1.5,
                        ),
                      ),
                      child: Column(
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                            children: List.generate(
                              7,
                              (_) => Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  color: VegasColors.warmGold,
                                  shape: BoxShape.circle,
                                  boxShadow: [
                                    BoxShadow(
                                      color: VegasColors.warmGold,
                                      blurRadius: 8,
                                      spreadRadius: 2,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            '🎧 BỤC DJ • LAS VEGAS 101',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              letterSpacing: 1.5,
                              color: VegasColors.cyanGlow,
                              shadows: [
                                Shadow(
                                  color: VegasColors.electricBlue,
                                  blurRadius: 10,
                                ),
                              ],
                            ),
                          ),
                          const Text(
                            '101 TRẦN PHÚ, BMT, ĐẮK LẮK',
                            style: TextStyle(
                              fontSize: 9.5,
                              color: Colors.white60,
                              letterSpacing: 1,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    const Text(
                      'KHU VỰC VIP (SÁT SÂN KHẤU)',
                      style: TextStyle(
                        fontSize: 11,
                        color: VegasColors.warmGold,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: vipTables
                          .map(
                            (t) =>
                                Expanded(child: _buildTableCard(provider, t)),
                          )
                          .toList(),
                    ),
                    const SizedBox(height: 18),

                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        _buildSideBarWithSeats(
                          provider,
                          'BAR TRÁI',
                          leftBarSeats,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Column(
                            children: [
                              const Text(
                                'KHU VỰC SOFA LOUNGE',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: VegasColors.cyanGlow,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: sofaTables
                                    .map(
                                      (t) => Expanded(
                                        child: _buildTableCard(
                                          provider,
                                          t,
                                          compact: true,
                                        ),
                                      ),
                                    )
                                    .toList(),
                              ),
                              const SizedBox(height: 18),
                              const Text(
                                'KHU VỰC STANDARD',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: Colors.white60,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: _buildTableCard(
                                      provider,
                                      stdTables[0],
                                      compact: true,
                                    ),
                                  ),
                                  Expanded(
                                    child: _buildTableCard(
                                      provider,
                                      stdTables[1],
                                      compact: true,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Row(
                                children: [
                                  Expanded(
                                    child: _buildTableCard(
                                      provider,
                                      stdTables[2],
                                      compact: true,
                                    ),
                                  ),
                                  Expanded(
                                    child: _buildTableCard(
                                      provider,
                                      stdTables[3],
                                      compact: true,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        _buildSideBarWithSeats(
                          provider,
                          'BAR PHẢI',
                          rightBarSeats,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),

          if (selected != null)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: const BoxDecoration(
                color: VegasColors.surfaceDark,
                borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
                border: Border(
                  top: BorderSide(color: VegasColors.warmGold, width: 1.5),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          selected.zone.startsWith('Bar')
                              ? 'Ghế ${selected.name} (${selected.zone}) • ${DateFormat('dd/MM').format(currentDate)}'
                              : '${selected.name} (${selected.zone}) • ${DateFormat('dd/MM').format(currentDate)}',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: VegasColors.cyanGlow,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Min-spend: ${_formatCurrency(selected.minSpend)} • ${selected.capacity} khách',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.white70,
                          ),
                        ),
                        if (DemoPricingConfig.isEnabled)
                          Text(
                            'GIÁ DEMO: giảm ${DemoPricingConfig.effectiveDiscountPercent}% (chỉ áp dụng đặt mới)',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.redAccent,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        Text(
                          'Cọc giữ chỗ (30%): ${_formatCurrency(selected.requiredDeposit)}',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            color: VegasColors.warmGold,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 14,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: () =>
                        _showDepositBookingDialog(context, provider, selected),
                    child: const Text(
                      'CHỌN LỊCH & CỌC',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSideBarWithSeats(
    NightReserveProvider provider,
    String barTitle,
    List<ClubTable> seats,
  ) {
    return Container(
      width: 44,
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
      decoration: BoxDecoration(
        color: VegasColors.electricBlue.withOpacity(0.1),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: VegasColors.electricBlue.withOpacity(0.6),
          width: 1,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.wine_bar, size: 14, color: VegasColors.warmGold),
          const SizedBox(height: 2),
          Text(
            barTitle,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 8.5,
              fontWeight: FontWeight.bold,
              color: VegasColors.warmGold,
            ),
          ),
          const SizedBox(height: 6),
          ...seats.map((seat) {
            final isBooked = provider.isTableBookedOnDate(
              seat.id,
              provider.selectedDate,
            );
            final isSelected = provider.selectedTableId == seat.id;
            Color seatBg;
            Color seatBorder;
            Color textColor;

            if (isBooked) {
              seatBg = Colors.grey.shade900;
              seatBorder = Colors.grey.shade700;
              textColor = Colors.grey;
            } else if (isSelected) {
              seatBg = VegasColors.warmGold;
              seatBorder = Colors.white;
              textColor = Colors.black;
            } else {
              seatBg = VegasColors.electricBlue.withOpacity(0.2);
              seatBorder = VegasColors.cyanGlow;
              textColor = VegasColors.cyanGlow;
            }

            return GestureDetector(
              onTap: isBooked ? null : () => provider.selectTable(seat.id),
              child: Container(
                width: 34,
                height: 32,
                margin: const EdgeInsets.symmetric(vertical: 3),
                decoration: BoxDecoration(
                  color: seatBg,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: seatBorder,
                    width: isSelected ? 1.8 : 1.2,
                  ),
                ),
                child: Center(
                  child: Text(
                    seat.name,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: textColor,
                    ),
                  ),
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildLegendItem(Color color, String label) {
    return Row(
      children: [
        Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(4),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: const TextStyle(fontSize: 12, color: Colors.white70),
        ),
      ],
    );
  }

  Widget _buildTableCard(
    NightReserveProvider provider,
    ClubTable table, {
    bool compact = false,
  }) {
    final isBooked = provider.isTableBookedOnDate(
      table.id,
      provider.selectedDate,
    );
    final isSelected = provider.selectedTableId == table.id;
    Color bgColor;
    Color borderColor;

    if (isBooked) {
      bgColor = Colors.grey.shade900;
      borderColor = Colors.grey.shade700;
    } else if (isSelected) {
      bgColor = VegasColors.warmGold.withOpacity(0.22);
      borderColor = VegasColors.warmGold;
    } else {
      bgColor = VegasColors.electricBlue.withOpacity(0.12);
      borderColor = VegasColors.cyanGlow;
    }

    return GestureDetector(
      onTap: isBooked ? null : () => provider.selectTable(table.id),
      child: Container(
        margin: EdgeInsets.all(compact ? 3 : 5),
        padding: EdgeInsets.symmetric(
          vertical: compact ? 8 : 10,
          horizontal: 4,
        ),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: borderColor, width: isSelected ? 2 : 1.2),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              table.name,
              style: TextStyle(
                fontSize: compact ? 11.5 : 14,
                fontWeight: FontWeight.bold,
                color: isBooked ? Colors.grey : Colors.white,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              isBooked ? 'Đã đặt' : '${table.capacity} người',
              style: TextStyle(
                fontSize: compact ? 9.5 : 11,
                color: isBooked
                    ? Colors.redAccent
                    : (isSelected
                          ? VegasColors.warmGold
                          : VegasColors.cyanGlow),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showDepositBookingDialog(
    BuildContext context,
    NightReserveProvider provider,
    ClubTable table,
  ) async {
    void showAvailabilityMessage(String message) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), backgroundColor: Colors.redAccent),
      );
    }

    try {
      final available = await provider.billingApi.isTableAvailable(
        tableId: table.id,
        date: provider.formatDateKey(provider.selectedDate),
      );
      if (!context.mounted) return;
      if (!available) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Bàn đã được đặt trên hệ thống cho ngày này.'),
            backgroundColor: Colors.redAccent,
          ),
        );
        return;
      }
    } on BillingException catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Chưa thể xác nhận tình trạng bàn: ${error.message}'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
      return;
    } on TimeoutException {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Kết nối kiểm tra bàn quá thời gian. Hãy thử lại.'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
      return;
    } on http.ClientException {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Không kết nối được để kiểm tra bàn.'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
      return;
    } on FormatException {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Phản hồi kiểm tra bàn không hợp lệ.'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
      return;
    }

    final user = provider.currentUser!;
    final discountPercent = user.membershipTier.discountPercent;
    DateTime chosenDate = provider.selectedDate;
    TimeOfDay chosenTime = const TimeOfDay(hour: 21, minute: 30);
    final String orderCode = SePayConfig.generateOrderCode();
    final Map<String, int> comboQuantities = {};

    Timer? pollingTimer;
    bool isCheckingNow = false;
    bool isCompleted = false;

    String formatTime24(TimeOfDay t) {
      final h = t.hour.toString().padLeft(2, '0');
      final m = t.minute.toString().padLeft(2, '0');
      return '$h:$m';
    }

    bool isWithinOperatingHours(TimeOfDay time) {
      final isEveningOrLateNight = time.hour >= 19;
      final isEarlyMorning =
          time.hour < 3 || (time.hour == 3 && time.minute == 0);
      return isEveningOrLateNight || isEarlyMorning;
    }

    int calcRawComboTotal() {
      int total = 0;
      for (final item in provider.combos) {
        final qty = comboQuantities[item.id] ?? 0;
        total += item.price * qty;
      }
      return total;
    }

    int calcDiscountedComboTotal() {
      final raw = calcRawComboTotal();
      return (raw * (100 - discountPercent) / 100).round();
    }

    List<String> buildPreOrderSummary() {
      final list = <String>[];
      for (final item in provider.combos) {
        final qty = comboQuantities[item.id] ?? 0;
        if (qty > 0) {
          list.add('${item.name} x$qty');
        }
      }
      return list;
    }

    List<Map<String, dynamic>> buildPreOrderBillItems() {
      final items = <Map<String, dynamic>>[];
      for (final item in provider.combos) {
        final quantity = comboQuantities[item.id] ?? 0;
        if (quantity > 0) {
          items.add({
            'itemName': item.name,
            'unitPrice': (item.price * (100 - discountPercent) / 100).round(),
            'quantity': quantity,
          });
        }
      }
      return items;
    }

    final displayTitle = table.zone.startsWith('Bar')
        ? 'Ghế ${table.name} (${table.zone})'
        : table.name;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogContext, setModalState) {
          final isAlreadyBookedThatDay = provider.isTableBookedOnDate(
            table.id,
            chosenDate,
          );
          final formattedDate = DateFormat('dd/MM/yyyy').format(chosenDate);
          final formattedTime = formatTime24(chosenTime);
          final discountedComboTotal = calcDiscountedComboTotal();
          final meetsMinSpend = discountedComboTotal >= table.minSpend;
          final preOrderedSummary = buildPreOrderSummary();
          final preOrderedBillItems = buildPreOrderBillItems();

          Future<void> handlePaymentSuccess() async {
            if (isCompleted) {
              return;
            }
            isCompleted = true;
            pollingTimer?.cancel();

            final ok = await provider.bookTableWithDeposit(
              tableId: table.id,
              bookingDate: chosenDate,
              bookingTime: formattedTime,
              orderCode: orderCode,
              preOrderedItems: preOrderedSummary,
              preOrderedBillItems: preOrderedBillItems,
            );

            if (ctx.mounted) {
              Navigator.pop(ctx);
            }

            if (ok) {
              provider.setTabIndex(2); // Tự động chuyển sang Tab Vé đặt bàn

              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    backgroundColor: Colors.green.shade800,
                    duration: const Duration(seconds: 5),
                    content: Row(
                      children: [
                        const Icon(
                          Icons.check_circle,
                          color: Colors.white,
                          size: 22,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Đã nhận chuyển khoản ${_formatCurrency(table.requiredDeposit)}! Vé $displayTitle ($formattedTime • $formattedDate) đã sẵn sàng.',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }
              final syncError = provider.lastBookingSyncError;
              if (syncError != null && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    backgroundColor: Colors.deepOrange.shade800,
                    duration: const Duration(seconds: 8),
                    content: Text(
                      'Vé đã lưu trên máy nhưng bill chưa đồng bộ: $syncError',
                    ),
                  ),
                );
              }
            }
          }

          pollingTimer ??= Timer.periodic(const Duration(seconds: 3), (
            timer,
          ) async {
            if (isCompleted || isAlreadyBookedThatDay || isCheckingNow) {
              return;
            }
            isCheckingNow = true;
            final paid = await SePayConfig.checkTransactionPaid(
              orderCode: orderCode,
              expectedAmount: table.requiredDeposit,
            );
            isCheckingNow = false;

            if (paid) {
              await handlePaymentSuccess();
            }
          });

          return PopScope(
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) {
                pollingTimer?.cancel();
              }
            },
            child: AlertDialog(
              backgroundColor: VegasColors.surfaceDark,
              title: Text(
                'Đặt Lịch, Combo & Cọc • $displayTitle',
                style: const TextStyle(
                  color: VegasColors.cyanGlow,
                  fontSize: 16,
                ),
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.black26,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: VegasColors.electricBlue.withOpacity(0.4),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'LAS VEGAS 101 • 101 Trần Phú, BMT, Đắk Lắk',
                            style: TextStyle(
                              fontSize: 11,
                              color: VegasColors.warmGold,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const Divider(color: Colors.white12, height: 12),
                          if (DemoPricingConfig.isEnabled)
                            Text(
                              'GIÁ DEMO: giảm ${DemoPricingConfig.effectiveDiscountPercent}% cho combo, min-spend và tiền cọc. Số tiền QR/đối soát cũng đã giảm.',
                              style: const TextStyle(
                                fontSize: 11,
                                color: Colors.redAccent,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          Text(
                            'Khách đặt: ${user.fullName} (${user.phone}) • ${user.membershipTier.name}',
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Min-spend vị trí: ${_formatCurrency(table.minSpend)}',
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.grey,
                            ),
                          ),
                          Text(
                            'Tiền cọc giữ chỗ (30%): ${_formatCurrency(table.requiredDeposit)}',
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: VegasColors.warmGold,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // CHỌN NGÀY
                    const Text(
                      'Chọn ngày đặt bàn:',
                      style: TextStyle(fontSize: 12, color: Colors.white70),
                    ),
                    const SizedBox(height: 6),
                    InkWell(
                      onTap: () async {
                        final now = DateTime.now();
                        final picked = await showDatePicker(
                          context: dialogContext,
                          initialDate: chosenDate,
                          firstDate: DateTime(now.year, now.month, now.day),
                          lastDate: now.add(const Duration(days: 60)),
                          builder: (context, child) {
                            return Theme(
                              data: ThemeData.dark().copyWith(
                                colorScheme: const ColorScheme.dark(
                                  primary: VegasColors.cyanGlow,
                                  onPrimary: Colors.black,
                                  surface: VegasColors.surfaceDark,
                                  onSurface: Colors.white,
                                ),
                              ),
                              child: child!,
                            );
                          },
                        );
                        if (picked != null) {
                          try {
                            final available = await provider.billingApi
                                .isTableAvailable(
                                  tableId: table.id,
                                  date: DateFormat('yyyy-MM-dd').format(picked),
                                );
                            if (!available) {
                              showAvailabilityMessage(
                                'Bàn đã được đặt trên hệ thống cho ngày này.',
                              );
                              return;
                            }
                            setModalState(() => chosenDate = picked);
                          } on BillingException catch (error) {
                            showAvailabilityMessage(
                              'Chưa thể xác nhận tình trạng bàn: ${error.message}',
                            );
                          } on TimeoutException {
                            showAvailabilityMessage(
                              'Kết nối kiểm tra bàn quá thời gian. Hãy thử lại.',
                            );
                          } on http.ClientException {
                            showAvailabilityMessage(
                              'Không kết nối được để kiểm tra bàn.',
                            );
                          } on FormatException {
                            showAvailabilityMessage(
                              'Phản hồi kiểm tra bàn không hợp lệ.',
                            );
                          }
                        }
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black26,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isAlreadyBookedThatDay
                                ? Colors.redAccent
                                : VegasColors.cyanGlow,
                          ),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              children: [
                                const Icon(
                                  Icons.calendar_today,
                                  size: 16,
                                  color: VegasColors.cyanGlow,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  formattedDate,
                                  style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            ),
                            const Text(
                              'Thay đổi',
                              style: TextStyle(
                                fontSize: 12,
                                color: VegasColors.warmGold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (isAlreadyBookedThatDay)
                      const Padding(
                        padding: EdgeInsets.only(top: 4),
                        child: Text(
                          '⚠️ Vị trí này đã có khách đặt vào ngày này!',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Colors.redAccent,
                          ),
                        ),
                      ),
                    const SizedBox(height: 10),

                    // CHỌN GIỜ (19:00 - 03:00)
                    const Text(
                      'Chọn giờ nhận bàn (19:00 - 03:00):',
                      style: TextStyle(fontSize: 12, color: Colors.white70),
                    ),
                    const SizedBox(height: 6),
                    InkWell(
                      onTap: () async {
                        final pickedTime = await showTimePicker(
                          context: dialogContext,
                          initialTime: isWithinOperatingHours(chosenTime)
                              ? chosenTime
                              : const TimeOfDay(hour: 21, minute: 30),
                          helpText: 'GIỜ HOẠT ĐỘNG: 19:00 - 03:00',
                          builder: (context, child) {
                            return MediaQuery(
                              data: MediaQuery.of(context)
                                  .copyWith(alwaysUse24HourFormat: true),
                              child: Theme(
                                data: ThemeData.dark().copyWith(
                                  colorScheme: const ColorScheme.dark(
                                    primary: VegasColors.warmGold,
                                    onPrimary: Colors.black,
                                    surface: VegasColors.surfaceDark,
                                    onSurface: Colors.white,
                                  ),
                                ),
                                child: child!,
                              ),
                            );
                          },
                        );
                        if (pickedTime != null) {
                          if (!isWithinOperatingHours(pickedTime)) {
                            if (dialogContext.mounted) {
                              ScaffoldMessenger.of(dialogContext).showSnackBar(
                                const SnackBar(
                                  backgroundColor: Colors.redAccent,
                                  content: Text(
                                    'Las Vegas 101 chỉ mở cửa từ 19:00 đến 03:00! Vui lòng chọn giờ trong khung này.',
                                  ),
                                ),
                              );
                            }
                            return;
                          }
                          setModalState(() => chosenTime = pickedTime);
                        }
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black26,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: VegasColors.warmGold),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              children: [
                                const Icon(
                                  Icons.access_time_filled,
                                  size: 17,
                                  color: VegasColors.warmGold,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  formattedTime,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                    color: VegasColors.warmGold,
                                  ),
                                ),
                              ],
                            ),
                            const Text(
                              '19:00 - 03:00',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: VegasColors.cyanGlow,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children:
                          [
                            const TimeOfDay(hour: 19, minute: 30),
                            const TimeOfDay(hour: 21, minute: 30),
                            const TimeOfDay(hour: 23, minute: 00),
                            const TimeOfDay(hour: 1, minute: 00),
                          ].map((preset) {
                            final label = formatTime24(preset);
                            final isCurrent =
                                chosenTime.hour == preset.hour &&
                                chosenTime.minute == preset.minute;
                            return ChoiceChip(
                              label: Text(
                                label,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: isCurrent
                                      ? Colors.black
                                      : Colors.white,
                                ),
                              ),
                              selected: isCurrent,
                              selectedColor: VegasColors.warmGold,
                              backgroundColor: Colors.black38,
                              onSelected: (_) {
                                if (isWithinOperatingHours(preset)) {
                                  setModalState(() => chosenTime = preset);
                                }
                              },
                            );
                          }).toList(),
                    ),

                    const SizedBox(height: 14),
                    // CHỨC NĂNG 5: GỌI TRƯỚC COMBO / ĐỒ UỐNG
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Gọi trước Combo / Đồ uống:',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: VegasColors.cyanGlow,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (discountPercent > 0)
                          Text(
                            'Ưu đãi hạng -$discountPercent%',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.greenAccent,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ...provider.combos.map((combo) {
                      final qty = comboQuantities[combo.id] ?? 0;
                      return Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black26,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: qty > 0
                                ? VegasColors.warmGold
                                : Colors.white12,
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    combo.name,
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.white,
                                    ),
                                  ),
                                  Text(
                                    _formatCurrency(combo.price),
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      color: VegasColors.warmGold,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(
                                Icons.remove_circle_outline,
                                size: 18,
                                color: Colors.white70,
                              ),
                              onPressed: qty > 0
                                  ? () => setModalState(
                                      () => comboQuantities[combo.id] = qty - 1,
                                    )
                                  : null,
                            ),
                            Text(
                              '$qty',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(
                                Icons.add_circle_outline,
                                size: 18,
                                color: VegasColors.cyanGlow,
                              ),
                              onPressed: () => setModalState(
                                () => comboQuantities[combo.id] = qty + 1,
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.black38,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Dự kiến combo (sau ưu đãi): ${_formatCurrency(discountedComboTotal)}',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                          ),
                          Text(
                            meetsMinSpend
                                ? '✓ Đã đạt mức Min-spend (${_formatCurrency(table.minSpend)})'
                                : '• Còn thiếu ${_formatCurrency(table.minSpend - discountedComboTotal)} để đạt Min-spend (thanh toán phần còn lại tại quán)',
                            style: TextStyle(
                              fontSize: 11,
                              color: meetsMinSpend
                                  ? Colors.greenAccent
                                  : VegasColors.warmGold,
                            ),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 14),
                    const Center(
                      child: Text(
                        'Quét mã VietQR hoặc chọn App Ngân hàng bên dưới:',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          color: VegasColors.cyanGlow,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Center(
                      child: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Image.network(
                          SePayConfig.buildQrImageUrl(
                            amount: table.requiredDeposit,
                            orderCode: orderCode,
                          ),
                          width: 200,
                          height: 225,
                          fit: BoxFit.contain,
                          loadingBuilder: (context, child, progress) {
                            if (progress == null) {
                              return child;
                            }
                            return const SizedBox(
                              width: 200,
                              height: 225,
                              child: Center(child: CircularProgressIndicator()),
                            );
                          },
                          errorBuilder: (_, __, ___) => QrImageView(
                            data:
                                '${SePayConfig.bankId}|${SePayConfig.accountNo}|${table.requiredDeposit}|$orderCode',
                            version: QrVersions.auto,
                            size: 140,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),

                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: VegasColors.electricBlue.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: VegasColors.cyanGlow.withOpacity(0.5),
                        ),
                      ),
                      child: Column(
                        children: [
                          Text(
                            '${SePayConfig.bankId}: ${SePayConfig.accountNo} • ${SePayConfig.accountName}',
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Nội dung CK bắt buộc: $orderCode',
                            style: const TextStyle(
                              fontSize: 12,
                              color: VegasColors.warmGold,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 6),
                          const Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              SizedBox(
                                width: 12,
                                height: 12,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: VegasColors.cyanGlow,
                                ),
                              ),
                              SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  'Đang chờ nhận tiền tự động qua hệ thống...',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: VegasColors.cyanGlow,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),

                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: VegasColors.cyanGlow,
                          side: const BorderSide(
                            color: VegasColors.cyanGlow,
                            width: 1.3,
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        icon: const Icon(Icons.open_in_new, size: 18),
                        label: const Text(
                          'Chuyển khoản qua App Ngân hàng / Ví',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 12.5,
                          ),
                        ),
                        onPressed: () {
                          _showBankPickerSheet(
                            context,
                            amount: table.requiredDeposit,
                            orderCode: orderCode,
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    pollingTimer?.cancel();
                    Navigator.pop(ctx);
                  },
                  child: const Text(
                    'Đóng / Hủy',
                    style: TextStyle(color: Colors.white60),
                  ),
                ),
                ElevatedButton.icon(
                  icon: const Icon(Icons.sync, size: 17),
                  label: const Text('Kiểm tra ngay'),
                  onPressed: isAlreadyBookedThatDay
                      ? null
                      : () async {
                          final paid = await SePayConfig.checkTransactionPaid(
                            orderCode: orderCode,
                            expectedAmount: table.requiredDeposit,
                          );
                          if (paid) {
                            await handlePaymentSuccess();
                          } else if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Hệ thống chưa nhận được giao dịch. Vui lòng đợi vài giây sau khi chuyển khoản!',
                                ),
                              ),
                            );
                          }
                        },
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

// ==========================================
// 8. MÀN HÌNH VÉ ĐẶT BÀN
// ==========================================
class MyTicketsScreen extends StatelessWidget {
  const MyTicketsScreen({super.key});

  String _formatCurrency(int amount) {
    return NumberFormat.currency(locale: 'vi_VN', symbol: 'đ').format(amount);
  }

  void _openCustomerBill(
    BuildContext context,
    NightReserveProvider provider,
    TableBooking booking,
  ) {
    if (!BillingApi.supportsCloudBooking(booking.orderCode) ||
        booking.billAccessToken.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Vé cũ chưa có mã truy cập bill cloud. Vui lòng liên hệ nhân viên.',
          ),
        ),
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CustomerBillScreen(
          api: provider.billingApi,
          orderCode: booking.orderCode,
          accessToken: booking.billAccessToken,
        ),
      ),
    );
  }

  void _showSwapTableDialog(
    BuildContext context,
    NightReserveProvider provider,
    TableBooking booking,
  ) {
    final candidates = provider.getAvailableSameTierTables(booking);
    String? chosenTableId = candidates.isNotEmpty ? candidates.first.id : null;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogContext, setModalState) {
          return AlertDialog(
            backgroundColor: VegasColors.surfaceDark,
            title: Text(
              'Đổi bàn cùng cấp • ${booking.tableName}',
              style: const TextStyle(color: VegasColors.cyanGlow, fontSize: 16),
            ),
            content: candidates.isEmpty
                ? Text(
                    'Hiện không còn bàn/ghế trống cùng hạng vào ngày ${booking.bookingDate}.',
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Ngày ${booking.bookingDate} • ${booking.bookingTime} • Giữ nguyên cọc ${_formatCurrency(booking.depositPaid)}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: VegasColors.warmGold,
                        ),
                      ),
                      const SizedBox(height: 10),
                      ...candidates.map((table) {
                        final title = table.zone.startsWith('Bar')
                            ? 'Ghế ${table.name} (${table.zone})'
                            : '${table.name} (${table.zone} • ${table.capacity} khách)';
                        final isSelected = chosenTableId == table.id;
                        return Semantics(
                          selected: isSelected,
                          button: true,
                          child: InkWell(
                            onTap: () {
                              setModalState(() => chosenTableId = table.id);
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Row(
                                children: [
                                  Icon(
                                    isSelected
                                        ? Icons.radio_button_checked
                                        : Icons.radio_button_off,
                                    color: VegasColors.cyanGlow,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      title,
                                      style: const TextStyle(
                                        fontSize: 13.5,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      }),
                    ],
                  ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text(
                  'Đóng',
                  style: TextStyle(color: Colors.white60),
                ),
              ),
              if (candidates.isNotEmpty && chosenTableId != null)
                ElevatedButton(
                  onPressed: () async {
                    final ok = await provider.swapBookingTable(
                      oldBookingKey: booking.bookingKey,
                      newTableId: chosenTableId!,
                    );
                    if (ctx.mounted) {
                      Navigator.pop(ctx);
                    }
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          backgroundColor: ok
                              ? Colors.green.shade800
                              : Colors.redAccent,
                          content: Text(
                            ok
                                ? 'Đã đổi bàn thành công! Mã QR Check-in đã được cập nhật.'
                                : provider.lastBookingSyncError ??
                                      'Không thể đổi bàn. Vui lòng thử lại!',
                          ),
                        ),
                      );
                    }
                  },
                  child: const Text('Xác nhận đổi'),
                ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<NightReserveProvider>();
    final bookings = provider.currentUserBookings;

    return Scaffold(
      appBar: AppBar(title: const Text('🎟️ Vé Đặt Bàn Đã Cọc')),
      body: bookings.isEmpty
          ? const Center(
              child: Text(
                'Tài khoản của bạn chưa đặt bàn nào.\nHãy chọn ngày, vị trí trên Sơ đồ bàn và thanh toán cọc nhé!',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey),
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: bookings.length,
              itemBuilder: (context, index) {
                final booking = bookings[index];
                final qrPayload =
                    'NIGHTRESERVE|LASVEGAS101|${booking.tableId}|${booking.bookingDate}_${booking.bookingTime}|${booking.bookedByPhone}|${booking.orderCode}';
                final displayTitle = booking.tableZone.startsWith('Bar')
                    ? 'Ghế ${booking.tableName} • ${booking.tableZone}'
                    : '${booking.tableName} • Khu ${booking.tableZone}';

                return Card(
                  color: VegasColors.surfaceDark,
                  margin: const EdgeInsets.only(bottom: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: const BorderSide(
                      color: VegasColors.electricBlue,
                      width: 1.5,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              displayTitle,
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: VegasColors.warmGold,
                              ),
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                TextButton.icon(
                                  onPressed: () => _showSwapTableDialog(
                                    context,
                                    provider,
                                    booking,
                                  ),
                                  icon: const Icon(
                                    Icons.swap_horiz,
                                    color: VegasColors.cyanGlow,
                                    size: 18,
                                  ),
                                  label: const Text(
                                    'Đổi bàn',
                                    style: TextStyle(
                                      color: VegasColors.cyanGlow,
                                    ),
                                  ),
                                ),
                                TextButton.icon(
                                  onPressed: () async {
                                    final ok = await provider.cancelBooking(
                                      booking.bookingKey,
                                    );
                                    if (!context.mounted) return;
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          ok
                                              ? 'Đã hủy vé. Tiền cọc cần được quán đối soát thủ công.'
                                              : provider.lastBookingSyncError ?? 'Không thể hủy vé. Vui lòng thử lại.',
                                        ),
                                        backgroundColor: ok
                                            ? Colors.green.shade800
                                            : Colors.redAccent,
                                      ),
                                    );
                                  },
                                  icon: const Icon(
                                    Icons.cancel_outlined,
                                    color: Colors.redAccent,
                                    size: 18,
                                  ),
                                  label: const Text(
                                    'Hủy chỗ',
                                    style: TextStyle(color: Colors.redAccent),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                        const Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            '📍 LAS VEGAS 101 • 101 Trần Phú, BMT',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.white60,
                            ),
                          ),
                        ),
                        const Divider(color: Colors.white12),
                        const SizedBox(height: 6),
                        Text(
                          'Khách hàng: ${booking.customerName} (${booking.bookedByPhone})',
                          style: const TextStyle(fontSize: 14),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(
                              Icons.event_available,
                              size: 16,
                              color: VegasColors.cyanGlow,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'Lịch nhận chỗ: ${booking.bookingTime} • Ngày ${booking.bookingDate}',
                              style: const TextStyle(
                                color: VegasColors.cyanGlow,
                                fontWeight: FontWeight.bold,
                                fontSize: 13.5,
                              ),
                            ),
                          ],
                        ),
                        if (booking.preOrderedItems.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: Colors.black26,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              'Combo gọi trước: ${booking.preOrderedItems.join(', ')}',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 12,
                                color: VegasColors.warmGold,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                        if (BillingApi.supportsCloudBooking(
                              booking.orderCode,
                            ) &&
                            booking.billAccessToken.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Flexible(
                                child: SelectableText(
                                  'Mã giao dịch: ${booking.orderCode}',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: Colors.white54,
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: 'Sao chép mã giao dịch',
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints(
                                  minWidth: 36,
                                  minHeight: 36,
                                ),
                                onPressed: () async {
                                  await Clipboard.setData(
                                    ClipboardData(text: booking.orderCode),
                                  );
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Đã sao chép mã giao dịch.',
                                      ),
                                    ),
                                  );
                                },
                                icon: const Icon(
                                  Icons.copy,
                                  size: 16,
                                  color: VegasColors.cyanGlow,
                                ),
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.green.withOpacity(0.15),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: Colors.greenAccent.withOpacity(0.5),
                            ),
                          ),
                          child: Text(
                            'Đã cọc: ${_formatCurrency(booking.depositPaid)}',
                            style: const TextStyle(
                              fontSize: 13.5,
                              color: Colors.greenAccent,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        if (booking.orderCode.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            onPressed: () =>
                                _openCustomerBill(context, provider, booking),
                            icon: const Icon(
                              Icons.receipt_long,
                              color: VegasColors.cyanGlow,
                            ),
                            label: const Text(
                              'Xem bill & thanh toán còn lại',
                              style: TextStyle(color: VegasColors.cyanGlow),
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),
                        const Text(
                          '📞 Hotline: 0947099999',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: VegasColors.warmGold,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: QrImageView(
                            data: qrPayload,
                            version: QrVersions.auto,
                            size: 135.0,
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Đưa mã QR này cho lễ tân khi Check-in',
                          style: TextStyle(fontSize: 12, color: Colors.grey),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}

// ==========================================
// 9. MÀN HÌNH THÔNG TIN CÁ NHÂN & HẠNG THÀNH VIÊN
// ==========================================
class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key});

  String _formatCurrency(int amount) {
    return NumberFormat.currency(locale: 'vi_VN', symbol: 'đ').format(amount);
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<NightReserveProvider>();
    final user = provider.currentUser!;
    final tier = user.membershipTier;

    double progress = 1.0;
    int remainingToNext = 0;
    if (tier.nextTierThreshold != null) {
      final range = tier.nextTierThreshold! - tier.minSpendRequired;
      final currentInTier = user.totalSpent - tier.minSpendRequired;
      progress = (currentInTier / range).clamp(0.0, 1.0);
      remainingToNext = tier.nextTierThreshold! - user.totalSpent;
    }

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: const Row(
          children: [
            Icon(Icons.person_pin, color: VegasColors.cyanGlow, size: 22),
            SizedBox(width: 8),
            Text(
              'Hồ Sơ Thành Viên',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Khu vực nhân viên',
            icon: const Icon(Icons.badge_outlined, color: VegasColors.cyanGlow),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => StaffLoginScreen(api: provider.billingApi),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Đăng xuất',
            icon: const Icon(Icons.logout, color: Colors.redAccent),
            onPressed: () => provider.logout(),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    tier.color.withOpacity(0.28),
                    VegasColors.surfaceDark,
                  ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: tier.color, width: 1.6),
                boxShadow: [
                  BoxShadow(
                    color: tier.color.withOpacity(0.22),
                    blurRadius: 14,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: tier.color.withOpacity(0.18),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: tier.color.withOpacity(0.6),
                                ),
                              ),
                              child: Icon(
                                tier.icon,
                                color: tier.color,
                                size: 26,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Flexible(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'HẠNG THÀNH VIÊN',
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: Colors.white70,
                                      letterSpacing: 1.1,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    tier.name,
                                    style: TextStyle(
                                      fontSize: 20,
                                      fontWeight: FontWeight.w900,
                                      color: tier.color,
                                      letterSpacing: 1,
                                      shadows: [
                                        Shadow(
                                          color: tier.color.withOpacity(0.85),
                                          blurRadius: 12,
                                        ),
                                        const Shadow(
                                          color: Colors.black87,
                                          blurRadius: 4,
                                          offset: Offset(0, 1),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            'LAS VEGAS 101',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: Colors.white70,
                              fontSize: 11.5,
                            ),
                          ),
                          SizedBox(height: 2),
                          Text(
                            '101 Trần Phú, BMT',
                            style: TextStyle(
                              color: Colors.white54,
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const Divider(color: Colors.white12, height: 24),
                  Text(
                    user.fullName.toUpperCase(),
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.8,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'SĐT: ${user.phone}',
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 12.5,
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'Tổng chi tiêu tích lũy tại Club:',
                    style: TextStyle(fontSize: 11.5, color: Colors.white70),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _formatCurrency(user.totalSpent),
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                      color: VegasColors.cyanGlow,
                    ),
                  ),
                  const SizedBox(height: 12),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 7,
                      backgroundColor: Colors.black45,
                      valueColor: AlwaysStoppedAnimation<Color>(tier.color),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    tier.nextTierThreshold != null
                        ? 'Chi tiêu thêm ${_formatCurrency(remainingToNext)} để lên hạng tiếp theo'
                        : 'Bạn đã đạt hạng thành viên cao nhất (${tier.name})!',
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: Colors.white70,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: VegasColors.surfaceDark,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: VegasColors.electricBlue.withOpacity(0.45),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(
                        Icons.card_giftcard,
                        color: VegasColors.warmGold,
                        size: 18,
                      ),
                      SizedBox(width: 6),
                      Text(
                        'ĐẶC QUYỀN HẠNG HIỆN TẠI',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                          color: VegasColors.warmGold,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    tier.perk,
                    style: const TextStyle(
                      fontSize: 13.5,
                      height: 1.4,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            const Row(
              children: [
                Icon(
                  Icons.leaderboard_rounded,
                  color: VegasColors.cyanGlow,
                  size: 18,
                ),
                SizedBox(width: 6),
                Text(
                  'CÁC MỐC HẠNG THÀNH VIÊN',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13.5,
                    color: VegasColors.cyanGlow,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            _buildTierRow(
              'ĐỒNG',
              '0đ - 5.000.000đ',
              const Color(0xFFF59E0B),
              Icons.shield,
              tier.name == 'ĐỒNG',
            ),
            _buildTierRow(
              'BẠC',
              'Từ 5.000.000đ',
              const Color(0xFFCBD5E1),
              Icons.stars,
              tier.name == 'BẠC',
            ),
            _buildTierRow(
              'VÀNG',
              'Từ 15.000.000đ',
              const Color(0xFFFFD700),
              Icons.military_tech,
              tier.name == 'VÀNG',
            ),
            _buildTierRow(
              'BẠCH KIM',
              'Từ 30.000.000đ',
              const Color(0xFFE0E7FF),
              Icons.workspace_premium,
              tier.name == 'BẠCH KIM',
            ),
            _buildTierRow(
              'KIM CƯƠNG',
              'Từ 50.000.000đ',
              const Color(0xFF00F5FF),
              Icons.diamond,
              tier.name == 'KIM CƯƠNG',
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTierRow(
    String name,
    String condition,
    Color color,
    IconData icon,
    bool isCurrentTier,
  ) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isCurrentTier
            ? color.withOpacity(0.18)
            : color.withOpacity(0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isCurrentTier ? color : color.withOpacity(0.35),
          width: isCurrentTier ? 1.5 : 1,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Icon(icon, size: 16, color: color),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    'HẠNG $name',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 12.5,
                      letterSpacing: 0.4,
                      color: color,
                      shadows: [
                        Shadow(color: color.withOpacity(0.65), blurRadius: 8),
                      ],
                    ),
                  ),
                ),
                if (isCurrentTier) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Text(
                      'HIỆN TẠI',
                      style: TextStyle(
                        fontSize: 8.5,
                        fontWeight: FontWeight.w900,
                        color: Colors.black,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 6),
          Text(
            condition,
            style: TextStyle(
              fontSize: 12,
              fontWeight: isCurrentTier ? FontWeight.bold : FontWeight.w500,
              color: isCurrentTier ? Colors.white : Colors.white70,
            ),
          ),
        ],
      ),
    );
  }
}
