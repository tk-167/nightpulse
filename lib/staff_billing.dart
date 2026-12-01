import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

const _billingSurface = Color(0xFF131A22);
const _billingCyan = Color(0xFF00E5FF);
const _billingGold = Color(0xFFFFB84D);

class BillingException implements Exception {
  final String message;

  const BillingException(this.message);

  @override
  String toString() => message;
}

class BillingApi {
  static final RegExp _bookingReferencePattern = RegExp(
    r'^LV101(?:[A-F0-9]{16}|[A-Z0-9]{4,5}[0-9]{4})$',
    caseSensitive: false,
  );

  final String backendBaseUrl;
  final String supabaseUrl;
  final String supabaseAnonKey;
  final http.Client _client;

  BillingApi({
    required this.backendBaseUrl,
    required this.supabaseUrl,
    required this.supabaseAnonKey,
    http.Client? client,
  }) : _client = client ?? http.Client();

  void close() => _client.close();

  static bool supportsCloudBooking(String orderCode) =>
      _bookingReferencePattern.hasMatch(orderCode);

  static String? extractOrderCodeFromQr(String rawValue) {
    final value = rawValue.trim();
    final parts = value.split('|');
    final candidate = parts.length == 1
        ? value
        : parts.length == 6 &&
              parts[0].toUpperCase() == 'NIGHTRESERVE' &&
              parts[1].toUpperCase() == 'LASVEGAS101'
        ? parts.last
        : '';
    final orderCode = candidate.trim().toUpperCase();
    return supportsCloudBooking(orderCode) ? orderCode : null;
  }

  static String generateCustomerToken() {
    final random = Random.secure();
    return List<String>.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  Uri _backendUri(String path) {
    final base = backendBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) {
      throw const BillingException('Chưa cấu hình địa chỉ backend bill.');
    }
    return Uri.parse('$base$path');
  }

  Future<Map<String, dynamic>> _backendRequest(
    String path, {
    String method = 'GET',
    String? accessToken,
    String? bookingToken,
    Map<String, dynamic>? body,
  }) async {
    final headers = <String, String>{'Accept': 'application/json'};
    if (accessToken != null) {
      headers['Authorization'] = 'Bearer $accessToken';
    }
    if (bookingToken != null) {
      headers['X-Booking-Token'] = bookingToken;
    }
    if (body != null) {
      headers['Content-Type'] = 'application/json';
    }
    final uri = _backendUri(path);
    final response = switch (method) {
      'POST' =>
        await _client
            .post(uri, headers: headers, body: jsonEncode(body))
            .timeout(const Duration(seconds: 12)),
      'PATCH' =>
        await _client
            .patch(uri, headers: headers, body: jsonEncode(body))
            .timeout(const Duration(seconds: 12)),
      _ =>
        await _client
            .get(uri, headers: headers)
            .timeout(const Duration(seconds: 12)),
    };
    return _decodeResponse(response);
  }

  Map<String, dynamic> _decodeResponse(http.Response response) {
    Map<String, dynamic> data;
    try {
      data = Map<String, dynamic>.from(jsonDecode(response.body) as Map);
    } on FormatException {
      throw const BillingException('Backend trả về dữ liệu không hợp lệ.');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw BillingException(
        data['error'] is String
            ? data['error'] as String
            : 'Yêu cầu thất bại (${response.statusCode}).',
      );
    }
    return data;
  }

  Future<void> confirmBooking({
    required String orderCode,
    required String accessToken,
    required String customerName,
    required String phone,
    required String tableId,
    required String tableName,
    required String tableZone,
    required String bookingDate,
    required String bookingTime,
    required int depositAmount,
    required List<Map<String, dynamic>> preorderedItems,
  }) async {
    await _backendRequest(
      '/api/bookings/confirm',
      method: 'POST',
      body: {
        'orderCode': orderCode,
        'accessToken': accessToken,
        'customerName': customerName,
        'phone': phone,
        'tableId': tableId,
        'tableName': tableName,
        'tableZone': tableZone,
        'bookingDate': bookingDate,
        'bookingTime': bookingTime,
        'depositAmount': depositAmount,
        'preorderedItems': preorderedItems,
      },
    );
  }

  Future<bool> isTableAvailable({
    required String tableId,
    required String date,
  }) async {
    final uri = _backendUri('/api/bookings/availability')
        .replace(queryParameters: {'tableId': tableId, 'date': date});
    final response = await _client
        .get(uri)
        .timeout(const Duration(seconds: 12));
    return _decodeResponse(response)['available'] == true;
  }

  Future<void> swapCustomerBooking({
    required String orderCode,
    required String accessToken,
    required String tableId,
  }) async {
    await _backendRequest(
      '/api/customer/bills/${Uri.encodeComponent(orderCode.trim())}/table',
      method: 'POST',
      bookingToken: accessToken,
      body: {'tableId': tableId},
    );
  }

  Future<void> cancelCustomerBooking({
    required String orderCode,
    required String accessToken,
  }) async {
    await _backendRequest(
      '/api/customer/bills/${Uri.encodeComponent(orderCode.trim())}/cancel',
      method: 'POST',
      bookingToken: accessToken,
      body: const {},
    );
  }

  Future<Map<String, dynamic>> signInStaff({
    required String email,
    required String password,
  }) async {
    final base = supabaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final anonKey = supabaseAnonKey.trim();
    if (base.isEmpty || anonKey.isEmpty) {
      throw const BillingException(
        'Chưa cấu hình Supabase cho tài khoản nhân viên.',
      );
    }
    final response = await _client
        .post(
          Uri.parse('$base/auth/v1/token?grant_type=password'),
          headers: {'apikey': anonKey, 'Content-Type': 'application/json'},
          body: jsonEncode({'email': email.trim(), 'password': password}),
        )
        .timeout(const Duration(seconds: 12));
    final session = _decodeResponse(response);
    final accessToken = session['access_token'];
    if (accessToken is! String || accessToken.isEmpty) {
      throw const BillingException('Supabase không trả về phiên đăng nhập.');
    }
    final staffData = await _backendRequest(
      '/api/staff/menu',
      accessToken: accessToken,
    );
    final staff = Map<String, dynamic>.from(staffData['staff'] as Map);
    return {
      'accessToken': accessToken,
      'fullName': staff['full_name'] ?? '',
      'role': staff['role'] ?? 'staff',
    };
  }

  Future<Map<String, dynamic>> loadStaffMenu(String accessToken) =>
      _backendRequest('/api/staff/menu', accessToken: accessToken);

  Future<Map<String, dynamic>> getStaffBill(
    String accessToken,
    String orderCode,
  ) => _backendRequest(
    '/api/staff/bookings/${Uri.encodeComponent(orderCode.trim())}',
    accessToken: accessToken,
  );

  Future<Map<String, dynamic>> addBillItem({
    required String accessToken,
    required String orderCode,
    required String menuItemId,
    required int quantity,
  }) => _backendRequest(
    '/api/staff/bookings/${Uri.encodeComponent(orderCode.trim())}/items',
    method: 'POST',
    accessToken: accessToken,
    body: {'menuItemId': menuItemId, 'quantity': quantity},
  );

  Future<Map<String, dynamic>> recordCashPayment({
    required String accessToken,
    required String orderCode,
  }) => _backendRequest(
    '/api/staff/bookings/${Uri.encodeComponent(orderCode.trim())}/cash',
    method: 'POST',
    accessToken: accessToken,
    body: const {},
  );

  Future<Map<String, dynamic>> closeStaffBill({
    required String accessToken,
    required String orderCode,
  }) => _backendRequest(
    '/api/staff/bookings/${Uri.encodeComponent(orderCode.trim())}/close',
    method: 'POST',
    accessToken: accessToken,
    body: const {},
  );

  Future<void> createMenuItem({
    required String accessToken,
    required String name,
    required String category,
    required int unitPrice,
  }) async {
    await _backendRequest(
      '/api/staff/menu',
      method: 'POST',
      accessToken: accessToken,
      body: {
        'name': name.trim(),
        'category': category.trim(),
        'unitPrice': unitPrice,
      },
    );
  }

  Future<void> updateMenuItem({
    required String accessToken,
    required String id,
    required String name,
    required String category,
    required int unitPrice,
  }) async {
    await _backendRequest(
      '/api/staff/menu/${Uri.encodeComponent(id)}',
      method: 'PATCH',
      accessToken: accessToken,
      body: {
        'name': name.trim(),
        'category': category.trim(),
        'unitPrice': unitPrice,
      },
    );
  }

  Future<void> createStaffAccount({
    required String accessToken,
    required String email,
    required String password,
    required String fullName,
    required String role,
  }) async {
    await _backendRequest(
      '/api/staff/users',
      method: 'POST',
      accessToken: accessToken,
      body: {
        'email': email.trim(),
        'password': password,
        'fullName': fullName.trim(),
        'role': role,
      },
    );
  }

  Future<Map<String, dynamic>> getCustomerBill({
    required String orderCode,
    required String accessToken,
  }) => _backendRequest(
    '/api/customer/bills/${Uri.encodeComponent(orderCode.trim())}',
    bookingToken: accessToken,
  );

  Future<Map<String, dynamic>> createCustomerPayment({
    required String orderCode,
    required String accessToken,
  }) => _backendRequest(
    '/api/customer/bills/${Uri.encodeComponent(orderCode.trim())}/sepay-intent',
    method: 'POST',
    bookingToken: accessToken,
    body: const {},
  );

  Future<bool> checkPaymentStatus({
    required String reference,
    required int amount,
  }) async {
    final uri = _backendUri('/api/payments/status').replace(
      queryParameters: {'orderCode': reference, 'amount': amount.toString()},
    );
    final response = await _client
        .get(uri)
        .timeout(const Duration(seconds: 12));
    return _decodeResponse(response)['paid'] == true;
  }

  Future<Map<String, dynamic>> confirmCustomerPayment({
    required String orderCode,
    required String accessToken,
    required String reference,
  }) => _backendRequest(
    '/api/customer/bills/${Uri.encodeComponent(orderCode.trim())}/sepay-confirm',
    method: 'POST',
    bookingToken: accessToken,
    body: {'reference': reference},
  );

  String buildQrUrl({required int amount, required String reference}) {
    final info = Uri.encodeComponent(reference);
    const accountName = 'NGO TUAN KIET';
    return 'https://img.vietqr.io/image/MB-0905278153-compact2.png'
        '?amount=$amount&addInfo=$info&accountName=${Uri.encodeComponent(accountName)}';
  }
}

class StaffLoginScreen extends StatefulWidget {
  final BillingApi api;

  const StaffLoginScreen({super.key, required this.api});

  @override
  State<StaffLoginScreen> createState() => _StaffLoginScreenState();
}

class _StaffLoginScreenState extends State<StaffLoginScreen> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _isLoading = false;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _signIn() async {
    if (_isLoading) return;
    setState(() => _isLoading = true);
    try {
      final session = await widget.api.signInStaff(
        email: _emailController.text,
        password: _passwordController.text,
      );
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => StaffDashboardScreen(
            api: widget.api,
            accessToken: session['accessToken'] as String,
            staffName: session['fullName'] as String,
            role: session['role'] as String,
          ),
        ),
      );
    } on BillingException catch (error) {
      _showError(error.message);
    } on TimeoutException {
      _showError('Kết nối quá thời gian. Vui lòng thử lại.');
    } on http.ClientException {
      _showError('Không thể kết nối dịch vụ. Hãy kiểm tra mạng.');
    } on FormatException {
      _showError('Thông tin đăng nhập trả về không hợp lệ.');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: Colors.redAccent),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Đăng nhập nhân viên')),
    body: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Card(
            color: _billingSurface,
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.badge_outlined,
                    size: 44,
                    color: _billingCyan,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _emailController,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                      labelText: 'Email nhân viên',
                      prefixIcon: Icon(Icons.email_outlined),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _passwordController,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Mật khẩu',
                      prefixIcon: Icon(Icons.lock_outline),
                    ),
                    onSubmitted: (_) => _signIn(),
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: _isLoading ? null : _signIn,
                      child: Text(
                        _isLoading ? 'Đang đăng nhập...' : 'ĐĂNG NHẬP',
                      ),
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

class StaffDashboardScreen extends StatefulWidget {
  final BillingApi api;
  final String accessToken;
  final String staffName;
  final String role;

  const StaffDashboardScreen({
    super.key,
    required this.api,
    required this.accessToken,
    required this.staffName,
    required this.role,
  });

  @override
  State<StaffDashboardScreen> createState() => _StaffDashboardScreenState();
}

class _StaffDashboardScreenState extends State<StaffDashboardScreen> {
  final _orderCodeController = TextEditingController();
  final _quantityController = TextEditingController(text: '1');
  List<Map<String, dynamic>> _menu = [];
  Map<String, dynamic>? _bill;
  String? _selectedMenuId;
  bool _isLoading = false;

  bool get _isManager => widget.role == 'manager';

  @override
  void initState() {
    super.initState();
    _loadMenu();
  }

  @override
  void dispose() {
    _orderCodeController.dispose();
    _quantityController.dispose();
    super.dispose();
  }

  Future<void> _loadMenu() async {
    try {
      final data = await widget.api.loadStaffMenu(widget.accessToken);
      if (!mounted) return;
      setState(() {
        _menu = List<Map<String, dynamic>>.from(data['menu'] as List);
        _selectedMenuId ??= _menu.isEmpty ? null : _menu.first['id'] as String;
      });
    } on BillingException catch (error) {
      _showMessage(error.message, isError: true);
    } on TimeoutException {
      _showMessage('Kết nối quá thời gian khi tải danh mục.', isError: true);
    } on http.ClientException {
      _showMessage('Không thể kết nối để tải danh mục.', isError: true);
    } on FormatException {
      _showMessage('Danh mục trả về không hợp lệ.', isError: true);
    }
  }

  Future<void> _loadBill() async {
    final code = _orderCodeController.text.trim().toUpperCase();
    if (code.isEmpty || _isLoading) return;
    setState(() => _isLoading = true);
    try {
      final data = await widget.api.getStaffBill(widget.accessToken, code);
      if (mounted) setState(() => _bill = data);
    } on BillingException catch (error) {
      _showMessage(error.message, isError: true);
    } on TimeoutException {
      _showMessage('Kết nối quá thời gian khi tra vé.', isError: true);
    } on http.ClientException {
      _showMessage('Không thể kết nối để tra vé.', isError: true);
    } on FormatException {
      _showMessage('Bill trả về không hợp lệ.', isError: true);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _scanBookingQr() async {
    final orderCode = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(builder: (_) => const BookingQrScannerScreen()),
    );
    if (!mounted || orderCode == null) return;
    _orderCodeController.text = orderCode;
    await _loadBill();
  }

  Future<void> _addItem() async {
    final id = _selectedMenuId;
    final bill = _bill;
    final quantity = int.tryParse(_quantityController.text);
    if (id == null || bill == null || quantity == null || quantity < 1) {
      _showMessage('Chọn món và nhập số lượng hợp lệ.', isError: true);
      return;
    }
    await _performBillAction(
      () => widget.api.addBillItem(
        accessToken: widget.accessToken,
        orderCode: bill['booking']['orderCode'] as String,
        menuItemId: id,
        quantity: quantity,
      ),
      successMessage: 'Đã thêm món vào bill.',
    );
  }

  Future<void> _recordCash() async {
    final bill = _bill;
    if (bill == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Xác nhận nhận tiền mặt'),
        content: Text(
          'Ghi nhận ${_money(bill['balanceDue'] as int)} đã thanh toán bằng tiền mặt?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Quay lại'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Đã nhận tiền'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _performBillAction(
      () => widget.api.recordCashPayment(
        accessToken: widget.accessToken,
        orderCode: bill['booking']['orderCode'] as String,
      ),
      successMessage: 'Đã ghi nhận thanh toán tiền mặt.',
    );
  }

  Future<void> _closeBill() async {
    final bill = _bill;
    if (bill == null) return;
    await _performBillAction(
      () => widget.api.closeStaffBill(
        accessToken: widget.accessToken,
        orderCode: bill['booking']['orderCode'] as String,
      ),
      successMessage: 'Đã chốt bill. Tiền dư cọc cần được đối soát thủ công.',
    );
  }

  Future<void> _performBillAction(
    Future<Map<String, dynamic>> Function() action, {
    required String successMessage,
  }) async {
    if (_isLoading) return;
    setState(() => _isLoading = true);
    try {
      final bill = await action();
      if (!mounted) return;
      setState(() => _bill = bill);
      _showMessage(successMessage);
    } on BillingException catch (error) {
      _showMessage(error.message, isError: true);
    } on TimeoutException {
      _showMessage(
        'Kết nối quá thời gian. Hãy tải lại bill để kiểm tra.',
        isError: true,
      );
    } on http.ClientException {
      _showMessage('Không thể kết nối dịch vụ bill.', isError: true);
    } on FormatException {
      _showMessage('Dữ liệu bill trả về không hợp lệ.', isError: true);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _createMenuItem() => _showMenuItemDialog();

  Future<void> _manageMenuItems() async {
    if (_menu.isEmpty) await _loadMenu();
    if (!mounted) return;
    if (_menu.isEmpty) {
      _showMessage('Chưa có món nào trong danh mục.', isError: true);
      return;
    }

    final item = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Chọn món cần sửa'),
        content: SizedBox(
          width: double.maxFinite,
          height: 340,
          child: ListView(
            children: _menu.map((menuItem) {
              final catalogPrice =
                  (menuItem['catalog_unit_price'] as num?)?.toInt() ??
                  (menuItem['unit_price'] as num).toInt();
              final billPrice = (menuItem['unit_price'] as num).toInt();
              final priceDescription = catalogPrice == billPrice
                  ? _money(catalogPrice)
                  : 'Gốc ${_money(catalogPrice)} • demo ${_money(billPrice)}';
              return ListTile(
                title: Text(menuItem['name'] as String),
                subtitle: Text('${menuItem['category']} • $priceDescription'),
                trailing: const Icon(Icons.edit_outlined),
                onTap: () => Navigator.pop(dialogContext, menuItem),
              );
            }).toList(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Đóng'),
          ),
        ],
      ),
    );
    if (item != null && mounted) await _showMenuItemDialog(item: item);
  }

  Future<void> _showMenuItemDialog({Map<String, dynamic>? item}) async {
    final name = TextEditingController(text: item?['name'] as String? ?? '');
    final category = TextEditingController(
      text: item?['category'] as String? ?? 'Đồ uống',
    );
    final initialPrice =
        (item?['catalog_unit_price'] as num?)?.toInt() ??
        (item?['unit_price'] as num?)?.toInt();
    final price = TextEditingController(text: initialPrice?.toString() ?? '');

    try {
      final saved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(item == null ? 'Thêm món vào danh mục' : 'Sửa món'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: 'Tên món'),
                ),
                TextField(
                  controller: category,
                  decoration: const InputDecoration(labelText: 'Danh mục'),
                ),
                TextField(
                  controller: price,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Giá gốc (đ)'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Hủy'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Lưu'),
            ),
          ],
        ),
      );
      if (saved != true) return;

      final unitPrice = int.tryParse(price.text.trim());
      if (name.text.trim().isEmpty || unitPrice == null || unitPrice < 0) {
        _showMessage('Tên món hoặc giá không hợp lệ.', isError: true);
        return;
      }

      final itemId = item?['id'] as String?;
      if (itemId == null) {
        await widget.api.createMenuItem(
          accessToken: widget.accessToken,
          name: name.text,
          category: category.text,
          unitPrice: unitPrice,
        );
      } else {
        await widget.api.updateMenuItem(
          accessToken: widget.accessToken,
          id: itemId,
          name: name.text,
          category: category.text,
          unitPrice: unitPrice,
        );
      }
      await _loadMenu();
      _showMessage(itemId == null ? 'Đã thêm món.' : 'Đã cập nhật món.');
    } on BillingException catch (error) {
      _showMessage(
        error.message == 'Staff endpoint not found.'
            ? 'Backend Render chưa có API sửa món. Hãy deploy bản mới rồi thử lại.'
            : error.message,
        isError: true,
      );
    } on TimeoutException {
      _showMessage('Kết nối quá thời gian khi lưu món.', isError: true);
    } on http.ClientException {
      _showMessage('Không thể kết nối để lưu món.', isError: true);
    } on FormatException {
      _showMessage('Dữ liệu món ăn trả về không hợp lệ.', isError: true);
    } finally {
      name.dispose();
      category.dispose();
      price.dispose();
    }
  }

  Future<void> _createStaffAccount() async {
    final name = TextEditingController();
    final email = TextEditingController();
    final password = TextEditingController();
    String role = 'staff';
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Tạo tài khoản nhân viên'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: 'Họ tên'),
                ),
                TextField(
                  controller: email,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: 'Email đăng nhập',
                  ),
                ),
                TextField(
                  controller: password,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Mật khẩu (tối thiểu 8 ký tự)',
                  ),
                ),
                DropdownButtonFormField<String>(
                  initialValue: role,
                  decoration: const InputDecoration(labelText: 'Quyền'),
                  items: const [
                    DropdownMenuItem(value: 'staff', child: Text('Nhân viên')),
                    DropdownMenuItem(value: 'manager', child: Text('Quản lý')),
                  ],
                  onChanged: (value) {
                    if (value != null) setDialogState(() => role = value);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Hủy'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Tạo'),
            ),
          ],
        ),
      ),
    );
    if (saved != true) return;
    try {
      await widget.api.createStaffAccount(
        accessToken: widget.accessToken,
        email: email.text,
        password: password.text,
        fullName: name.text,
        role: role,
      );
      _showMessage(
        'Đã tạo tài khoản. Có thể đăng nhập bằng email và mật khẩu vừa đặt.',
      );
    } on BillingException catch (error) {
      _showMessage(error.message, isError: true);
    } on TimeoutException {
      _showMessage('Kết nối quá thời gian khi tạo tài khoản.', isError: true);
    } on http.ClientException {
      _showMessage('Không thể kết nối để tạo tài khoản.', isError: true);
    }
  }

  void _showMessage(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Colors.redAccent : Colors.green.shade800,
      ),
    );
  }

  String _money(int amount) =>
      NumberFormat.currency(locale: 'vi_VN', symbol: 'đ').format(amount);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text('Nhân viên • ${widget.staffName}'),
      actions: [
        if (_isManager)
          IconButton(
            tooltip: 'Tạo tài khoản nhân viên',
            onPressed: _createStaffAccount,
            icon: const Icon(Icons.person_add_alt_1),
          ),
        if (_isManager)
          IconButton(
            tooltip: 'Thêm món',
            onPressed: _createMenuItem,
            icon: const Icon(Icons.add_shopping_cart),
          ),
        if (_isManager)
          IconButton(
            tooltip: 'Sửa món trong danh mục',
            onPressed: _manageMenuItems,
            icon: const Icon(Icons.edit_note),
          ),
        IconButton(
          tooltip: 'Đăng xuất',
          onPressed: () => Navigator.of(context).pushReplacement(
            MaterialPageRoute<void>(
              builder: (_) => StaffLoginScreen(api: widget.api),
            ),
          ),
          icon: const Icon(Icons.logout),
        ),
      ],
    ),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          color: _billingSurface,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Tra cứu vé đặt bàn',
                  style: TextStyle(
                    color: _billingGold,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _orderCodeController,
                        textCapitalization: TextCapitalization.characters,
                        decoration: const InputDecoration(
                          labelText: 'Mã giao dịch trên vé',
                          hintText: 'LV101...',
                        ),
                        onSubmitted: (_) => _loadBill(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filledTonal(
                      tooltip: 'Quét QR vé khách',
                      onPressed: _isLoading ? null : _scanBookingQr,
                      icon: const Icon(Icons.qr_code_scanner),
                    ),
                    const SizedBox(width: 4),
                    IconButton.filled(
                      onPressed: _isLoading ? null : _loadBill,
                      icon: const Icon(Icons.search),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (_bill != null) ...[const SizedBox(height: 12), _buildBillCard()],
      ],
    ),
  );

  Widget _buildBillCard() {
    final bill = _bill!;
    final booking = Map<String, dynamic>.from(bill['booking'] as Map);
    final items = List<Map<String, dynamic>>.from(bill['items'] as List);
    final isClosed = booking['status'] != 'open';
    return Card(
      color: _billingSurface,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${booking['tableName']} • ${booking['bookingDate']} ${booking['bookingTime']}',
              style: const TextStyle(
                color: _billingCyan,
                fontWeight: FontWeight.bold,
              ),
            ),
            Text('Khách: ${booking['customerName']} • ${booking['phone']}'),
            Row(
              children: [
                Expanded(
                  child: SelectableText(
                    'Mã giao dịch: ${booking['orderCode']}',
                  ),
                ),
                IconButton(
                  tooltip: 'Sao chép mã giao dịch',
                  visualDensity: VisualDensity.compact,
                  onPressed: () async {
                    await Clipboard.setData(
                      ClipboardData(text: booking['orderCode'] as String),
                    );
                    if (mounted) _showMessage('Đã sao chép mã giao dịch.');
                  },
                  icon: const Icon(Icons.copy, size: 18),
                ),
              ],
            ),
            const Divider(),
            if (items.isEmpty)
              const Text('Chưa ghi nhận món.')
            else
              ...items.map(
                (item) => ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('${item['itemName']} × ${item['quantity']}'),
                  subtitle: Text(_money(item['unitPrice'] as int)),
                  trailing: Text(
                    _money(
                      (item['unitPrice'] as int) * (item['quantity'] as int),
                    ),
                  ),
                ),
              ),
            const Divider(),
            _amountRow('Tổng bill', bill['totalAmount'] as int),
            _amountRow('Tiền cọc đã trả', -(bill['depositAmount'] as int)),
            _amountRow(
              'Đã thanh toán thêm',
              (bill['paidAmount'] as int) - (bill['depositAmount'] as int),
            ),
            _amountRow(
              'Còn phải thu',
              bill['balanceDue'] as int,
              emphasize: true,
            ),
            if ((bill['surplus'] as int) > 0)
              Text(
                'Tiền dư cọc: ${_money(bill['surplus'] as int)} • xử lý hoàn/đối soát thủ công.',
                style: const TextStyle(color: _billingGold),
              ),
            if (!isClosed) ...[
              const SizedBox(height: 12),
              if (_menu.isEmpty)
                const Text('Quản lý cần thêm danh mục món trước khi ghi order.')
              else
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: DropdownButtonFormField<String>(
                        initialValue: _selectedMenuId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Món đã phục vụ',
                        ),
                        items: _menu.map((item) {
                          final id = item['id'] as String;
                          return DropdownMenuItem(
                            value: id,
                            child: Text(
                              '${item['name']} • ${_money(item['unit_price'] as int)}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          );
                        }).toList(),
                        onChanged: (value) =>
                            setState(() => _selectedMenuId = value),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 58,
                      child: TextField(
                        controller: _quantityController,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'SL'),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Thêm vào bill',
                      onPressed: _isLoading ? null : _addItem,
                      icon: const Icon(Icons.add_circle, color: _billingCyan),
                    ),
                  ],
                ),
              const SizedBox(height: 12),
              if ((bill['balanceDue'] as int) > 0)
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _isLoading ? null : _recordCash,
                    icon: const Icon(Icons.payments_outlined),
                    label: Text(
                      'Ghi nhận tiền mặt • ${_money(bill['balanceDue'] as int)}',
                    ),
                  ),
                )
              else
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _isLoading ? null : _closeBill,
                    icon: const Icon(Icons.check_circle_outline),
                    label: const Text('Chốt bill'),
                  ),
                ),
            ] else if (booking['status'] == 'cancelled')
              const Text(
                'Vé đã hủy. Tiền cọc cần được quán đối soát thủ công.',
                style: TextStyle(color: _billingGold),
              )
            else if (isClosed)
              const Text(
                'Bill đã thanh toán và đóng.',
                style: TextStyle(color: Colors.greenAccent),
              ),
          ],
        ),
      ),
    );
  }

  Widget _amountRow(String label, int amount, {bool emphasize = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: TextStyle(color: emphasize ? _billingGold : null),
            ),
            Text(
              _money(amount),
              style: TextStyle(
                color: emphasize ? _billingGold : null,
                fontWeight: emphasize ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ],
        ),
      );
}

class BookingQrScannerScreen extends StatefulWidget {
  const BookingQrScannerScreen({super.key});

  @override
  State<BookingQrScannerScreen> createState() => _BookingQrScannerScreenState();
}

class _BookingQrScannerScreenState extends State<BookingQrScannerScreen> {
  bool _hasReturnedResult = false;

  void _onDetect(BarcodeCapture capture) {
    if (_hasReturnedResult) return;
    for (final barcode in capture.barcodes) {
      final orderCode = BillingApi.extractOrderCodeFromQr(
        barcode.rawValue ?? '',
      );
      if (orderCode == null) continue;
      _hasReturnedResult = true;
      Navigator.of(context).pop(orderCode);
      return;
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Quét QR vé đặt bàn')),
    body: Stack(
      fit: StackFit.expand,
      children: [
        MobileScanner(onDetect: _onDetect),
        Positioned(
          left: 16,
          right: 16,
          bottom: 24,
          child: SafeArea(
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Text(
                'Đưa QR trên vé khách vào khung hình. Có thể nhập mã vé thủ công nếu không quét được.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

class CustomerBillScreen extends StatefulWidget {
  final BillingApi api;
  final String orderCode;
  final String accessToken;

  const CustomerBillScreen({
    super.key,
    required this.api,
    required this.orderCode,
    required this.accessToken,
  });

  @override
  State<CustomerBillScreen> createState() => _CustomerBillScreenState();
}

class _CustomerBillScreenState extends State<CustomerBillScreen> {
  Map<String, dynamic>? _bill;
  Timer? _pollTimer;
  String? _paymentReference;
  int? _paymentAmount;
  bool _isLoading = false;
  bool _isCheckingPayment = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _loadBill();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadBill() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      final bill = await widget.api.getCustomerBill(
        orderCode: widget.orderCode,
        accessToken: widget.accessToken,
      );
      if (mounted) {
        setState(() => _bill = bill);
      }
    } on BillingException catch (error) {
      if (mounted) {
        setState(() => _errorMessage = error.message);
      }
    } on TimeoutException {
      if (mounted) {
        setState(
          () => _errorMessage = 'Kết nối quá thời gian. Hãy thử tải lại.',
        );
      }
    } on http.ClientException {
      if (mounted) {
        setState(() => _errorMessage = 'Không thể kết nối dịch vụ bill.');
      }
    } on FormatException {
      if (mounted) {
        setState(() => _errorMessage = 'Dữ liệu bill không hợp lệ.');
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _startPayment() async {
    try {
      final intent = await widget.api.createCustomerPayment(
        orderCode: widget.orderCode,
        accessToken: widget.accessToken,
      );
      if (!mounted) return;
      setState(() {
        _paymentReference = intent['reference'] as String;
        _paymentAmount = intent['amount'] as int;
      });
      _pollTimer?.cancel();
      _pollTimer = Timer.periodic(
        const Duration(seconds: 5),
        (_) => _pollPayment(),
      );
    } on BillingException catch (error) {
      _showMessage(error.message, isError: true);
    } on TimeoutException {
      _showMessage(
        'Kết nối quá thời gian khi tạo mã thanh toán.',
        isError: true,
      );
    } on http.ClientException {
      _showMessage('Không thể kết nối để tạo mã thanh toán.', isError: true);
    }
  }

  Future<void> _pollPayment() async {
    final reference = _paymentReference;
    final amount = _paymentAmount;
    if (reference == null || amount == null || _isCheckingPayment) return;
    _isCheckingPayment = true;
    try {
      final isPaid = await widget.api.checkPaymentStatus(
        reference: reference,
        amount: amount,
      );
      if (!isPaid) return;
      final result = await widget.api.confirmCustomerPayment(
        orderCode: widget.orderCode,
        accessToken: widget.accessToken,
        reference: reference,
      );
      if (result['paid'] == true && mounted) {
        _pollTimer?.cancel();
        setState(() {
          _paymentReference = null;
          _paymentAmount = null;
          _bill = Map<String, dynamic>.from(result['bill'] as Map);
        });
        _showMessage('Đã xác nhận thanh toán.');
      }
    } on BillingException catch (error) {
      if (mounted) _showMessage(error.message, isError: true);
    } on TimeoutException {
      if (mounted) {
        _showMessage('Chưa kiểm tra được giao dịch, ứng dụng sẽ thử lại.');
      }
    } on http.ClientException {
      if (mounted) {
        _showMessage('Mất kết nối tạm thời, ứng dụng sẽ thử lại.');
      }
    } on FormatException {
      if (mounted) {
        _showMessage('Phản hồi thanh toán không hợp lệ.', isError: true);
      }
    } finally {
      _isCheckingPayment = false;
    }
  }

  void _showMessage(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Colors.redAccent : Colors.green.shade800,
      ),
    );
  }

  String _money(int amount) =>
      NumberFormat.currency(locale: 'vi_VN', symbol: 'đ').format(amount);

  @override
  Widget build(BuildContext context) {
    final bill = _bill;
    final items = bill == null
        ? const <Map<String, dynamic>>[]
        : List<Map<String, dynamic>>.from(bill['items'] as List);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Bill đặt bàn'),
        actions: [
          IconButton(
            tooltip: 'Tải lại bill',
            onPressed: _isLoading ? null : _loadBill,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _isLoading && bill == null
          ? const Center(child: CircularProgressIndicator())
          : _errorMessage != null && bill == null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_errorMessage!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    OutlinedButton(
                      onPressed: _loadBill,
                      child: const Text('Thử lại'),
                    ),
                  ],
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  color: _billingSurface,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${bill!['booking']['tableName']} • ${bill['booking']['bookingDate']} ${bill['booking']['bookingTime']}',
                          style: const TextStyle(
                            color: _billingCyan,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const Divider(),
                        if (items.isEmpty)
                          const Text('Nhân viên chưa ghi nhận món.')
                        else
                          ...items.map(
                            (item) => ListTile(
                              contentPadding: EdgeInsets.zero,
                              dense: true,
                              title: Text(
                                '${item['itemName']} × ${item['quantity']}',
                              ),
                              trailing: Text(
                                _money(
                                  (item['unitPrice'] as int) *
                                      (item['quantity'] as int),
                                ),
                              ),
                            ),
                          ),
                        const Divider(),
                        _amountRow('Tổng bill', bill['totalAmount'] as int),
                        _amountRow('Tiền cọc', -(bill['depositAmount'] as int)),
                        _amountRow(
                          'Đã thanh toán thêm',
                          (bill['paidAmount'] as int) -
                              (bill['depositAmount'] as int),
                        ),
                        _amountRow(
                          'Còn phải trả',
                          bill['balanceDue'] as int,
                          emphasize: true,
                        ),
                        if ((bill['surplus'] as int) > 0)
                          Text(
                            'Tiền dư cọc ${_money(bill['surplus'] as int)} sẽ được quán đối soát thủ công.',
                            style: const TextStyle(color: _billingGold),
                          ),
                        if ((bill['booking']['status'] as String) == 'closed')
                          const Text(
                            'Bill đã thanh toán.',
                            style: TextStyle(color: Colors.greenAccent),
                          )
                        else if ((bill['booking']['status'] as String) ==
                            'cancelled')
                          const Text(
                            'Vé đã hủy. Vui lòng liên hệ quán để đối soát tiền cọc.',
                            style: TextStyle(color: _billingGold),
                          )
                        else if ((bill['balanceDue'] as int) > 0 &&
                            _paymentReference == null)
                          Padding(
                            padding: const EdgeInsets.only(top: 14),
                            child: SizedBox(
                              width: double.infinity,
                              child: FilledButton.icon(
                                onPressed: _startPayment,
                                icon: const Icon(Icons.qr_code_2),
                                label: Text(
                                  'Thanh toán MB Bank • ${_money(bill['balanceDue'] as int)}',
                                ),
                              ),
                            ),
                          ),
                        if (_paymentReference != null &&
                            _paymentAmount != null) ...[
                          const SizedBox(height: 12),
                          Center(
                            child: Image.network(
                              widget.api.buildQrUrl(
                                amount: _paymentAmount!,
                                reference: _paymentReference!,
                              ),
                              width: 230,
                              height: 230,
                              errorBuilder: (context, error, stackTrace) =>
                                  const SizedBox(
                                    width: 230,
                                    height: 230,
                                    child: Center(
                                      child: Text(
                                        'Không tải được QR. Hãy nhập thông tin chuyển khoản bên dưới.',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(color: Colors.black87),
                                      ),
                                    ),
                                  ),
                            ),
                          ),
                          Text(
                            'MB Bank • 0905278153\nNội dung: $_paymentReference\nSố tiền: ${_money(_paymentAmount!)}',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: _billingGold),
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'Ứng dụng đang tự kiểm tra giao dịch. Không chuyển khoản lần hai cho cùng mã này.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white60,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Có thể thanh toán tiền mặt tại quầy. Phần tiền cọc dư không tự động hoàn.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white60, fontSize: 12),
                ),
              ],
            ),
    );
  }

  Widget _amountRow(String label, int amount, {bool emphasize = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: TextStyle(color: emphasize ? _billingGold : null),
            ),
            Text(
              _money(amount),
              style: TextStyle(
                color: emphasize ? _billingGold : null,
                fontWeight: emphasize ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ],
        ),
      );
}
