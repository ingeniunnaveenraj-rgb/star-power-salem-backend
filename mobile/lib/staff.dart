import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'brand.dart';

class StaffScreen extends StatefulWidget {
  const StaffScreen({super.key, required this.session, required this.api, required this.onSignOut});
  final Session session;
  final PortalApi api;
  final VoidCallback onSignOut;

  @override
  State<StaffScreen> createState() => _StaffScreenState();
}

const disclosures = <String, (String, String, IconData)>{
  'call': ('SIM calling', 'CALL_PHONE lets the app place a call from your SIM when you tap an assigned contact. Android’s phone app handles the call and may show its number. Carrier rates may apply.', Icons.phone_outlined),
  'log': ('Call history', 'READ_CALL_LOG lets a managed install read call outcomes, timestamps and durations. Only calls matching your assigned contacts are sent to your administrator while shift sync is on. Android requires an approved installer to allow this permission.', Icons.receipt_long_outlined),
  'phone': ('Phone state', 'READ_PHONE_STATE notifies the app when a call ends so it can look for a completed call and a matching recording. The app does not use your microphone or record calls itself.', Icons.cell_tower_rounded),
  'notifications': ('Sync notification', 'The notification stays visible during shift sync and lets you stop it at any time. Sync does not start if notifications are off.', Icons.notifications_outlined),
};

class _StaffScreenState extends State<StaffScreen> with WidgetsBindingObserver {
  var contacts = <JsonRow>[];
  var permissions = <String, dynamic>{};
  late final Timer timer;
  int tab = 0;
  String search = '';
  String? error;
  String? dialing;
  bool loading = true;
  bool changingSetup = false;
  bool refreshing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(loadContacts());
    unawaited(readState());
    timer = Timer.periodic(const Duration(seconds: 3), (_) => readState());
  }

  @override
  void dispose() {
    timer.cancel(); searchController.dispose(); WidgetsBinding.instance.removeObserver(this); super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) { unawaited(readState()); unawaited(loadContacts()); }
  }

  bool grant(String key) => permissions[key] == true;
  bool get canSync => grant('log') && grant('phone') && grant('notifications');
  bool get running => grant('running');

  Future<void> loadContacts() async {
    if (refreshing) return;
    refreshing = true;
    try {
      final data = records(await widget.api.send('staff/contacts'));
      if (mounted) setState(() { contacts = data; error = null; });
    } catch (failure) {
      if (mounted) setState(() => error = describeError(failure));
    } finally {
      refreshing = false;
      if (mounted && loading) setState(() => loading = false);
    }
  }

  Future<void> readState() async {
    try {
      final state = await device.invokeMapMethod<String, dynamic>('state');
      if (mounted && state != null) setState(() => permissions = state);
    } on PlatformException {}
  }

  Future<bool> confirm(String title, String description, String action) async =>
      await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
        title: Text(title), content: Text(description), actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: Text(action)),
        ],
      )) ?? false;

  Future<bool> requestPermission(String key) async {
    if (grant(key)) return true;
    final (title, detail, _) = disclosures[key]!;
    if (!await confirm(title, detail, 'Continue') || !mounted) return false;
    final state = await device.invokeMapMethod<String, dynamic>('permission', {'name': key});
    if (!mounted || state == null) return false;
    setState(() => permissions = state);
    if (!grant(key)) toast(context, key == 'log'
        ? 'Call history is not available. Ask your managed-device administrator.'
        : 'Permission is off. You can review it in Android settings.');
    return grant(key);
  }

  Future<void> changeSetup(Future<void> Function() update) async {
    if (changingSetup) return;
    setState(() => changingSetup = true);
    try { await update(); }
    catch (failure) { if (mounted) toast(context, describeError(failure)); }
    finally { if (mounted) setState(() => changingSetup = false); }
  }

  Future<void> chooseFolder() => changeSetup(() async {
    if (!await confirm('Built-in recording folder',
        'Select only the folder where your phone’s dialer saves company call recordings. Star Power Salem does not record audio. During a shift it uploads only supported files that can be matched to an assigned call. Only administrators can open or download uploaded recordings.',
        'Choose folder') || !mounted) return;
    final state = await device.invokeMapMethod<String, dynamic>('folder');
    if (mounted && state != null) setState(() => permissions = state);
  });

  Future<void> changeShift() => changeSetup(() async {
    if (running) {
      await device.invokeMethod('stopShift');
    } else {
      if (!await confirm('Start shift sync',
          'While sync is on, your organization receives activity for assigned contacts and any matching recordings from the folder you selected. Start only when your company’s recording notice and consent requirements are met. Use the notification to stop at any time.',
          'Start sync') || !mounted) return;
      await device.invokeMethod('startShift');
    }
    await readState();
  });

  Future<void> callContact(JsonRow contact) async {
    if (dialing != null || changingSetup) return;
    final id = contact['id'] as String;
    setState(() => dialing = id);
    try {
      if (!await requestPermission('call') || !mounted) return;
      await device.invokeMethod('dial', {'id': id});
    } on PlatformException catch (failure) {
      if (!mounted) return;
      if (failure.code == 'SESSION') { widget.onSignOut(); return; }
      toast(context, describeError(failure));
      if (failure.code == 'ASSIGNMENT') unawaited(loadContacts());
    } catch (failure) {
      if (mounted) toast(context, describeError(failure));
    } finally {
      if (mounted) setState(() => dialing = null);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: ProductBar(role: 'Staff workspace', onSignOut: widget.onSignOut),
    body: AnimatedSwitcher(duration: const Duration(milliseconds: 180), child: tab == 0 ? buildContacts() : buildSetup()),
    bottomNavigationBar: NavigationBar(selectedIndex: tab, onDestinationSelected: (value) => setState(() => tab = value), destinations: const [
      NavigationDestination(icon: Icon(Icons.contacts_outlined), selectedIcon: Icon(Icons.contacts_rounded), label: 'Contacts'),
      NavigationDestination(icon: Icon(Icons.tune_rounded), label: 'Device setup'),
    ]),
  );

  Widget buildContacts() {
    final query = search.trim().toLowerCase();
    final results = contacts.where((contact) => (contact['name'] as String).toLowerCase().contains(query)).toList();
    final intro = [
      const BannerPanel(eyebrow: 'Company directory', title: 'Assigned contacts',
          detail: 'Tap a name to call from your SIM. Contact numbers stay out of this workspace.', icon: Icons.call_outlined),
      Panel(child: Row(children: [
        Icon(running ? Icons.sync : Icons.sync_disabled, color: navySoft), const SizedBox(width: 11),
        Expanded(child: Text(running ? 'Shift sync is on' : 'Shift sync is off', style: Theme.of(context).textTheme.titleMedium)),
        TextButton(onPressed: () => setState(() => tab = 1), child: Text(running ? 'Manage' : 'Set up')),
      ])),
      TextField(key: const PageStorageKey('contact-search'), decoration: const InputDecoration(labelText: 'Search contact names', prefixIcon: Icon(Icons.search)),
          onChanged: (value) => setState(() => search = value), controller: searchController),
      if (error != null) InlineNotice(error!, error: true),
      if (loading) const Padding(padding: EdgeInsets.symmetric(vertical: 9), child: LinearProgressIndicator()),
      if (!loading && results.isEmpty) EmptyPanel(icon: Icons.groups_outlined,
          title: query.isEmpty ? 'No contacts assigned' : 'No matching names',
          detail: query.isEmpty ? 'Contacts appear here when an administrator uploads your list. Pull down to refresh.' : 'Try a different name.'),
      if (results.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(horizontal: 3), child: Text(
          '${results.length} ${results.length == 1 ? 'CONTACT' : 'CONTACTS'}',
          style: const TextStyle(color: muted, fontSize: 10, letterSpacing: 1.5, fontWeight: FontWeight.w800))),
    ];
    return RefreshIndicator(key: const ValueKey('staff-contacts'), onRefresh: loadContacts, child: ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
      itemCount: intro.length + results.length + 1,
      itemBuilder: (context, index) {
        if (index < intro.length) return Padding(padding: const EdgeInsets.only(bottom: 11), child: intro[index]);
        if (index == intro.length + results.length) return const CopyrightLink();
        final contact = results[index - intro.length];
        final name = contact['name'] as String;
        return Padding(padding: const EdgeInsets.only(bottom: 8), child: Material(
          color: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: line)),
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 13, vertical: 4),
            leading: CircleAvatar(backgroundColor: const Color(0xFFE8EEF8), foregroundColor: navySoft,
              child: Text(name.characters.first.toUpperCase(), style: const TextStyle(fontWeight: FontWeight.w700))),
            title: Text(name, style: Theme.of(context).textTheme.titleMedium),
            trailing: dialing == contact['id'] ? const SizedBox(width: 19, height: 19, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.call_outlined, color: navySoft, size: 20),
            onTap: dialing == null ? () => callContact(contact) : null,
          ),
        ));
      },
    ));
  }

  final searchController = TextEditingController();

  Widget buildSetup() => panelList([
    const BannerPanel(eyebrow: 'Managed device', title: 'Device setup', detail: 'Review permissions, then start and stop sync for each work shift.', icon: Icons.tune),
    Panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Shift status', style: Theme.of(context).textTheme.titleMedium), const SizedBox(height: 5),
      Text(permissions['syncStatus'] as String? ?? 'Checking device status…'), const SizedBox(height: 13),
      FilledButton.icon(onPressed: changingSetup || (!canSync && !running) ? null : changeShift,
        icon: Icon(running ? Icons.stop_circle_outlined : Icons.play_circle_outline),
        label: Text(running ? 'Stop shift sync' : 'Start shift sync')),
    ])),
    Panel(padding: EdgeInsets.zero, child: Column(children: [
      for (final entry in disclosures.entries) ListTile(
        leading: Icon(entry.value.$3, color: navySoft), title: Text(entry.value.$1),
        subtitle: Text(grant(entry.key) ? 'Allowed' : 'Not allowed'),
        trailing: Icon(grant(entry.key) ? Icons.check_circle_outline : Icons.chevron_right_rounded, color: navySoft),
        onTap: grant(entry.key) || changingSetup ? null : () => changeSetup(() async { await requestPermission(entry.key); }),
      ),
    ])),
    Panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Recording folder', style: Theme.of(context).textTheme.titleMedium), const SizedBox(height: 5),
      Text(grant('folder') ? 'Android folder access is saved. Files are not visible in this workspace.'
        : 'Optional. Select the folder used by the built-in dialer, if Android makes it available.'),
      const SizedBox(height: 8),
      Wrap(spacing: 5, children: [
        TextButton.icon(onPressed: running || changingSetup ? null : chooseFolder,
            icon: const Icon(Icons.folder_open_outlined), label: Text(grant('folder') ? 'Change folder' : 'Choose folder')),
        if (grant('folder')) TextButton(onPressed: running || changingSetup ? null : () => changeSetup(() async {
          await device.invokeMethod('forgetFolder'); await readState();
        }), child: const Text('Remove access')),
      ]),
    ])),
    const InlineNotice('If call history stays unavailable, your administrator needs to review the managed installer. No default dialer change is required.'),
    TextButton.icon(onPressed: () => changeSetup(() async { await device.invokeMethod('settings'); }),
      icon: const Icon(Icons.settings_outlined), label: const Text('Open Android app settings')),
  ], key: const ValueKey('staff-setup'));
}
