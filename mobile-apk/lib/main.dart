import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

void main() {
  runApp(const AntigravityPhoneApp());
}

class AntigravityPhoneApp extends StatelessWidget {
  const AntigravityPhoneApp({super.key});

  @override
  Widget build(BuildContext context) {
    const bg = Color(0xFF090D16);
    const surface = Color(0xFF111827);
    const primary = Color(0xFF38BDF8);

    return MaterialApp(
      title: 'Antigravity',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: bg,
        colorScheme: const ColorScheme.dark(
          primary: primary,
          secondary: Color(0xFF818CF8),
          surface: surface,
        ),
        useMaterial3: true,
        dialogTheme: DialogThemeData(
          backgroundColor: surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        ),
      ),
      home: const BridgeShell(),
    );
  }
}

class ChatMessage {
  final String role;
  final String text;
  final List<String> tools;
  final List<String> toolOutputs;

  ChatMessage({required this.role, required this.text, this.tools = const [], this.toolOutputs = const []});

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        role: (j['role'] ?? 'assistant').toString(),
        text: (j['text'] ?? '').toString(),
        tools: (j['tools'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? const [],
        toolOutputs: (j['toolOutputs'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? const [],
      );
}

class ConversationItem {
  final String id;
  final String title;
  final String model;
  ConversationItem({required this.id, required this.title, this.model = ''});
}

class GitFileChange {
  final String file;
  final String status;
  final int added;
  final int deleted;
  GitFileChange({required this.file, required this.status, required this.added, required this.deleted});
}

class BridgeShell extends StatefulWidget {
  const BridgeShell({super.key});
  @override
  State<BridgeShell> createState() => _BridgeShellState();
}

class _BridgeShellState extends State<BridgeShell> {
  static const _bg = Color(0xFF090D16);
  static const _card = Color(0xFF111827);
  static const _border = Color(0xFF1F2937);
  static const _accent = Color(0xFF38BDF8);
  static const _indigo = Color(0xFF818CF8);
  static const _emerald = Color(0xFF10B981);
  static const _rose = Color(0xFFF43F5E);
  static const _muted = Color(0xFF94A3B8);

  String _host = '';
  int _port = 7890;
  String _token = '';
  String _pcName = 'PC';
  int? _pingMs;
  List<Map<String, dynamic>> _discoveredPcs = [];
  Map<String, String> _tokensByHost = {};
  String _selectedModel = 'gemini-4-hydrogen-medium';
  String _activeChatModel = '';
  String _workspace = '';
  int _tabIndex = 0;

  bool _connected = false;
  bool _discovering = false;
  bool _sending = false;

  List<Map<String, String>> _models = [
    {'id': 'gemini-4-hydrogen-medium', 'label': 'Gemini 4 Hydrogen (Medium)'},
    {'id': 'flash', 'label': 'Tier: Flash (Default)'},
    {'id': 'flash_lite', 'label': 'Tier: Flash Lite (Fast)'},
    {'id': 'pro', 'label': 'Tier: Pro (Complex)'},
  ];

  List<ConversationItem> _conversations = [];
  String? _activeId;
  List<ChatMessage> _messages = [];
  WebSocket? _ws;
  Timer? _reconnectTimer;
  final TextEditingController _inputCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  static const _pickerChannel = MethodChannel('antigravity/picker');
  String? _pendingAttachName;
  String? _pendingAttachB64;

  bool _gitLoading = false;
  bool _isGitRepo = true;
  List<GitFileChange> _gitFiles = [];
  int _totalAdded = 0;
  int _totalDeleted = 0;
  String _gitLog = '';

  Uint8List? _screenshotBytes;
  bool _snapping = false;
  bool _liveScreen = false;
  bool _ecoStream = true;
  String _screenMode = 'touch'; // 'touch' | 'cursor' | 'zoom'
  bool _fullScreen = false;
  bool _fsBarExpanded = false;
  double _cursorSpeed = 2.2;
  double _pendingDx = 0;
  double _pendingDy = 0;
  Timer? _moveFlushTimer;
  int _screenW = 1920;
  int _screenH = 1080;
  int _screenLeft = 0;
  int _screenTop = 0;

  final TextEditingController _cmdCtrl = TextEditingController();
  final TextEditingController _clipCtrl = TextEditingController();
  String _termOut = 'Ready.';

  @override
  void initState() {
    super.initState();
    _autoConnect();
  }

  @override
  void dispose() {
    _reconnectTimer?.cancel();
    _ws?.close();
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    _cmdCtrl.dispose();
    _clipCtrl.dispose();
    super.dispose();
  }

  Future<String> _configFilePath() async {
    try {
      final dir = await _pickerChannel.invokeMethod<String>('getConfigDir');
      if (dir != null && dir.isNotEmpty) return '$dir/agy_bridge_cfg.json';
    } catch (_) {}
    return '${Directory.systemTemp.path}/agy_bridge_cfg.json';
  }

  Future<void> _loadSavedConfig() async {
    try {
      var f = File(await _configFilePath());
      if (!await f.exists()) {
        final legacy = File('${Directory.systemTemp.path}/agy_bridge_cfg.json');
        if (await legacy.exists()) f = legacy;
      }
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        final rawTokens = j['tokens'];
        final loadedTokens = <String, String>{};
        if (rawTokens is Map) {
          rawTokens.forEach((k, v) {
            if (v != null && v.toString().isNotEmpty) loadedTokens[k.toString()] = v.toString();
          });
        }
        if ((j['host'] ?? '').toString().isNotEmpty) {
          final h = j['host'].toString();
          final p = int.tryParse(j['port'].toString()) ?? 7890;
          final t = (j['token'] ?? '').toString();
          if (t.isNotEmpty) loadedTokens['$h:$p'] = t;
          setState(() {
            _host = h;
            _port = p;
            _token = t;
            _pcName = (j['pcName'] ?? 'PC').toString();
            _tokensByHost = loadedTokens;
          });
          await _saveConfig();
        } else if (loadedTokens.isNotEmpty) {
          setState(() => _tokensByHost = loadedTokens);
        }
      }
    } catch (_) {}
  }

  Future<void> _saveConfig() async {
    try {
      if (_host.isNotEmpty && _token.isNotEmpty) {
        _tokensByHost['$_host:$_port'] = _token;
      }
      final f = File(await _configFilePath());
      await f.writeAsString(jsonEncode({
        'host': _host,
        'port': _port,
        'token': _token,
        'pcName': _pcName,
        'tokens': _tokensByHost,
      }));
    } catch (_) {}
  }

  Future<void> _autoConnect() async {
    await _loadSavedConfig();
    final pcs = await _discoverLanPc();
    if (_host.isEmpty || (pcs.length > 1 && !pcs.any((p) => p['ip'].toString() == _host))) {
      if (pcs.length > 1) _toast('Found ${pcs.length} PCs — select your PC');
      if (mounted) _settingsDialog();
      return;
    }
    if (_token.isEmpty) {
      _toast('Found $_pcName — tap Pair with PC');
      if (mounted) _settingsDialog();
      return;
    }
    await _measurePing();
    await _loadModels();
    await _loadConversations();
    await _loadWorkspace();
    _connectWs();
  }

  Future<void> _measurePing() async {
    if (_host.isEmpty) return;
    final sw = Stopwatch()..start();
    try {
      await _api('/api/workspace');
      sw.stop();
      if (mounted) setState(() => _pingMs = sw.elapsedMilliseconds);
    } catch (_) {
      if (mounted) setState(() => _pingMs = null);
    }
  }

  Future<List<Map<String, dynamic>>> _discoverLanPc() async {
    setState(() => _discovering = true);
    final found = <String, Map<String, dynamic>>{};
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;
      socket.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = socket?.receive();
          if (dg == null) return;
          try {
            final data = jsonDecode(utf8.decode(dg.data)) as Map<String, dynamic>;
            if (data['ip'] != null) {
              final p = int.tryParse(data['port'].toString()) ?? 7890;
              found['${data['ip']}:$p'] = data;
            }
          } catch (_) {}
        }
      });
      socket.send(utf8.encode('AGY_DISCOVER'), InternetAddress('255.255.255.255'), 7891);
      await Future.delayed(const Duration(milliseconds: 1400));
      if (found.isNotEmpty && mounted) {
        final list = found.values.toList();
        setState(() {
          _discoveredPcs = list;
          if (list.length == 1) {
            final first = list.first;
            final newHost = first['ip'].toString();
            final newPort = int.tryParse(first['port'].toString()) ?? 7890;
            final key = '$newHost:$newPort';
            final discTok = (first['token'] ?? '').toString();
            final savedTok = _tokensByHost[key] ?? (_host == newHost && _port == newPort ? _token : '');
            _host = newHost;
            _port = newPort;
            _token = discTok.isNotEmpty ? discTok : savedTok;
            _pcName = (first['name'] ?? 'PC').toString();
          }
        });
        await _saveConfig();
      }
    } catch (_) {
    } finally {
      socket?.close();
      if (mounted) setState(() => _discovering = false);
    }
    return found.values.toList();
  }

  Future<Map<String, dynamic>> _api(String path,
      {String method = 'GET', Map<String, dynamic>? body, Duration timeout = const Duration(seconds: 8)}) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.openUrl(method, Uri.parse('http://$_host:$_port$path'));
      req.headers.set('x-bridge-token', _token);
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final res = await req.close();
      final text = await res.transform(utf8.decoder).join();
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw Exception(text.isEmpty ? 'HTTP ${res.statusCode}' : text);
      }
      return jsonDecode(text) as Map<String, dynamic>;
    } finally {
      client.close();
    }
  }

  Future<void> _loadModels() async {
    try {
      final d = await _api('/api/models');
      final list = (d['models'] as List<dynamic>? ?? [])
          .map((e) => {'id': e['id'].toString(), 'label': e['label'].toString()})
          .toList();
      if (list.isNotEmpty && mounted) setState(() => _models = list);
    } catch (_) {}
  }

  Future<void> _loadWorkspace() async {
    try {
      final d = await _api('/api/workspace');
      if (mounted) setState(() => _workspace = (d['workspace'] ?? '').toString());
    } catch (_) {}
  }

  Future<void> _loadConversations({String? selectId}) async {
    try {
      final data = await _api('/api/conversations');
      final list = (data['conversations'] as List<dynamic>? ?? [])
          .map((e) => ConversationItem(
                id: e['id'].toString(),
                title: e['title'].toString(),
                model: (e['model'] ?? '').toString(),
              ))
          .toList();
      if (!mounted) return;
      setState(() {
        _conversations = list;
        if (selectId != null) {
          _activeId = selectId;
        } else if (_activeId == null && list.isNotEmpty) {
          _activeId = list.first.id;
        }
      });
      if (_activeId != null) await _openConversation(_activeId!);
    } catch (e) {
      _toast('Connect failed: $e');
      if (e.toString().contains('Unauthorized') && mounted) {
        _settingsDialog();
      }
    }
  }

  Future<void> _openConversation(String id) async {
    try {
      final data = await _api('/api/conversations/${Uri.encodeComponent(id)}');
      final msgs = (data['messages'] as List<dynamic>? ?? [])
          .map((e) => ChatMessage.fromJson(e as Map<String, dynamic>))
          .toList();
      if (!mounted) return;
      setState(() {
        _activeId = id;
        _messages = msgs;
        _activeChatModel = (data['model'] ?? '').toString();
      });
      _scrollToBottom();
      _ws?.add(jsonEncode({'type': 'watch', 'conversationId': id}));
    } catch (e) {
      _toast('Error: $e');
    }
  }

  void _connectWs() {
    _reconnectTimer?.cancel();
    _ws?.close();
    if (_host.isEmpty || _token.isEmpty) return;
    WebSocket.connect('ws://$_host:$_port/?token=${Uri.encodeComponent(_token)}').then((ws) {
      if (!mounted) {
        ws.close();
        return;
      }
      _ws = ws;
      setState(() => _connected = true);
      if (_activeId != null) ws.add(jsonEncode({'type': 'watch', 'conversationId': _activeId}));
      ws.listen(
        (raw) {
          try {
            if (raw is List<int>) {
              final bytes = raw is Uint8List ? raw : Uint8List.fromList(raw);
              if (bytes.length > 16) {
                final bd = ByteData.sublistView(bytes, 0, 16);
                if (mounted) {
                  setState(() {
                    _screenshotBytes = Uint8List.sublistView(bytes, 16);
                    _screenW = bd.getInt32(0, Endian.little);
                    _screenH = bd.getInt32(4, Endian.little);
                    _screenLeft = bd.getInt32(8, Endian.little);
                    _screenTop = bd.getInt32(12, Endian.little);
                  });
                }
                ws.add('{"type":"screenAck"}');
              }
              return;
            }
            final msg = jsonDecode(raw.toString()) as Map<String, dynamic>;
            if (msg['type'] == 'screenFrame' && msg['base64'] != null) {
              if (mounted) {
                setState(() {
                  _screenshotBytes = base64Decode(msg['base64'].toString());
                  _screenW = int.tryParse(msg['width'].toString()) ?? 1920;
                  _screenH = int.tryParse(msg['height'].toString()) ?? 1080;
                  _screenLeft = int.tryParse(msg['left'].toString()) ?? 0;
                  _screenTop = int.tryParse(msg['top'].toString()) ?? 0;
                });
              }
              ws.add('{"type":"screenAck"}');
            } else if (msg['type'] == 'conversations') {
              final list = (msg['conversations'] as List<dynamic>? ?? [])
                  .map((e) => ConversationItem(
                        id: e['id'].toString(),
                        title: e['title'].toString(),
                        model: (e['model'] ?? '').toString(),
                      ))
                  .toList();
              if (mounted) {
                setState(() => _conversations = list);
              }
            } else if (msg['type'] == 'messages' && msg['conversationId'] == _activeId) {
              final list = (msg['messages'] as List<dynamic>? ?? [])
                  .map((e) => ChatMessage.fromJson(e as Map<String, dynamic>))
                  .toList();
              if (mounted) {
                setState(() {
                  _messages = list;
                  if ((msg['model'] ?? '').toString().isNotEmpty) {
                    _activeChatModel = msg['model'].toString();
                  }
                });
                _scrollToBottom();
              }
            }
          } catch (_) {}
        },
        onDone: () {
          if (mounted) setState(() => _connected = false);
          _reconnectTimer = Timer(const Duration(seconds: 3), _connectWs);
        },
        onError: (_) {
          if (mounted) setState(() => _connected = false);
          _reconnectTimer = Timer(const Duration(seconds: 3), _connectWs);
        },
      );
    }).catchError((_) {
      if (mounted) setState(() => _connected = false);
      _reconnectTimer = Timer(const Duration(seconds: 3), _connectWs);
    });
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _pickAttachment() async {
    try {
      final res = await _pickerChannel.invokeMapMethod<String, dynamic>('pickFile');
      if (res != null && mounted) {
        setState(() {
          _pendingAttachName = res['name']?.toString();
          _pendingAttachB64 = res['base64']?.toString();
        });
      }
    } catch (e) {
      _toast('Attach error: $e');
    }
  }

  Future<void> _sendMessage() async {
    var text = _inputCtrl.text.trim();
    if ((text.isEmpty && _pendingAttachB64 == null) || _sending) return;
    final attachName = _pendingAttachName;
    final attachB64 = _pendingAttachB64;
    _inputCtrl.clear();
    setState(() {
      _sending = true;
      _pendingAttachName = null;
      _pendingAttachB64 = null;
    });
    try {
      if (attachB64 != null && attachName != null) {
        final up = await _api('/api/upload', method: 'POST', body: {
          'filename': attachName,
          'base64': attachB64,
        });
        final pcPath = up['path']?.toString() ?? attachName;
        text = text.isEmpty ? 'Attached file: $pcPath' : '$text\n\nAttached file: $pcPath';
      }
      if (_activeId == null) {
        final res = await _api('/api/conversations/new',
            method: 'POST', body: {'prompt': text, 'model': _selectedModel});
        await _loadConversations(selectId: res['conversationId']?.toString());
      } else {
        await _api('/api/conversations/${Uri.encodeComponent(_activeId!)}/send',
            method: 'POST', body: {'content': text});
      }
    } catch (e) {
      _toast('Send failed: $e');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _newChatDialog() async {
    final ctrl = TextEditingController();
    final prompt = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('New Chat ($_selectedModel)', style: const TextStyle(fontSize: 16)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 3,
          decoration: InputDecoration(
            hintText: 'Ask Antigravity...',
            filled: true,
            fillColor: _bg,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Start')),
        ],
      ),
    );
    if (prompt == null || prompt.isEmpty) return;
    setState(() => _sending = true);
    try {
      final res = await _api('/api/conversations/new',
          method: 'POST', body: {'prompt': prompt, 'model': _selectedModel});
      await _loadConversations(selectId: res['conversationId']?.toString());
    } catch (e) {
      _toast('Failed: $e');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _showChatsSheet() {
    bool refreshing = false;
    bool initialized = false;
    showModalBottomSheet(
      context: context,
      backgroundColor: _card,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          Future<void> refresh() async {
            if (!ctx.mounted) return;
            setSheet(() => refreshing = true);
            try {
              final data = await _api('/api/conversations');
              final list = (data['conversations'] as List<dynamic>? ?? [])
                  .map((e) => ConversationItem(
                        id: e['id'].toString(),
                        title: e['title'].toString(),
                        model: (e['model'] ?? '').toString(),
                      ))
                  .toList();
              if (mounted) setState(() => _conversations = list);
            } catch (_) {}
            if (ctx.mounted) setSheet(() => refreshing = false);
          }

          if (!initialized) {
            initialized = true;
            Future.microtask(refresh);
          }

          return SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 10),
                Container(width: 40, height: 4, decoration: BoxDecoration(color: _border, borderRadius: BorderRadius.circular(4))),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
                  child: Row(
                    children: [
                      const Text('Sessions', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                      const Spacer(),
                      IconButton(
                        onPressed: refreshing ? null : refresh,
                        icon: refreshing
                            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.refresh, size: 20),
                        tooltip: 'Refresh sessions',
                      ),
                      FilledButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _newChatDialog();
                        },
                        icon: const Icon(Icons.add, size: 18),
                        label: const Text('New Chat'),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: _conversations.length,
                    separatorBuilder: (_, _) => const Divider(height: 1, color: _border),
                    itemBuilder: (_, i) {
                      final c = _conversations[i];
                      final selected = c.id == _activeId;
                      return ListTile(
                        leading: Icon(
                          selected ? Icons.chat_bubble : Icons.chat_bubble_outline,
                          color: selected ? _accent : _muted,
                          size: 20,
                        ),
                        title: Text(c.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 14, fontWeight: selected ? FontWeight.w600 : FontWeight.normal)),
                        subtitle: c.model.isNotEmpty
                            ? Text(c.model, style: const TextStyle(fontSize: 11, color: _muted))
                            : null,
                        trailing: selected ? const Icon(Icons.check_circle, color: _accent, size: 18) : null,
                        onTap: () {
                          Navigator.pop(ctx);
                          _openConversation(c.id);
                        },
                      );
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

  void _modelDialog() {
    showModalBottomSheet(
      context: context,
      backgroundColor: _card,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(width: 40, height: 4, decoration: BoxDecoration(color: _border, borderRadius: BorderRadius.circular(4))),
              ),
              const SizedBox(height: 12),
              const Text('Select AI Model', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              if (_activeChatModel.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Active chat: $_activeChatModel', style: const TextStyle(fontSize: 12, color: _muted)),
                ),
              const SizedBox(height: 8),
              ..._models.map((m) => ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(m['label'] ?? m['id']!, style: const TextStyle(fontSize: 14)),
                    subtitle: Text(m['id']!, style: const TextStyle(fontSize: 11, color: _muted)),
                    trailing: _selectedModel == m['id'] ? const Icon(Icons.check_circle, color: _accent) : null,
                    onTap: () {
                      setState(() => _selectedModel = m['id']!);
                      Navigator.pop(ctx);
                      _newChatDialog();
                    },
                  )),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _loadGitStatus() async {
    setState(() => _gitLoading = true);
    try {
      final d = await _api('/api/git/status');
      final files = (d['files'] as List<dynamic>? ?? [])
          .map((e) => GitFileChange(
                file: e['file'].toString(),
                status: e['status'].toString(),
                added: int.tryParse(e['added'].toString()) ?? 0,
                deleted: int.tryParse(e['deleted'].toString()) ?? 0,
              ))
          .toList();
      if (mounted) {
        setState(() {
          if ((d['workspace'] ?? '').toString().isNotEmpty) {
            _workspace = d['workspace'].toString();
          }
          _isGitRepo = d['isRepo'] == true;
          _gitFiles = files;
          _totalAdded = int.tryParse(d['totalAdded'].toString()) ?? 0;
          _totalDeleted = int.tryParse(d['totalDeleted'].toString()) ?? 0;
        });
      }
    } catch (e) {
      _toast('Git error: $e');
    } finally {
      if (mounted) setState(() => _gitLoading = false);
    }
  }

  Future<void> _gitAction(String endpoint, [Map<String, dynamic>? body]) async {
    setState(() => _gitLoading = true);
    try {
      final res = await _api(endpoint, method: 'POST', body: body ?? {});
      if (mounted) setState(() => _gitLog = (res['output'] ?? 'Done').toString());
      await _loadGitStatus();
    } catch (e) {
      _toast('Git failed: $e');
    } finally {
      if (mounted) setState(() => _gitLoading = false);
    }
  }

  Future<void> _commitDialog() async {
    final ctrl = TextEditingController();
    final msg = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Commit Changes'),
        content: TextField(controller: ctrl, autofocus: true, decoration: const InputDecoration(hintText: 'Commit message')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Commit')),
        ],
      ),
    );
    if (msg != null && msg.isNotEmpty) await _gitAction('/api/git/commit', {'message': msg});
  }

  Future<void> _viewDiff(String file) async {
    try {
      final d = await _api('/api/git/diff?file=${Uri.encodeComponent(file)}');
      final diffText = (d['diff'] ?? '').toString();
      if (!mounted) return;
      showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        backgroundColor: _bg,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
        builder: (ctx) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.75,
          builder: (_, sc) => Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    Expanded(child: Text(file, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14))),
                    IconButton(onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close)),
                  ],
                ),
              ),
              const Divider(height: 1, color: _border),
              Expanded(
                child: ListView(
                  controller: sc,
                  padding: const EdgeInsets.all(12),
                  children: diffText.split('\n').map((line) {
                    Color color = _muted;
                    if (line.startsWith('+') && !line.startsWith('+++')) {
                      color = _emerald;
                    } else if (line.startsWith('-') && !line.startsWith('---')) {
                      color = _rose;
                    } else if (line.startsWith('@@')) {
                      color = _accent;
                    }
                    return Text(line, style: TextStyle(fontFamily: 'monospace', fontSize: 12, color: color));
                  }).toList(),
                ),
              ),
            ],
          ),
        ),
      );
    } catch (e) {
      _toast('Diff error: $e');
    }
  }

  Future<void> _snapScreen() async {
    setState(() => _snapping = true);
    try {
      final d = await _api('/api/screenshot?q=60');
      final b64 = (d['base64'] ?? '').toString();
      if (b64.isNotEmpty && mounted) {
        setState(() {
          _screenshotBytes = base64Decode(b64);
          _screenW = int.tryParse(d['width'].toString()) ?? 1920;
          _screenH = int.tryParse(d['height'].toString()) ?? 1080;
          _screenLeft = int.tryParse(d['left'].toString()) ?? 0;
          _screenTop = int.tryParse(d['top'].toString()) ?? 0;
        });
      }
    } catch (e) {
      _toast('Screen snap failed: $e');
    } finally {
      if (mounted) setState(() => _snapping = false);
    }
  }

  void _sendStartScreen() {
    _ws?.add(jsonEncode({
      'type': 'startScreen',
      'fps': _ecoStream ? 10 : 15,
      'quality': _ecoStream ? 26 : 45,
      'maxWidth': _ecoStream ? 854 : 1280,
      'binary': true,
      'ack': true,
    }));
  }

  void _toggleLiveScreen() {
    setState(() => _liveScreen = !_liveScreen);
    if (_liveScreen) {
      _sendStartScreen();
    } else {
      _ws?.add(jsonEncode({'type': 'stopScreen'}));
    }
  }

  void _toggleStreamQuality() {
    setState(() => _ecoStream = !_ecoStream);
    if (_liveScreen) _sendStartScreen();
  }

  void _queueMouseMove(double dx, double dy) {
    _pendingDx += dx;
    _pendingDy += dy;
    _moveFlushTimer ??= Timer(const Duration(milliseconds: 20), () {
      _moveFlushTimer = null;
      if (_pendingDx.abs() >= 1 || _pendingDy.abs() >= 1) {
        _sendRemoteInput('moverel', x: _pendingDx, y: _pendingDy);
      }
      _pendingDx = 0;
      _pendingDy = 0;
    });
  }

  void _cycleScreenMode() {
    setState(() {
      if (_screenMode == 'touch') {
        _screenMode = 'cursor';
      } else if (_screenMode == 'cursor') {
        _screenMode = 'zoom';
      } else {
        _screenMode = 'touch';
      }
    });
  }

  IconData get _screenModeIcon => _screenMode == 'cursor'
      ? Icons.mouse
      : _screenMode == 'zoom'
          ? Icons.zoom_in
          : Icons.touch_app;

  String get _screenModeLabel => _screenMode == 'cursor'
      ? 'Cursor'
      : _screenMode == 'zoom'
          ? 'Zoom'
          : 'Touch';

  void _cursorSettingsDialog() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _card,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.tune, color: _accent, size: 20),
                    const SizedBox(width: 8),
                    const Text('Cursor Settings', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                    const Spacer(),
                    Text('${_cursorSpeed.toStringAsFixed(1)}x',
                        style: const TextStyle(color: _accent, fontWeight: FontWeight.bold)),
                  ],
                ),
                Slider(
                  value: _cursorSpeed,
                  min: 0.5,
                  max: 6.0,
                  divisions: 22,
                  label: '${_cursorSpeed.toStringAsFixed(1)}x',
                  onChanged: (v) {
                    setState(() => _cursorSpeed = v);
                    setSheet(() {});
                  },
                ),
                const SizedBox(height: 6),
                const Text('Precision Nudge', style: TextStyle(fontSize: 12, color: _muted)),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton.filledTonal(
                        onPressed: () => _sendRemoteInput('moverel', x: -15 * _cursorSpeed, y: 0),
                        icon: const Icon(Icons.arrow_back)),
                    const SizedBox(width: 6),
                    Column(
                      children: [
                        IconButton.filledTonal(
                            onPressed: () => _sendRemoteInput('moverel', x: 0, y: -15 * _cursorSpeed),
                            icon: const Icon(Icons.arrow_upward)),
                        const SizedBox(height: 6),
                        IconButton.filledTonal(
                            onPressed: () => _sendRemoteInput('moverel', x: 0, y: 15 * _cursorSpeed),
                            icon: const Icon(Icons.arrow_downward)),
                      ],
                    ),
                    const SizedBox(width: 6),
                    IconButton.filledTonal(
                        onPressed: () => _sendRemoteInput('moverel', x: 15 * _cursorSpeed, y: 0),
                        icon: const Icon(Icons.arrow_forward)),
                    const SizedBox(width: 16),
                    FilledButton.tonal(
                        onPressed: () => _sendRemoteInput('clickcur'), child: const Text('L-Click')),
                    const SizedBox(width: 6),
                    FilledButton.tonal(
                        onPressed: () => _sendRemoteInput('rclickcur'), child: const Text('R-Click')),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _toggleFullScreen() {
    setState(() => _fullScreen = !_fullScreen);
    if (_fullScreen) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  void _sendRemoteInput(String action,
      {double? x, double? y, int? delta, String? text, String? key, List<String>? mods, String? vk}) {
    final payload = <String, dynamic>{'type': 'remoteInput', 'action': action};
    if (x != null) payload['x'] = x;
    if (y != null) payload['y'] = y;
    if (delta != null) payload['delta'] = delta;
    if (text != null) payload['text'] = text;
    if (key != null) payload['key'] = key;
    if (mods != null) payload['mods'] = mods;
    if (vk != null) payload['vk'] = vk;
    if (_ws != null && _connected) {
      _ws!.add(jsonEncode(payload));
    } else {
      _api('/api/remote/input', method: 'POST', body: payload).catchError((_) => <String, dynamic>{});
    }
  }

  Offset? _mapToPcCoords(Offset localPos, Size boxSize) {
    if (_screenW <= 0 || _screenH <= 0 || boxSize.width <= 0 || boxSize.height <= 0) return null;
    final imgAspect = _screenW / _screenH;
    final boxAspect = boxSize.width / boxSize.height;
    double renderW, renderH, offsetX = 0, offsetY = 0;
    if (boxAspect > imgAspect) {
      renderH = boxSize.height;
      renderW = renderH * imgAspect;
      offsetX = (boxSize.width - renderW) / 2;
    } else {
      renderW = boxSize.width;
      renderH = renderW / imgAspect;
      offsetY = (boxSize.height - renderH) / 2;
    }
    final dx = localPos.dx - offsetX;
    final dy = localPos.dy - offsetY;
    if (dx < 0 || dy < 0 || dx > renderW || dy > renderH) return null;
    final pcX = _screenLeft + (dx / renderW) * _screenW;
    final pcY = _screenTop + (dy / renderH) * _screenH;
    return Offset(pcX, pcY);
  }

  void _remoteTextDialog() {
    final txtCtrl = TextEditingController();
    bool ctrl = false, alt = false, shift = false, win = false;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _bg,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          void pressVk(String vk) {
            final mods = <String>[];
            if (ctrl) mods.add('0x11');
            if (shift) mods.add('0x10');
            if (alt) mods.add('0x12');
            if (win) mods.add('0x5B');
            _sendRemoteInput('vk', mods: mods, vk: vk);
            if (ctrl || shift || alt || win) {
              setSheet(() {
                ctrl = false;
                shift = false;
                alt = false;
                win = false;
              });
            }
          }

          Widget kBtn(String label, String vk, {double w = 32, Color? bg}) {
            return Padding(
              padding: const EdgeInsets.all(2),
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () => pressVk(vk),
                child: Container(
                  width: w,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: bg ?? _card,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: _border),
                  ),
                  child: Text(label, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                ),
              ),
            );
          }

          Widget modBtn(String label, bool active, VoidCallback onTap, {double w = 44}) {
            return Padding(
              padding: const EdgeInsets.all(2),
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: onTap,
                child: Container(
                  width: w,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: active ? _accent : _card,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: active ? _accent : _border),
                  ),
                  child: Text(label,
                      style: TextStyle(
                          fontSize: 11, fontWeight: FontWeight.bold, color: active ? _bg : Colors.white)),
                ),
              ),
            );
          }

          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(8, 8, 8, MediaQuery.of(ctx).viewInsets.bottom + 8),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: txtCtrl,
                            decoration: InputDecoration(
                              hintText: 'Type text...',
                              isDense: true,
                              filled: true,
                              fillColor: _card,
                              border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                            ),
                            onSubmitted: (v) {
                              if (v.isNotEmpty) {
                                _sendRemoteInput('text', text: v);
                                txtCtrl.clear();
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: 6),
                        FilledButton(
                          onPressed: () {
                            if (txtCtrl.text.isNotEmpty) {
                              _sendRemoteInput('text', text: txtCtrl.text);
                              txtCtrl.clear();
                            }
                          },
                          child: const Text('Send'),
                        ),
                        IconButton(onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close, size: 20)),
                      ],
                    ),
                    const SizedBox(height: 6),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          kBtn('Esc', '0x1B', w: 38),
                          for (var i = 1; i <= 12; i++) kBtn('F$i', '0x${(0x6F + i).toRadixString(16)}', w: 32),
                          kBtn('PrtSc', '0x2C', w: 42),
                          kBtn('Del', '0x2E', w: 36),
                        ],
                      ),
                    ),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final ch in ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0'])
                            kBtn(ch, '0x${ch.codeUnitAt(0).toRadixString(16)}'),
                          kBtn('-', '0xBD'),
                          kBtn('=', '0xBB'),
                          kBtn('Back', '0x08', w: 46),
                        ],
                      ),
                    ),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          kBtn('Tab', '0x09', w: 38),
                          for (final ch in ['Q', 'W', 'E', 'R', 'T', 'Y', 'U', 'I', 'O', 'P'])
                            kBtn(ch, '0x${ch.codeUnitAt(0).toRadixString(16)}'),
                          kBtn('[', '0xDB'),
                          kBtn(']', '0xDD'),
                        ],
                      ),
                    ),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final ch in ['A', 'S', 'D', 'F', 'G', 'H', 'J', 'K', 'L'])
                            kBtn(ch, '0x${ch.codeUnitAt(0).toRadixString(16)}'),
                          kBtn(';', '0xBA'),
                          kBtn("'", '0xDE'),
                          kBtn('Enter', '0x0D', w: 52, bg: _accent.withValues(alpha: 0.2)),
                        ],
                      ),
                    ),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          modBtn('Shift', shift, () => setSheet(() => shift = !shift), w: 48),
                          for (final ch in ['Z', 'X', 'C', 'V', 'B', 'N', 'M'])
                            kBtn(ch, '0x${ch.codeUnitAt(0).toRadixString(16)}'),
                          kBtn(',', '0xBC'),
                          kBtn('.', '0xBE'),
                          kBtn('/', '0xBF'),
                        ],
                      ),
                    ),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          modBtn('Ctrl', ctrl, () => setSheet(() => ctrl = !ctrl)),
                          modBtn('Win', win, () => setSheet(() => win = !win)),
                          modBtn('Alt', alt, () => setSheet(() => alt = !alt)),
                          kBtn('Space', '0x20', w: 96),
                          kBtn('←', '0x25'),
                          kBtn('↑', '0x26'),
                          kBtn('↓', '0x28'),
                          kBtn('→', '0x27'),
                          kBtn('WinKey', '0x5B', w: 54),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _runExec([String? overrideCmd]) async {
    final cmd = (overrideCmd ?? _cmdCtrl.text).trim();
    if (cmd.isEmpty) return;
    if (overrideCmd != null) _cmdCtrl.text = cmd;
    setState(() => _termOut = 'Running...');
    try {
      final res = await _api('/api/exec', method: 'POST', body: {'command': cmd});
      if (mounted) setState(() => _termOut = (res['output'] ?? '(no output)').toString());
    } catch (e) {
      if (mounted) setState(() => _termOut = 'Error: $e');
    }
  }

  Future<void> _workspaceDialog() async {
    List<String> repos = [];
    try {
      final d = await _api('/api/workspace');
      if ((d['workspace'] ?? '').toString().isNotEmpty) {
        _workspace = d['workspace'].toString();
      }
      repos = (d['repos'] as List<dynamic>? ?? []).map((e) => e.toString()).toList();
    } catch (_) {}
    if (!mounted) return;
    final ctrl = TextEditingController(text: _workspace);
    final dir = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('PC Workspace Folder'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (repos.isNotEmpty) ...[
                const Text('Detected Git Repos', style: TextStyle(fontSize: 12, color: _muted)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: repos
                      .map((r) => ActionChip(
                            label: Text(r.split(RegExp(r'[/\\]')).last, style: const TextStyle(fontSize: 12)),
                            onPressed: () => Navigator.pop(ctx, r),
                          ))
                      .toList(),
                ),
                const SizedBox(height: 12),
              ],
              TextField(controller: ctrl, decoration: const InputDecoration(hintText: r'C:\path\to\repo')),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('Set')),
        ],
      ),
    );
    if (dir != null && dir.isNotEmpty) {
      try {
        final d = await _api('/api/workspace', method: 'POST', body: {'workspace': dir});
        if (mounted) setState(() => _workspace = (d['workspace'] ?? dir).toString());
        await _loadGitStatus();
      } catch (e) {
        _toast('Workspace error: $e');
      }
    }
  }

  void _settingsDialog() {
    final hostCtrl = TextEditingController(text: _host);
    final portCtrl = TextEditingController(text: _port.toString());
    final tokenCtrl = TextEditingController(text: _token);
    bool hideToken = true;
    bool scanning = false;
    bool connecting = false;
    String? sheetMsg;
    Color sheetMsgColor = _rose;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _card,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                        width: 40, height: 4, decoration: BoxDecoration(color: _border, borderRadius: BorderRadius.circular(4))),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: (_connected ? _emerald : _rose).withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(_connected ? Icons.wifi : Icons.wifi_off,
                            color: _connected ? _emerald : _rose, size: 22),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(_connected ? 'Connected to $_pcName' : 'PC Connection',
                                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                            Text(
                              _connected
                                  ? '$_host:$_port${_pingMs != null ? '  •  ${_pingMs}ms' : ''}'
                                  : 'Scan Wi-Fi or paste bridge URL / token',
                              style: const TextStyle(fontSize: 12, color: _muted),
                            ),
                          ],
                        ),
                      ),
                      if (_connected)
                        TextButton(
                          onPressed: () {
                            _ws?.close();
                            setState(() {
                              _connected = false;
                              _pingMs = null;
                            });
                            setSheet(() {});
                          },
                          child: const Text('Disconnect', style: TextStyle(color: _rose)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: scanning
                              ? null
                              : () async {
                                  setSheet(() {
                                    scanning = true;
                                    sheetMsg = null;
                                  });
                                  final list = await _discoverLanPc();
                                  if (list.length == 1) {
                                    hostCtrl.text = _host;
                                    portCtrl.text = _port.toString();
                                    tokenCtrl.text = _token;
                                    sheetMsg = tokenCtrl.text.trim().isEmpty
                                        ? 'Found $_pcName. Tap "Pair with PC" below.'
                                        : 'Found $_pcName.';
                                    sheetMsgColor = _accent;
                                  } else if (list.length > 1) {
                                    sheetMsg = 'Found ${list.length} PCs — select your PC below.';
                                    sheetMsgColor = _accent;
                                  } else {
                                    sheetMsg = 'No PC found on Wi-Fi.';
                                    sheetMsgColor = _rose;
                                  }
                                  setSheet(() => scanning = false);
                                },
                          icon: scanning
                              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.radar, size: 18),
                          label: Text(scanning ? 'Scanning...' : 'Scan Wi-Fi'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: () async {
                            final clip = await Clipboard.getData('text/plain');
                            final raw = (clip?.text ?? '').trim();
                            final uri = Uri.tryParse(raw);
                            if (uri != null && uri.host.isNotEmpty) {
                              hostCtrl.text = uri.host;
                              if (uri.hasPort) portCtrl.text = uri.port.toString();
                              final tok = uri.queryParameters['token'];
                              if (tok != null && tok.isNotEmpty) tokenCtrl.text = tok;
                              setSheet(() {
                                sheetMsg = 'URL imported.';
                                sheetMsgColor = _emerald;
                              });
                            } else if (RegExp(r'^[0-9a-fA-F]{8,}$').hasMatch(raw)) {
                              tokenCtrl.text = raw;
                              setSheet(() {
                                sheetMsg = 'Token pasted.';
                                sheetMsgColor = _emerald;
                              });
                            } else {
                              setSheet(() {
                                sheetMsg = 'Clipboard does not contain a bridge URL or token.';
                                sheetMsgColor = _rose;
                              });
                            }
                          },
                          icon: const Icon(Icons.content_paste_go, size: 18),
                          label: const Text('Paste URL'),
                        ),
                      ),
                    ],
                  ),
                  if (_discoveredPcs.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      _discoveredPcs.length > 1
                          ? 'Discovered PCs (${_discoveredPcs.length}) — Select yours'
                          : 'Discovered PCs',
                      style: const TextStyle(fontSize: 12, color: _muted),
                    ),
                    const SizedBox(height: 6),
                    ..._discoveredPcs.map((pc) {
                      final pcIp = pc['ip'].toString();
                      final pcPort = (pc['port'] ?? 7890).toString();
                      final key = '$pcIp:$pcPort';
                      final paired = _tokensByHost.containsKey(key) || (pc['token'] ?? '').toString().isNotEmpty;
                      final selected = pcIp == hostCtrl.text && pcPort == portCtrl.text;
                      return Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        decoration: BoxDecoration(
                          color: _bg,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: selected ? _accent : _border),
                        ),
                        child: ListTile(
                          dense: true,
                          leading: Icon(Icons.computer, color: selected ? _accent : _muted, size: 20),
                          title: Text((pc['name'] ?? 'PC').toString(),
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                          subtitle: Text('$pcIp:$pcPort${paired ? '  •  Paired' : ''}',
                              style: TextStyle(fontSize: 11, color: paired ? _emerald : _muted)),
                          trailing: Icon(selected ? Icons.check_circle : Icons.arrow_forward_ios,
                              size: selected ? 18 : 14, color: selected ? _accent : _muted),
                          onTap: () {
                            hostCtrl.text = pcIp;
                            portCtrl.text = pcPort;
                            final tok = (pc['token'] ?? '').toString();
                            tokenCtrl.text = tok.isNotEmpty ? tok : (_tokensByHost[key] ?? '');
                            setState(() => _pcName = (pc['name'] ?? 'PC').toString());
                            setSheet(() => sheetMsg = null);
                          },
                        ),
                      );
                    }),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: TextField(
                          controller: hostCtrl,
                          decoration: InputDecoration(
                            labelText: 'PC LAN IP',
                            filled: true,
                            fillColor: _bg,
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 1,
                        child: TextField(
                          controller: portCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: 'Port',
                            filled: true,
                            fillColor: _bg,
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: tokenCtrl,
                    obscureText: hideToken,
                    onChanged: (_) => setSheet(() {}),
                    decoration: InputDecoration(
                      labelText: 'Pairing Token',
                      hintText: 'From pc-bridge/.bridge-token or QR URL',
                      filled: true,
                      fillColor: _bg,
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.content_paste, size: 18),
                            tooltip: 'Paste token',
                            onPressed: () async {
                              final clip = await Clipboard.getData('text/plain');
                              final raw = (clip?.text ?? '').trim();
                              if (raw.isNotEmpty) {
                                final uri = Uri.tryParse(raw);
                                tokenCtrl.text = (uri != null && (uri.queryParameters['token'] ?? '').isNotEmpty)
                                    ? uri.queryParameters['token']!
                                    : raw;
                                setSheet(() => sheetMsg = null);
                              }
                            },
                          ),
                          IconButton(
                            icon: Icon(hideToken ? Icons.visibility : Icons.visibility_off, size: 18),
                            onPressed: () => setSheet(() => hideToken = !hideToken),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (sheetMsg != null) ...[
                    const SizedBox(height: 10),
                    Text(sheetMsg!, style: TextStyle(fontSize: 12, color: sheetMsgColor)),
                  ],
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    height: 46,
                    child: FilledButton(
                      onPressed: connecting
                          ? null
                          : () async {
                              final h = hostCtrl.text.trim();
                              final p = int.tryParse(portCtrl.text.trim()) ?? 7890;
                              var t = tokenCtrl.text.trim();
                              if (h.isEmpty) {
                                setSheet(() {
                                  sheetMsg = 'Enter PC LAN IP.';
                                  sheetMsgColor = _rose;
                                });
                                return;
                              }
                              setSheet(() {
                                connecting = true;
                                sheetMsg = t.isEmpty ? 'Click "Yes" on your PC screen to approve pairing...' : null;
                                sheetMsgColor = _accent;
                              });
                              setState(() {
                                _host = h;
                                _port = p;
                                _token = t;
                              });
                              try {
                                if (t.isEmpty) {
                                  final pr = await _api('/api/pair',
                                      method: 'POST', body: {'device': 'Android'}, timeout: const Duration(seconds: 35));
                                  t = (pr['token'] ?? '').toString();
                                  if (t.isEmpty) throw Exception('Pairing declined');
                                  tokenCtrl.text = t;
                                  setState(() => _token = t);
                                }
                                await _api('/api/workspace');
                                await _saveConfig();
                                if (ctx.mounted) Navigator.pop(ctx);
                                await _measurePing();
                                await _loadModels();
                                await _loadConversations();
                                await _loadWorkspace();
                                _connectWs();
                              } catch (e) {
                                setSheet(() {
                                  connecting = false;
                                  sheetMsg = 'Connect failed: $e';
                                  sheetMsgColor = _rose;
                                });
                              }
                            },
                      child: connecting
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
                            )
                          : Text(tokenCtrl.text.trim().isEmpty ? 'Pair with PC' : 'Save & Connect',
                              style: const TextStyle(fontWeight: FontWeight.bold)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  String get _currentTitle {
    if (_tabIndex == 1) return 'Git Changes';
    if (_tabIndex == 2) return 'PC Screen';
    if (_tabIndex == 3) return 'PC Tools';
    final match = _conversations.where((c) => c.id == _activeId);
    if (match.isNotEmpty) return match.first.title;
    return _discovering ? 'Finding $_pcName...' : 'Antigravity';
  }

  @override
  Widget build(BuildContext context) {
    final isFullScreen = _fullScreen && _tabIndex == 2;
    return Scaffold(
      appBar: isFullScreen
          ? null
          : AppBar(
        backgroundColor: _bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleSpacing: 12,
        title: GestureDetector(
          onTap: _tabIndex == 0 ? _showChatsSheet : null,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: _card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _border),
            ),
            child: Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _connected ? _emerald : _rose,
                    boxShadow: [BoxShadow(color: (_connected ? _emerald : _rose).withValues(alpha: 0.6), blurRadius: 6)],
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(_currentTitle, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                ),
                if (_tabIndex == 0) const Icon(Icons.keyboard_arrow_down, size: 18, color: _muted),
              ],
            ),
          ),
        ),
        actions: [
          GestureDetector(
            onTap: _modelDialog,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: [_accent.withValues(alpha: 0.16), _indigo.withValues(alpha: 0.16)]),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: _accent.withValues(alpha: 0.4)),
              ),
              child: Text(
                _activeChatModel.isNotEmpty ? _activeChatModel : _selectedModel,
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: _accent),
              ),
            ),
          ),
          IconButton(onPressed: _settingsDialog, icon: const Icon(Icons.wifi_find, size: 20)),
        ],
      ),
      body: IndexedStack(
        index: _tabIndex,
        children: [
          _buildChatTab(),
          _buildGitTab(),
          _buildScreenTab(),
          _buildToolsTab(),
        ],
      ),
      bottomNavigationBar: isFullScreen
          ? null
          : Container(
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: _border))),
        child: NavigationBar(
          height: 64,
          backgroundColor: _card,
          indicatorColor: _accent.withValues(alpha: 0.18),
          selectedIndex: _tabIndex,
          onDestinationSelected: (i) {
            setState(() => _tabIndex = i);
            if (i == 1) _loadGitStatus();
            if (i == 2 && _screenshotBytes == null) _snapScreen();
          },
          destinations: [
            const NavigationDestination(icon: Icon(Icons.forum_outlined), selectedIcon: Icon(Icons.forum, color: _accent), label: 'Chat'),
            NavigationDestination(
              icon: Badge(
                isLabelVisible: _gitFiles.isNotEmpty,
                label: Text('${_gitFiles.length}'),
                child: const Icon(Icons.difference_outlined),
              ),
              selectedIcon: const Icon(Icons.difference, color: _accent),
              label: 'Git',
            ),
            const NavigationDestination(icon: Icon(Icons.screenshot_monitor_outlined), selectedIcon: Icon(Icons.screenshot_monitor, color: _accent), label: 'Screen'),
            const NavigationDestination(icon: Icon(Icons.tune_outlined), selectedIcon: Icon(Icons.tune, color: _accent), label: 'Tools'),
          ],
        ),
      ),
    );
  }

  Widget _buildChatTab() {
    return Column(
      children: [
        Expanded(
          child: _messages.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.auto_awesome, size: 40, color: _accent.withValues(alpha: 0.7)),
                      const SizedBox(height: 10),
                      const Text('Antigravity CLI Bridge', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 4),
                      Text(
                        _connected
                            ? 'Connected to $_pcName ($_host)'
                            : _host.isEmpty
                                ? 'Tap Wi-Fi icon to pair with PC'
                                : 'Disconnected from $_pcName ($_host)',
                        style: const TextStyle(fontSize: 12, color: _muted),
                      ),
                    ],
                  ),
                )
              : ListView.builder(
                  controller: _scrollCtrl,
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  itemCount: _messages.length,
                  itemBuilder: (_, i) {
                    final m = _messages[i];
                    final isUser = m.role == 'user';
                    return Align(
                      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.86),
                        decoration: BoxDecoration(
                          gradient: isUser
                              ? const LinearGradient(colors: [Color(0xFF0284C7), Color(0xFF4F46E5)])
                              : null,
                          color: isUser ? null : _card,
                          borderRadius: BorderRadius.only(
                            topLeft: const Radius.circular(16),
                            topRight: const Radius.circular(16),
                            bottomLeft: Radius.circular(isUser ? 16 : 4),
                            bottomRight: Radius.circular(isUser ? 4 : 16),
                          ),
                          border: isUser ? null : Border.all(color: _border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (!isUser)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 6),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    const Text('Antigravity', style: TextStyle(fontSize: 11, color: _muted, fontWeight: FontWeight.w600)),
                                    InkWell(
                                      onTap: () {
                                        Clipboard.setData(ClipboardData(text: m.text));
                                        _toast('Copied');
                                      },
                                      child: const Icon(Icons.copy, size: 14, color: _muted),
                                    ),
                                  ],
                                ),
                              ),
                            isUser
                                ? SelectableText(m.text, style: const TextStyle(fontSize: 14, height: 1.45))
                                : _MarkdownMessage(text: m.text),
                            if (m.toolOutputs.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: Theme(
                                  data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                                  child: ExpansionTile(
                                    tilePadding: EdgeInsets.zero,
                                    dense: true,
                                    title: Text('View Output (${m.toolOutputs.length})',
                                        style: const TextStyle(fontSize: 11, color: _accent, fontWeight: FontWeight.w600)),
                                    children: [
                                      Container(
                                        width: double.infinity,
                                        padding: const EdgeInsets.all(10),
                                        decoration: BoxDecoration(
                                          color: _bg,
                                          borderRadius: BorderRadius.circular(8),
                                          border: Border.all(color: _border),
                                        ),
                                        child: SelectableText(
                                          m.toolOutputs.join('\n---\n'),
                                          style: const TextStyle(fontFamily: 'monospace', fontSize: 11, color: _muted),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            if (m.tools.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    ...m.tools.map((t) => Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: _bg,
                                            borderRadius: BorderRadius.circular(6),
                                            border: Border.all(color: _border),
                                          ),
                                          child: Text(t, style: const TextStyle(fontSize: 10, color: _accent)),
                                        )),
                                    if (m.tools.any((t) => t == 'edit_file' || t == 'write_file'))
                                      InkWell(
                                        onTap: () {
                                          setState(() => _tabIndex = 1);
                                          _loadGitStatus();
                                        },
                                        borderRadius: BorderRadius.circular(8),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                          decoration: BoxDecoration(
                                            color: _accent.withValues(alpha: 0.16),
                                            borderRadius: BorderRadius.circular(8),
                                            border: Border.all(color: _accent.withValues(alpha: 0.5)),
                                          ),
                                          child: const Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(Icons.rate_review_outlined, size: 12, color: _accent),
                                              SizedBox(width: 4),
                                              Text('Review', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: _accent)),
                                            ],
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          decoration: const BoxDecoration(color: _bg, border: Border(top: BorderSide(color: _border))),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_pendingAttachName != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Chip(
                    avatar: const Icon(Icons.attach_file, size: 16, color: _accent),
                    label: Text(_pendingAttachName!, style: const TextStyle(fontSize: 12)),
                    deleteIcon: const Icon(Icons.close, size: 16),
                    onDeleted: () => setState(() {
                      _pendingAttachName = null;
                      _pendingAttachB64 = null;
                    }),
                  ),
                ),
              Row(
                children: [
                  Container(
                    decoration: BoxDecoration(
                      color: _card,
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(color: _border),
                    ),
                    child: IconButton(
                      onPressed: _sending ? null : _pickAttachment,
                      icon: const Icon(Icons.attach_file, color: _accent, size: 20),
                      tooltip: 'Attach file or image',
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: TextField(
                      controller: _inputCtrl,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _sendMessage(),
                      decoration: InputDecoration(
                        hintText: 'Message Antigravity...',
                        hintStyle: const TextStyle(color: _muted, fontSize: 14),
                        filled: true,
                        fillColor: _card,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: const BorderSide(color: _border),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: const BorderSide(color: _border),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(colors: [_accent, _indigo]),
                      borderRadius: BorderRadius.circular(22),
                    ),
                    child: IconButton(
                      onPressed: _sending ? null : _sendMessage,
                      color: const Color(0xFF090D16),
                      icon: _sending
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.arrow_upward_rounded),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildGitTab() {
    return Column(
      children: [
        Container(
          margin: const EdgeInsets.all(12),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: _card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: _border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.folder_outlined, size: 16, color: _accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(_workspace.isEmpty ? 'Workspace' : _workspace,
                        overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: _muted)),
                  ),
                  TextButton(onPressed: _workspaceDialog, child: const Text('Change')),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  _statPill('${_gitFiles.length} Files', _accent),
                  const SizedBox(width: 8),
                  _statPill('+$_totalAdded', _emerald),
                  const SizedBox(width: 8),
                  _statPill('-$_totalDeleted', _rose),
                  const Spacer(),
                  if (_gitLoading) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                ],
              ),
              const SizedBox(height: 12),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    FilledButton.tonalIcon(onPressed: _loadGitStatus, icon: const Icon(Icons.refresh, size: 16), label: const Text('Refresh')),
                    const SizedBox(width: 8),
                    FilledButton.tonalIcon(onPressed: () => _gitAction('/api/git/pull'), icon: const Icon(Icons.download, size: 16), label: const Text('Pull')),
                    const SizedBox(width: 8),
                    FilledButton.tonalIcon(onPressed: _commitDialog, icon: const Icon(Icons.check, size: 16), label: const Text('Commit')),
                    const SizedBox(width: 8),
                    FilledButton.icon(onPressed: () => _gitAction('/api/git/push'), icon: const Icon(Icons.upload, size: 16), label: const Text('Push')),
                    if (_gitFiles.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: () => _gitAction('/api/git/discard', {}),
                        icon: const Icon(Icons.delete_sweep, size: 16, color: _rose),
                        label: const Text('Remove All', style: TextStyle(color: _rose)),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        if (_gitLog.isNotEmpty)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.symmetric(horizontal: 12),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: _card, borderRadius: BorderRadius.circular(10), border: Border.all(color: _border)),
            child: Text(_gitLog, style: const TextStyle(fontSize: 12, fontFamily: 'monospace', color: _muted)),
          ),
        Expanded(
          child: !_isGitRepo
              ? const Center(child: Text('Selected folder is not a Git repository.', style: TextStyle(color: _muted)))
              : _gitFiles.isEmpty
                  ? const Center(child: Text('Working tree clean.', style: TextStyle(color: _muted)))
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      itemCount: _gitFiles.length,
                      itemBuilder: (_, i) {
                        final f = _gitFiles[i];
                        return Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          decoration: BoxDecoration(
                            color: _card,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: _border),
                          ),
                          child: ListTile(
                            onTap: () => _viewDiff(f.file),
                            leading: Container(
                              width: 30,
                              height: 30,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: _accent.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(f.status, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: _accent)),
                            ),
                            title: Text(f.file, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
                            subtitle: Text('+${f.added}  -${f.deleted}', style: const TextStyle(fontSize: 12, color: _muted)),
                            trailing: IconButton(
                              icon: const Icon(Icons.delete_outline, color: _rose),
                              onPressed: () => _gitAction('/api/git/discard', {'file': f.file}),
                            ),
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }

  Widget _statPill(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(text,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: color,
            fontFeatures: const [FontFeature.tabularFigures()],
          )),
    );
  }

  Widget _buildScreenCanvas() {
    if (_screenshotBytes == null) {
      return Center(
        child: Text(
          _liveScreen ? 'Streaming...' : 'Tap "Live" or "Snap" to control PC.',
          style: const TextStyle(color: _muted),
        ),
      );
    }
    if (_screenMode == 'touch') {
      return LayoutBuilder(
        builder: (ctx, constraints) {
          final size = Size(constraints.maxWidth, constraints.maxHeight);
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) {
              final p = _mapToPcCoords(d.localPosition, size);
              if (p != null) _sendRemoteInput('click', x: p.dx, y: p.dy);
            },
            onDoubleTapDown: (d) {
              final p = _mapToPcCoords(d.localPosition, size);
              if (p != null) _sendRemoteInput('dblclick', x: p.dx, y: p.dy);
            },
            onLongPressStart: (d) {
              final p = _mapToPcCoords(d.localPosition, size);
              if (p != null) _sendRemoteInput('rclick', x: p.dx, y: p.dy);
            },
            onVerticalDragUpdate: (d) {
              if (d.delta.dy.abs() > 2) {
                _sendRemoteInput('scroll', delta: (d.delta.dy * -12).round());
              }
            },
            child: Image.memory(
              _screenshotBytes!,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              width: size.width,
              height: size.height,
            ),
          );
        },
      );
    }
    if (_screenMode == 'cursor') {
      return LayoutBuilder(
        builder: (ctx, constraints) {
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanUpdate: (d) {
              _queueMouseMove(d.delta.dx * _cursorSpeed, d.delta.dy * _cursorSpeed);
            },
            onTap: () => _sendRemoteInput('clickcur'),
            onDoubleTap: () {
              _sendRemoteInput('clickcur');
              Future.delayed(const Duration(milliseconds: 60), () => _sendRemoteInput('clickcur'));
            },
            onLongPress: () => _sendRemoteInput('rclickcur'),
            child: Image.memory(
              _screenshotBytes!,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              width: constraints.maxWidth,
              height: constraints.maxHeight,
            ),
          );
        },
      );
    }
    return InteractiveViewer(
      minScale: 0.5,
      maxScale: 5.0,
      child: Center(
        child: Image.memory(_screenshotBytes!, fit: BoxFit.contain, gaplessPlayback: true),
      ),
    );
  }

  Widget _miniFsBtn(IconData icon, Color color, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Icon(icon, color: color, size: 16),
      ),
    );
  }

  Widget _buildScreenTab() {
    if (_fullScreen) {
      return Stack(
        children: [
          Positioned.fill(
            child: Container(color: Colors.black, child: _buildScreenCanvas()),
          ),
          Positioned(
            top: 8,
            right: 8,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: _border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_fsBarExpanded) ...[
                    _miniFsBtn(_liveScreen ? Icons.pause : Icons.play_arrow,
                        _liveScreen ? _emerald : _accent, _toggleLiveScreen),
                    _miniFsBtn(_screenModeIcon, Colors.white, _cycleScreenMode),
                    _miniFsBtn(_ecoStream ? Icons.speed : Icons.hd, _ecoStream ? _emerald : _accent,
                        _toggleStreamQuality),
                    if (_screenMode == 'cursor')
                      _miniFsBtn(Icons.settings, Colors.white, _cursorSettingsDialog),
                    _miniFsBtn(Icons.keyboard, Colors.white, _remoteTextDialog),
                    _miniFsBtn(Icons.fullscreen_exit, Colors.white, _toggleFullScreen),
                  ],
                  _miniFsBtn(
                    _fsBarExpanded ? Icons.chevron_right : Icons.tune,
                    _accent,
                    () => setState(() => _fsBarExpanded = !_fsBarExpanded),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                FilledButton.icon(
                  onPressed: _toggleLiveScreen,
                  style: FilledButton.styleFrom(
                    backgroundColor: _liveScreen ? _emerald : _accent,
                    foregroundColor: const Color(0xFF090D16),
                  ),
                  icon: Icon(_liveScreen ? Icons.pause : Icons.play_arrow, size: 18),
                  label: Text(_liveScreen ? 'Live ON' : 'Live'),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: _snapping ? null : _snapScreen,
                  icon: const Icon(Icons.camera_alt_outlined, size: 18),
                  label: const Text('Snap'),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: _cycleScreenMode,
                  icon: Icon(_screenModeIcon, size: 18),
                  label: Text(_screenModeLabel),
                ),
                if (_screenMode == 'cursor') ...[
                  const SizedBox(width: 6),
                  IconButton.filledTonal(
                    onPressed: _cursorSettingsDialog,
                    icon: const Icon(Icons.settings, size: 18),
                    tooltip: 'Cursor Settings',
                  ),
                ],
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: _toggleStreamQuality,
                  icon: Icon(_ecoStream ? Icons.speed : Icons.hd, size: 18),
                  label: Text(_ecoStream ? 'Eco' : 'HD'),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: _remoteTextDialog,
                  icon: const Icon(Icons.keyboard, size: 18),
                  label: const Text('Type'),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: _toggleFullScreen,
                  icon: const Icon(Icons.fullscreen, size: 18),
                  label: const Text('Full'),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: _card,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: _border),
            ),
            clipBehavior: Clip.antiAlias,
            child: _buildScreenCanvas(),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final k in const [
                  ['Enter', '{ENTER}'],
                  ['Back', '{BACKSPACE}'],
                  ['Esc', '{ESC}'],
                  ['Tab', '{TAB}'],
                  ['Ctrl+C', '^c'],
                  ['Ctrl+V', '^v'],
                  ['Alt+Tab', '%{TAB}'],
                  ['Win+D', '^{ESC}'],
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ActionChip(
                      label: Text(k[0], style: const TextStyle(fontSize: 11)),
                      onPressed: () => _sendRemoteInput('key', key: k[1]),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildToolsTab() {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: _card, borderRadius: BorderRadius.circular(16), border: Border.all(color: _border)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.terminal, size: 18, color: _accent),
                  SizedBox(width: 8),
                  Text('PC Terminal', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                children: ['git status', 'node -v', 'dir']
                    .map((cmd) => ActionChip(
                          label: Text(cmd, style: const TextStyle(fontSize: 11)),
                          onPressed: () => _runExec(cmd),
                        ))
                    .toList(),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _cmdCtrl,
                      decoration: InputDecoration(
                        hintText: 'Run command...',
                        filled: true,
                        fillColor: _bg,
                        isDense: true,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                      ),
                      onSubmitted: (_) => _runExec(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: () => _runExec(), child: const Text('Run')),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: _bg, borderRadius: BorderRadius.circular(10), border: Border.all(color: _border)),
                child: SelectableText(_termOut, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: _card, borderRadius: BorderRadius.circular(16), border: Border.all(color: _border)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.content_paste, size: 18, color: _indigo),
                  SizedBox(width: 8),
                  Text('PC Clipboard Sync', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _clipCtrl,
                maxLines: 3,
                decoration: InputDecoration(
                  hintText: 'Clipboard text...',
                  filled: true,
                  fillColor: _bg,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  FilledButton.tonal(
                    onPressed: () async {
                      try {
                        final d = await _api('/api/clipboard');
                        _clipCtrl.text = (d['text'] ?? '').toString();
                      } catch (e) {
                        _toast('Clipboard error: $e');
                      }
                    },
                    child: const Text('Get PC Clipboard'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () async {
                      try {
                        await _api('/api/clipboard', method: 'POST', body: {'text': _clipCtrl.text});
                        _toast('Copied to PC clipboard');
                      } catch (e) {
                        _toast('Clipboard error: $e');
                      }
                    },
                    child: const Text('Send to PC'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _MarkdownMessage extends StatelessWidget {
  final String text;
  const _MarkdownMessage({required this.text});

  static const _bg = Color(0xFF090D16);
  static const _border = Color(0xFF1F2937);
  static const _accent = Color(0xFF38BDF8);
  static const _muted = Color(0xFF94A3B8);

  @override
  Widget build(BuildContext context) {
    final blocks = <Widget>[];
    final lines = text.split('\n');
    var i = 0;

    while (i < lines.length) {
      final line = lines[i];

      // Fenced code block
      if (line.trimLeft().startsWith('```')) {
        final lang = line.trimLeft().substring(3).trim();
        final codeLines = <String>[];
        i++;
        while (i < lines.length && !lines[i].trimLeft().startsWith('```')) {
          codeLines.add(lines[i]);
          i++;
        }
        i++; // skip closing ```
        final code = codeLines.join('\n');
        blocks.add(Container(
          width: double.infinity,
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: _bg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: _border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(lang.isEmpty ? 'code' : lang, style: const TextStyle(fontSize: 10, color: _muted)),
                  const Spacer(),
                  InkWell(
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: code));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Copied code'), duration: Duration(seconds: 1)),
                      );
                    },
                    child: const Icon(Icons.copy, size: 14, color: _muted),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SelectableText(
                  code,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12, height: 1.4, color: Color(0xFFE2E8F0)),
                ),
              ),
            ],
          ),
        ));
        continue;
      }

      // Headings
      final hMatch = RegExp(r'^(#{1,3})\s+(.*)$').firstMatch(line);
      if (hMatch != null) {
        final level = hMatch.group(1)!.length;
        blocks.add(Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 4),
          child: _buildRichLine(
            hMatch.group(2)!,
            baseStyle: TextStyle(
              fontSize: level == 1 ? 17 : level == 2 ? 15.5 : 14.5,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
        ));
        i++;
        continue;
      }

      // Bullet list
      final bMatch = RegExp(r'^(\s*)[-*]\s+(.*)$').firstMatch(line);
      if (bMatch != null) {
        final indent = (bMatch.group(1)!.length ~/ 2) * 10.0;
        blocks.add(Padding(
          padding: EdgeInsets.only(left: 4 + indent, top: 2, bottom: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('•  ', style: TextStyle(color: _accent, fontWeight: FontWeight.bold, fontSize: 14)),
              Expanded(child: _buildRichLine(bMatch.group(2)!)),
            ],
          ),
        ));
        i++;
        continue;
      }

      // Numbered list
      final nMatch = RegExp(r'^(\s*)(\d+\.)\s+(.*)$').firstMatch(line);
      if (nMatch != null) {
        final indent = (nMatch.group(1)!.length ~/ 2) * 10.0;
        blocks.add(Padding(
          padding: EdgeInsets.only(left: 4 + indent, top: 2, bottom: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${nMatch.group(2)} ', style: const TextStyle(color: _accent, fontWeight: FontWeight.w600, fontSize: 13.5)),
              Expanded(child: _buildRichLine(nMatch.group(3)!)),
            ],
          ),
        ));
        i++;
        continue;
      }

      if (line.trim().isEmpty) {
        blocks.add(const SizedBox(height: 6));
      } else {
        blocks.add(Padding(
          padding: const EdgeInsets.symmetric(vertical: 1.5),
          child: _buildRichLine(line),
        ));
      }
      i++;
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: blocks);
  }

  Widget _buildRichLine(String line, {TextStyle? baseStyle}) {
    final style = baseStyle ?? const TextStyle(fontSize: 14, height: 1.45, color: Color(0xFFE2E8F0));
    final spans = <InlineSpan>[];
    final tokenRe = RegExp(r'(\*\*[^*]+\*\*|`[^`]+`|\[[^\]]+\]\([^)]+\))');
    var last = 0;

    for (final m in tokenRe.allMatches(line)) {
      if (m.start > last) {
        spans.add(TextSpan(text: line.substring(last, m.start), style: style));
      }
      final tok = m.group(0)!;
      if (tok.startsWith('**')) {
        spans.add(TextSpan(
          text: tok.substring(2, tok.length - 2),
          style: style.copyWith(fontWeight: FontWeight.bold, color: Colors.white),
        ));
      } else if (tok.startsWith('`')) {
        spans.add(TextSpan(
          text: ' ${tok.substring(1, tok.length - 1)} ',
          style: style.copyWith(
            fontFamily: 'monospace',
            fontSize: 12.5,
            color: _accent,
            backgroundColor: _bg,
          ),
        ));
      } else if (tok.startsWith('[')) {
        final lm = RegExp(r'^\[([^\]]+)\]\(([^)]+)\)$').firstMatch(tok);
        final label = lm?.group(1) ?? tok;
        spans.add(TextSpan(
          text: label,
          style: style.copyWith(color: _accent, fontWeight: FontWeight.w600),
        ));
      }
      last = m.end;
    }
    if (last < line.length) {
      spans.add(TextSpan(text: line.substring(last), style: style));
    }

    return SelectableText.rich(TextSpan(children: spans));
  }
}
