import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:so_thu_chi/capture/bank_email.dart';
import 'package:so_thu_chi/capture/capture_channel.dart';
import 'package:so_thu_chi/capture/gmail_sync.dart';
import 'package:so_thu_chi/data/models.dart';
import 'package:so_thu_chi/state/app_state.dart';
import 'package:so_thu_chi/state/settings.dart';
import 'package:so_thu_chi/ui/more/gmail_screen.dart';
import 'package:so_thu_chi/ui/overview/overview_screen.dart';

import 'helpers.dart';

const _url = 'https://script.google.com/macros/s/AKfycbTEST/exec';
const _key = 'ABCD-EFGH-JKLM-NPQR';

List<(String, String)> _transfer({
  String amount = '(VND) 135,000.00',
  String content = 'AB12345 tra tien com',
  String receiver = 'TRAN THI B - …4321',
  String status = 'Giao dịch thành công',
  String time = '15-12-2026 10:20:30',
}) => [
  ('Ngày, giờ giao dịch', time),
  ('Loại giao dịch', 'Chuyển tiền nhanh ngoài MB'),
  ('Số tham chiếu', '…0001'),
  ('Tài khoản trích nợ', 'NGUYEN VAN A - …6789 (VND)'),
  ('Người thụ hưởng', receiver),
  ('Số tiền giao dịch', amount),
  ('Nội dung chuyển tiền', content),
  ('Tình trạng', status),
];

List<(String, String)> _card(
  String amount,
  String content, {
  String label = 'Thông tin thẻ',
}) => [
  (label, '123456....7890'),
  ('Hạn mức tín dụng còn lại', '5,000,000 VND'),
  ('Giao dịch gần nhất', amount),
  ('Ngày, giờ giao dịch', '2026-12-15 08:09:10'),
  ('Nội dung', content),
];

BankEmail _mail(List<(String, String)> rows, {String id = 'm1'}) => BankEmail(
  id: id,
  from: 'mbebanking@mbbank.com.vn',
  time: DateTime.utc(2026, 12, 15, 3, 21),
  rows: rows,
);

/// Script giả: cùng quy ước với pwa/apps_script/Code.gs.
class _FakeScript {
  final List<({String id, DateTime time, List<(String, String)> rows})> box =
      [];
  final List<Map<String, Object?>> requests = [];
  int pageSize = 25;
  String key = _key;
  String? rawResponse;
  Object? failure;
  Completer<void>? gate;

  void add(String id, DateTime time, List<(String, String)> rows) =>
      box.add((id: id, time: time, rows: rows));

  Future<String> post(Uri url, String body) async {
    final request = jsonDecode(body) as Map<String, Object?>;
    requests.add(request);
    await gate?.future;
    if (failure != null) throw failure!;
    if (rawResponse != null) return rawResponse!;
    if (request['key'] != key) return '{"ok":false,"error":"bad_key"}';
    final exclude = (request['exclude']! as List).toSet();
    final after = (request['after']! as int) * 1000;
    final found =
        box
            .where(
              (m) =>
                  m.time.millisecondsSinceEpoch > after &&
                  !exclude.contains(m.id),
            )
            .toList()
          ..sort((a, b) => a.time.compareTo(b.time));
    return jsonEncode({
      'ok': true,
      'messages': [
        for (final m in found.take(pageSize))
          {
            'id': m.id,
            'time': m.time.millisecondsSinceEpoch,
            'from': 'mbebanking@mbbank.com.vn',
            'rows': [
              for (final (k, v) in m.rows) [k, v],
            ],
          },
      ],
      'more': found.length > pageSize,
    });
  }
}

Future<GmailSync> _sync(_FakeScript script, {DateTime Function()? now}) async {
  SharedPreferences.setMockInitialValues({});
  return GmailSync(
    await SharedPreferences.getInstance(),
    script.post,
    now: now,
  );
}

Future<AppState> _state(_FakeScript script) async {
  final repo = await createRepo();
  SharedPreferences.setMockInitialValues({'auto_listen': false});
  final state = AppState(
    repo,
    await AppSettings.load(),
    gmail: GmailSync(await SharedPreferences.getInstance(), script.post),
  );
  await state.load();
  return state;
}

void main() {
  group('Tách email MB Bank', () {
    test('chuyển khoản: số tiền, người nhận, giờ Việt Nam', () {
      final c = captureFromBankEmail(_mail(_transfer()))!;
      expect(c.id, 'gmail-m1');
      expect(c.amount, 135000);
      expect(c.type, TxnType.expense);
      expect(c.content, 'TRAN THI B: AB12345 tra tien com');
      expect(c.bankKey, 'mbbank');
      expect(c.card, isFalse);
      expect(c.time.toUtc(), DateTime.utc(2026, 12, 15, 3, 20, 30));
      expect(c.rawText, startsWith(kEmailRawPrefix));
    });

    test('nội dung mặc định được thay bằng tên người nhận', () {
      final c = captureFromBankEmail(
        _mail(_transfer(content: 'NGUYEN VAN A chuyen tien')),
      )!;
      expect(c.content, 'Chuyển tiền cho TRAN THI B');
    });

    test('thanh toán hoá đơn không có người nhận', () {
      final rows = _transfer(content: 'THANH TOAN HOA DON')
        ..removeWhere((r) => r.$1 == 'Người thụ hưởng')
        ..add(('Mã khách hàng', '…6789'));
      expect(captureFromBankEmail(_mail(rows))!.content, 'THANH TOAN HOA DON');
    });

    test('chi tiêu và hoàn trả thẻ', () {
      final spend = captureFromBankEmail(
        _mail(_card('-52,000 VND', 'Giao dịch chi tiêu tại Grab* A-1')),
      )!;
      expect((spend.amount, spend.type), (52000, TxnType.expense));
      expect(spend.content, 'Grab* A-1');
      expect(spend.card, isTrue);
      expect(spend.time.toUtc(), DateTime.utc(2026, 12, 15, 1, 9, 10));

      final refund = captureFromBankEmail(
        _mail(_card('+52,000 VND', 'Hoàn trả giao dịch tại SHOP X')),
      )!;
      expect((refund.amount, refund.type), (52000, TxnType.income));
      expect(refund.content, 'Hoàn trả giao dịch tại SHOP X');
    });

    test('ngoại tệ: không lấy nhầm thành tiền đồng', () {
      final c = captureFromBankEmail(
        _mail(_card('-2.2 USD', 'Giao dịch chi tiêu tại SHOP Y')),
      )!;
      expect(c.amount, 0);
      expect(c.content, '2.2 USD – SHOP Y');
    });

    test('trả nợ thẻ, giao dịch lỗi, sao kê: không phải khoản thu chi', () {
      for (final rows in [
        _card(
          '+500,000 VND',
          'Giao dịch hoàn hạn mức do thanh toán sao kê thẻ tín dụng.',
          label: 'Thông tin TK thẻ',
        ),
        _transfer(status: 'Giao dịch không thành công'),
        _transfer(status: 'Giao dịch thất bại'),
        _transfer(amount: '(VND) 0.00'),
        _transfer(amount: ''),
        <(String, String)>[],
      ]) {
        expect(captureFromBankEmail(_mail(rows)), isNull, reason: '$rows');
      }
    });

    test('các dạng số tiền, giờ hỏng thì dùng giờ nhận email', () {
      int amount(String t) =>
          captureFromBankEmail(_mail(_transfer(amount: t)))!.amount;
      expect(amount('(VND) 12,500,000.00'), 12500000);
      expect(amount('1 VND'), 1);
      expect(amount('999,999,999,999 VND'), 999999999999);
      expect(amount('5000'), 5000);
      for (final bad in ['', 'hôm qua', '45-13-2026 10:00:00']) {
        final c = captureFromBankEmail(_mail(_transfer(time: bad)))!;
        expect(c.time, _mail(const []).time, reason: bad);
      }
    });

    test('lưu và đọc lại giao dịch chờ không mất thông tin', () {
      final c = captureFromBankEmail(_mail(_card('-52,000 VND', 'X')))!;
      final back = CaptureData.fromMap(
        jsonDecode(jsonEncode(c.toMap())) as Map,
      );
      expect(back.toMap(), c.toMap());
      expect(back.fromGmail, isTrue);
    });
  });

  group('Đồng bộ', () {
    final day = DateTime.utc(2026, 12, 15);

    test('link và mã sai định dạng bị từ chối trước khi gửi đi', () async {
      final script = _FakeScript();
      final g = await _sync(script);
      for (final (url, key) in [
        ('http://script.google.com/macros/s/x/exec', _key),
        ('https://script.google.com.evil.com/macros/s/x/exec', _key),
        ('https://script.google.com@evil.com/macros/s/x/exec', _key),
        ('https://script.google.com:8443/macros/s/x/exec', _key),
        ('https://script.google.com/macros/s/x/dev', _key),
        ('https://script.google.com/home/projects/x/edit', _key),
        ('', _key),
        (_url, 'ABCD'),
      ]) {
        await expectLater(
          g.connect(url: url, key: key, since: day),
          throwsA(isA<GmailSyncException>()),
          reason: '$url $key',
        );
      }
      expect(script.requests, isEmpty);
      expect(g.connected, isFalse);
    });

    test('sai mã hoặc link lạ: không lưu kết nối', () async {
      final script = _FakeScript()..key = 'khác';
      final g = await _sync(script);
      Future<int> connect() => g.connect(url: _url, key: _key, since: day);
      await expectLater(connect(), throwsA(isA<GmailSyncException>()));
      script.rawResponse = '<html>Sign in</html>';
      await expectLater(connect(), throwsA(isA<GmailSyncException>()));
      expect(g.connected, isFalse);
      expect(g.lastError, isNull);
    });

    test('mỗi email chỉ lấy một lần, kể cả đã ghi hoặc mở lại app', () async {
      final script = _FakeScript()
        ..add('cu', day.subtract(const Duration(hours: 1)), _transfer())
        ..add('a', day.add(const Duration(hours: 1)), _transfer())
        ..add('saoke', day.add(const Duration(hours: 2)), const []);
      final g = await _sync(script);
      expect(await g.connect(url: ' $_url?x=1 ', key: _key, since: day), 1);
      expect(g.pending.single.id, 'gmail-a');

      await g.remove('gmail-a');
      expect(await g.sync(), 0);

      final reopened = GmailSync(
        await SharedPreferences.getInstance(),
        script.post,
      );
      expect(reopened.connected, isTrue);
      script.add('b', day.add(const Duration(days: 3)), _transfer());
      expect(await reopened.sync(), 1);
      // Mốc đã dời lên: email cũ bị quên mã nhưng không được lấy lại.
      for (var i = 0; i < 3; i++) {
        expect(await reopened.sync(), 0);
      }
      expect(reopened.pending.single.id, 'gmail-b');
    });

    test('email đúng ranh giới mốc thời gian không bị lấy lại', () async {
      final script = _FakeScript();
      final t0 = day.add(const Duration(hours: 5));
      script.add('bien', t0, _transfer());
      final g = await _sync(script);
      expect(await g.connect(url: _url, key: _key, since: day), 1);
      await g.clearPending();
      // Email mới cách đúng một ngày cộng dưới một giây.
      script.add(
        'moi',
        t0.add(const Duration(days: 1, milliseconds: 500)),
        _transfer(),
      );
      expect(await g.sync(), 1);
      for (var i = 0; i < 3; i++) {
        expect(await g.sync(), 0);
      }
      expect(g.pending.single.id, 'gmail-moi');
    });

    test('email tới muộn trong vòng một ngày vẫn được lấy', () async {
      final script = _FakeScript()
        ..add('a', day.add(const Duration(hours: 20)), _transfer());
      final g = await _sync(script);
      await g.connect(url: _url, key: _key, since: day);
      script.add('muon', day.add(const Duration(hours: 3)), _transfer());
      expect(await g.sync(), 1);
    });

    test('nhiều email: gọi nhiều lượt tới hết', () async {
      final script = _FakeScript()..pageSize = 10;
      for (var i = 0; i < 57; i++) {
        script.add('m$i', day.add(Duration(hours: i * 3)), _transfer());
      }
      final g = await _sync(script);
      expect(
        await g.connect(
          url: _url,
          key: _key,
          since: day.subtract(const Duration(days: 1)),
        ),
        57,
      );
      expect(g.pending.map((c) => c.id).toSet(), hasLength(57));
      expect(await g.sync(), 0);
    });

    test('tự kiểm tra: tối đa mỗi phút một lần, không ném lỗi', () async {
      var now = day.add(const Duration(days: 1));
      final script = _FakeScript();
      final g = await _sync(script, now: () => now);
      expect(await g.autoSync(), 0);
      expect(script.requests, isEmpty, reason: 'chưa kết nối');
      await g.connect(url: _url, key: _key, since: day);
      final before = script.requests.length;
      await g.autoSync();
      expect(script.requests, hasLength(before));

      now = now.add(const Duration(minutes: 2));
      script.failure = Exception('Failed to fetch');
      expect(await g.autoSync(), 0);
      expect(g.lastError, isNull, reason: 'mất mạng thì không nhắc');

      now = now.add(const Duration(minutes: 2));
      script
        ..failure = null
        ..key = 'đã đổi';
      expect(await g.autoSync(), 0);
      expect(g.lastError, contains('layMaKetNoi'));

      now = now.add(const Duration(minutes: 2));
      script.key = _key;
      await g.autoSync();
      expect(g.lastError, isNull);
      expect(g.lastSync!.toUtc(), now);
    });

    test('dữ liệu lạ từ script báo lỗi, không hỏng danh sách', () async {
      final script = _FakeScript()
        ..add('a', day.add(const Duration(hours: 1)), _transfer());
      final g = await _sync(script);
      await g.connect(url: _url, key: _key, since: day);
      for (final raw in [
        '[]',
        'null',
        '{"ok":true}',
        '{"ok":true,"messages":[1]}',
      ]) {
        script.rawResponse = raw;
        await expectLater(
          g.sync(),
          throwsA(isA<GmailSyncException>()),
          reason: raw,
        );
      }
      expect(g.pending, hasLength(1));
    });

    test('ngắt kết nối giữa lúc đang lấy: không ghi lại dữ liệu', () async {
      final script = _FakeScript()
        ..add('a', day.add(const Duration(hours: 1)), _transfer());
      final g = await _sync(script);
      await g.connect(url: _url, key: _key, since: day);
      script
        ..add('b', day.add(const Duration(hours: 2)), _transfer())
        ..gate = Completer<void>();
      final running = g.sync();
      await Future<void>.delayed(Duration.zero);
      await g.disconnect();
      script.gate!.complete();
      expect(await running, 0);
      expect(g.pending, isEmpty);
      expect(g.connected, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys().where((k) => k.startsWith('gmail_')), isEmpty);
    });
  });

  group('Trong app', () {
    test('chọn thẻ tín dụng cho giao dịch thẻ', () async {
      final state = await _state(_FakeScript());
      const bank = Account(
        name: 'MB',
        type: AccountType.bank,
        bankKey: 'mbbank',
      );
      const card = Account(name: 'Thẻ', type: AccountType.credit);
      await state.saveAccount(bank);
      String? pick({required bool card}) =>
          state.accountForBank('mbbank', card: card)?.name;
      final first = pick(card: false);
      expect(pick(card: true), isNotNull);
      await state.saveAccount(card);
      expect(pick(card: true), 'Thẻ');
      await state.saveAccount(card.copyWith(name: 'Thẻ MB', bankKey: 'mbbank'));
      expect(pick(card: true), 'Thẻ MB');
      expect(pick(card: false), first);
    });

    testWidgets('kết nối, giao dịch hiện ở Tổng quan, ghi xong thì hết chờ', (
      tester,
    ) async {
      setPhoneSize(tester, height: 2600);
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      String two(int v) => '$v'.padLeft(2, '0');
      final stamp =
          '${two(today.day)}-${two(today.month)}-${today.year} 12:30:00';
      final script = _FakeScript()
        ..add(
          'a',
          today.add(const Duration(minutes: 5)),
          _transfer(time: stamp),
        )
        ..add(
          'b',
          today.add(const Duration(minutes: 6)),
          _card('-2.2 USD', 'Giao dịch chi tiêu tại SHOP Y'),
        );
      final state = await _state(script);
      await pushPage(tester, state, const GmailScreen());

      final connect = find.text('Kết nối');
      await tester.enterText(find.byKey(const Key('gmail_url')), _url);
      await tester.enterText(find.byKey(const Key('gmail_key')), 'SAI');
      await tester.ensureVisible(connect);
      await tester.tap(connect);
      await tester.pumpAndSettle();
      expect(find.textContaining('Mã bí mật gồm 16 chữ'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('gmail_key')), _key);
      await tester.tap(connect);
      await tester.pumpAndSettle();
      expect(find.text('Đã kết nối'), findsOneWidget);
      expect(state.pending, hasLength(2));

      // Đã tự ghi khoản này trước khi email tới -> nhắc có thể trùng.
      await state.addTransaction(
        TransactionRecord(
          type: TxnType.expense,
          amount: 135000,
          accountId: state.accounts.first.id!,
          note: 'Cơm trưa',
          date: today.add(const Duration(hours: 12, minutes: 31)),
        ),
      );
      await state.refreshPending();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        wrap(state, const Scaffold(body: OverviewScreen())),
      );
      await tester.pumpAndSettle();
      expect(find.text('Giao dịch ngân hàng chờ ghi (2)'), findsOneWidget);
      expect(
        find.textContaining('Có thể đã ghi: "Cơm trưa" lúc 12:31'),
        findsOneWidget,
      );
      expect(find.text('Ngoại tệ – chạm để nhập số tiền'), findsOneWidget);

      await tester.tap(find.textContaining('TRAN THI B: AB12345 tra tien com'));
      await tester.pumpAndSettle();
      expect(find.text('135.000'), findsOneWidget);
      await tester.tap(find.byKey(const Key('quick_save')));
      await tester.pumpAndSettle();
      expect(state.pending.map((c) => c.id), ['gmail-b']);
      await state.syncGmail();
      expect(state.pending.map((c) => c.id), ['gmail-b']);

      await state.clearPending();
      expect(state.pending, isEmpty);
    });

    testWidgets('mã hết tác dụng: Tổng quan nhắc, chạm để mở màn Gmail', (
      tester,
    ) async {
      setPhoneSize(tester, height: 2600);
      final script = _FakeScript();
      final state = await _state(script);
      await state.connectGmail(url: _url, key: _key, since: DateTime.now());
      script.key = 'đã đổi';
      await expectLater(state.syncGmail(), throwsA(isA<GmailSyncException>()));
      await tester.pumpWidget(
        wrap(state, const Scaffold(body: OverviewScreen())),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Không lấy được giao dịch từ Gmail'));
      await tester.pumpAndSettle();
      expect(find.text('Đã kết nối'), findsOneWidget);
      await tester.tap(find.text('Ngắt kết nối'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Ngắt kết nối'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('gmail_url')), findsOneWidget);
      expect(state.gmail!.lastError, isNull);
    });
  });
}
