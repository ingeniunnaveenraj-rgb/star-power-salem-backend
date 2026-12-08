import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'admin.dart';
import 'api.dart';
import 'brand.dart';
import 'staff.dart';

void main() => runApp(const StarPowerApp());

class StarPowerApp extends StatelessWidget {
  const StarPowerApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Star Power Salem', debugShowCheckedModeBanner: false, theme: brandTheme(), home: const Workspace(),
  );
}

class Workspace extends StatefulWidget {
  const Workspace({super.key});

  @override
  State<Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<Workspace> {
  Session? session;
  PortalApi? api;
  String? signedOutMessage;
  bool restoring = true;

  @override
  void initState() {
    super.initState();
    unawaited(restoreSession());
  }

  Future<void> restoreSession() async {
    try {
      final saved = await device.invokeMapMethod<String, dynamic>('restoreSession');
      if (saved != null && saved['token'] is String &&
          (saved['role'] == 'staff' || saved['role'] == 'admin')) {
        var restored = Session.from(saved);
        if (restored.expiresAt <= DateTime.now().millisecondsSinceEpoch ~/ 1000 + 90) {
          final refreshApi = PortalApi(session: restored);
          try {
            final refreshed = await refreshApi.send('session/refresh', method: 'POST',
              payload: <String, dynamic>{if (restored.isAdmin) 'refreshToken': restored.refreshToken}) as JsonRow;
            restored = Session.from(refreshed);
            await restored.bind();
          } catch (_) {
            await device.invokeMethod('clearSession');
            restored = const Session(token: '', role: '', name: '');
          } finally {
            refreshApi.close();
          }
        }
        if (restored.token.isNotEmpty && mounted) signedIn(restored);
      }
    } on PlatformException {
      // If secure storage is unavailable, leave the user at sign-in.
    } finally {
      if (mounted) setState(() => restoring = false);
    }
  }

  void signedIn(Session value) {
    setState(() {
      session = value;
      signedOutMessage = null;
      api = PortalApi(session: value, onExpired: () => unawaited(signOut(expired: true)));
    });
  }

  Future<void> signOut({bool expired = false}) async {
    final previous = api;
    if (previous == null) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    setState(() {
      session = null;
      api = null;
      signedOutMessage = expired ? 'Your session ended. Sign in again to continue.' : null;
    });
    try { await device.invokeMethod('clearSession'); } on PlatformException {}
    try { if (!expired) await previous.send('session', method: 'DELETE'); }
    catch (_) {} finally { previous.close(); }
  }

  @override
  Widget build(BuildContext context) {
    final current = session;
    if (restoring) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    return AnimatedSwitcher(duration: const Duration(milliseconds: 220), child: current == null
        ? SignInScreen(key: const ValueKey('sign-in'), onSignedIn: signedIn, notice: signedOutMessage)
        : current.isAdmin
          ? AdminScreen(key: ValueKey(current), session: current, api: api!, onSignOut: signOut)
          : StaffScreen(key: ValueKey(current), session: current, api: api!, onSignOut: signOut));
  }
}

class SignInScreen extends StatefulWidget {
  const SignInScreen({super.key, required this.onSignedIn, this.notice});
  final ValueChanged<Session> onSignedIn;
  final String? notice;

  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends State<SignInScreen> {
  final account = TextEditingController();
  final password = TextEditingController();
  final form = GlobalKey<FormState>();
  final api = PortalApi();
  String role = 'staff';
  String? error;
  bool busy = false;
  bool hidden = true;

  @override
  void dispose() {
    account.dispose(); password.dispose(); api.close(); super.dispose();
  }

  Future<void> submit() async {
    if (busy || !form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() { busy = true; error = null; });
    try {
      final response = await api.send('session', method: 'POST', payload: {
        'account': account.text.trim(), 'password': password.text, 'role': role,
      });
      final session = Session.from(response as JsonRow);
      await session.bind();
      if (!mounted) return;
      password.clear();
      widget.onSignedIn(session);
    } catch (failure) {
      if (mounted) setState(() => error = describeError(failure));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 500),
      child: ListView(shrinkWrap: true, padding: const EdgeInsets.all(23), children: [
        const Row(children: [BrandMark(), SizedBox(width: 12), Text('STAR POWER SALEM',
          style: TextStyle(color: navy, fontWeight: FontWeight.w900, letterSpacing: 1.7, fontSize: 12))]),
        const SizedBox(height: 22),
        const BannerPanel(eyebrow: 'Managed call workspace', title: 'Every call.\nAccounted for.',
          detail: 'Company contacts, SIM calling and call activity in one place.'),
        const SizedBox(height: 23),
        Text('Sign in', style: Theme.of(context).textTheme.headlineSmall), const SizedBox(height: 6),
        const Text('Use the account provided by your organization.'), const SizedBox(height: 15),
        SegmentedButton<String>(segments: const [
          ButtonSegment(value: 'staff', label: Text('Staff'), icon: Icon(Icons.badge_outlined)),
          ButtonSegment(value: 'admin', label: Text('Admin'), icon: Icon(Icons.shield_outlined)),
        ], selected: {role}, onSelectionChanged: busy ? null : (value) => setState(() { role = value.first; error = null; })),
        const SizedBox(height: 15),
        Form(key: form, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextFormField(controller: account, enabled: !busy, autocorrect: false,
            keyboardType: role == 'admin' ? TextInputType.emailAddress : TextInputType.text,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(labelText: role == 'admin' ? 'Email address' : 'Username', prefixIcon: const Icon(Icons.person_outline)),
            validator: (value) => (value?.trim().isEmpty ?? true) ? 'Enter your sign-in.' : null),
          const SizedBox(height: 10),
          TextFormField(controller: password, enabled: !busy, obscureText: hidden, enableSuggestions: false, autocorrect: false,
            textInputAction: TextInputAction.done, onFieldSubmitted: (_) => submit(),
            decoration: InputDecoration(labelText: 'Password', prefixIcon: const Icon(Icons.lock_outline), suffixIcon: IconButton(
              icon: Icon(hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined),
              tooltip: hidden ? 'Show password' : 'Hide password', onPressed: () => setState(() => hidden = !hidden))),
            validator: (value) => (value?.isEmpty ?? true) ? 'Enter your password.' : null),
          if (error != null || widget.notice != null) ...[
            const SizedBox(height: 10), InlineNotice(error ?? widget.notice!, error: error != null),
          ],
          const SizedBox(height: 16),
          FilledButton.icon(onPressed: busy ? null : submit, icon: busy
              ? const SizedBox(width: 17, height: 17, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.arrow_forward_rounded), label: Text(busy ? 'Signing in…' : 'Continue to workspace')),
        ])),
        const SizedBox(height: 13), const CopyrightLink(),
      ]),
    ))),
  );
}
