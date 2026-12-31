import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../capture/gmail_sync.dart';
import '../../core/format.dart';
import '../../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Kết nối Gmail qua Apps Script để tự lấy giao dịch từ email MB Bank (bản PWA).
class GmailScreen extends StatefulWidget {
  const GmailScreen({super.key});

  /// Mã script đóng gói kèm bản PWA (`pwa/apps_script/`).
  static const scriptFiles = ['Code.gs', 'appsscript.json'];

  @override
  State<GmailScreen> createState() => _GmailScreenState();
}

class _GmailScreenState extends State<GmailScreen> {
  final _urlCtrl = TextEditingController();
  final _keyCtrl = TextEditingController();
  DateTime _since = dateOnly(DateTime.now());
  bool _busy = false;
  String? _error;
  final Map<String, String> _scripts = {};

  @override
  void initState() {
    super.initState();
    _loadScripts();
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _keyCtrl.dispose();
    super.dispose();
  }

  /// Đọc sẵn để nút Sao chép chạy ngay khi chạm (Safari chỉ cho ghi bộ nhớ tạm
  /// ngay trong thao tác chạm).
  Future<void> _loadScripts() async {
    for (final name in GmailScreen.scriptFiles) {
      try {
        _scripts[name] = await rootBundle.loadString('apps_script/$name');
      } catch (_) {
        // Không có trong bản cài này: nút sao chép bị tắt.
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _copy(String name) async {
    await Clipboard.setData(ClipboardData(text: _scripts[name]!));
    if (mounted) showSnack(context, 'Đã sao chép $name');
  }

  Future<void> _run(Future<int> Function(AppState state) action) async {
    if (_busy) return;
    final state = context.read<AppState>();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final added = await action(state);
      if (mounted) {
        showSnack(
          context,
          added == 0
              ? 'Không có giao dịch mới'
              : 'Có $added giao dịch mới, xem ở Tổng quan',
        );
      }
    } on GmailSyncException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    final state = context.read<AppState>();
    final ok = await confirmDialog(
      context,
      title: 'Ngắt kết nối Gmail?',
      message:
          'App sẽ quên link, mã bí mật và các giao dịch từ Gmail đang chờ ghi. '
          'Giao dịch đã ghi vẫn giữ nguyên.',
      confirm: 'Ngắt kết nối',
      destructive: true,
    );
    if (!ok) return;
    await state.disconnectGmail();
    if (mounted) setState(() => _error = null);
  }

  Future<void> _pickSince() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _since,
      firstDate: DateTime(now.year - 1, now.month, now.day),
      lastDate: now,
      helpText: 'Lấy email từ ngày',
    );
    if (d != null) setState(() => _since = d);
  }

  @override
  Widget build(BuildContext context) {
    final gmail = context.watch<AppState>().gmail;
    return Scaffold(
      appBar: AppBar(title: const Text('Lấy giao dịch từ Gmail')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
        children: gmail == null
            ? const [Text('Tính năng này chỉ có ở bản cài từ trình duyệt.')]
            : gmail.connected
            ? _connected(gmail)
            : _setup(),
      ),
    );
  }

  Widget _errorText(String? error) => error == null
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(error, style: const TextStyle(color: kExpenseColor)),
        );

  Widget _button(IconData icon, String label, VoidCallback onPressed) =>
      FilledButton.icon(
        onPressed: _busy ? null : onPressed,
        icon: _busy
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Icon(icon),
        label: Text(_busy ? 'Đang đọc Gmail…' : label),
      );

  List<Widget> _connected(GmailSync gmail) {
    final last = gmail.lastSync;
    return [
      SectionCard(
        title: 'Đã kết nối',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${last == null ? 'Chưa đọc được email nào.' : 'Kiểm tra gần nhất: ${formatDateTime(last)}.'} '
              'App tự kiểm tra mỗi khi mở hoặc quay lại; giao dịch mới nằm ở '
              'Tổng quan → Giao dịch ngân hàng chờ ghi.',
            ),
            _errorText(_error ?? gmail.lastError),
            const SizedBox(height: 12),
            _button(
              Icons.refresh,
              'Kiểm tra ngay',
              () => _run((s) => s.syncGmail()),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: _busy ? null : _disconnect,
              child: const Text('Ngắt kết nối'),
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      const _ScopeCard(),
    ];
  }

  List<Widget> _setup() {
    return [
      const _ScopeCard(),
      const SizedBox(height: 12),
      SectionCard(
        title: 'Thiết lập một lần (nên làm trên máy tính)',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _Step(
              1,
              'Mở script.google.com bằng đúng tài khoản Gmail nhận email của '
              'MB Bank → New project (Dự án mới).',
            ),
            const _Step(
              2,
              'Project Settings (biểu tượng bánh răng) → bật Show "appsscript.json" '
              'manifest file in editor.',
            ),
            _Step(
              3,
              'Quay lại Editor (< >), thay toàn bộ nội dung hai tệp bằng mã '
              'dưới đây, rồi bấm Save (biểu tượng đĩa mềm).',
              child: Wrap(
                spacing: 8,
                children: [
                  for (final name in GmailScreen.scriptFiles)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.copy, size: 18),
                      label: Text('Sao chép $name'),
                      onPressed: _scripts[name] == null
                          ? null
                          : () => _copy(name),
                    ),
                ],
              ),
            ),
            const _Step(
              4,
              'Mở Code.gs, chọn hàm layMaKetNoi, bấm Run và cho phép quyền đọc '
              'Gmail. Google báo "chưa xác minh ứng dụng" vì đây là script riêng '
              'của bạn: chọn Advanced → Go to … Mã bí mật hiện ở Execution log.',
            ),
            const _Step(
              5,
              'Deploy → New deployment → Select type: Web app. Execute as: Me. '
              'Who has access: Anyone. Bấm Deploy, sao chép link Web app.',
            ),
            const _Step(
              6,
              'Nhập link và mã bí mật vào đây. Link có thể gửi qua Zalo, email; '
              'mã bí mật thì nên gõ tay.',
            ),
            TextField(
              key: const Key('gmail_url'),
              controller: _urlCtrl,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Link Web app',
                hintText: 'https://script.google.com/macros/s/…/exec',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('gmail_key'),
              controller: _keyCtrl,
              autocorrect: false,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(
                labelText: 'Mã bí mật',
                hintText: 'ABCD-EFGH-JKLM-NPQR',
              ),
            ),
            const SizedBox(height: 4),
            TextButton.icon(
              onPressed: _busy ? null : _pickSince,
              icon: const Icon(Icons.event),
              label: Text('Lấy email từ ngày ${formatDate(_since)}'),
            ),
            _errorText(_error),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: _button(
                Icons.link,
                'Kết nối',
                () => _run(
                  (s) => s.connectGmail(
                    url: _urlCtrl.text,
                    key: _keyCtrl.text,
                    since: _since,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ];
  }
}

class _ScopeCard extends StatelessWidget {
  const _ScopeCard();

  @override
  Widget build(BuildContext context) {
    return const SectionCard(
      title: 'Đọc những gì?',
      child: Text(
        '• Email MB Bank báo chuyển khoản, thanh toán hoá đơn, chi tiêu và hoàn '
        'tiền thẻ. Tiền vào tài khoản chưa lấy được từ email, vẫn phải tự ghi.\n'
        '• Bỏ qua sao kê, thông báo dư nợ và lần trả nợ thẻ (chuyển tiền giữa '
        'hai tài khoản của bạn, không phải khoản thu).\n'
        '• Giao dịch ngoại tệ: app ghi sẵn số ngoại tệ, bạn nhập số tiền đồng.\n'
        '• Script nằm trong tài khoản Google của bạn, chỉ có quyền đọc. Giữ kín '
        'link và mã bí mật: ai có cả hai sẽ xem được các giao dịch này. Lộ mã '
        'thì chạy hàm doiMaKetNoi trong script để đổi.',
      ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step(this.number, this.text, {this.child});

  final int number;
  final String text;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 12,
            child: Text('$number', style: const TextStyle(fontSize: 13)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [Text(text), ?child],
            ),
          ),
        ],
      ),
    );
  }
}
