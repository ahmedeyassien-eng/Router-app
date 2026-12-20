import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

void main() => runApp(const App());

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'راوتر WE',
        themeMode: ThemeMode.system,
        theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.teal),
        darkTheme: ThemeData(
            useMaterial3: true,
            colorSchemeSeed: Colors.teal,
            brightness: Brightness.dark),
        builder: (c, w) =>
            Directionality(textDirection: TextDirection.rtl, child: w!),
        home: const LoginPage(),
      );
}

class Device {
  final String name, ip, mac, type;
  final bool online;
  Device(this.name, this.ip, this.mac, this.type, this.online);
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


List<Device> parseDevices(String raw) {
  final body = _dec(raw);
  final out = <Device>[];
  for (final m in RegExp(r'new USERDevice\(([^)]*)\)').allMatches(body)) {
    final f = RegExp(r'"([^"]*)"')
        .allMatches(m.group(1)!)
        .map((x) => x.group(1)!)
        .toList();
    if (f.length < 6) continue;
    final name =
        f.length > 8 && f[8].trim().isNotEmpty ? f[8] : 'جهاز بدون اسم';
    out.add(Device(name, f[1], f[2].toUpperCase(), f.length > 6 ? f[6] : '',
        f[5].toLowerCase() == 'online'));
  }
  return out;
}

class WebRouterPage extends StatefulWidget {
  final String ip;
  const WebRouterPage({super.key, required this.ip});
  @override
  State<WebRouterPage> createState() => _WebRouterPageState();
}

class _WebRouterPageState extends State<WebRouterPage> {
  late final WebViewController controller;
  List<Device> devices = [];
  String status = 'سجّل دخول في صفحة الراوتر اللي تحت، وبعدين اضغط "اقرأ الأجهزة".';
  String raw = '';

  @override
  void initState() {
    super.initState();
    controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onSslAuthError: (SslAuthError error) => error.proceed(),
      ))
      ..loadRequest(Uri.parse('https://${widget.ip}/'));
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

  Future<String> _xhr(String method) async {
    final js = "(function(){try{var x=new XMLHttpRequest();"
        "x.open('$method','/html/bbsp/common/GetLanUserDevInfo.asp',false);"
        "x.send();return x.status+'\\n'+x.responseText;}"
        "catch(e){return 'ERR:'+e;}})()";
    final r = await controller.runJavaScriptReturningResult(js);
    return _unwrap(r);
  }

  Future<void> readDevices() async {
    setState(() => status = 'جاري القراءة...');
    try {
      var r = await _xhr('GET');
      if (!r.contains('USERDevice')) {
        r = '$r\n---POST---\n${await _xhr('POST')}';
      }
      raw = r;
      final d = parseDevices(r);
      setState(() {
        devices = d;
        status = d.isEmpty
            ? 'مفيش أجهزة اتقرت. اتأكد إنك سجّلت دخول، أو اضغط "الرد الخام" وابعتهولي.'
            : 'تم: ${d.where((x) => x.online).length} متصل من ${d.length}';
      });
    } catch (e) {
      setState(() => status = 'خطأ: $e');
    }
  }

  void showRaw() {
    showDialog(
        context: context,
        builder: (_) => AlertDialog(
              title: const Text('الرد الخام'),
              content: SingleChildScrollView(
                  child: SelectableText(
                      raw.isEmpty ? '(فاضي)' : (raw.length > 1500 ? raw.substring(0, 1500) : raw))),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('إغلاق'))
              ],
            ));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('المتصفح المدمج')),
        body: Column(children: [
          Expanded(flex: 5, child: WebViewWidget(controller: controller)),
          Padding(
              padding: const EdgeInsets.all(8),
              child: Row(children: [
                Expanded(
                    child: FilledButton(
                        onPressed: readDevices,
                        child: const Text('اقرأ الأجهزة'))),
                const SizedBox(width: 8),
                OutlinedButton(
                    onPressed: showRaw, child: const Text('الرد الخام')),
              ])),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(status)),
          Expanded(
              flex: 3,
              child: ListView(children: [
                for (final d in devices)
                  ListTile(
                    dense: true,
                    leading: Icon(Icons.circle,
                        size: 14,
                        color: d.online ? Colors.green : Colors.grey),
                    title: Text(d.name),
                    subtitle: Text('${d.ip}  •  ${d.mac}  •  ${d.type}'),
                  ),
              ])),
        ]),
      );
}
