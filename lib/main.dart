import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';

/// Termux-style UI with a local Ubuntu 24.04 ARM64 QEMU VM backend.
/// v1.2: file import/export (SFTP to guest localhost:2222), Safari
/// port forwards, shortcut bar, copy, cooling mode (1 vCPU),
/// auto-login, disk backup/restore + stopped-VM disk snapshot.
/// Removed vs original: subscription/IAP, ads, tracking, Firebase,
/// OpenAI chat, remote server accounts, injected dylib, embedded .env.

const _method = MethodChannel('termux_ubuntu/qemu');
const _events = EventChannel('termux_ubuntu/qemu_serial');
const _guestUser = 'admin';
const _guestPassword = 'ubuntu';
const _downloads = '/home/admin/Downloads';

class TermTheme {
  final String name;
  final TerminalTheme theme;
  const TermTheme(this.name, this.theme);
}

TerminalTheme _t(Color bg, Color fg, Color cursor) => TerminalTheme(
      cursor: cursor,
      selection: fg.withOpacity(0.3),
      foreground: fg,
      background: bg,
      black: const Color(0xFF000000),
      red: const Color(0xFFCD3131),
      green: const Color(0xFF0DBC79),
      yellow: const Color(0xFFE5E510),
      blue: const Color(0xFF2472C8),
      magenta: const Color(0xFFBC3FBC),
      cyan: const Color(0xFF11A8CD),
      white: const Color(0xFFE5E5E5),
      brightBlack: const Color(0xFF666666),
      brightRed: const Color(0xFFF14C4C),
      brightGreen: const Color(0xFF23D18B),
      brightYellow: const Color(0xFFF5F543),
      brightBlue: const Color(0xFF3B8EEA),
      brightMagenta: const Color(0xFFD670D6),
      brightCyan: const Color(0xFF29B8DB),
      brightWhite: const Color(0xFFFFFFFF),
      searchHitBackground: const Color(0xFFFFFF2B),
      searchHitBackgroundCurrent: const Color(0xFF31FF26),
      searchHitForeground: const Color(0xFF000000),
    );

// OLED appended last so saved theme indexes stay stable.
final themes = <TermTheme>[
  TermTheme('Dark', _t(const Color(0xFF0C0C0C), const Color(0xFFCCCCCC), const Color(0xFFFFFFFF))),
  TermTheme('Light', _t(const Color(0xFFFFFFFF), const Color(0xFF1A1A1A), const Color(0xFF000000))),
  TermTheme('Solarized Dark', _t(const Color(0xFF002B36), const Color(0xFF839496), const Color(0xFF93A1A1))),
  TermTheme('Solarized Light', _t(const Color(0xFFFDF6E3), const Color(0xFF657B83), const Color(0xFF586E75))),
  TermTheme('Neon', _t(const Color(0xFF0A0014), const Color(0xFF00FF9C), const Color(0xFFFF00E5))),
  TermTheme('Fairyfloss', _t(const Color(0xFF5A5475), const Color(0xFFF8F8F2), const Color(0xFFFFB8D1))),
  TermTheme('Panic Palette', _t(const Color(0xFF2B2B2B), const Color(0xFFF0F0F0), const Color(0xFFFF3B30))),
  TermTheme('Playdate', _t(const Color(0xFFFFC500), const Color(0xFF1A1A1A), const Color(0xFF000000))),
  TermTheme('OLED Black', _t(const Color(0xFF000000), const Color(0xFFE8E8E8), const Color(0xFF00E5A0))),
];

const _shortcuts = <String>[
  'sudo apt update',
  'sudo docker ps',
  'nmap localhost',
  'htop',
  'df -h',
  'free -h',
  'tmux',
  'ls ~/Downloads',
  'sudo poweroff',
];

void main() => runApp(const TermuxUbuntuApp());

class TermuxUbuntuApp extends StatelessWidget {
  const TermuxUbuntuApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Termux Ubuntu',
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(useMaterial3: true),
        home: const TerminalPage(),
      );
}

class TerminalPage extends StatefulWidget {
  const TerminalPage({super.key});
  @override
  State<TerminalPage> createState() => _TerminalPageState();
}

class _TerminalPageState extends State<TerminalPage> {
  final terminal = Terminal(maxLines: 10000);
  final controller = TerminalController();
  final _termFocus = FocusNode();
  StreamSubscription<dynamic>? _serialSub;
  bool vmRunning = false;
  bool ctrlArmed = false;
  bool cooling = false;
  bool autoLogin = false;
  bool _sentUser = false;
  bool _sentPassword = false;
  String _tail = '';
  String _transcript = '';
  String? _busy;
  int? _diskBytes;
  int? _snapshotBytes;
  int themeIndex = 0;
  double fontSize = 13;

  @override
  void initState() {
    super.initState();
    _restore();
    _refreshStatus();
    terminal.onOutput = _sendToVm;
    terminal.onResize = (w, h, pw, ph) {
      _method.invokeMethod('resize', {'cols': w, 'rows': h});
    };
    _serialSub = _events.receiveBroadcastStream().listen((data) {
      final text = data is Uint8List
          ? utf8.decode(data, allowMalformed: true)
          : data is String
              ? data
              : '';
      if (text.isEmpty) return;
      terminal.write(text);
      _transcript += text;
      if (_transcript.length > 200000) {
        _transcript = _transcript.substring(_transcript.length - 200000);
      }
      _maybeAutoLogin(text);
    });
    terminal.write('Ubuntu 24.04 ARM64 (QEMU, local VM) v1.2\r\n'
        'Enable JIT in StikDebug (legacy.js), then tap ▶ to boot.\r\n');
  }

  void _maybeAutoLogin(String text) {
    if (!autoLogin || !vmRunning) return;
    _tail = (_tail + text);
    if (_tail.length > 2000) _tail = _tail.substring(_tail.length - 2000);
    if (!_sentUser && _tail.contains('login:')) {
      _sentUser = true;
      _tail = '';
      _sendRaw('$_guestUser\n');
    } else if (_sentUser && !_sentPassword && _tail.contains('Password:')) {
      _sentPassword = true;
      _tail = '';
      _sendRaw('$_guestPassword\n');
    }
  }

  Future<void> _restore() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      themeIndex = (p.getInt('theme') ?? 0).clamp(0, themes.length - 1);
      fontSize = p.getDouble('fontSize') ?? 13;
      cooling = p.getBool('cooling') ?? false;
      autoLogin = p.getBool('autoLogin') ?? false;
    });
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setInt('theme', themeIndex);
    await p.setDouble('fontSize', fontSize);
    await p.setBool('cooling', cooling);
    await p.setBool('autoLogin', autoLogin);
  }

  void _sendRaw(String data) {
    _method.invokeMethod(
        'write', {'data': Uint8List.fromList(utf8.encode(data))});
  }

  void _sendToVm(String data) {
    var bytes = utf8.encode(data);
    if (ctrlArmed && bytes.length == 1) {
      final c = bytes[0];
      setState(() => ctrlArmed = false);
      if (c == 0x76 || c == 0x56) {
        _paste(); // CTRL+V pastes instead of sending ^V
        return;
      }
      if (c >= 0x61 && c <= 0x7a) bytes = Uint8List.fromList([c - 0x60]);
      if (c >= 0x41 && c <= 0x5a) bytes = Uint8List.fromList([c - 0x40]);
    }
    _method.invokeMethod('write', {'data': bytes});
  }

  void _sendKey(String seq) {
    _sendRaw(seq);
    // Extra-row taps can steal focus / drop the keyboard; restore it so
    // the next typed key (e.g. after arming CTRL) reaches the terminal.
    _termFocus.requestFocus();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData('text/plain');
    final text = data?.text;
    if (text != null && text.isNotEmpty) _sendRaw(text);
    _termFocus.requestFocus();
  }

  Future<void> _copy() async {
    final selection = controller.selection;
    final text = selection != null
        ? terminal.buffer.getText(selection)
        : _transcript.replaceAll('\r\n', '\n');
    if (text.trim().isEmpty) {
      _snack('Nothing to copy yet');
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    controller.clearSelection();
    _snack(selection != null ? 'Selection copied' : 'Terminal text copied');
    _termFocus.requestFocus();
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _toggleVm() async {
    try {
      if (vmRunning) {
        await _method.invokeMethod('stop');
      } else {
        _sentUser = false;
        _sentPassword = false;
        _tail = '';
        terminal.write('\r\nBooting Ubuntu…\r\n');
        await _method.invokeMethod('start', {'cpus': cooling ? 1 : 2});
      }
      if (mounted) setState(() => vmRunning = !vmRunning);
    } on PlatformException catch (e) {
      terminal.write('\r\nVM error: ${e.message}\r\n');
    }
  }

  // ---- Files / disk helpers -------------------------------------------

  Future<File> _diskFile() async {
    final docs = await getApplicationDocumentsDirectory();
    return File('${docs.path}/Ubuntu.utm/Data/ubuntu.qcow2');
  }

  Future<File> _snapshotFile() async {
    final docs = await getApplicationDocumentsDirectory();
    return File('${docs.path}/ubuntu-snapshot.qcow2');
  }

  Future<void> _refreshStatus() async {
    try {
      final disk = await _diskFile();
      final snap = await _snapshotFile();
      final d = await disk.exists() ? await disk.length() : null;
      final s = await snap.exists() ? await snap.length() : null;
      if (mounted) {
        setState(() {
          _diskBytes = d;
          _snapshotBytes = s;
        });
      }
    } catch (_) {
      // Status is best-effort only.
    }
  }

  String _fmtBytes(int? bytes) {
    if (bytes == null) return 'not copied yet (boot once)';
    if (bytes >= 1 << 30) return '${(bytes / (1 << 30)).toStringAsFixed(2)} GB';
    if (bytes >= 1 << 20) return '${(bytes / (1 << 20)).toStringAsFixed(0)} MB';
    return '$bytes B';
  }

  Future<bool> _confirm(String title, String body) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Continue')),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _runBusy(String label, Future<void> Function() work) async {
    if (_busy != null) return;
    setState(() => _busy = label);
    try {
      await work();
    } catch (e) {
      _snack('$label failed: $e');
      terminal.write('\r\n[$label failed: $e]\r\n');
    } finally {
      if (mounted) setState(() => _busy = null);
      await _refreshStatus();
    }
  }

  Future<SSHClient> _ssh() async {
    if (!vmRunning) {
      throw StateError('Boot Ubuntu and wait for login first');
    }
    return SSHClient(
      await SSHSocket.connect('127.0.0.1', 2222,
          timeout: const Duration(seconds: 15)),
      username: _guestUser,
      onPasswordRequest: () => _guestPassword,
    );
  }

  Future<void> _importFile() => _runBusy('Import', () async {
        final result = await FilePicker.platform.pickFiles();
        final path = result?.files.single.path;
        if (path == null) return;
        final name = result!.files.single.name;
        final client = await _ssh();
        try {
          final sftp = await client.sftp();
          try {
            await sftp.mkdir(_downloads);
          } catch (_) {
            // Already exists.
          }
          final remote = await sftp.open('$_downloads/$name',
              mode: SftpFileOpenMode.create |
                  SftpFileOpenMode.truncate |
                  SftpFileOpenMode.write);
          try {
            await remote.write(File(path).openRead().cast());
          } finally {
            await remote.close();
          }
        } finally {
          client.close();
        }
        _snack('Imported to ~/Downloads/$name');
        terminal.write('\r\n[Imported ~/Downloads/$name]\r\n');
      });

  Future<void> _exportFile() => _runBusy('Export', () async {
        final client = await _ssh();
        List<SftpName> items;
        try {
          final sftp = await client.sftp();
          items = await sftp.listdir(_downloads);
        } finally {
          client.close();
        }
        final files = items
            .where((i) =>
                !i.attr.isDirectory &&
                i.filename != '.' &&
                i.filename != '..')
            .toList();
        if (!mounted) return;
        if (files.isEmpty) {
          _snack('~/Downloads is empty in Ubuntu');
          return;
        }
        final chosen = await showDialog<SftpName>(
          context: context,
          builder: (ctx) => SimpleDialog(
            title: const Text('Export from ~/Downloads'),
            children: [
              for (final f in files)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, f),
                  child: Text('${f.filename}  (${_fmtBytes(f.attr.size)})'),
                ),
            ],
          ),
        );
        if (chosen == null) return;
        final docs = await getApplicationDocumentsDirectory();
        final local = File('${docs.path}/${chosen.filename}');
        final client2 = await _ssh();
        try {
          final sftp = await client2.sftp();
          await sftp.download('$_downloads/${chosen.filename}',
              local.openWrite(),
              closeDestination: true);
        } finally {
          client2.close();
        }
        await Share.shareXFiles([XFile(local.path)],
            text: chosen.filename);
      });

  Future<void> _backupDisk() => _runBusy('Backup', () async {
        if (vmRunning) {
          throw StateError('Stop Ubuntu first (sudo poweroff)');
        }
        final disk = await _diskFile();
        if (!await disk.exists()) {
          throw StateError('Disk not found — boot Ubuntu once first');
        }
        if (!await _confirm('Backup Ubuntu disk?',
            'Disk is ${_fmtBytes(await disk.length())}. Sharing a file this large can take a while.')) {
          return;
        }
        await Share.shareXFiles([XFile(disk.path)],
            text: 'Termux Ubuntu disk backup (ubuntu.qcow2)');
      });

  Future<void> _restoreDisk() => _runBusy('Restore', () async {
        if (vmRunning) {
          throw StateError('Stop Ubuntu first (sudo poweroff)');
        }
        final result = await FilePicker.platform.pickFiles();
        final path = result?.files.single.path;
        if (path == null) return;
        if (!await _confirm('Replace Ubuntu disk?',
            'This overwrites your current Ubuntu disk with the picked file. This cannot be undone.')) {
          return;
        }
        final disk = await _diskFile();
        await disk.parent.create(recursive: true);
        await File(path).copy(disk.path);
        _snack('Disk restored. Relaunch the app, then boot.');
      });

  Future<void> _snapshotCreate() => _runBusy('Snapshot', () async {
        if (vmRunning) {
          throw StateError('Stop Ubuntu first (sudo poweroff)');
        }
        final disk = await _diskFile();
        if (!await disk.exists()) {
          throw StateError('Disk not found — boot Ubuntu once first');
        }
        if (!await _confirm('Create snapshot?',
            'Copies the whole disk (${_fmtBytes(await disk.length())}) inside the app. Needs that much free space. One snapshot only; creating again replaces it.')) {
          return;
        }
        await disk.copy((await _snapshotFile()).path);
        _snack('Snapshot saved');
      });

  Future<void> _snapshotRestore() => _runBusy('Snapshot restore', () async {
        if (vmRunning) {
          throw StateError('Stop Ubuntu first (sudo poweroff)');
        }
        final snap = await _snapshotFile();
        if (!await snap.exists()) {
          throw StateError('No snapshot saved yet');
        }
        if (!await _confirm('Restore snapshot?',
            'Replaces the current Ubuntu disk with the snapshot. Changes since the snapshot are lost.')) {
          return;
        }
        await snap.copy((await _diskFile()).path);
        _snack('Snapshot restored. Relaunch the app, then boot.');
      });

  @override
  void dispose() {
    _serialSub?.cancel();
    _termFocus.dispose();
    super.dispose();
  }

  // ---- UI --------------------------------------------------------------

  Widget _keyButton(String label, VoidCallback onTap, {bool active = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
      child: Material(
        color: active ? Colors.teal : const Color(0xFF2A2A2A),
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            child: Text(label,
                style: const TextStyle(color: Colors.white, fontSize: 12)),
          ),
        ),
      ),
    );
  }

  Widget _drawerTile(IconData icon, String title, String? subtitle,
      VoidCallback onTap) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle),
      onTap: () {
        Navigator.pop(context);
        onTap();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = themes[themeIndex];
    return Scaffold(
      backgroundColor: t.theme.background,
      appBar: AppBar(
        backgroundColor: const Color(0xFF101010),
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Termux Ubuntu',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            Text(
              _busy ??
                  (vmRunning
                      ? 'Ubuntu running · ${cooling ? 1 : 2} vCPU · 1536 MB'
                      : 'Ubuntu stopped · JIT via StikDebug'),
              style: const TextStyle(fontSize: 11, color: Colors.white60),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: vmRunning ? 'Stop VM' : 'Boot Ubuntu',
            icon: Icon(vmRunning ? Icons.stop_circle : Icons.play_circle,
                color: vmRunning ? Colors.redAccent : Colors.greenAccent),
            onPressed: _toggleVm,
          ),
          IconButton(
            tooltip: 'Copy terminal text',
            icon: const Icon(Icons.copy),
            onPressed: _copy,
          ),
          PopupMenuButton<int>(
            tooltip: 'Theme',
            icon: const Icon(Icons.palette),
            onSelected: (i) {
              setState(() => themeIndex = i);
              _save();
            },
            itemBuilder: (_) => [
              for (var i = 0; i < themes.length; i++)
                PopupMenuItem(value: i, child: Text(themes[i].name)),
            ],
          ),
          IconButton(
            tooltip: 'Smaller font',
            icon: const Icon(Icons.text_decrease),
            onPressed: () {
              setState(() => fontSize = (fontSize - 1).clamp(9, 24));
              _save();
            },
          ),
          IconButton(
            tooltip: 'Larger font',
            icon: const Icon(Icons.text_increase),
            onPressed: () {
              setState(() => fontSize = (fontSize + 1).clamp(9, 24));
              _save();
            },
          ),
        ],
      ),
      drawer: Drawer(
        backgroundColor: const Color(0xFF141414),
        child: ListView(
          children: [
            const DrawerHeader(
              decoration: BoxDecoration(color: Color(0xFF0A0A0A)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.terminal, size: 44, color: Colors.greenAccent),
                  SizedBox(height: 8),
                  Text('Ubuntu 24.04 ARM64 — local VM',
                      style: TextStyle(
                          color: Colors.white, fontWeight: FontWeight.w600)),
                  Text('root / admin · password: ubuntu (change it)',
                      style: TextStyle(color: Colors.white70, fontSize: 12)),
                ],
              ),
            ),
            _drawerTile(
                vmRunning ? Icons.stop : Icons.play_arrow,
                vmRunning ? 'Stop Ubuntu' : 'Boot Ubuntu',
                cooling ? 'Cooling mode: 1 vCPU' : '2 vCPU · 1536 MB RAM',
                _toggleVm),
            const Divider(),
            const ListTile(
                title: Text('Files',
                    style: TextStyle(fontWeight: FontWeight.bold))),
            _drawerTile(Icons.file_upload, 'Import file to Ubuntu',
                'Phone → ~/Downloads (Ubuntu must be booted)', _importFile),
            _drawerTile(Icons.file_download, 'Export file from Ubuntu',
                '~/Downloads → share sheet', _exportFile),
            const Divider(),
            const ListTile(
                title: Text('Settings',
                    style: TextStyle(fontWeight: FontWeight.bold))),
            SwitchListTile(
              secondary: const Icon(Icons.ac_unit),
              title: const Text('Cooling mode'),
              subtitle: const Text('1 vCPU: less heat, slower. Next boot.'),
              value: cooling,
              onChanged: (v) {
                setState(() => cooling = v);
                _save();
              },
            ),
            SwitchListTile(
              secondary: const Icon(Icons.login),
              title: const Text('Auto-login'),
              subtitle: const Text('Type admin / ubuntu at login prompt'),
              value: autoLogin,
              onChanged: (v) {
                setState(() => autoLogin = v);
                _save();
              },
            ),
            const Divider(),
            const ListTile(
                title: Text('Disk',
                    style: TextStyle(fontWeight: FontWeight.bold))),
            ListTile(
              leading: const Icon(Icons.storage),
              title: const Text('Status'),
              subtitle: Text(
                  'Disk: ${_fmtBytes(_diskBytes)}\nSnapshot: ${_fmtBytes(_snapshotBytes)}\nRAM: 1536 MB · Safari ports: 8080, 8000, 3000, 5000'),
              onTap: _refreshStatus,
            ),
            _drawerTile(Icons.backup, 'Backup disk',
                'Share ubuntu.qcow2 (VM stopped)', _backupDisk),
            _drawerTile(Icons.restore, 'Restore disk',
                'Replace disk from a backup file (VM stopped)', _restoreDisk),
            _drawerTile(Icons.camera_alt, 'Create snapshot',
                'Copy disk inside app (VM stopped)', _snapshotCreate),
            _drawerTile(Icons.history, 'Restore snapshot',
                'Go back to saved disk (VM stopped)', _snapshotRestore),
            const Divider(),
            const ListTile(
              leading: Icon(Icons.language),
              title: Text('Web tools in Safari'),
              subtitle: Text(
                  'Run a server in Ubuntu on port 8080 (or 8000/3000/5000), then open http://localhost:8080 in Safari. Keep this app running.'),
            ),
            const ListTile(
              leading: Icon(Icons.info_outline),
              title: Text('About v1.2'),
              subtitle: Text(
                  'Real QEMU full-system emulation with JIT via '
                  'StikDebug (legacy.js). No subscription, ads, tracking, '
                  'or cloud backend. Disk persists in the app container; '
                  'keep the same bundle ID when re-signing every 7 days. '
                  'Sessions: tap tmux shortcut for multiple terminals.'),
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: TerminalView(
              terminal,
              controller: controller,
              theme: t.theme,
              textStyle: TerminalStyle(fontSize: fontSize),
              autofocus: true,
              focusNode: _termFocus,
              // iOS soft keyboard sends no hardware delete event;
              // without this, backspace never reaches onOutput.
              deleteDetection: true,
              // visiblePassword disables iOS autocorrect/autocapitalize/
              // smart punctuation that mangle shell commands.
              keyboardType: TextInputType.visiblePassword,
              backgroundOpacity: 1,
            ),
          ),
          Container(
            color: const Color(0xFF101010),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final cmd in _shortcuts)
                    _keyButton(cmd, () => _sendKey('$cmd\n')),
                ],
              ),
            ),
          ),
          Container(
            color: const Color(0xFF141414),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _keyButton('⌫', () => _sendKey('\x7f')),
                  _keyButton('ESC', () => _sendKey('\x1b')),
                  _keyButton('TAB', () => _sendKey('\t')),
                  _keyButton('CTRL', () {
                    setState(() => ctrlArmed = !ctrlArmed);
                    _termFocus.requestFocus();
                  }, active: ctrlArmed),
                  _keyButton('^C', () => _sendKey('\x03')),
                  _keyButton('^A', () => _sendKey('\x01')),
                  _keyButton('^E', () => _sendKey('\x05')),
                  _keyButton('^U', () => _sendKey('\x15')),
                  _keyButton('^K', () => _sendKey('\x0b')),
                  _keyButton('^L', () => _sendKey('\x0c')),
                  _keyButton('^D', () => _sendKey('\x04')),
                  _keyButton('^Z', () => _sendKey('\x1a')),
                  _keyButton('PASTE', _paste),
                  _keyButton('COPY', _copy),
                  _keyButton('ALT', () => _sendKey('\x1b')),
                  _keyButton('-', () => _sendKey('-')),
                  _keyButton('/', () => _sendKey('/')),
                  _keyButton('|', () => _sendKey('|')),
                  _keyButton('~', () => _sendKey('~')),
                  _keyButton('HOME', () => _sendKey('\x1b[H')),
                  _keyButton('↑', () => _sendKey('\x1b[A')),
                  _keyButton('END', () => _sendKey('\x1b[F')),
                  _keyButton('PGUP', () => _sendKey('\x1b[5~')),
                  _keyButton('←', () => _sendKey('\x1b[D')),
                  _keyButton('↓', () => _sendKey('\x1b[B')),
                  _keyButton('→', () => _sendKey('\x1b[C')),
                  _keyButton('PGDN', () => _sendKey('\x1b[6~')),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
