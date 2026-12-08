import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'brand.dart';
import 'report_export.dart';

class AdminScreen extends StatefulWidget {
  const AdminScreen({super.key, required this.session, required this.api, required this.onSignOut});
  final Session session;
  final PortalApi api;
  final VoidCallback onSignOut;

  @override
  State<AdminScreen> createState() => _AdminScreenState();
}

String dayKey(DateTime date) => '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

String formatTime(dynamic raw) {
  final date = DateTime.tryParse(raw?.toString() ?? '')?.toLocal();
  if (date == null) return 'Time unavailable';
  return '${dayKey(date)} · ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
}

String durationLabel(dynamic raw) {
  if (raw is! num) return 'Unverified';
  final seconds = raw.toInt();
  if (seconds < 60) return '${seconds}s';
  if (seconds < 3600) return '${seconds ~/ 60}m ${seconds % 60}s';
  return '${seconds ~/ 3600}h ${(seconds % 3600) ~/ 60}m';
}

extension Total on List<JsonRow> {
  int total(String key) => fold<int>(0, (total, row) => total + (row[key] as num).toInt());
}

class _AdminScreenState extends State<AdminScreen> with WidgetsBindingObserver {
  late final Timer timer;
  final audioPlaying = ValueNotifier(false);
  List<JsonRow> staff = [];
  List<JsonRow> calls = [];
  List<JsonRow> summary = [];
  String? staffError;
  String? activityError;
  String? selected;
  DateTimeRange? dates;
  int tab = 0;
  int page = 0;
  int revision = 0;
  bool hasMore = false;
  bool loadingStaff = true;
  bool loadingActivity = true;
  bool fetching = false;
  bool foreground = true;
  String? importing;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    device.setMethodCallHandler((call) async {
      if (call.method == 'recordingEnded' && mounted) audioPlaying.value = false;
    });
    unawaited(loadStaff());
    unawaited(loadCalls());
    timer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (foreground && tab != 1 && page == 0 && !fetching) unawaited(loadCalls());
    });
  }

  @override
  void dispose() {
    timer.cancel();
    WidgetsBinding.instance.removeObserver(this);
    device.setMethodCallHandler(null);
    audioPlaying.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground && tab != 1 && !fetching) unawaited(loadCalls());
  }

  Future<void> loadStaff() async {
    try {
      final data = records(await widget.api.send('admin/staff'));
      if (!mounted) return;
      setState(() { staff = data; staffError = null; });
    } catch (failure) {
      if (mounted) setState(() => staffError = describeError(failure));
    } finally {
      if (mounted && loadingStaff) setState(() => loadingStaff = false);
    }
  }

  Future<void> loadCalls() async {
    if (tab == 1) return;
    final current = ++revision;
    fetching = true;
    try {
      final response = await widget.api.send('admin/calls', query: {
        if (selected != null) 'user': selected!,
        if (dates != null) 'from': dayKey(dates!.start),
        if (dates != null) 'to': dayKey(dates!.end),\n        'tz': '${DateTime.now().timeZoneOffset.inMinutes}',
        if (tab == 2) 'recordings': '1',
        'page': '$page',
      }) as JsonRow;
      if (!mounted || current != revision) return;
      setState(() {
        calls = records(response['calls']); summary = records(response['summary']);
        hasMore = response['hasMore'] == true; activityError = null;
      });
    } catch (failure) {
      if (mounted && current == revision) setState(() => activityError = describeError(failure));
    } finally {
      if (current == revision) {
        fetching = false;
        if (mounted && loadingActivity) setState(() => loadingActivity = false);
      }
    }
  }

  void changeFeed(VoidCallback change, {bool reset = true}) {
    setState(() {
      change();
      if (reset) page = 0;
      calls = []; summary = []; hasMore = false; activityError = null; loadingActivity = true;
    });
    if (tab == 1) {
      revision += 1;
      fetching = false;
      unawaited(loadStaff());
    } else {
      unawaited(loadCalls());
    }
  }

  Future<void> selectDates() async {
    final today = DateTime.now();
    final selection = await showDateRangePicker(context: context, initialDateRange: dates,
      firstDate: DateTime(2020), lastDate: DateTime(today.year, today.month, today.day),
      helpText: 'FILTER BY LOCAL DATE');
    if (selection != null && mounted) changeFeed(() => dates = selection);
  }

  Future<void> editAccount([JsonRow? user]) async {
    final saved = await showDialog<bool>(context: context, builder: (context) => AccountEditor(api: widget.api, user: user));
    if (saved == true && mounted) {
      toast(context, user == null ? 'Staff account created.' : 'Staff account updated.');
      await loadStaff();
    }
  }

  Future<void> importSheet(JsonRow user) async {
    if (importing != null) return;
    final id = user['id'] as String;
    setState(() => importing = id);
    try {
      final selection = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['csv', 'xlsx'], withData: false);
      if (selection == null || !mounted) return;
      final file = selection.files.single;
      final path = file.path;
      if (path == null || file.size > 2 * 1024 * 1024) throw const PortalError('Choose a file under 2 MB.');
      final local = File(path);
      if (await local.length() > 2 * 1024 * 1024) throw const PortalError('Choose a file under 2 MB.');
      if (!mounted) return;
      final confirmed = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
        title: const Text('Replace assigned contacts?'),
        content: Text('Import ${file.name} for ${user['name']}. This replaces their current list but keeps call history.'),
        actions: [TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Replace list'))],
      ));
      if (confirmed != true || !mounted) return;
      final result = await widget.api.send('admin/staff/$id/contacts', method: 'PUT',
        query: {'format': file.extension!.toLowerCase()}, file: await local.readAsBytes()) as JsonRow;
      if (mounted) toast(context, '${result['count']} contacts assigned to ${user['name']}.');
    } catch (failure) {
      if (mounted) toast(context, describeError(failure));
    } finally {
      try { await FilePicker.platform.clearTemporaryFiles(); } catch (_) {}
      if (mounted) setState(() => importing = null);
    }
  }

  Future<void> exportReport() async {
    if (fetching) return;
    final format = await showModalBottomSheet<String>(context: context, builder: (sheet) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const ListTile(title: Text('Export filtered call report'), subtitle: Text('Includes summary statistics and all matching call rows')),
        ListTile(leading: const Icon(Icons.table_chart_outlined), title: const Text('Excel spreadsheet (.xlsx)'), onTap: () => Navigator.pop(sheet, 'xlsx')),
        ListTile(leading: const Icon(Icons.picture_as_pdf_outlined), title: const Text('PDF report (.pdf)'), onTap: () => Navigator.pop(sheet, 'pdf')),
        ListTile(leading: const Icon(Icons.description_outlined), title: const Text('Word document (.docx)'), onTap: () => Navigator.pop(sheet, 'docx')),
      ]),
    ));
    if (format == null || !mounted) return;
    try {
      final all = <JsonRow>[];
      var currentPage = 0;
      var more = true;
      while (more) {
        final response = await widget.api.send('admin/calls', query: {
          if (selected != null) 'user': selected!,
          if (dates != null) 'from': dayKey(dates!.start),
          if (dates != null) 'to': dayKey(dates!.end),
          'tz': '${DateTime.now().timeZoneOffset.inMinutes}',
          'page': '$currentPage',
        }) as JsonRow;
        all.addAll(records(response['calls']));
        more = response['hasMore'] == true;
        currentPage++;
        if (currentPage > 100) throw const PortalError('The report is too large to export in one file.');
      }
      final selectedStaff = staff.where((u) => u['id'] == selected).toList();
      final staffLabel = selected == null ? 'All staff' :
        (selectedStaff.isEmpty ? 'Selected staff' : selectedStaff.first['name'] as String);
      final dateLabel = dates == null ? 'All dates (local)' : '${dayKey(dates!.start)} to ${dayKey(dates!.end)} (local)';
      await exportCallReport(context: context, format: format, calls: all, summary: summary,
        staffLabel: staffLabel, dateLabel: dateLabel);
    } catch (failure) {
      if (mounted) toast(context, describeError(failure));
    }
  }

  Future<void> showRecording(JsonRow entry) async {
    audioPlaying.value = false;
    await showDialog<void>(context: context, builder: (dialog) => RecordingDialog(entry: entry, playing: audioPlaying));
    try { await device.invokeMethod('stopAudio'); } on PlatformException {}
    if (mounted) audioPlaying.value = false;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: ProductBar(role: 'Admin workspace', onSignOut: widget.onSignOut),
    body: AnimatedSwitcher(duration: const Duration(milliseconds: 180), child: tab == 1 ? team() : feed(tab == 2)),
    bottomNavigationBar: NavigationBar(selectedIndex: tab, onDestinationSelected: (value) {
      if (value != tab) changeFeed(() => tab = value);
    }, destinations: const [
      NavigationDestination(icon: Icon(Icons.insights_outlined), selectedIcon: Icon(Icons.insights), label: 'Activity'),
      NavigationDestination(icon: Icon(Icons.groups_outlined), selectedIcon: Icon(Icons.groups), label: 'Staff'),
      NavigationDestination(icon: Icon(Icons.graphic_eq_rounded), label: 'Recordings'),
    ]),
  );

  Widget team() => RefreshIndicator(key: const ValueKey('team'), onRefresh: loadStaff, child: panelList([
    const BannerPanel(eyebrow: 'Access & assignment', title: 'Manage staff',
        detail: 'Create accounts and give each staff member their own company directory.', icon: Icons.groups_outlined),
    FilledButton.icon(onPressed: () => editAccount(), icon: const Icon(Icons.person_add_alt_1), label: const Text('Create staff account')),
    const InlineNotice('Import a CSV or XLSX up to 2 MB. Accepted headers: Name / Contact Name / Full Name and Phone Number / Phone / Mobile / Mobile Number / Contact Number. Format phone numbers as text to preserve leading zeros and match the managed device country code.'),
    if (loadingStaff) const LinearProgressIndicator(),
    if (staffError != null) InlineNotice(staffError!, error: true),
    if (staffError == null && !loadingStaff && staff.isEmpty) const EmptyPanel(
      icon: Icons.badge_outlined, title: 'No staff accounts', detail: 'Create an account to assign the first contact sheet.'),
    for (final user in staff) Panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        const CircleAvatar(backgroundColor: Color(0xFFE8EEF8), foregroundColor: navySoft, child: Icon(Icons.person_outline)),
        const SizedBox(width: 11),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(user['name'] as String, style: Theme.of(context).textTheme.titleMedium), Text(user['username'] as String),
        ])),
        Chip(label: Text(user['active'] == true ? 'Active' : 'Inactive'), visualDensity: VisualDensity.compact),
      ]),
      const SizedBox(height: 7),
      Wrap(spacing: 5, children: [
        TextButton.icon(onPressed: () => editAccount(user), icon: const Icon(Icons.edit_outlined, size: 17), label: const Text('Edit account')),
        TextButton.icon(onPressed: importing == null ? () => importSheet(user) : null,
          icon: const Icon(Icons.upload_file_outlined, size: 17), label: Text(importing == user['id'] ? 'Importing…' : 'Import contacts')),
      ]),
    ])),
  ]));

  Widget filters() => Panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    DropdownButtonFormField<String>(
      key: ValueKey(selected), value: selected ?? '', isExpanded: true,
      decoration: const InputDecoration(labelText: 'Filter by staff member', prefixIcon: Icon(Icons.person_search_outlined)),
      items: [const DropdownMenuItem(value: '', child: Text('All staff')),
        for (final user in staff) DropdownMenuItem(value: user['id'] as String, child: Text(user['name'] as String, overflow: TextOverflow.ellipsis))],
      onChanged: (value) => changeFeed(() => selected = value == null || value.isEmpty ? null : value),
    ),
    if (staffError != null) TextButton(onPressed: loadStaff, child: const Text('Reload staff filters')),
    Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      TextButton.icon(onPressed: selectDates, icon: const Icon(Icons.calendar_month_outlined, size: 17),
        label: Text(dates == null ? 'All dates · local' : '${dayKey(dates!.start)} → ${dayKey(dates!.end)} · local')),
      if (dates != null) TextButton(onPressed: () => changeFeed(() => dates = null), child: const Text('Clear dates')),
    ]),
  ]));

  Widget feed(bool recordingsOnly) => RefreshIndicator(key: ValueKey(recordingsOnly ? 'recordings' : 'activity'), onRefresh: loadCalls, child: panelList([
    BannerPanel(eyebrow: recordingsOnly ? 'Admin-only archive' : 'Managed fleet',
      title: recordingsOnly ? 'Call recordings' : 'Call activity',
      detail: recordingsOnly ? 'Review and export recordings matched to verified calls.' : 'Review SIM call attempts and verified outcomes. Updates automatically on the newest page.',
      icon: recordingsOnly ? Icons.graphic_eq : Icons.insights),
    filters(),
    if (!recordingsOnly) Align(alignment: Alignment.centerRight, child: FilledButton.tonalIcon(
      onPressed: fetching ? null : exportReport, icon: const Icon(Icons.file_download_outlined),
      label: const Text('Export / Download Report'))),
    if (!recordingsOnly) Row(children: [
      Expanded(child: MetricTile(value: '${summary.total('total')}', label: 'Calls', icon: Icons.call_outlined)), const SizedBox(width: 7),
      Expanded(child: MetricTile(value: '${summary.total('connected')}', label: 'Connected', icon: Icons.call_received_rounded)), const SizedBox(width: 7),
      Expanded(child: MetricTile(value: '${summary.total('missed')}', label: 'Missed', icon: Icons.call_missed_rounded)),
    ]),
    if (!recordingsOnly) Row(children: [
      Expanded(child: MetricTile(value: '${summary.total('notAnswered')}', label: 'Not answered', icon: Icons.phone_missed_outlined)),
      const SizedBox(width: 7),
      Expanded(child: MetricTile(value: durationLabel(summary.total('seconds')), label: 'Total duration', icon: Icons.timer_outlined)),
    ]),
    if (!recordingsOnly && summary.isNotEmpty) Panel(padding: EdgeInsets.zero, child: ExpansionTile(
      leading: const Icon(Icons.badge_outlined, color: navySoft), title: const Text('Summary by staff member'),
      children: [for (final row in summary) ListTile(title: Text(row['userName'] as String),
        subtitle: Text('${row['total']} calls · ${row['connected']} connected · ${row['missed']} missed · ${row['notAnswered']} unanswered · ${durationLabel(row['seconds'])}'))],
    )),
    if (loadingActivity) const LinearProgressIndicator(),
    if (activityError != null) InlineNotice(activityError!, error: true),
    if (calls.isEmpty && !loadingActivity && activityError == null) EmptyPanel(
      icon: recordingsOnly ? Icons.headphones_outlined : Icons.call_outlined,
      title: recordingsOnly ? 'No matching recordings' : 'No matching calls',
      detail: recordingsOnly ? 'Recordings appear when a managed device can match an audio file to a call.' : 'Try a different filter or wait for an assigned call to sync.'),
    for (final entry in calls) CallTile(entry: entry, onOpen: entry['recordingType'] != null ? () => showRecording(entry) : null),
    if (page > 0 || hasMore) Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
      TextButton(onPressed: page > 0 ? () => changeFeed(() => page -= 1, reset: false) : null, child: const Text('Newer')),
      Text('Page ${page + 1}'),
      TextButton(onPressed: hasMore ? () => changeFeed(() => page += 1, reset: false) : null, child: const Text('Older')),
    ]),
  ]));
}

class MetricTile extends StatelessWidget {
  const MetricTile({super.key, required this.value, required this.label, required this.icon});
  final String value;
  final String label;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Panel(padding: const EdgeInsets.all(10), child: Column(
    crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, size: 17, color: navySoft), const SizedBox(height: 5),
      FittedBox(fit: BoxFit.scaleDown, child: Text(value, style: Theme.of(context).textTheme.headlineSmall)),
      Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: muted)),
    ],
  ));
}

class CallTile extends StatelessWidget {
  const CallTile({super.key, required this.entry, this.onOpen});
  final JsonRow entry;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final outgoing = entry['direction'] == 'outgoing';
    final (status, tint, ink) = switch (entry['status']) {
      'connected' => ('Connected', const Color(0xFFE5F2ED), const Color(0xFF255D4A)),
      'missed' => ('Missed', const Color(0xFFFBEDEB), const Color(0xFF78332D)),
      'not_answered' => ('Not answered', const Color(0xFFFAF0DD), const Color(0xFF624919)),
      _ => ('Awaiting device log', const Color(0xFFE8EEF8), navySoft),
    };
    return Panel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(outgoing ? Icons.north_east_rounded : Icons.south_west_rounded, color: ink, size: 18), const SizedBox(width: 9),
        Expanded(child: Text(entry['contactName'] as String, style: Theme.of(context).textTheme.titleMedium)),
        const SizedBox(width: 6),
        Flexible(child: DecoratedBox(decoration: BoxDecoration(color: tint, borderRadius: BorderRadius.circular(9)),
          child: Padding(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              child: Text(status, style: TextStyle(color: ink, fontSize: 11, fontWeight: FontWeight.w700))))),
      ]),
      const SizedBox(height: 5), Text('${entry['userName']} · ${outgoing ? 'Outgoing' : 'Incoming'}'),
      Text('${formatTime(entry['startedAt'])} · ${durationLabel(entry['duration'])}'),
      if (onOpen != null) TextButton.icon(onPressed: onOpen, icon: const Icon(Icons.headphones_outlined, size: 17), label: const Text('Open recording')),
    ]));
  }
}

class AccountEditor extends StatefulWidget {
  const AccountEditor({super.key, required this.api, this.user});
  final PortalApi api;
  final JsonRow? user;

  @override
  State<AccountEditor> createState() => _AccountEditorState();
}

class _AccountEditorState extends State<AccountEditor> {
  late final name = TextEditingController(text: widget.user?['name'] as String?);
  late final username = TextEditingController(text: widget.user?['username'] as String?);
  final password = TextEditingController();
  late bool active = widget.user?['active'] as bool? ?? true;
  bool saving = false;
  String? error;

  @override
  void dispose() { name.dispose(); username.dispose(); password.dispose(); super.dispose(); }

  Future<void> save() async {
    setState(() { saving = true; error = null; });
    try {
      final id = widget.user?['id'];
      await widget.api.send(id == null ? 'admin/staff' : 'admin/staff/$id', method: id == null ? 'POST' : 'PATCH', payload: {
        'name': name.text, 'username': username.text, 'active': active,
        if (id == null || password.text.isNotEmpty) 'password': password.text,
      });
      if (mounted) Navigator.pop(context, true);
    } catch (failure) {
      if (mounted) setState(() { error = describeError(failure); saving = false; });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.user == null ? 'Create staff account' : 'Edit staff account'),
    content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      TextField(controller: name, enabled: !saving, decoration: const InputDecoration(labelText: 'Display name')),
      const SizedBox(height: 9), TextField(controller: username, enabled: !saving, autocorrect: false,
        decoration: const InputDecoration(labelText: 'Username')),
      const SizedBox(height: 9), TextField(controller: password, enabled: !saving, obscureText: true, enableSuggestions: false, autocorrect: false,
        decoration: InputDecoration(labelText: widget.user == null ? 'Password' : 'New password (optional)', helperText: 'At least 12 characters')),
      if (widget.user != null) SwitchListTile(contentPadding: EdgeInsets.zero, value: active,
        title: const Text('Account active'), subtitle: const Text('Turning this off revokes staff sessions.'),
        onChanged: saving ? null : (value) => setState(() => active = value)),
      if (error != null) InlineNotice(error!, error: true),
    ])),
    actions: [TextButton(onPressed: saving ? null : () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: saving ? null : save, child: Text(saving ? 'Saving…' : 'Save account'))],
  );
}

class RecordingDialog extends StatefulWidget {
  const RecordingDialog({super.key, required this.entry, required this.playing});
  final JsonRow entry;
  final ValueNotifier<bool> playing;

  @override
  State<RecordingDialog> createState() => _RecordingDialogState();
}

class _RecordingDialogState extends State<RecordingDialog> {
  bool busy = false;
  String? message;
  bool error = false;

  Future<void> action(bool save) async {
    setState(() { busy = true; message = null; error = false; });
    try {
      final id = widget.entry['id'];
      if (save) {
        final saved = await device.invokeMethod<bool>('save', {'id': id, 'mime': widget.entry['recordingType']});
        if (saved == true && mounted) setState(() => message = 'Recording saved to your selected location.');
      } else if (widget.playing.value) {
        await device.invokeMethod('stopAudio');
        if (mounted) widget.playing.value = false;
      } else {
        await device.invokeMethod('play', {'id': id});
        if (mounted) widget.playing.value = true;
      }
    } catch (failure) {
      if (mounted) setState(() { message = describeError(failure); error = true; });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    icon: const Icon(Icons.graphic_eq_rounded, color: navySoft),
    title: Text(widget.entry['contactName'] as String),
    content: Column(mainAxisSize: MainAxisSize.min, children: [
      Text('${widget.entry['userName']} · ${durationLabel(widget.entry['duration'])}', textAlign: TextAlign.center),
      Text(formatTime(widget.entry['startedAt']), textAlign: TextAlign.center), const SizedBox(height: 14),
      ValueListenableBuilder<bool>(valueListenable: widget.playing, builder: (context, playing, _) =>
        FilledButton.icon(onPressed: busy ? null : () => action(false), icon: Icon(playing ? Icons.stop : Icons.play_arrow),
          label: Text(playing ? 'Stop playback' : 'Play recording'))),
      TextButton.icon(onPressed: busy ? null : () => action(true), icon: const Icon(Icons.download_outlined), label: const Text('Download audio')),
      if (busy) const LinearProgressIndicator(),
      if (message != null) InlineNotice(message!, error: error),
    ]),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
  );
}
