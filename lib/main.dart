import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Hive.initFlutter();
  final box = await Hive.openBox('nightreserve_box');

  // Làm mới dữ liệu sạch để hỗ trợ cấu trúc đặt bàn theo Ngày & Giờ tùy ý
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
// CẤU HÌNH TÀI KHOẢN NHẬN CỌC VIETQR
// ==========================================
class PaymentAppOption {
  final String id;
  final String name;
  final String shortName;
  final Color brandColor;
  final IconData icon;

  const PaymentAppOption({
    required this.id,
    required this.name,
    required this.shortName,
    required this.brandColor,
    required this.icon,
  });
}

class VietQRConfig {
  static const String bankId = 'TCB';
  static const String accountNo = '4716072005';
  static const String accountName = 'NGO TUAN KIET';

  static const List<PaymentAppOption> supportedApps = [
    PaymentAppOption(
      id: 'tcb',
      name: 'Techcombank Mobile',
      shortName: 'TCB',
      brandColor: Color(0xFFE31837),
      icon: Icons.account_balance,
    ),
    PaymentAppOption(
      id: 'mb',
      name: 'MB Bank',
      shortName: 'MB',
      brandColor: Color(0xFF141ED2),
      icon: Icons.account_balance,
    ),
    PaymentAppOption(
      id: 'vcb',
      name: 'VCB Digibank (Vietcombank)',
      shortName: 'VCB',
      brandColor: Color(0xFF006B3F),
      icon: Icons.account_balance,
    ),
    PaymentAppOption(
      id: 'bidv',
      name: 'BIDV SmartBanking',
      shortName: 'BIDV',
      brandColor: Color(0xFF00529C),
      icon: Icons.account_balance,
    ),
    PaymentAppOption(
      id: 'icb',
      name: 'VietinBank iPay',
      shortName: 'CTG',
      brandColor: Color(0xFF005993),
      icon: Icons.account_balance,
    ),
    PaymentAppOption(
      id: 'acb',
      name: 'ACB ONE',
      shortName: 'ACB',
      brandColor: Color(0xFF0066B3),
      icon: Icons.account_balance,
    ),
    PaymentAppOption(
      id: 'tpb',
      name: 'TPBank Mobile',
      shortName: 'TPB',
      brandColor: Color(0xFF6B2D90),
      icon: Icons.account_balance,
    ),
    PaymentAppOption(
      id: 'vpb',
      name: 'VPBank NEO',
      shortName: 'VPB',
      brandColor: Color(0xFF009A44),
      icon: Icons.account_balance,
    ),
    PaymentAppOption(
      id: 'momo',
      name: 'Ví điện tử MoMo',
      shortName: 'MOMO',
      brandColor: Color(0xFFA50064),
      icon: Icons.account_balance_wallet,
    ),
    PaymentAppOption(
      id: 'zalopay',
      name: 'Ví điện tử ZaloPay',
      shortName: 'ZALO',
      brandColor: Color(0xFF0068FF),
      icon: Icons.account_balance_wallet,
    ),
  ];

  static String buildQrImageUrl({
    required int amount,
    required String addInfo,
  }) {
    return Uri.https(
      'img.vietqr.io',
      '/image/$bankId-$accountNo-compact2.png',
      {
        'amount': amount.toString(),
        'addInfo': addInfo,
        'accountName': accountName,
      },
    ).toString();
  }

  static Uri buildAppDeepLink({
    required String appId,
    required int amount,
    required String addInfo,
  }) {
    return Uri.https('dl.vietqr.io', '/pay', {
      'app': appId,
      'ba': '$accountNo@$bankId',
      'am': amount.toString(),
      'tn': addInfo,
      'bn': accountName,
    });
  }
}

class ManualPaymentException implements Exception {
  final String message;

  const ManualPaymentException(this.message);

  @override
  String toString() => message;
}

class ManualPaymentConfig {
  static const String apiBaseUrl = String.fromEnvironment(
    'PAYMENT_API_BASE_URL',
  );
  static const String _orderCodeCharacters = '0123456789ABCDEF';
  static final Random _secureRandom = Random.secure();

  static String generateOrderCode() {
    final suffix = List.generate(
      16,
      (_) =>
          _orderCodeCharacters[_secureRandom.nextInt(
            _orderCodeCharacters.length,
          )],
    ).join();
    return 'LV101$suffix';
  }

  static Future<String> submitRequest({
    required String orderCode,
    required int amount,
    required String tableId,
    required String tableName,
    required String tableZone,
    required String customerName,
    required String phone,
    required String bookingDate,
    required String bookingTime,
  }) async {
    final requestUri = _endpoint('/api/manual-payments');
    try {
      final response = await http
          .post(
            requestUri,
            headers: const {
              'Accept': 'application/json',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'orderCode': orderCode,
              'amount': amount,
              'tableId': tableId,
              'tableName': tableName,
              'tableZone': tableZone,
              'customerName': customerName,
              'phone': phone,
              'bookingDate': bookingDate,
              'bookingTime': bookingTime,
            }),
          )
          .timeout(const Duration(seconds: 8));
      final payload = _decodeResponse(response);
      final status = payload['status'];
      if (!{'pending', 'approved', 'rejected'}.contains(status)) {
        throw const ManualPaymentException(
          'Backend trả về trạng thái yêu cầu không hợp lệ.',
        );
      }
      return status as String;
    } on http.ClientException {
      throw const ManualPaymentException(
        'Không kết nối được backend xác nhận thanh toán.',
      );
    } on TimeoutException {
      throw const ManualPaymentException(
        'Backend xác nhận thanh toán phản hồi quá lâu.',
      );
    }
  }

  static Future<String> checkStatus({required String orderCode}) async {
    try {
      final statusUri = _endpoint('/api/manual-payments/status')
          .replace(queryParameters: {'orderCode': orderCode});
      final response = await http
          .get(statusUri, headers: const {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 8));
      final payload = _decodeResponse(response);
      final status = payload['status'];
      if (!{'pending', 'approved', 'rejected'}.contains(status)) {
        throw const ManualPaymentException(
          'Backend trả về trạng thái yêu cầu không hợp lệ.',
        );
      }
      return status as String;
    } on http.ClientException {
      throw const ManualPaymentException(
        'Không kết nối được backend xác nhận thanh toán.',
      );
    } on TimeoutException {
      throw const ManualPaymentException(
        'Backend xác nhận thanh toán phản hồi quá lâu.',
      );
    }
  }

  static Uri _endpoint(String path) {
    final configuredBaseUrl = apiBaseUrl.trim();
    final baseUri = Uri.tryParse(configuredBaseUrl);
    if (configuredBaseUrl.isEmpty ||
        baseUri == null ||
        !baseUri.hasScheme ||
        baseUri.host.isEmpty ||
        !{'http', 'https'}.contains(baseUri.scheme)) {
      throw const ManualPaymentException(
        'URL backend xác nhận thanh toán chưa được cấu hình hợp lệ.',
      );
    }
    return baseUri.resolve(path);
  }

  static Map<String, dynamic> _decodeResponse(http.Response response) {
    dynamic payload;
    try {
      payload = jsonDecode(response.body);
    } on FormatException {
      throw const ManualPaymentException(
        'Backend trả về dữ liệu xác nhận không hợp lệ.',
      );
    }

    if (payload is! Map<String, dynamic>) {
      throw const ManualPaymentException(
        'Backend trả về dữ liệu xác nhận không hợp lệ.',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final error = payload['error'];
      throw ManualPaymentException(
        error is String
            ? error
            : 'Backend không xử lý được yêu cầu (HTTP ${response.statusCode}).',
      );
    }
    return payload;
  }
}

// ==========================================
// 1. MODELS & HẠNG THÀNH VIÊN
// ==========================================
class MembershipTier {
  final String name;
  final Color color;
  final IconData icon;
  final int minSpendRequired;
  final int? nextTierThreshold;
  final String perk;

  MembershipTier({
    required this.name,
    required this.color,
    required this.icon,
    required this.minSpendRequired,
    this.nextTierThreshold,
    required this.perk,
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
        perk: 'Giảm 20% tổng bill + Tặng 1 chai Champagne mỗi lần đặt bàn VIP',
      );
    } else if (totalSpent >= 30000000) {
      return MembershipTier(
        name: 'BẠCH KIM',
        color: const Color(0xFFE0E7FF),
        icon: Icons.workspace_premium,
        minSpendRequired: 30000000,
        nextTierThreshold: 50000000,
        perk: 'Giảm 15% tổng bill + Ưu tiên giữ bàn đẹp cuối tuần',
      );
    } else if (totalSpent >= 15000000) {
      return MembershipTier(
        name: 'VÀNG',
        color: const Color(0xFFFFD700),
        icon: Icons.military_tech,
        minSpendRequired: 15000000,
        nextTierThreshold: 30000000,
        perk: 'Giảm 10% tổng bill + Tặng 1 tháp Cocktail chào mừng',
      );
    } else if (totalSpent >= 5000000) {
      return MembershipTier(
        name: 'BẠC',
        color: const Color(0xFFCBD5E1),
        icon: Icons.stars,
        minSpendRequired: 5000000,
        nextTierThreshold: 15000000,
        perk: 'Giảm 5% tổng bill + Miễn phí đĩa trái cây theo mùa',
      );
    } else {
      return MembershipTier(
        name: 'ĐỒNG',
        color: const Color(0xFFF59E0B),
        icon: Icons.shield,
        minSpendRequired: 0,
        nextTierThreshold: 5000000,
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
  static const int demoDiscountPercent = 90;

  final String id;
  final String name;
  final String zone;
  final int capacity;
  final int minSpend;

  ClubTable({
    required this.id,
    required this.name,
    required this.zone,
    required this.capacity,
    required this.minSpend,
  });

  int get effectiveMinSpend =>
      (minSpend * (100 - demoDiscountPercent) / 100).round();

  int get requiredDeposit => (effectiveMinSpend * 0.3).round();
}

class TableBooking {
  final String bookingKey; // VD: "2026-11-12_VIP-01"
  final String tableId;
  final String tableName;
  final String tableZone;
  final String bookedByPhone;
  final String customerName;
  final String bookingDate; // dd/MM/yyyy
  final String bookingTime; // HH:mm
  final int depositPaid;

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
  );
}

// ==========================================
// 2. STATE MANAGEMENT & HIVE SYNC
// ==========================================
class NightReserveProvider extends ChangeNotifier {
  final Box _box = Hive.box('nightreserve_box');

  UserAccount? _currentUser;
  UserAccount? get currentUser => _currentUser;

  String? _selectedTableId;
  String? get selectedTableId => _selectedTableId;

  DateTime _selectedDate = DateTime.now();
  DateTime get selectedDate => _selectedDate;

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
    // 5 Ghế Quầy Bar Trái (L1 -> L5)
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
    // 5 Ghế Quầy Bar Phải (R1 -> R5)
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

    // Dữ liệu đặt trước mặc định cho ngày hôm nay để sơ đồ sinh động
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
    _bookingsByKey['${todayKey}_BAR-L2'] = TableBooking(
      bookingKey: '${todayKey}_BAR-L2',
      tableId: 'BAR-L2',
      tableName: 'L2',
      tableZone: 'Bar Trái',
      bookedByPhone: '0900000000',
      customerName: 'Khách đặt trước',
      bookingDate: todayDisplay,
      bookingTime: '21:30',
      depositPaid: 120000,
    );
    _bookingsByKey['${todayKey}_BAR-R4'] = TableBooking(
      bookingKey: '${todayKey}_BAR-R4',
      tableId: 'BAR-R4',
      tableName: 'R4',
      tableZone: 'Bar Phải',
      bookedByPhone: '0900000000',
      customerName: 'Khách đặt trước',
      bookingDate: todayDisplay,
      bookingTime: '22:00',
      depositPaid: 120000,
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
    if (_currentUser == null) return;
    final usersMap = Map<String, dynamic>.from(
      _box.get('users', defaultValue: {}),
    );
    usersMap[_currentUser!.phone] = _currentUser!.toMap();
    await _box.put('users', usersMap);
    await _box.put('current_user', _currentUser!.toMap());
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

    final newUser = UserAccount(
      phone: phone,
      fullName: fullName,
      password: password,
      totalSpent: 0,
    );
    _currentUser = newUser;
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
    if (!usersMap.containsKey(phone)) {
      return 'Tài khoản không tồn tại. Vui lòng đăng ký!';
    }

    final userData = Map<String, dynamic>.from(usersMap[phone]);
    if (userData['password'] != password) {
      return 'Mật khẩu không chính xác!';
    }

    _currentUser = UserAccount.fromMap(userData);
    await _box.put('current_user', _currentUser!.toMap());
    notifyListeners();
    return null;
  }

  Future<void> logout() async {
    _currentUser = null;
    _selectedTableId = null;
    await _box.delete('current_user');
    notifyListeners();
  }

  List<ClubTable> get tables => _tables;

  ClubTable? get selectedTable {
    if (_selectedTableId == null) return null;
    try {
      return _tables.firstWhere((t) => t.id == _selectedTableId);
    } catch (_) {
      return null;
    }
  }

  List<TableBooking> get currentUserBookings {
    if (_currentUser == null) return [];
    final list = _bookingsByKey.values
        .where((b) => b.bookedByPhone == _currentUser!.phone)
        .toList();
    list.sort((a, b) => a.bookingKey.compareTo(b.bookingKey));
    return list;
  }

  void selectTable(String tableId) {
    if (isTableBookedOnDate(tableId, _selectedDate)) return;
    _selectedTableId = (_selectedTableId == tableId) ? null : tableId;
    notifyListeners();
  }

  Future<bool> bookTableWithDeposit({
    required String tableId,
    required DateTime bookingDate,
    required String bookingTime,
  }) async {
    if (_currentUser == null) return false;
    final key = makeBookingKey(bookingDate, tableId);
    if (_bookingsByKey.containsKey(key)) {
      return false; // Bàn đã được đặt vào ngày này
    }

    final table = _tables.firstWhere((t) => t.id == tableId);
    final deposit = table.requiredDeposit;

    _bookingsByKey[key] = TableBooking(
      bookingKey: key,
      tableId: table.id,
      tableName: table.name,
      tableZone: table.zone,
      bookedByPhone: _currentUser!.phone,
      customerName: _currentUser!.fullName,
      bookingDate: formatDateDisplay(bookingDate),
      bookingTime: bookingTime,
      depositPaid: deposit,
    );

    _selectedDate = DateTime(
      bookingDate.year,
      bookingDate.month,
      bookingDate.day,
    );
    _selectedTableId = null;

    _currentUser!.totalSpent += deposit;
    await _syncCurrentUserToHive();
    await _syncBookingsToHive();
    notifyListeners();
    return true;
  }

  Future<void> cancelBooking(String bookingKey) async {
    if (_bookingsByKey.containsKey(bookingKey)) {
      _bookingsByKey.remove(bookingKey);
      await _syncBookingsToHive();
      notifyListeners();
    }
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
            color: Colors.black.withValues(alpha: 0.5),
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
            color: VegasColors.badgeInk.withValues(alpha: 0.6),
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
                color: VegasColors.badgeInk.withValues(alpha: 0.85),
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
    if (!_formKey.currentState!.validate()) return;

    final provider = context.read<NightReserveProvider>();
    String? errorMessage;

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
                  color: VegasColors.electricBlue.withValues(alpha: 0.6),
                  width: 1.5,
                ),
                boxShadow: [
                  BoxShadow(
                    color: VegasColors.electricBlue.withValues(alpha: 0.18),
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
// 5. MÀN HÌNH CHÍNH (3 TABS: SƠ ĐỒ, VÉ, HỒ SƠ)
// ==========================================
class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  int _currentIndex = 0;

  @override
  Widget build(BuildContext context) {
    final screens = const [
      FloorPlanScreen(),
      MyTicketsScreen(),
      ProfileScreen(),
    ];

    return Scaffold(
      body: screens[_currentIndex],
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _currentIndex,
        backgroundColor: VegasColors.surfaceDark,
        selectedItemColor: VegasColors.cyanGlow,
        unselectedItemColor: Colors.grey,
        onTap: (index) => setState(() => _currentIndex = index),
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.map_outlined),
            label: 'Sơ đồ bàn',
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
// 6. MÀN HÌNH SƠ ĐỒ BÀN + LỊCH CHỌN NGÀY & GIỜ TÙY Ý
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
                  color: VegasColors.warmGold.withValues(alpha: 0.55),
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
          // THANH CHỌN NGÀY ĐẶT BÀN TRÊN SƠ ĐỒ
          Container(
            margin: const EdgeInsets.fromLTRB(12, 2, 12, 6),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: VegasColors.surfaceDark,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: VegasColors.cyanGlow.withValues(alpha: 0.45),
              ),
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
                      color: VegasColors.electricBlue.withValues(alpha: 0.25),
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

          // CHÚ THÍCH TRẠNG THÁI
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
                      color: VegasColors.electricBlue.withValues(alpha: 0.2),
                      blurRadius: 14,
                    ),
                  ],
                ),
                child: Column(
                  children: [
                    // BỤC DJ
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

                    // KHU VIP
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

                    // CỤM GIỮA: QUẦY BAR 5 GHẾ 2 BÊN BAO QUANH SOFA & STANDARD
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

          // THANH CHI TIẾT & ĐẶT CỌC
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
                          'Min-spend: ${_formatCurrency(selected.effectiveMinSpend)} • ${selected.capacity} khách',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.white70,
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
        color: VegasColors.electricBlue.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: VegasColors.electricBlue.withValues(alpha: 0.6),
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
              seatBg = VegasColors.electricBlue.withValues(alpha: 0.2);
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
      bgColor = VegasColors.warmGold.withValues(alpha: 0.22);
      borderColor = VegasColors.warmGold;
    } else {
      bgColor = VegasColors.electricBlue.withValues(alpha: 0.12);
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

  void _showBankPickerSheet(
    BuildContext context, {
    required int amount,
    required String transferNote,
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
                    'Số tiền cọc: ${_formatCurrency(amount)} • STK: ${VietQRConfig.accountNo} (${VietQRConfig.bankId})',
                    style: const TextStyle(
                      fontSize: 12,
                      color: VegasColors.warmGold,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: ListView.separated(
                      controller: scrollController,
                      itemCount: VietQRConfig.supportedApps.length,
                      separatorBuilder: (context, index) =>
                          const SizedBox(height: 8),
                      itemBuilder: (_, index) {
                        final app = VietQRConfig.supportedApps[index];
                        return InkWell(
                          onTap: () async {
                            Navigator.pop(sheetCtx);
                            final clipboardText = [
                              'Ngân hàng: ${VietQRConfig.bankId}',
                              'Số tài khoản: ${VietQRConfig.accountNo}',
                              'Chủ tài khoản: ${VietQRConfig.accountName}',
                              'Số tiền: ${_formatCurrency(amount)}',
                              'Nội dung chuyển khoản: $transferNote',
                            ].join('\n');

                            var copied = false;
                            String? copyError;
                            try {
                              await Clipboard.setData(
                                ClipboardData(text: clipboardText),
                              );
                              copied = true;
                            } on PlatformException catch (error) {
                              copyError = error.message ?? error.code;
                            }

                            final copyStatus = copied
                                ? 'Đã sao chép thông tin chuyển khoản.'
                                : 'Không sao chép được thông tin: $copyError';
                            if (kIsWeb) {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      '$copyStatus Mở ứng dụng ngân hàng để hoàn tất.',
                                    ),
                                  ),
                                );
                              }
                              return;
                            }

                            try {
                              final launched = await launchUrl(
                                VietQRConfig.buildAppDeepLink(
                                  appId: app.id,
                                  amount: amount,
                                  addInfo: transferNote,
                                ),
                                mode: LaunchMode.externalApplication,
                              );

                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    backgroundColor: VegasColors.surfaceDark,
                                    content: Text(
                                      launched
                                          ? 'Đang mở ${app.name}. $copyStatus'
                                          : 'Không mở được ${app.name}. $copyStatus',
                                      style: const TextStyle(
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                );
                              }
                            } on PlatformException catch (error) {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    backgroundColor: VegasColors.surfaceDark,
                                    content: Text(
                                      'Không mở được ${app.name}: ${error.message ?? error.code}. $copyStatus',
                                      style: const TextStyle(
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                );
                              }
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
                                color: app.brandColor.withValues(alpha: 0.55),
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
                                        'Chuyển khoản nhanh VietQR 24/7',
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

  void _showDepositBookingDialog(
    BuildContext context,
    NightReserveProvider provider,
    ClubTable table,
  ) {
    final floorPlanContext = context;
    final user = provider.currentUser!;
    DateTime chosenDate = provider.selectedDate;
    TimeOfDay chosenTime = const TimeOfDay(hour: 21, minute: 30);
    final orderCode = ManualPaymentConfig.generateOrderCode();
    Timer? pollingTimer;
    var isCheckingPayment = false;
    var manualRequestSubmitted = false;
    var manualRequestRejected = false;
    var isDialogClosed = false;
    String? paymentStatusMessage;

    String formatTime24(TimeOfDay t) {
      final h = t.hour.toString().padLeft(2, '0');
      final m = t.minute.toString().padLeft(2, '0');
      return '$h:$m';
    }

    final displayTitle = table.zone.startsWith('Bar')
        ? 'Ghế ${table.name} (${table.zone})'
        : table.name;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModalState) {
          final isAlreadyBookedThatDay = provider.isTableBookedOnDate(
            table.id,
            chosenDate,
          );
          final formattedDate = DateFormat('dd/MM/yyyy').format(chosenDate);
          final formattedTime = formatTime24(chosenTime);
          final transferContent = orderCode;
          final depositQrData =
              'VIETQR|${VietQRConfig.bankId}-${VietQRConfig.accountNo}|$transferContent|AMOUNT_${table.requiredDeposit}';

          Future<void> handlePaymentSuccess() async {
            if (isDialogClosed) return;
            isDialogClosed = true;
            pollingTimer?.cancel();

            final bookingTime = formatTime24(chosenTime);
            final ok = await provider.bookTableWithDeposit(
              tableId: table.id,
              bookingDate: chosenDate,
              bookingTime: bookingTime,
            );
            if (ctx.mounted) Navigator.pop(ctx);

            if (floorPlanContext.mounted) {
              ScaffoldMessenger.of(floorPlanContext).showSnackBar(
                SnackBar(
                  backgroundColor: ok
                      ? Colors.green.shade800
                      : Colors.red.shade800,
                  content: Text(
                    ok
                        ? 'Đã xác nhận tiền cọc ${_formatCurrency(table.requiredDeposit)}. Vé $displayTitle lúc $bookingTime ngày ${DateFormat('dd/MM/yyyy').format(chosenDate)} đã sẵn sàng.'
                        : 'Đã nhận tiền nhưng bàn này vừa được đặt. Vui lòng liên hệ quán để được hỗ trợ.',
                  ),
                ),
              );
            }
          }

          Future<void> checkManualStatus() async {
            if (isDialogClosed ||
                isCheckingPayment ||
                !manualRequestSubmitted ||
                provider.isTableBookedOnDate(table.id, chosenDate)) {
              return;
            }

            isCheckingPayment = true;
            if (context.mounted) setModalState(() {});
            try {
              final status = await ManualPaymentConfig.checkStatus(
                orderCode: orderCode,
              );
              if (isDialogClosed) return;
              if (status == 'approved') {
                await handlePaymentSuccess();
              } else if (status == 'rejected') {
                pollingTimer?.cancel();
                manualRequestRejected = true;
                paymentStatusMessage = 'Nhân viên chưa thể xác nhận khoản cọc. Vui lòng liên hệ quán.';
              }
            } on ManualPaymentException catch (error) {
              paymentStatusMessage = error.message;
            } finally {
              isCheckingPayment = false;
              if (context.mounted && !isDialogClosed) {
                setModalState(() {});
              }
            }
          }

          Future<void> requestManualApproval() async {
            if (isDialogClosed ||
                isCheckingPayment ||
                manualRequestSubmitted ||
                provider.isTableBookedOnDate(table.id, chosenDate)) {
              return;
            }

            isCheckingPayment = true;
            if (context.mounted) setModalState(() {});
            try {
              final status = await ManualPaymentConfig.submitRequest(
                orderCode: orderCode,
                amount: table.requiredDeposit,
                tableId: table.id,
                tableName: table.name,
                tableZone: table.zone,
                customerName: user.fullName,
                phone: user.phone,
                bookingDate: formattedDate,
                bookingTime: formattedTime,
              );
              manualRequestSubmitted = true;
              if (status == 'approved') {
                await handlePaymentSuccess();
              } else if (status == 'rejected') {
                manualRequestRejected = true;
                paymentStatusMessage = 'Nhân viên chưa thể xác nhận khoản cọc. Vui lòng liên hệ quán.';
              } else {
                paymentStatusMessage =
                    'Đã gửi yêu cầu $orderCode. Vui lòng chờ nhân viên đối chiếu giao dịch.';
                pollingTimer = Timer.periodic(
                  const Duration(seconds: 5),
                  (_) => unawaited(checkManualStatus()),
                );
              }
            } on ManualPaymentException catch (error) {
              paymentStatusMessage = error.message;
            } finally {
              isCheckingPayment = false;
              if (context.mounted && !isDialogClosed) {
                setModalState(() {});
              }
            }
          }

          return PopScope(
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) {
                isDialogClosed = true;
                pollingTimer?.cancel();
              }
            },
            child: AlertDialog(
              backgroundColor: VegasColors.surfaceDark,
              title: Text(
                'Đặt Lịch & Cọc • $displayTitle',
                style: const TextStyle(
                  color: VegasColors.cyanGlow,
                  fontSize: 16.5,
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
                          color: VegasColors.electricBlue.withValues(
                            alpha: 0.4,
                          ),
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
                          Text(
                            'Khách đặt: ${user.fullName} (${user.phone})',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Min-spend vị trí: ${_formatCurrency(table.effectiveMinSpend)}',
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.grey,
                            ),
                          ),
                          Text(
                            'Tiền cọc bắt buộc (30%): ${_formatCurrency(table.requiredDeposit)}',
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: VegasColors.warmGold,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    // CHỌN NGÀY ĐẶT BÀN
                    const Text(
                      'Chọn ngày đặt bàn:',
                      style: TextStyle(fontSize: 12, color: Colors.white70),
                    ),
                    const SizedBox(height: 6),
                    InkWell(
                      onTap: () async {
                        final now = DateTime.now();
                        final picked = await showDatePicker(
                          context: context,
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
                          setModalState(() => chosenDate = picked);
                        }
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 11,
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
                          '⚠️ Vị trí này đã có khách đặt vào ngày này, vui lòng chọn ngày khác!',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Colors.redAccent,
                          ),
                        ),
                      ),
                    const SizedBox(height: 12),

                    // CHỌN GIỜ NHẬN BÀN TÙY Ý
                    const Text(
                      'Chọn giờ nhận bàn (tùy ý):',
                      style: TextStyle(fontSize: 12, color: Colors.white70),
                    ),
                    const SizedBox(height: 6),
                    InkWell(
                      onTap: () async {
                        final pickedTime = await showTimePicker(
                          context: context,
                          initialTime: chosenTime,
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
                          setModalState(() => chosenTime = pickedTime);
                        }
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 11,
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
                              'Chọn giờ',
                              style: TextStyle(
                                fontSize: 12,
                                color: VegasColors.cyanGlow,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    // Gợi ý nhanh các khung giờ phổ biến
                    Wrap(
                      spacing: 6,
                      children:
                          [
                            const TimeOfDay(hour: 20, minute: 30),
                            const TimeOfDay(hour: 21, minute: 30),
                            const TimeOfDay(hour: 22, minute: 00),
                            const TimeOfDay(hour: 23, minute: 00),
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
                              onSelected: (_) =>
                                  setModalState(() => chosenTime = preset),
                            );
                          }).toList(),
                    ),

                    const SizedBox(height: 14),
                    const Center(
                      child: Text(
                        'Mở App Ngân hàng / Ví điện tử để quét mã VietQR:',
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
                          boxShadow: [
                            BoxShadow(
                              color: VegasColors.cyanGlow.withValues(
                                alpha: 0.25,
                              ),
                              blurRadius: 12,
                            ),
                          ],
                        ),
                        child: Image.network(
                          VietQRConfig.buildQrImageUrl(
                            amount: table.requiredDeposit,
                            addInfo: transferContent,
                          ),
                          width: 210,
                          height: 235,
                          fit: BoxFit.contain,
                          loadingBuilder: (context, child, loadingProgress) {
                            if (loadingProgress == null) return child;
                            return const SizedBox(
                              width: 210,
                              height: 235,
                              child: Center(
                                child: CircularProgressIndicator(
                                  color: VegasColors.electricBlue,
                                ),
                              ),
                            );
                          },
                          errorBuilder: (context, error, stackTrace) {
                            return Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                QrImageView(
                                  data: depositQrData,
                                  version: QrVersions.auto,
                                  size: 140,
                                ),
                                const Text(
                                  'Chế độ Offline • Chuyển khoản thủ công',
                                  style: TextStyle(
                                    fontSize: 10,
                                    color: Colors.black54,
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.black26,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Column(
                        children: [
                          Text(
                            'Ngân hàng: ${VietQRConfig.bankId} • STK: ${VietQRConfig.accountNo}',
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            'Chủ TK: ${VietQRConfig.accountName}',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.white70,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Nội dung CK: $transferContent',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 11,
                              color: VegasColors.warmGold,
                              fontWeight: FontWeight.bold,
                            ),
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
                        onPressed: () => _showBankPickerSheet(
                          context,
                          amount: table.requiredDeposit,
                          transferNote: transferContent,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      paymentStatusMessage ??
                          (ManualPaymentConfig.apiBaseUrl.trim().isEmpty
                              ? 'Backend chưa được cấu hình. Vui lòng liên hệ nhân viên để xác nhận cọc.'
                              : manualRequestSubmitted
                              ? 'Yêu cầu đã gửi. Nhân viên sẽ kiểm tra giao dịch có nội dung $transferContent.'
                              : 'Sau khi chuyển khoản, gửi yêu cầu để nhân viên kiểm tra nội dung $transferContent và xác nhận cọc.'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 11,
                        color: Colors.white70,
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    isDialogClosed = true;
                    pollingTimer?.cancel();
                    Navigator.pop(ctx);
                  },
                  child: const Text('Hủy'),
                ),
                ElevatedButton.icon(
                  icon: isCheckingPayment
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.sync, size: 18),
                  label: Text(
                    isCheckingPayment
                        ? 'Đang gửi yêu cầu...'
                        : manualRequestRejected
                        ? 'Yêu cầu chưa được duyệt'
                        : manualRequestSubmitted
                        ? 'Đang chờ nhân viên duyệt'
                        : 'Đã chuyển khoản • Gửi nhân viên',
                  ),
                  onPressed:
                      isAlreadyBookedThatDay ||
                          isCheckingPayment ||
                          manualRequestSubmitted ||
                          ManualPaymentConfig.apiBaseUrl.trim().isEmpty
                      ? null
                      : () => unawaited(requestManualApproval()),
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
// 7. MÀN HÌNH VÉ ĐẶT BÀN (HIỂN THỊ NGÀY + GIỜ + ĐÃ CỌC + HOTLINE)
// ==========================================
class MyTicketsScreen extends StatelessWidget {
  const MyTicketsScreen({super.key});

  String _formatCurrency(int amount) {
    return NumberFormat.currency(locale: 'vi_VN', symbol: 'đ').format(amount);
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
                    'NIGHTRESERVE|LASVEGAS101|${booking.tableId}|${booking.bookingDate}_${booking.bookingTime}|${booking.bookedByPhone}|DEPOSIT_${booking.depositPaid}';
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
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              displayTitle,
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: VegasColors.warmGold,
                              ),
                            ),
                            TextButton.icon(
                              onPressed: () =>
                                  provider.cancelBooking(booking.bookingKey),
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
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.green.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: Colors.greenAccent.withValues(alpha: 0.5),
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
// 8. MÀN HÌNH THÔNG TIN CÁ NHÂN & HẠNG THÀNH VIÊN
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
            // THẺ HẠNG THÀNH VIÊN
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    tier.color.withValues(alpha: 0.28),
                    VegasColors.surfaceDark,
                  ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: tier.color, width: 1.6),
                boxShadow: [
                  BoxShadow(
                    color: tier.color.withValues(alpha: 0.22),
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
                                color: tier.color.withValues(alpha: 0.18),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: tier.color.withValues(alpha: 0.6),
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
                                          color: tier.color.withValues(
                                            alpha: 0.85,
                                          ),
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

            // ĐẶC QUYỀN HẠNG HIỆN TẠI
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: VegasColors.surfaceDark,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: VegasColors.electricBlue.withValues(alpha: 0.45),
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

            // CÁC MỐC HẠNG THÀNH VIÊN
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
            ? color.withValues(alpha: 0.18)
            : color.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isCurrentTier ? color : color.withValues(alpha: 0.35),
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
                        Shadow(
                          color: color.withValues(alpha: 0.65),
                          blurRadius: 8,
                        ),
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
