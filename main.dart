import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

void main() => runApp(const App());

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'AE-ROUTER',
        themeMode: ThemeMode.system,
        theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.teal),
        darkTheme: ThemeData(
            useMaterial3: true,
            colorSchemeSeed: Colors.teal,
            brightness: Brightness.dark),
        builder: (c, w) =>
            Directionality(textDirection: TextDirection.rtl, child: w!),
        home: const WebRouterPage(ip: '192.168.100.1'),
      );
}

class Device {
  final String name, ip, mac, type;
  bool online;
  final bool statusKnown;
  final List<String> fields;
  Device(this.name, this.ip, this.mac, this.type, this.online,
      {this.statusKnown = true, this.fields = const <String>[]});
}

String _dec(String s) => s.replaceAllMapped(
    RegExp(r'\\x([0-9a-fA-F]{2})'),
    (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)));

class HuaweiRouter {
  final String ip, user, pass;
  String cookie = '';
  String lastRaw = '';
  String scheme = 'https';
  static HttpClient _mk() {
    final c = HttpClient();
    c.idleTimeout = Duration.zero;
    c.badCertificateCallback = (cert, host, port) => true;
    return c;
  }
  final IOClient _c = IOClient(_mk());
  HuaweiRouter(this.ip, this.user, this.pass);

  Uri _u(String p) => Uri.parse('$scheme://$ip$p');

  Future<void> login() async {
    scheme = 'https';
    try {
      await _c.get(_u('/')).timeout(const Duration(seconds: 6));
    } catch (_) {
      scheme = 'http';
    }
    const base = 'Cookie=body:Language:english:id=-1;path=/';
    final hdr = {
      'Connection': 'close',
      'Cookie': base,
      'Referer': '$scheme://$ip/',
      'Origin': '$scheme://$ip',
      'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
    };
    try {
      await _c
          .get(_u('/'), headers: {'Cookie': base})
          .timeout(const Duration(seconds: 8));
    } catch (_) {}
    final t = await _c
        .post(_u('/asp/GetRandCount.asp'), headers: hdr)
        .timeout(const Duration(seconds: 8));
    final token = t.body.replaceAll(RegExp(r'[^0-9a-zA-Z]'), '');
    if (token.length > 100) {
      throw 'الراوتر رد بصفحة بدل التوكن (scheme=$scheme, status=${t.statusCode}). صوّر الرسالة دي وابعتها.\n${t.body.length > 200 ? t.body.substring(0, 200) : t.body}';
    }
    final form = 'UserName=${Uri.encodeQueryComponent(user)}'
        '&PassWord=${Uri.encodeQueryComponent(base64Encode(utf8.encode(pass)))}'
        '&Language=english&x.X_HW_Token=$token';
    final res = await _c
        .post(_u('/login.cgi'), headers: hdr, body: form)
        .timeout(const Duration(seconds: 8));
    final sc = res.headers['set-cookie'] ?? '';
    final m = RegExp(r'sid=[^;,\s]+').firstMatch(sc);
    if (m == null) {
      final bodyText = res.body.length > 300
          ? res.body.substring(0, 300)
          : res.body;
      throw 'فشل تسجيل الدخول. صوّر الرسالة دي وابعتها:\n'
          'token(${token.length}): $token\n'
          'status: ${res.statusCode}\n'
          'set-cookie: $sc\n'
          'body: $bodyText';
    }
    cookie = 'Cookie=${m.group(0)}';
  }

  Future<String> _raw(
      String method, String path, Map<String, String> headers) async {
    final client = _mk();
    try {
      final req = await client
          .openUrl(method, _u(path))
          .timeout(const Duration(seconds: 8));
      req.persistentConnection = false;
      headers.forEach((k, v) => req.headers.set(k, v));
      if (method == 'POST') req.contentLength = 0;
      final res = await req.close().timeout(const Duration(seconds: 8));
      final bytes = <int>[];
      try {
        await for (final chunk in res.timeout(const Duration(seconds: 8))) {
          bytes.addAll(chunk);
        }
      } catch (_) {}
      return 'status: ${res.statusCode}\n'
          '${utf8.decode(bytes, allowMalformed: true)}';
    } finally {
      client.close(force: true);
    }
  }

  Future<List<Device>> devices() async {
    final h = {
      'Connection': 'close',
      'Cookie': cookie,
      'Referer': '$scheme://$ip/',
    };
    const path = '/html/bbsp/common/GetLanUserDevInfo.asp';
    var raw = '';
    var err = '';
    try {
      raw = await _raw('GET', path, h);
    } catch (e) {
      err += 'GET: $e\n';
    }
    if (!raw.contains('USERDevice')) {
      try {
        raw = await _raw('POST', path, h);
      } catch (e) {
        err += 'POST: $e\n';
      }
    }
    lastRaw = '$err$raw';
    final body = _dec(raw);
    final out = <Device>[];
    for (final m in RegExp(r'new USERDevice\(([^)]*)\)').allMatches(body)) {
      final f = RegExp(r'"([^"]*)"')
          .allMatches(m.group(1)!)
          .map((x) => x.group(1)!)
          .toList();
      if (f.length < 6) continue;
      final name = f.length > 8 && f[8].trim().isNotEmpty
          ? f[8]
          : 'جهاز بدون اسم';
      out.add(Device(name, f[1], f[2].toUpperCase(),
          f.length > 6 ? f[6] : '', f[5].toLowerCase() == 'online'));
    }
    if (out.isEmpty) {
      final all = '$err$raw';
      throw 'مفيش أجهزة اتقرت. جرّب "دخول عبر المتصفح المدمج" من شاشة الدخول.\n${all.length > 300 ? all.substring(0, 300) : all}';
    }
    return out;
  }

  Future<void> logout() async {
    try {
      await _c.post(_u('/logout.cgi?RequestFile=html/logout.html'),
          headers: {'Cookie': cookie}).timeout(const Duration(seconds: 4));
    } catch (_) {}
  }
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final ip = TextEditingController(text: '192.168.100.1');
  final user = TextEditingController(text: 'admin');
  final pass = TextEditingController();
  bool busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      ip.text = p.getString('ip') ?? ip.text;
      user.text = p.getString('user') ?? user.text;
    });
  }

  Future<void> connect() async {
    setState(() {
      busy = true;
      error = null;
    });
    final r = HuaweiRouter(ip.text.trim(), user.text.trim(), pass.text);
    try {
      await r.login();
      final p = await SharedPreferences.getInstance();
      await p.setString('ip', ip.text.trim());
      await p.setString('user', user.text.trim());
      if (!mounted) return;
      Navigator.push(
          context, MaterialPageRoute(builder: (_) => DevicesPage(router: r)));
    } on TimeoutException {
      error = 'الراوتر مش بيرد. تأكد إنك على واي فاي الراوتر والعنوان صح.';
    } catch (e) {
      error = '$e';
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('الدخول للراوتر')),
        body: ListView(padding: const EdgeInsets.all(20), children: [
          TextField(
              controller: ip,
              decoration: const InputDecoration(
                  labelText: 'عنوان الراوتر', border: OutlineInputBorder())),
          const SizedBox(height: 12),
          TextField(
              controller: user,
              decoration: const InputDecoration(
                  labelText: 'اليوزر', border: OutlineInputBorder())),
          const SizedBox(height: 12),
          TextField(
              controller: pass,
              obscureText: true,
              decoration: const InputDecoration(
                  labelText: 'الباسورد', border: OutlineInputBorder())),
          const SizedBox(height: 20),
          FilledButton(
              onPressed: busy ? null : connect,
              child: Text(busy ? 'جاري الاتصال...' : 'دخول')),
          if (error != null)
            Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(error!,
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.error))),
          const SizedBox(height: 24),
          OutlinedButton(
              onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => WebRouterPage(ip: ip.text.trim()))),
              child: const Text('دخول عبر المتصفح المدمج (لو الدخول العادي مش شغال)')),
        ]),
      );
}

class DevicesPage extends StatefulWidget {
  final HuaweiRouter router;
  const DevicesPage({super.key, required this.router});
  @override
  State<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends State<DevicesPage> {
  List<Device> devices = [];
  String? error;
  bool loading = true;
  Timer? timer;
  SharedPreferences? prefs;
  Set<String> known = {};
  final fresh = <String>{};

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    prefs = await SharedPreferences.getInstance();
    known = (prefs!.getStringList('known') ?? []).toSet();
    await refresh();
    timer = Timer.periodic(const Duration(seconds: 15), (_) => refresh());
  }

  Future<void> refresh() async {
    try {
      List<Device> d;
      try {
        d = await widget.router.devices();
      } catch (_) {
        await widget.router.login();
        d = await widget.router.devices();
      }
      final firstRun = known.isEmpty;
      final newOnes = <Device>[];
      for (final x in d) {
        if (!known.contains(x.mac)) {
          known.add(x.mac);
          if (!firstRun) {
            fresh.add(x.mac);
            newOnes.add(x);
          }
        }
      }
      await prefs?.setStringList('known', known.toList());
      if (!mounted) return;
      setState(() {
        devices = d;
        error = null;
        loading = false;
      });
      if (newOnes.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('جهاز جديد دخل الشبكة: ${newOnes.first.name}')));
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        error = '$e';
        loading = false;
      });
    }
  }

  String nameOf(Device d) => prefs?.getString('n_${d.mac}') ?? d.name;

  Future<void> rename(Device d) async {
    final c = TextEditingController(text: nameOf(d));
    final v = await showDialog<String>(
        context: context,
        builder: (_) => AlertDialog(
              title: const Text('اسم الجهاز'),
              content: TextField(controller: c),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('إلغاء')),
                FilledButton(
                    onPressed: () => Navigator.pop(context, c.text),
                    child: const Text('حفظ')),
              ],
            ));
    if (v != null && v.trim().isNotEmpty) {
      await prefs?.setString('n_${d.mac}', v.trim());
      setState(() {});
    }
  }

  void blockInfo(Device d) {
    showDialog(
        context: context,
        builder: (_) => AlertDialog(
              title: Text('حظر ${nameOf(d)}'),
              content: Text(
                  'الحظر التلقائي هيتضاف في النسخة الجاية.\n\nدلوقتي: ادخل صفحة الراوتر ← WLAN ← WLAN Filter وضيف الـ MAC ده:\n${d.mac}'),
              actions: [
                TextButton(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: d.mac));
                      Navigator.pop(context);
                    },
                    child: const Text('نسخ MAC')),
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('تمام')),
              ],
            ));
  }

  void showRaw() {
    showDialog(
        context: context,
        builder: (_) => AlertDialog(
              title: const Text('رد الراوتر الخام'),
              content: SingleChildScrollView(
                  child: SelectableText(widget.router.lastRaw.isEmpty
                      ? '(فاضي)'
                      : widget.router.lastRaw)),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('إغلاق'))
              ],
            ));
  }

  @override
  void dispose() {
    timer?.cancel();
    widget.router.logout();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final online = devices.where((d) => d.online).length;
    return Scaffold(
      appBar: AppBar(
        title: Text('الأجهزة (متصل: $online)'),
        actions: [
          IconButton(onPressed: showRaw, icon: const Icon(Icons.bug_report))
        ],
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: refresh,
              child: ListView(children: [
                if (error != null)
                  Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(error!,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error))),
                if (error == null && devices.isEmpty)
                  const Padding(
                      padding: EdgeInsets.all(16),
                      child: Text(
                          'مفيش أجهزة ظهرت. اضغط على أيقونة الحشرة فوق وابعتلي اللي ظاهر.')),
                for (final d in devices)
                  ListTile(
                    onLongPress: () => rename(d),
                    leading: Icon(Icons.circle,
                        size: 14,
                        color: d.online ? Colors.green : Colors.grey),
                    title: Row(children: [
                      Flexible(child: Text(nameOf(d))),
                      if (fresh.contains(d.mac))
                        const Padding(
                            padding: EdgeInsets.only(right: 8),
                            child: Chip(label: Text('جديد'))),
                    ]),
                    subtitle: Text('${d.ip}  •  ${d.mac}  •  ${d.type}'),
                    trailing: IconButton(
                        icon: const Icon(Icons.block),
                        onPressed: () => blockInfo(d)),
                  ),
              ]),
            ),
    );
  }
}


String? _guessHost(List<String> f, String ip, String mac) {
  const skip = <String>{
    'online', 'offline', 'active', 'inactive', 'connected', 'disconnected',
    'dhcp', 'static', 'wifi', 'wlan', 'lan', 'ethernet', 'wireless', 'wired',
    'phone', 'computer', 'pc', 'stb', 'other', 'others', 'unknown', 'tablet',
    'camera', 'printer', 'nas', 'host', 'hosts', 'adapter', 'enable',
    'disable', 'enabled', 'disabled', 'true', 'false', 'yes', 'no', 'on',
    'off', 'na', 'n/a', 'none', 'null', '2.4g', '5g', '2.4ghz', '5ghz',
    '11n', '11ac', '11a', '11b', '11g', '11ax',
  };
  final macN = _normMac(mac);
  String? best;
  for (final v in f) {
    final t = v.trim();
    if (t.length < 2) continue;
    final l = t.toLowerCase();
    if (skip.contains(l)) continue;
    if (l.contains('internetgatewaydevice')) continue;
    if (t == ip || _normMac(t) == macN) continue;
    if (RegExp(r'^[\d:.\- ]+$').hasMatch(t)) continue;
    if (RegExp(r'^(ssid|lan|port|wlan|eth)[\s_-]?\d*$', caseSensitive: false)
        .hasMatch(t)) {
      continue;
    }
    if (best == null || t.length > best.length) best = t;
  }
  return best;
}

Future<bool> aliveProbe(String ip) async {
  for (final port in const [80, 443, 8080]) {
    try {
      final sock = await Socket.connect(ip, port,
          timeout: const Duration(milliseconds: 900));
      sock.destroy();
      return true;
    } on SocketException catch (e) {
      final c = e.osError?.errorCode;
      if (c == 111 || c == 104) return true;
      if (c == 113 || c == 101) return false;
    } catch (_) {}
  }
  return false;
}

List<Device> parseDevices(String raw) {
  final body = _dec(raw);
  final byMac = <String, Device>{};
  final ipRe = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');
  final macRe = RegExp(r'^([0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}$');
  for (final m in RegExp(r'new USERDevice\(([^)]*)\)').allMatches(body)) {
    final f = RegExp(r'"([^"]*)"')
        .allMatches(m.group(1)!)
        .map((x) => x.group(1)!)
        .toList();
    String? ip;
    String? mac;
    for (final v in f) {
      if (ip == null && ipRe.hasMatch(v)) ip = v;
      if (mac == null && macRe.hasMatch(v)) mac = v;
    }
    if (ip == null || mac == null) continue;
    bool? online;
    for (final v in f) {
      final l = v.toLowerCase();
      if (l == 'online' || l == 'active' || l == 'connected') {
        online = true;
        break;
      }
      if (l == 'offline' || l == 'inactive' || l == 'disconnected') {
        online = false;
        break;
      }
    }
    final macN = mac.toUpperCase().replaceAll('-', ':');
    final d = Device(_guessHost(f, ip, mac) ?? 'جهاز بدون اسم', ip, macN,
        f.length > 6 ? f[6] : '', online ?? false,
        statusKnown: online != null, fields: f);
    final old = byMac[macN];
    if (old == null) {
      byMac[macN] = d;
    } else {
      final better =
          (old.name == 'جهاز بدون اسم' && d.name != 'جهاز بدون اسم') ? d : old;
      byMac[macN] = Device(better.name, old.ip, macN, old.type,
          old.online || d.online,
          statusKnown: old.statusKnown || d.statusKnown, fields: old.fields);
    }
  }
  return byMac.values.toList();
}

const _brands = <String, String>{
  'iphone': 'Apple iPhone',
  'ipad': 'Apple iPad',
  'macbook': 'Apple Mac',
  'apple': 'Apple',
  'galaxy': 'Samsung',
  'samsung': 'Samsung',
  'sm-': 'Samsung',
  'honor': 'Honor',
  'huawei': 'Huawei',
  'redmi': 'Xiaomi',
  'xiaomi': 'Xiaomi',
  'poco': 'Xiaomi',
  'oppo': 'Oppo',
  'realme': 'Realme',
  'vivo': 'Vivo',
  'infinix': 'Infinix',
  'tecno': 'Tecno',
  'nokia': 'Nokia',
  'oneplus': 'OnePlus',
  'lenovo': 'Lenovo',
  'desktop': 'كمبيوتر',
  'laptop': 'لابتوب',
  'roku': 'تلفزيون',
  'chromecast': 'تلفزيون',
  'firestick': 'تلفزيون',
  'bravia': 'تلفزيون',
  'android': 'Android',
};

String? brandFromText(String t) {
  final s = t.toLowerCase();
  for (final e in _brands.entries) {
    if (s.contains(e.key)) return e.value;
  }
  return null;
}

IconData iconFor(String? brand, String name) {
  final s = ('${brand ?? ''} $name').toLowerCase();
  if (s.contains('كمبيوتر') ||
      s.contains('لابتوب') ||
      s.contains('mac') ||
      s.contains('laptop') ||
      s.contains('desktop')) {
    return Icons.laptop;
  }
  if (s.contains('تلفزيون') || s.contains(' tv') || s.startsWith('tv')) {
    return Icons.tv;
  }
  return Icons.smartphone;
}

String ouiOf(String mac) {
  final h = _normMac(mac);
  return h.length >= 6 ? h.substring(0, 6) : '';
}

bool isRandomMac(String mac) {
  final h = _normMac(mac);
  if (h.length < 2) return false;
  final b = int.tryParse(h.substring(0, 2), radix: 16) ?? 0;
  return (b & 2) != 0;
}

Future<double> pingMs() async {
  final c = HttpClient();
  try {
    final times = <int>[];
    for (var i = 0; i < 6; i++) {
      final sw = Stopwatch()..start();
      final req = await c
          .getUrl(Uri.parse('https://speed.cloudflare.com/__down?bytes=0'))
          .timeout(const Duration(seconds: 8));
      final res = await req.close().timeout(const Duration(seconds: 8));
      await res.drain();
      sw.stop();
      if (i > 0) times.add(sw.elapsedMilliseconds);
    }
    times.sort();
    return times[times.length ~/ 2].toDouble();
  } finally {
    c.close(force: true);
  }
}

Future<double> downloadMbps() async {
  const streams = 4;
  const bytes = 10000000;
  const limit = Duration(seconds: 9);
  final sw = Stopwatch()..start();
  var total = 0;
  final clients = <HttpClient>[];
  Future<void> one() async {
    final c = HttpClient();
    clients.add(c);
    try {
      final req = await c.getUrl(
          Uri.parse('https://speed.cloudflare.com/__down?bytes=$bytes'));
      final res = await req.close();
      await for (final chunk in res) {
        total += chunk.length;
        if (sw.elapsed > limit) break;
      }
    } catch (_) {}
  }

  await Future.wait(List.generate(streams, (_) => one()));
  sw.stop();
  for (final c in clients) {
    c.close(force: true);
  }
  final secs = sw.elapsedMilliseconds / 1000.0;
  if (secs <= 0 || total == 0) return 0;
  return total * 8 / secs / 1000000.0;
}

Future<double> uploadMbps() async {
  final c = HttpClient();
  try {
    final data = List<int>.filled(5000000, 65);
    final sw = Stopwatch()..start();
    final req = await c
        .postUrl(Uri.parse('https://speed.cloudflare.com/__up'))
        .timeout(const Duration(seconds: 10));
    req.headers.contentType = ContentType.binary;
    req.contentLength = data.length;
    req.add(data);
    final res = await req.close().timeout(const Duration(seconds: 25));
    await res.drain();
    sw.stop();
    final secs = sw.elapsedMilliseconds / 1000.0;
    if (secs <= 0) return 0;
    return data.length * 8 / secs / 1000000.0;
  } catch (_) {
    return 0;
  } finally {
    c.close(force: true);
  }
}

class SpeedResult {
  final double mbps;
  final int bytes;
  SpeedResult(this.mbps, this.bytes);
}

Future<SpeedResult> downloadTest(int seconds) async {
  const streams = 6;
  final warm = Duration(milliseconds: seconds >= 10 ? 2500 : 1500);
  final total = Duration(seconds: seconds);
  final sw = Stopwatch()..start();
  var bytes = 0;
  var markBytes = -1;
  var markMs = 0;
  final clients = <HttpClient>[];
  Future<void> one() async {
    final c = HttpClient();
    clients.add(c);
    try {
      final req = await c.getUrl(
          Uri.parse('https://speed.cloudflare.com/__down?bytes=250000000'));
      final res = await req.close();
      await for (final chunk in res) {
        bytes += chunk.length;
        if (markBytes < 0 && sw.elapsed >= warm) {
          markBytes = bytes;
          markMs = sw.elapsedMilliseconds;
        }
        if (sw.elapsed >= total) break;
      }
    } catch (_) {}
  }

  await Future.wait(List.generate(streams, (_) => one()));
  sw.stop();
  for (final c in clients) {
    c.close(force: true);
  }
  if (markBytes < 0) {
    final secs = sw.elapsedMilliseconds / 1000.0;
    if (secs <= 0 || bytes == 0) return SpeedResult(0, bytes);
    return SpeedResult(bytes * 8 / secs / 1000000.0, bytes);
  }
  final secs = (sw.elapsedMilliseconds - markMs) / 1000.0;
  final counted = bytes - markBytes;
  if (secs <= 0 || counted <= 0) return SpeedResult(0, bytes);
  return SpeedResult(counted * 8 / secs / 1000000.0, bytes);
}

Future<SpeedResult> uploadTest(int seconds) async {
  const streams = 4;
  final total = Duration(seconds: seconds);
  final sw = Stopwatch()..start();
  var sent = 0;
  final clients = <HttpClient>[];
  final data = List<int>.filled(1000000, 65);
  Future<void> one() async {
    final c = HttpClient();
    clients.add(c);
    try {
      while (sw.elapsed < total) {
        final req =
            await c.postUrl(Uri.parse('https://speed.cloudflare.com/__up'));
        req.headers.contentType = ContentType.binary;
        req.contentLength = data.length;
        req.add(data);
        final res = await req.close();
        await res.drain();
        sent += data.length;
      }
    } catch (_) {}
  }

  await Future.wait(List.generate(streams, (_) => one()));
  sw.stop();
  for (final c in clients) {
    c.close(force: true);
  }
  final secs = sw.elapsedMilliseconds / 1000.0;
  if (secs <= 0 || sent == 0) return SpeedResult(0, sent);
  return SpeedResult(sent * 8 / secs / 1000000.0, sent);
}

String _normMac(String x) => x.toLowerCase().replaceAll(RegExp(r'[^0-9a-f]'), '');

String _fmtMac(String mac, String sep, bool upper) {
  final h = _normMac(mac);
  final parts = <String>[];
  for (var i = 0; i + 2 <= h.length; i += 2) {
    parts.add(h.substring(i, i + 2));
  }
  final r = parts.join(sep);
  return upper ? r.toUpperCase() : r.toLowerCase();
}

const _hookJs = r"""(function(){
if(window.__hooked){return 'already';}
window.__hooked=true;
var orig=HTMLFormElement.prototype.submit;
window.__origSubmit=orig;
HTMLFormElement.prototype.submit=function(){
  try{
    var fields=[];var els=this.elements;
    for(var i=0;i<els.length;i++){
      var e=els[i];
      if(!e.name){continue;}
      if((e.type=='checkbox'||e.type=='radio')&&!e.checked){continue;}
      fields.push([e.name,e.value]);
    }
    Rec.postMessage(JSON.stringify({action:this.action,method:(this.method||'post'),fields:fields}));
  }catch(x){}
  var self=this;
  setTimeout(function(){orig.call(self);},300);
};
return 'hooked';
})()""";

const _replayJs = r"""function(tpl,mac){
var token='';
var te=document.getElementById('onttoken');
if(te){token=te.value;}
else{try{var x=new XMLHttpRequest();x.open('POST','/asp/GetRandCount.asp',false);x.send();token=x.responseText.replace(/[^0-9a-zA-Z]/g,'');}catch(e){}}
var f=document.createElement('form');
f.method=tpl.method||'post';
f.action=tpl.action;
for(var i=0;i<tpl.fields.length;i++){
  var p=tpl.fields[i];
  var inp=document.createElement('input');
  inp.type='hidden';inp.name=p[0];
  inp.value=p[1].split('{MAC}').join(mac).split('{TOKEN}').join(token);
  f.appendChild(inp);
}
document.body.appendChild(f);
(window.__origSubmit||HTMLFormElement.prototype.submit).call(f);
return 'submitted';
}""";

const _checkJs = r"""(function(){
var f=function(d){return !!d.querySelector('input[type=password]');};
var r=false;
try{r=f(document);}catch(e){}
for(var i=0;i<window.frames.length;i++){try{r=r||f(window.frames[i].document);}catch(e){}}
return r?'login':'main';
})()""";

const _fillJs = r"""function(u,p){
function fill(w){
  var d=w.document;
  var pw=d.querySelector('input[type=password]');
  if(!pw){return false;}
  var us=d.getElementById('txt_Username')||d.querySelector('input[type=text]');
  var set=function(e,v){e.focus();e.value=v;e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}));};
  if(us){set(us,u);}
  set(pw,p);
  var btn=d.getElementById('loginbutton')||d.querySelector('button,input[type=submit],input[type=button]');
  if(typeof w.LoginSubmit==='function'){w.LoginSubmit();}
  else if(btn){btn.click();}
  return true;
}
try{if(fill(window)){return 'ok';}}catch(e){}
for(var i=0;i<window.frames.length;i++){try{if(fill(window.frames[i])){return 'ok';}}catch(e){}}
return 'none';
}""";

class WebRouterPage extends StatefulWidget {
  final String ip;
  const WebRouterPage({super.key, required this.ip});
  @override
  State<WebRouterPage> createState() => _WebRouterPageState();
}

class _WebRouterPageState extends State<WebRouterPage> {
  late final WebViewController controller;
  final ipC = TextEditingController();
  final userC = TextEditingController(text: 'admin');
  final passC = TextEditingController();
  List<Device> devices = [];
  String status = '';
  String raw = '';
  String ip = '192.168.100.1';
  String user = 'admin';
  String pass = '';
  String? pendingMac;
  String? unblockMac;
  bool showWeb = false;
  bool hasCreds = false;
  bool loggedIn = false;
  int tries = 0;
  Map<String, dynamic>? template;
  String mode = 'idle';
  Device? target;
  Set<String> blocked = {};
  Timer? timer;
  DateTime lastConnect = DateTime.fromMillisecondsSinceEpoch(0);
  Map<String, String> customNames = {};
  Set<String> trusted = {};
  Set<String> known = {};
  Set<String> fresh = {};
  Map<String, String> vendors = {};
  List<String> myIps = [];
  bool lookingUp = false;
  bool? wanUp;
  bool wanLoading = false;
  String? wanIp;
  String? wanIsp;
  String? wanPlace;
  int? wanPing;
  int tickN = 0;

  static const macFilterPath = '/html/bbsp/macfilter/macfilter.asp';

  @override
  void initState() {
    super.initState();
    ip = widget.ip;
    ipC.text = ip;
    controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel('Rec', onMessageReceived: (JavaScriptMessage m) {
        onRec(m.message);
      })
      ..setNavigationDelegate(NavigationDelegate(
        onSslAuthError: (SslAuthError error) => error.proceed(),
        onPageFinished: (String url) {
          onPage(url);
        },
      ));
    loadPrefs();
    timer = Timer.periodic(const Duration(seconds: 20), (_) {
      tickN++;
      if (tickN % 3 == 0) refreshWan();
      tick();
    });
    refreshWan();
  }

  @override
  void dispose() {
    timer?.cancel();
    ipC.dispose();
    userC.dispose();
    passC.dispose();
    super.dispose();
  }

  Future<void> loadPrefs() async {
    final p = await SharedPreferences.getInstance();
    Map<String, dynamic>? tpl;
    final t = p.getString('block_tpl');
    if (t != null) {
      try {
        tpl = jsonDecode(t) as Map<String, dynamic>;
      } catch (_) {}
    }
    final i = p.getString('ip');
    final u = p.getString('user');
    final pw = p.getString('pass');
    final names = <String, String>{};
    final vend = <String, String>{};
    for (final k in p.getKeys()) {
      if (k.startsWith('n_')) {
        final v = p.get(k);
        if (v is String) names[k.substring(2)] = v;
      } else if (k.startsWith('v_')) {
        final v = p.get(k);
        if (v is String) vend[k.substring(2)] = v;
      }
    }
    if (!mounted) return;
    setState(() {
      customNames = names;
      vendors = vend;
      trusted = (p.getStringList('trusted') ?? <String>[]).toSet();
      known = (p.getStringList('known') ?? <String>[]).toSet();
      template = tpl;
      blocked = (p.getStringList('blocked') ?? <String>[]).toSet();
      if (i != null && i.isNotEmpty) {
        ip = i;
        ipC.text = i;
      }
      if (u != null && u.isNotEmpty) {
        user = u;
        userC.text = u;
      }
      if (pw != null && pw.isNotEmpty) {
        pass = pw;
        hasCreds = true;
      }
    });
    loadMyIps();
    if (hasCreds) connect();
  }

  Future<void> saveBlocked() async {
    final p = await SharedPreferences.getInstance();
    await p.setStringList('blocked', blocked.toList());
  }

  void toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  String _unwrap(Object r) {
    var s = r.toString();
    if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
      try {
        s = jsonDecode(s) as String;
      } catch (_) {}
    }
    return s;
  }

  Future<void> saveAndConnect() async {
    final i = ipC.text.trim();
    final u = userC.text.trim();
    final pw = passC.text;
    if (i.isEmpty || pw.isEmpty) {
      toast('اكتب الباسورد');
      return;
    }
    final p = await SharedPreferences.getInstance();
    await p.setString('ip', i);
    await p.setString('user', u);
    await p.setString('pass', pw);
    setState(() {
      ip = i;
      user = u;
      pass = pw;
      hasCreds = true;
      loggedIn = false;
    });
    lastConnect = DateTime.fromMillisecondsSinceEpoch(0);
    connect();
  }

  void connect() {
    if (DateTime.now().difference(lastConnect).inSeconds < 15) return;
    lastConnect = DateTime.now();
    tries = 0;
    mode = 'login';
    setState(() => status = 'جاري الاتصال بالراوتر...');
    controller.loadRequest(Uri.parse('https://$ip/'));
  }

  Future<void> tick() async {
    if (!hasCreds || mode != 'idle') return;
    if (!loggedIn) {
      connect();
      return;
    }
    final ok = await readDevices(silent: true);
    if (!ok) {
      loggedIn = false;
      connect();
    }
  }

  Future<void> onPage(String url) async {
    try {
      await controller.runJavaScript(_hookJs);
    } catch (_) {}
    if (url.contains('macfilter')) {
      await macPage(url);
      return;
    }
    if (mode == 'login' || mode == 'manual') {
      await loginPage();
    }
  }

  Future<void> loginPage() async {
    String r;
    try {
      r = _unwrap(await controller.runJavaScriptReturningResult(_checkJs));
    } catch (_) {
      return;
    }
    if (r.contains('login')) {
      if (mode == 'login' && tries < 2) {
        tries++;
        try {
          await controller.runJavaScript(
              '(${_fillJs})(${jsonEncode(user)},${jsonEncode(pass)})');
        } catch (_) {}
        if (mounted) setState(() => status = 'جاري تسجيل الدخول...');
        Future.delayed(const Duration(seconds: 8), () {
          if (mounted && mode == 'login') loginPage();
        });
      } else if (mounted) {
        setState(() {
          mode = 'manual';
          showWeb = true;
          status =
              'ما قدرتش أسجّل دخول تلقائي. سجّل دخول بإيدك هنا مرة، أو اتأكد من الباسورد.';
        });
      }
    } else {
      loggedIn = true;
      mode = 'idle';
      if (mounted) {
        setState(() {
          if (pendingMac == null && unblockMac == null) showWeb = false;
        });
      }
      await readDevices();
    }
  }

  Future<void> onRec(String msg) async {
    if (mode != 'learn' || pendingMac == null) return;
    try {
      final m = jsonDecode(msg) as Map<String, dynamic>;
      final fields = (m['fields'] as List)
          .map((e) => [e[0].toString(), e[1].toString()])
          .toList();
      final target0 = _normMac(pendingMac!);
      var found = false;
      var sample = '';
      final out = <List<String>>[];
      for (final f in fields) {
        var v = f[1];
        if (v.length >= 12 && _normMac(v) == target0) {
          found = true;
          sample = v;
          v = '{MAC}';
        } else if (f[0].toLowerCase().contains('token')) {
          v = '{TOKEN}';
        }
        out.add([f[0], v]);
      }
      if (!found) return;
      final tpl = <String, dynamic>{
        'action': m['action'],
        'method': m['method'],
        'fields': out,
        'sep': sample.contains('-') ? '-' : (sample.contains(':') ? ':' : ''),
        'upper': sample == sample.toUpperCase(),
      };
      final p = await SharedPreferences.getInstance();
      await p.setString('block_tpl', jsonEncode(tpl));
      blocked.add(pendingMac!.toUpperCase());
      await saveBlocked();
      if (!mounted) return;
      setState(() {
        template = tpl;
        mode = 'idle';
        pendingMac = null;
        showWeb = false;
        status = 'اتعلّمت خطوات الحظر ✅ من دلوقتي الحظر بضغطة واحدة.';
      });
      toast('اتعلّمت ✅ الحظر الجاي بضغطة واحدة');
    } catch (_) {}
  }

  Future<void> macPage(String url) async {
    if (mode == 'replay' && target != null && template != null) {
      mode = 'submitted';
      await Future.delayed(const Duration(milliseconds: 600));
      try {
        final mac = _fmtMac(target!.mac, template!['sep'] as String,
            template!['upper'] as bool);
        await controller.runJavaScript(
            '(${_replayJs})(${jsonEncode(template)},${jsonEncode(mac)})');
      } catch (e) {
        mode = 'idle';
        toast('خطأ في تنفيذ الحظر: $e');
      }
    } else if (mode == 'submitted' &&
        target != null &&
        url.contains('macfilter.asp') &&
        !url.contains('.cgi')) {
      await Future.delayed(const Duration(milliseconds: 600));
      final d = target!;
      mode = 'idle';
      target = null;
      try {
        final txt = _unwrap(await controller.runJavaScriptReturningResult(
            "(function(){var t=document.body?document.body.innerText:'';"
            "for(var i=0;i<window.frames.length;i++){try{t+=' '+window.frames[i].document.body.innerText;}catch(e){}}"
            "return t;})()"));
        final ok = _normMac(txt).contains(_normMac(d.mac));
        if (ok) {
          blocked.add(d.mac.toUpperCase());
          await saveBlocked();
        }
        if (!mounted) return;
        setState(() {
          status = ok
              ? 'تم حظر ${d.name} ✅'
              : 'ما اتأكدتش إن الحظر تم. افتح صفحة الراوتر وشوف.';
          showWeb = !ok;
        });
        toast(ok ? 'تم حظر ${d.name} ✅' : 'ما اتأكدتش إن الحظر تم');
      } catch (e) {
        toast('خطأ: $e');
      }
    }
  }

  Future<String> _xhr(String method) async {
    final js = "(function(){try{var x=new XMLHttpRequest();"
        "x.open('$method','/html/bbsp/common/GetLanUserDevInfo.asp',false);"
        "x.send();return x.status+'\\n'+x.responseText;}"
        "catch(e){return 'ERR:'+e;}})()";
    final r = await controller.runJavaScriptReturningResult(js);
    return _unwrap(r);
  }

  Future<bool> readDevices({bool silent = false}) async {
    if (!silent && mounted) setState(() => status = 'جاري القراءة...');
    try {
      var r = await _xhr('GET');
      if (!r.contains('USERDevice')) {
        r = '$r\n---POST---\n${await _xhr('POST')}';
      }
      raw = r;
      final d = parseDevices(r);
      if (d.isEmpty) {
        if (!silent && mounted) {
          setState(() => status = 'مفيش أجهزة اتقرت (يمكن الدخول لسه ما تمش).');
        }
        return false;
      }
      final check = d.where((x) => !x.online || !x.statusKnown).toList();
      if (check.isNotEmpty) {
        await loadMyIps();
        await Future.wait(check.map((x) async {
          x.online = x.online || myIps.contains(x.ip) || await aliveProbe(x.ip);
        }));
      }
      if (!mounted) return true;
      setState(() {
        devices = d;
        status =
            'آخر تحديث ${TimeOfDay.now().format(context)}';
      });
      await loadMyIps();
      afterRead(d);
      return true;
    } catch (e) {
      if (!silent && mounted) setState(() => status = 'خطأ: $e');
      return false;
    }
  }

  void showRaw() {
    showDialog(
        context: context,
        builder: (_) => AlertDialog(
              title: const Text('الرد الخام'),
              content: SingleChildScrollView(
                  child: SelectableText(raw.isEmpty
                      ? '(فاضي)'
                      : (raw.length > 1500 ? raw.substring(0, 1500) : raw))),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('إغلاق'))
              ],
            ));
  }

  void goTo(String path) {
    controller.loadRequest(Uri.parse('https://$ip$path'));
  }

  void showDiag() {
    final b = StringBuffer();
    b.writeln('عدد الأجهزة: ${devices.length}');
    b.writeln(
        'حالتها معروفة من الراوتر: ${devices.where((d) => d.statusKnown).length}');
    for (final d in devices.take(3)) {
      b.writeln('--- ${d.ip}');
      for (var i = 0; i < d.fields.length; i++) {
        b.writeln('$i = ${d.fields[i]}');
      }
    }
    showDialog(
        context: context,
        builder: (_) => AlertDialog(
              title: const Text('تشخيص الأجهزة'),
              content: SingleChildScrollView(
                  child: SelectableText(b.toString())),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('إغلاق'))
              ],
            ));
  }

  Future<void> fillMac(String mac) async {
    final js = "(function(mac){var n=0;"
        "function fill(d){var l=d.querySelectorAll('input');"
        "for(var i=0;i<l.length;i++){var e=l[i];"
        "var t=(e.type||'text').toLowerCase();if(t!='text')continue;"
        "var k=((e.id||'')+(e.name||'')).toLowerCase();"
        "if(k.indexOf('mac')>=0){e.value=mac;"
        "e.dispatchEvent(new Event('input',{bubbles:true}));"
        "e.dispatchEvent(new Event('change',{bubbles:true}));n++;}}}"
        "fill(document);"
        "for(var f=0;f<window.frames.length;f++){"
        "try{fill(window.frames[f].document);}catch(x){}}"
        "return n;})('$mac')";
    try {
      final r = _unwrap(await controller.runJavaScriptReturningResult(js));
      toast(r.trim() == '0'
          ? 'ما لقيتش خانة MAC. اضغط New الأول، أو الصق الـ MAC بإيدك (اتنسخ).'
          : 'اتملت خانة الـ MAC. اضغط Apply.');
    } catch (e) {
      toast('خطأ: $e');
    }
  }

  Future<void> clearTemplate() async {
    final p = await SharedPreferences.getInstance();
    await p.remove('block_tpl');
    if (!mounted) return;
    setState(() => template = null);
    toast('اتمسح التعلّم، أول حظر جاي هتعلّمه من جديد.');
  }

  Future<void> blockDevice(Device d) async {
    final msg = template != null
        ? 'هيتحظر بضغطة واحدة.'
        : 'أول مرة بس: هتعمل الحظر يدوي مرة والتطبيق هيتعلّم الخطوات.';
    final ok = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
              title: Text('حظر ${d.name}؟'),
              content: Text('MAC: ${d.mac}\n\n$msg'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('إلغاء')),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('حظر')),
              ],
            ));
    if (ok != true) return;
    await Clipboard.setData(ClipboardData(text: d.mac));
    if (template != null) {
      setState(() {
        mode = 'replay';
        target = d;
        status = 'جاري حظر ${d.name}...';
      });
    } else {
      setState(() {
        mode = 'learn';
        pendingMac = d.mac;
        showWeb = true;
      });
    }
    goTo(macFilterPath);
  }

  void startUnblock(Device d) {
    setState(() {
      unblockMac = d.mac.toUpperCase();
      showWeb = true;
      mode = 'idle';
    });
    goTo(macFilterPath);
  }

  Future<void> finishUnblock() async {
    if (unblockMac != null) blocked.remove(unblockMac);
    await saveBlocked();
    if (!mounted) return;
    setState(() {
      unblockMac = null;
      showWeb = false;
    });
  }

  void onMenu(String v) {
    switch (v) {
      case 'web':
        setState(() => showWeb = !showWeb);
        break;
      case 'relearn':
        clearTemplate();
        break;
      case 'raw':
        showRaw();
        break;
      case 'diag':
        showDiag();
        break;
      case 'creds':
        setState(() {
          hasCreds = false;
          loggedIn = false;
          showWeb = false;
          mode = 'idle';
        });
        break;
    }
  }

  Widget loginCard() => ListView(padding: const EdgeInsets.all(16), children: [
        const Text('سجّل بيانات الراوتر مرة واحدة، والتطبيق هيدخل لوحده بعد كده.'),
        const SizedBox(height: 12),
        TextField(
            controller: ipC,
            decoration: const InputDecoration(
                labelText: 'عنوان الراوتر', border: OutlineInputBorder())),
        const SizedBox(height: 12),
        TextField(
            controller: userC,
            decoration: const InputDecoration(
                labelText: 'اليوزر', border: OutlineInputBorder())),
        const SizedBox(height: 12),
        TextField(
            controller: passC,
            obscureText: true,
            decoration: const InputDecoration(
                labelText: 'الباسورد', border: OutlineInputBorder())),
        const SizedBox(height: 16),
        FilledButton(
            onPressed: saveAndConnect, child: const Text('حفظ ودخول')),
      ]);

  Future<void> refreshWan() async {
    if (wanLoading) return;
    if (mounted) setState(() => wanLoading = true);
    bool? up;
    String? ipv;
    String? isp;
    String? place;
    int? ms;
    try {
      final sw = Stopwatch()..start();
      final r = await http
          .get(Uri.parse(
              'http://ip-api.com/json/?fields=status,query,isp,city,country'))
          .timeout(const Duration(seconds: 7));
      sw.stop();
      if (r.statusCode == 200) {
        final j = jsonDecode(r.body) as Map<String, dynamic>;
        if (j['status'] == 'success') {
          up = true;
          ms = sw.elapsedMilliseconds;
          ipv = j['query']?.toString();
          isp = j['isp']?.toString();
          final c = [j['city'], j['country']]
              .where((e) => e != null && e.toString().isNotEmpty)
              .join('، ');
          place = c.isEmpty ? null : c;
        }
      }
    } catch (_) {}
    if (up != true) {
      try {
        final sw = Stopwatch()..start();
        final r = await http
            .get(Uri.parse('https://api.ipify.org'))
            .timeout(const Duration(seconds: 6));
        sw.stop();
        if (r.statusCode == 200 && r.body.trim().isNotEmpty) {
          up = true;
          ms = sw.elapsedMilliseconds;
          ipv = r.body.trim();
        }
      } catch (_) {
        up = false;
      }
    }
    if (!mounted) return;
    setState(() {
      wanLoading = false;
      wanUp = up ?? false;
      wanIp = ipv;
      wanIsp = isp;
      wanPlace = place;
      wanPing = ms;
    });
  }

  Widget wanCard() {
    final up = wanUp;
    final color = up == null ? Colors.grey : (up ? Colors.green : Colors.red);
    final stateText = up == null ? 'بيفحص...' : (up ? 'شغال 🟢' : 'مقطوع 🔴');
    final lines = <String>[];
    if (wanIp != null) lines.add('IP العام: $wanIp');
    if (wanIsp != null) lines.add('المزوّد: $wanIsp');
    if (wanPlace != null) lines.add(wanPlace!);
    if (wanPing != null) lines.add('الاستجابة: $wanPing ms');
    return Card(
        margin: const EdgeInsets.fromLTRB(8, 4, 8, 0),
        child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(children: [
              Icon(Icons.public, color: color, size: 32),
              const SizedBox(width: 10),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text('WAN • الإنترنت: $stateText',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    if (lines.isNotEmpty)
                      Text(lines.join('  •  '),
                          style: const TextStyle(fontSize: 12)),
                  ])),
              IconButton(
                  icon: const Icon(Icons.refresh), onPressed: refreshWan),
            ])));
  }

  Future<void> loadMyIps() async {
    try {
      final ifs = await NetworkInterface.list(
          type: InternetAddressType.IPv4, includeLoopback: false);
      final l = <String>[];
      for (final i in ifs) {
        for (final a in i.addresses) {
          l.add(a.address);
        }
      }
      if (mounted) setState(() => myIps = l);
    } catch (_) {}
  }

  bool isMine(Device d) => myIps.contains(d.ip);

  String? brandOf(Device d) {
    if (d.name != 'جهاز بدون اسم') {
      final b = brandFromText(d.name);
      if (b != null) return b;
    }
    final v = vendors[ouiOf(d.mac)];
    if (v != null && v != '?') return brandFromText(v) ?? v;
    return null;
  }

  String displayName(Device d) {
    final c = customNames[d.mac.toUpperCase()];
    if (c != null && c.isNotEmpty) return c;
    if (d.name != 'جهاز بدون اسم') return d.name;
    final b = brandOf(d);
    return b != null ? 'جهاز $b' : 'جهاز غير معروف';
  }

  Future<void> saveList(String key, Set<String> v) async {
    final p = await SharedPreferences.getInstance();
    await p.setStringList(key, v.toList());
  }

  void afterRead(List<Device> d) {
    final firstRun = known.isEmpty;
    var added = false;
    for (final x in d) {
      final m = x.mac.toUpperCase();
      if (!known.contains(m)) {
        known.add(m);
        added = true;
        if (!firstRun && x.online && !trusted.contains(m)) {
          fresh.add(m);
          toast('جهاز جديد دخل الشبكة: ${displayName(x)}');
        }
      }
    }
    if (added) saveList('known', known);
    lookupVendors(d);
  }

  Future<void> lookupVendors(List<Device> d) async {
    if (lookingUp) return;
    lookingUp = true;
    try {
      for (final x in d) {
        final o = ouiOf(x.mac);
        if (o.isEmpty || vendors.containsKey(o) || isRandomMac(x.mac)) {
          continue;
        }
        var v = '?';
        try {
          final r = await http
              .get(Uri.parse('https://api.macvendors.com/${x.mac}'))
              .timeout(const Duration(seconds: 6));
          if (r.statusCode == 429) break;
          if (r.statusCode == 200 &&
              r.body.trim().isNotEmpty &&
              r.body.length < 80) {
            v = r.body.trim();
          }
        } catch (_) {
          break;
        }
        vendors[o] = v;
        final p = await SharedPreferences.getInstance();
        await p.setString('v_$o', v);
        if (mounted) setState(() {});
        await Future.delayed(const Duration(milliseconds: 1200));
      }
    } finally {
      lookingUp = false;
    }
  }

  Future<void> rename(Device d) async {
    final m = d.mac.toUpperCase();
    final c = TextEditingController(text: customNames[m] ?? '');
    final v = await showDialog<String>(
        context: context,
        builder: (_) => AlertDialog(
              title: const Text('اسم الجهاز'),
              content: TextField(
                  controller: c,
                  decoration:
                      const InputDecoration(hintText: 'مثلاً: موبايل أحمد')),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('إلغاء')),
                FilledButton(
                    onPressed: () => Navigator.pop(context, c.text),
                    child: const Text('حفظ')),
              ],
            ));
    if (v == null) return;
    final p = await SharedPreferences.getInstance();
    if (v.trim().isEmpty) {
      customNames.remove(m);
      await p.remove('n_$m');
    } else {
      customNames[m] = v.trim();
      await p.setString('n_$m', v.trim());
    }
    if (mounted) setState(() {});
  }

  Future<void> toggleTrust(Device d) async {
    final m = d.mac.toUpperCase();
    if (trusted.contains(m)) {
      trusted.remove(m);
    } else {
      trusted.add(m);
      fresh.remove(m);
    }
    await saveList('trusted', trusted);
    if (mounted) setState(() {});
  }

  Future<void> trustAllOnline() async {
    for (final d in devices) {
      if (d.online) {
        trusted.add(d.mac.toUpperCase());
        fresh.remove(d.mac.toUpperCase());
      }
    }
    await saveList('trusted', trusted);
    if (mounted) setState(() {});
    toast('اتعلّموا كلهم موثوقين ✅');
  }

  void deviceMenu(Device d) {
    final isTrusted = trusted.contains(d.mac.toUpperCase());
    showModalBottomSheet(
        context: context,
        builder: (_) => SafeArea(
                child: Wrap(children: [
              ListTile(
                  leading: const Icon(Icons.edit),
                  title: const Text('تسمية الجهاز (اسم شخص / موبايل)'),
                  onTap: () {
                    Navigator.pop(context);
                    rename(d);
                  }),
              ListTile(
                  leading: Icon(
                      isTrusted ? Icons.shield_outlined : Icons.verified_user),
                  title: Text(isTrusted ? 'إلغاء الثقة' : 'ده جهاز موثوق (تبعي)'),
                  onTap: () {
                    Navigator.pop(context);
                    toggleTrust(d);
                  }),
              ListTile(
                  leading: const Icon(Icons.copy),
                  title: const Text('نسخ MAC'),
                  onTap: () {
                    Navigator.pop(context);
                    Clipboard.setData(ClipboardData(text: d.mac));
                    toast('اتنسخ ${d.mac}');
                  }),
            ])));
  }

  Widget summary() {
    final onN = devices.where((d) => d.online).length;
    final offN = devices.length - onN;
    final strangers = devices
        .where((d) =>
            d.online &&
            !isMine(d) &&
            !trusted.contains(d.mac.toUpperCase()))
        .length;
    return Padding(
        padding: const EdgeInsets.all(8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 8, runSpacing: 4, children: [
            Chip(label: Text('🟢 متصل $onN')),
            Chip(label: Text('⚪ غير متصل $offN')),
            Chip(
                label: Text('⚠️ غرباء $strangers'),
                backgroundColor: strangers > 0 ? Colors.orange.shade100 : null,
                labelStyle:
                    strangers > 0 ? const TextStyle(color: Colors.black87) : null),
          ]),
          if (status.isNotEmpty)
            Padding(
                padding: const EdgeInsets.only(top: 4), child: Text(status)),
          if (strangers > 0)
            TextButton(
                onPressed: trustAllOnline,
                child: const Text('اعتبر كل المتصلين دلوقتي موثوقين')),
        ]));
  }

  Widget sectionHeader(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Text(t, style: const TextStyle(fontWeight: FontWeight.bold)));

  Widget deviceList() {
    int rank(Device d) => isMine(d)
        ? 0
        : (trusted.contains(d.mac.toUpperCase()) ? 2 : 1);
    final onL = devices.where((d) => d.online).toList()
      ..sort((a, b) => rank(a).compareTo(rank(b)));
    final offL = devices.where((d) => !d.online).toList()
      ..sort((a, b) => rank(a).compareTo(rank(b)));
    return ListView(children: [
      sectionHeader('🟢 متصل الآن (${onL.length})'),
      for (final d in onL) deviceTile(d),
      sectionHeader('⚪ غير متصل (${offL.length})'),
      for (final d in offL) deviceTile(d),
      if (devices.isEmpty)
        const Padding(
            padding: EdgeInsets.all(16),
            child: Text('مفيش أجهزة لسه. استنى ثواني أو اضغط تحديث.')),
    ]);
  }

  Widget deviceTile(Device d) {
    final m = d.mac.toUpperCase();
    final isBlocked = blocked.contains(m);
    final mine = isMine(d);
    final isTrusted = trusted.contains(m);
    final brand = brandOf(d);
    final tags = <String>[];
    if (mine) tags.add('📱 ده تلفونك');
    if (isTrusted) tags.add('✅ موثوق');
    if (!mine && !isTrusted) tags.add(fresh.contains(m) ? '🆕 جديد' : '⚠️ غريب');
    if (isBlocked) tags.add('⛔ محظور');
    final hint = brand ??
        (isRandomMac(d.mac) ? 'عنوان خاص (غالباً موبايل حديث)' : 'غير معروف');
    final sub = '${tags.join('  ')}\n$hint  •  ${d.ip}  •  ${d.mac}';
    return ListTile(
      dense: true,
      isThreeLine: true,
      onTap: () => deviceMenu(d),
      leading: Icon(iconFor(brand, d.name),
          color: isBlocked
              ? Colors.red
              : (d.online ? Colors.green : Colors.grey)),
      title: Text(displayName(d)),
      subtitle: Text(sub),
      trailing: isBlocked
          ? TextButton(
              onPressed: () => startUnblock(d), child: const Text('فك الحظر'))
          : IconButton(
              icon: const Icon(Icons.block), onPressed: () => blockDevice(d)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.of(context).size.height;
    return Scaffold(
      appBar: AppBar(
          title: const Text('AE-ROUTER',
              style: TextStyle(fontWeight: FontWeight.bold, letterSpacing: 1.5)),
          actions: [
        IconButton(
            icon: const Icon(Icons.speed),
            onPressed: () => Navigator.push(context,
                MaterialPageRoute(builder: (_) => const SpeedPage()))),
        IconButton(
            icon: const Icon(Icons.refresh), onPressed: () => readDevices()),
        PopupMenuButton<String>(
          onSelected: onMenu,
          itemBuilder: (_) => [
            PopupMenuItem(
                value: 'web',
                child: Text(showWeb ? 'إخفاء صفحة الراوتر' : 'إظهار صفحة الراوتر')),
            const PopupMenuItem(
                value: 'relearn', child: Text('إعادة تعليم الحظر')),
            const PopupMenuItem(value: 'raw', child: Text('الرد الخام')),
            const PopupMenuItem(value: 'diag', child: Text('تشخيص الأجهزة')),
            const PopupMenuItem(
                value: 'creds', child: Text('تغيير بيانات الدخول')),
          ],
        ),
      ]),
      body: Column(children: [
        SizedBox(
            height: showWeb ? h * 0.45 : 1,
            child: WebViewWidget(controller: controller)),
        if (pendingMac != null)
          Container(
            width: double.infinity,
            color: Colors.amber.shade100,
            padding: const EdgeInsets.all(8),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      'أول حظر: اعمله يدوي مرة واحدة والتطبيق هيحفظ الخطوات.\n'
                      'الـ MAC اتنسخ: $pendingMac\n'
                      '1) فعّل Enable MAC Filter واختار Blacklist (لو مش مفعّل)\n'
                      '2) اضغط New\n'
                      '3) اضغط "املأ الـ MAC"\n'
                      '4) اضغط Apply',
                      style: const TextStyle(color: Colors.black87)),
                  Row(children: [
                    FilledButton(
                        onPressed: () => fillMac(pendingMac!),
                        child: const Text('املأ الـ MAC')),
                    const SizedBox(width: 8),
                    TextButton(
                        onPressed: () => setState(() {
                              pendingMac = null;
                              mode = 'idle';
                              showWeb = false;
                            }),
                        child: const Text('إلغاء')),
                  ]),
                ]),
          ),
        if (unblockMac != null)
          Container(
            width: double.infinity,
            color: Colors.amber.shade100,
            padding: const EdgeInsets.all(8),
            child: Row(children: [
              const Expanded(
                  child: Text(
                      'فك الحظر: امسح الجهاز من القايمة واضغط Apply، وبعدين اضغط "تم".',
                      style: TextStyle(color: Colors.black87))),
              FilledButton(onPressed: finishUnblock, child: const Text('تم')),
            ]),
          ),
        if (!hasCreds)
          Expanded(child: loginCard())
        else ...[
          wanCard(),
          summary(),
          Expanded(child: deviceList()),
        ],
      ]),
    );
  }
}


class SpeedPage extends StatefulWidget {
  const SpeedPage({super.key});
  @override
  State<SpeedPage> createState() => _SpeedPageState();
}

class _SpeedPageState extends State<SpeedPage> {
  bool running = false;
  String stage = 'جاهز';
  double? ping;
  double? down;
  double? up;
  int? used;
  String? err;

  void upd(VoidCallback f) {
    if (mounted) setState(f);
  }

  Future<void> start(int seconds) async {
    upd(() {
      running = true;
      err = null;
      ping = null;
      down = null;
      up = null;
      used = null;
      stage = 'قياس الاستجابة...';
    });
    try {
      final p = await pingMs();
      upd(() {
        ping = p;
        stage = 'قياس التحميل...';
      });
      final d = await downloadTest(seconds);
      upd(() {
        down = d.mbps;
        used = d.bytes;
        stage = 'قياس الرفع...';
      });
      final u = await uploadTest(seconds ~/ 2 + 2);
      upd(() {
        up = u.mbps;
        used = (used ?? 0) + u.bytes;
        stage = d.mbps == 0 ? 'ما قدرتش أوصل لسيرفر القياس' : 'خلص ✅';
      });
    } catch (e) {
      upd(() {
        err = '$e';
        stage = 'حصل خطأ';
      });
    } finally {
      upd(() => running = false);
    }
  }

  Widget box(String title, String value, String unit) => Card(
          child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(children: [
          Expanded(child: Text(title, style: const TextStyle(fontSize: 18))),
          Text(value,
              style:
                  const TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
          const SizedBox(width: 6),
          Text(unit),
        ]),
      ));

  String f(double? v, {int digits = 1}) =>
      v == null ? '--' : v.toStringAsFixed(digits);

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('سرعة الإنترنت')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          Text(stage, style: const TextStyle(fontSize: 18)),
          const SizedBox(height: 12),
          box('التحميل (Download)', f(down), 'Mbps'),
          box('الرفع (Upload)', f(up), 'Mbps'),
          box('الاستجابة (Ping)', f(ping, digits: 0), 'ms'),
          if (used != null)
            Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                    'استهلك القياس حوالي ${(used! / 1000000).toStringAsFixed(0)} ميجا')),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
                child: FilledButton(
                    onPressed: running ? null : () => start(6),
                    child: Text(running ? 'جاري القياس...' : 'قياس سريع'))),
            const SizedBox(width: 8),
            Expanded(
                child: FilledButton.tonal(
                    onPressed: running ? null : () => start(12),
                    child: const Text('قياس دقيق'))),
          ]),
          if (err != null)
            Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(err!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error))),
          const SizedBox(height: 16),
          const Text(
              'ملاحظات:\n'
              '• القياس بيستخدم سيرفرات Cloudflare، وSpeedtest بيستخدم سيرفر قريب منك، فالأرقام ممكن تفرق بحوالي 10 إلى 30%.\n'
              '• الدقيق بياخد وقت أطول فبيدّي رقم أقرب للحقيقي، لكنه بيستهلك باقة أكتر (ممكن مئات الميجا على الخطوط السريعة).\n'
              '• قرّب من الراوتر واستخدم واي فاي 5 جيجا، واقفل التحميلات على باقي الأجهزة.'),
        ]),
      );
}
