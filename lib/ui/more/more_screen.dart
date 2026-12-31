import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../capture/capture_channel.dart';
import '../../core/format.dart';
import '../../core/platform_hooks.dart';
import '../../state/app_state.dart';
import '../widgets/common.dart';
import 'accounts_screen.dart';
import 'auto_capture_screen.dart';
import 'categories_screen.dart';

class MoreScreen extends StatelessWidget {
  const MoreScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final budget = state.settings.monthlyBudget;
    void push(Widget w) =>
        Navigator.push(context, MaterialPageRoute(builder: (_) => w));

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: const Text('Khác'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
        children: [
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.bolt),
                  title: const Text('Tự động ghi chép'),
                  subtitle: Text(
                    CaptureChannel.supported
                        ? 'Đọc thông báo ngân hàng, bật cửa sổ ghi nhanh + giọng nói'
                        : kIsWeb
                        ? 'Lấy giao dịch từ Gmail, dán SMS hoặc nói để ghi'
                        : 'Dùng Phím tắt iOS để ghi từ SMS ngân hàng',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => push(const AutoCaptureScreen()),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.account_balance_wallet),
                  title: const Text('Tài khoản'),
                  subtitle: Text(
                    '${state.accounts.length} tài khoản · ${formatMoney(state.totalBalance)}',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => push(const AccountsScreen()),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.category),
                  title: const Text('Hạng mục thu chi'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => push(const CategoriesScreen()),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.speed),
                  title: const Text('Hạn mức chi tháng'),
                  subtitle: Text(budget > 0 ? formatMoney(budget) : 'Chưa đặt'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _editBudget(context, state),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.mic),
                  title: const Text('Tự bật micro khi ghi nhanh'),
                  value: state.settings.autoListen,
                  onChanged: state.setAutoListen,
                ),
                const Divider(height: 1),
                SwitchListTile(
                  secondary: const Icon(Icons.visibility_off),
                  title: const Text('Ẩn số dư ở Tổng quan'),
                  value: state.settings.hideBalance,
                  onChanged: state.setHideBalance,
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.table_view),
                  title: const Text('Xuất Excel (CSV)'),
                  subtitle: const Text('Toàn bộ giao dịch'),
                  onTap: () => _exportCsv(context, state),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.backup),
                  title: const Text('Sao lưu dữ liệu'),
                  subtitle: const Text(
                    'Tạo tệp .json để lưu Drive, Zalo, email…',
                  ),
                  onTap: () => _backup(context, state),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.restore),
                  title: const Text('Khôi phục dữ liệu'),
                  subtitle: const Text(
                    'Từ tệp sao lưu (ghi đè dữ liệu hiện tại)',
                  ),
                  onTap: () => _restore(context, state),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          const Card(
            child: ListTile(
              leading: Icon(Icons.info_outline),
              title: Text('Sổ Thu Chi 1.0.4'),
              subtitle: Text(
                'Dữ liệu lưu trên máy của bạn. Không quảng cáo, không gửi dữ liệu ra ngoài.',
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _editBudget(BuildContext context, AppState state) async {
    final current = state.settings.monthlyBudget;
    final v = await showTextInputDialog(
      context,
      title: 'Hạn mức chi mỗi tháng',
      initial: current > 0 ? formatNumber(current) : '',
      hint: '0 = không đặt',
      suffix: 'đ',
      money: true,
    );
    if (v != null) await state.setMonthlyBudget(parseMoneyInput(v));
  }

  /// iPad cần vị trí neo cho bảng chia sẻ.
  Rect? _origin(BuildContext context) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  Future<File> _writeTemp(String name, String content) async {
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/$name');
    await f.writeAsString(content);
    return f;
  }

  String _stamp() {
    final n = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${n.year}${two(n.month)}${two(n.day)}_${two(n.hour)}${two(n.minute)}';
  }

  /// Chia sẻ tệp xuất ra (bảng chia sẻ của hệ điều hành), hoặc giao cho
  /// [PlatformHooks.saveFile] (bản web: chia sẻ / tải tệp về máy).
  Future<void> _shareFile(
    BuildContext context, {
    required Rect? origin,
    required String name,
    required String content,
    required String mime,
    required String subject,
  }) async {
    final save = PlatformHooks.saveFile;
    if (save != null) {
      await save(name, utf8.encode(content), mime);
      return;
    }
    final f = await _writeTemp(name, content);
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(f.path, mimeType: mime)],
        subject: subject,
        sharePositionOrigin: origin,
      ),
    );
  }

  Future<void> _exportCsv(BuildContext context, AppState state) async {
    final origin = _origin(context);
    try {
      final csv = await state.repo.exportCsv();
      if (!context.mounted) return;
      await _shareFile(
        context,
        origin: origin,
        name: 'so_thu_chi_${_stamp()}.csv',
        content: csv,
        mime: 'text/csv',
        subject: 'Sổ thu chi',
      );
    } catch (e) {
      if (context.mounted) showSnack(context, 'Không xuất được: $e');
    }
  }

  Future<void> _backup(BuildContext context, AppState state) async {
    final origin = _origin(context);
    try {
      final data = await state.repo.exportAll();
      if (!context.mounted) return;
      await _shareFile(
        context,
        origin: origin,
        name: 'so_thu_chi_backup_${_stamp()}.json',
        content: const JsonEncoder.withIndent(' ').convert(data),
        mime: 'application/json',
        subject: 'Sao lưu Sổ thu chi',
      );
    } catch (e) {
      if (context.mounted) showSnack(context, 'Không sao lưu được: $e');
    }
  }

  Future<void> _restore(BuildContext context, AppState state) async {
    try {
      final res = await FilePicker.pickFiles(type: FileType.any);
      if (res.isEmpty) return;
      final bytes = await res.first.readAsBytes();
      final data = decodeBackupJson(bytes);
      if (data is! Map) throw const FormatException('Tệp không hợp lệ');
      if (!context.mounted) return;
      final ok = await confirmDialog(
        context,
        title: 'Khôi phục dữ liệu?',
        message: 'Toàn bộ dữ liệu hiện tại sẽ được thay bằng bản sao lưu.',
        confirm: 'Khôi phục',
        destructive: true,
      );
      if (!ok) return;
      await state.importBackup(Map<String, Object?>.from(data));
      if (context.mounted) showSnack(context, 'Đã khôi phục dữ liệu');
    } catch (e) {
      if (context.mounted) showSnack(context, 'Không khôi phục được: $e');
    }
  }
}

/// Đọc tệp sao lưu JSON; bỏ ký tự BOM mà một số trình soạn thảo trên máy tính
/// thêm vào đầu tệp (jsonDecode báo lỗi nếu còn BOM).
Object? decodeBackupJson(List<int> bytes) {
  var text = utf8.decode(bytes);
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  return jsonDecode(text);
}
