import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';

/// Reconstructed Termux-style UI (original Dart source was not in the IPA;
/// rebuilt from recovered assets/strings/screenshots) with the SSH/cloud
/// backend replaced by a local Ubuntu 24.04 ARM64 QEMU VM.
/// Removed vs original: subscription/IAP, ads, tracking, Firebase,
/// OpenAI chat, remote server accounts, injected dylib, embedded .env.

const _method = MethodChannel('termux_ubuntu/qemu');
const _events = EventChannel('termux_ubuntu/qemu_serial');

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

final themes = <TermTheme>[
  TermTheme('Dark', _t(const Color(0xFF0C0C0C), const Color(0xFFCCCCCC), const Color(0xFFFFFFFF))),
  TermTheme('Light', _t(const Color(0xFFFFFFFF), const Color(0xFF1A1A1A), const Color(0xFF000000))),
  TermTheme('Solarized Dark', _t(const Color(0xFF002B36), const Color(0xFF839496), const Color(0xFF93A1A1))),
  TermTheme('Solarized Light', _t(const Color(0xFFFDF6E3), const Color(0xFF657B83), const Color(0xFF586E75))),
  TermTheme('Neon', _t(const Color(0xFF0A0014), const Color(0xFF00FF9C), const Color(0xFFFF00E5))),
  TermTheme('Fairyfloss', _t(const Color(0xFF5A5475), const Color(0xFFF8F8F2), const Color(0xFFFFB8D1))),
  TermTheme('Panic Palette', _t(const Color(0xFF2B2B2B), const Color(0xFFF0F0F0), const Color(0xFFFF3B30))),
  TermTheme('Playdate', _t(const Color(0xFFFFC500), const Color(0xFF1A1A1A), const Color(0xFF000000))),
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
  int themeIndex = 0;
  double fontSize = 13;

  @override
  void initState() {
    super.initState();
    _restore();
    terminal.onOutput = _sendToVm;
    terminal.onResize = (w, h, pw, ph) {
      _method.invokeMethod('resize', {'cols': w, 'rows': h});
    };
    _serialSub = _events.receiveBroadcastStream().listen((data) {
      if (data is Uint8List) {
        terminal.write(utf8.decode(data, allowMalformed: true));
      } else if (data is String) {
        terminal.write(data);
      }
    });
    terminal.write('Ubuntu 24.04 ARM64 (QEMU, local VM)\r\n'
        'Enable JIT in StikDebug (legacy.js), then tap ▶ to boot.\r\n');
  }

  Future<void> _restore() async {
    final p = await SharedPreferences.getInstance();
    setState(() {
      themeIndex = p.getInt('theme') ?? 0;
      fontSize = p.getDouble('fontSize') ?? 13;
    });
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setInt('theme', themeIndex);
    await p.setDouble('fontSize', fontSize);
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
    _method.invokeMethod(
        'write', {'data': Uint8List.fromList(utf8.encode(seq))});
    // Extra-row taps can steal focus / drop the keyboard; restore it so
    // the next typed key (e.g. after arming CTRL) reaches the terminal.
    _termFocus.requestFocus();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData('text/plain');
    final text = data?.text;
    if (text != null && text.isNotEmpty) {
      _method.invokeMethod(
          'write', {'data': Uint8List.fromList(utf8.encode(text))});
    }
    _termFocus.requestFocus();
  }

  Future<void> _toggleVm() async {
    try {
      if (vmRunning) {
        await _method.invokeMethod('stop');
      } else {
        terminal.write('\r\nBooting Ubuntu…\r\n');
        await _method.invokeMethod('start');
      }
      setState(() => vmRunning = !vmRunning);
    } on PlatformException catch (e) {
      terminal.write('\r\nVM error: ${e.message}\r\n');
    }
  }

  @override
  void dispose() {
    _serialSub?.cancel();
    _termFocus.dispose();
    super.dispose();
  }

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

  @override
  Widget build(BuildContext context) {
    final t = themes[themeIndex];
    return Scaffold(
      backgroundColor: t.theme.background,
      appBar: AppBar(
        backgroundColor: const Color(0xFF141414),
        title: const Text('Termux — Ubuntu 24.04'),
        actions: [
          IconButton(
            tooltip: vmRunning ? 'Stop VM' : 'Boot Ubuntu',
            icon: Icon(vmRunning ? Icons.stop : Icons.play_arrow),
            onPressed: _toggleVm,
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
        child: ListView(
          children: [
            DrawerHeader(
              decoration: const BoxDecoration(color: Color(0xFF141414)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.terminal, size: 48, color: Colors.white),
                  const SizedBox(height: 8),
                  const Text('Ubuntu 24.04 ARM64 — local VM',
                      style: TextStyle(color: Colors.white)),
                  const Text('root / admin · password: ubuntu (change it)',
                      style: TextStyle(color: Colors.white70, fontSize: 12)),
                ],
              ),
            ),
            ListTile(
              leading: Icon(vmRunning ? Icons.stop : Icons.play_arrow),
              title: Text(vmRunning ? 'Stop Ubuntu' : 'Boot Ubuntu'),
              onTap: () {
                Navigator.pop(context);
                _toggleVm();
              },
            ),
            const ListTile(
              leading: Icon(Icons.info_outline),
              title: Text('About this build'),
              subtitle: Text(
                  'Real QEMU full-system emulation with JIT via '
                  'StikDebug (legacy.js). '
                  'No subscription, ads, tracking, or cloud backend. '
                  'Disk persists in the app container; keep the same '
                  'bundle ID when re-signing every 7 days.'),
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
