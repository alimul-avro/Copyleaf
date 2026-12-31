import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Clip, View;
import 'package:url_launcher/url_launcher.dart';

import '../app_model.dart';
import '../core/updates.dart';
import '../core/version.dart';
import '../core/store.dart';
import '../platform/native.dart';
import '../sync/lan_sync.dart';
import '../sync/oauth.dart';
import 'common.dart';
import 'pairing.dart';
import 'theme.dart';

/// A title and a panel of rows.
class _Section extends StatelessWidget {
  const _Section(this.title, this.rows);
  final String title;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
          padding: const EdgeInsets.only(top: 22, bottom: 8),
          child: Text(title, style: TextStyle(fontWeight: FontWeight.w600, color: c.muted))),
      Material(
        color: c.panel,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(children: [
            for (final (i, r) in rows.indexed) ...[if (i > 0) Divider(height: 1, color: c.line), r],
          ]),
        ),
      ),
    ]);
  }
}

class _Row extends StatelessWidget {
  const _Row(this.title, this.note, this.control, {this.icon, this.noteColor});
  final String title;
  final String? note;
  final Widget control;
  final IconData? icon;
  final Color? noteColor;

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 11),
      child: Row(spacing: 14, children: [
        if (icon != null) Icon(icon, size: 21, color: c.accent),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
            if (note != null) Text(note!, style: TextStyle(fontSize: 13, color: noteColor ?? c.muted)),
          ]),
        ),
        control,
      ]),
    );
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _autostart = false;

  @override
  void initState() {
    super.initState();
    Native.autostart().then((v) => mounted ? setState(() => _autostart = v) : null);
  }

  Widget _choice<T>(T value, Map<T, String> all, void Function(T) set) => DropdownButton<T>(
        value: value,
        underline: const SizedBox(),
        borderRadius: BorderRadius.circular(10),
        style: DefaultTextStyle.of(context).style,
        items: [for (final e in all.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
        onChanged: (v) => v == null ? null : set(v),
      );

  @override
  Widget build(BuildContext context) {
    final m = AppScope.of(context), c = Leaf.of(context);
    final limits = {for (final n in {100, 500, 1000, 5000, 20000, m.historyLimit}.toList()..sort()) n: '$n clips'};
    return ListView(padding: const EdgeInsets.fromLTRB(20, 18, 20, 32), children: [
      Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('Settings', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
            _Section('Phone and PC', [
              _Row(
                  m.anySync ? 'Sync is on' : 'Sync is off',
                  m.anySync ? syncStatus(m) : 'Send clips between your phone and PC, encrypted, over your Wi-Fi or free storage.',
                  FilledButton(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SyncPage())),
                      child: Text(m.anySync ? 'Manage' : 'Set up')),
                  icon: Icons.cloud_outlined),
            ]),
            _Section('Look', [
              _Row('Theme', null,
                  _choice(m.themeMode, const {ThemeMode.system: 'Same as the device', ThemeMode.light: 'Light', ThemeMode.dark: 'Dark'},
                      (v) => m.themeMode = v)),
            ]),
            _Section('Clips', [
              if (Native.isWindows)
                _Row('Save what I copy', 'Turn this off to copy something without keeping it.',
                    Switch(value: !m.paused, onChanged: (v) => m.paused = !v)),
              _Row('Keep in history', 'Older clips are deleted. Pinned clips and folders stay.',
                  _choice(m.historyLimit, limits, (v) => m.historyLimit = v)),
              _Row(
                  'Formatting',
                  'For everything you copy from now on.',
                  _choice(
                      m.formatting,
                      const {Formatting.keep: 'Keep', Formatting.simplify: 'Simplify', Formatting.remove: 'Remove'},
                      (v) => m.formatting = v)),
              _Row(
                  'Copy sound',
                  m.copySound == CopySound.own ? m.ownSoundName : 'Plays when a clip is saved or copied.',
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(
                        tooltip: 'Play the sound',
                        onPressed: m.copySound == CopySound.off ? null : m.playCopySound,
                        icon: const Icon(Icons.volume_up_outlined, size: 20)),
                    // Null stands for the last choice, which opens the file picker.
                    DropdownButton<CopySound?>(
                      value: m.copySound,
                      underline: const SizedBox(),
                      borderRadius: BorderRadius.circular(10),
                      style: DefaultTextStyle.of(context).style,
                      items: [
                        for (final s in CopySound.values)
                          if (s != CopySound.own || m.ownSoundName != null) DropdownMenuItem(value: s, child: Text(s.label)),
                        const DropdownMenuItem(value: null, child: Text('Choose a file…')),
                      ],
                      onChanged: (v) => v == null ? attempt(context, m.chooseOwnSound) : m.copySound = v,
                    ),
                  ])),
              _Row(
                  'Clear history',
                  'Deletes every clip that is not pinned or in a folder.',
                  OutlinedButton(
                      onPressed: () async {
                        if (await confirm(context, 'Clear the history?',
                            "This deletes the clips on all your devices. It can't be undone.", 'Clear')) {
                          m.store.clearHistory();
                        }
                      },
                      child: const Text('Clear'))),
            ]),
            if (!Native.isPhone)
              _Section('Screenshots and recordings', [
                _Row('After a screenshot', 'Applies to all three kinds.',
                    _choice(m.afterShot, {for (final a in AfterShot.values) a: a.label}, (v) => m.afterShot = v)),
                _Row('Folder for screenshots', m.shotFolder,
                    OutlinedButton(onPressed: () => attempt(context, m.chooseShotFolder), child: const Text('Change'))),
                _Row('Folder for recordings', m.recordingFolder,
                    OutlinedButton(onPressed: () => attempt(context, m.chooseRecordingFolder), child: const Text('Change'))),
              ]),
            if (!Native.isPhone)
              _Section('Shortcuts', [
                for (final k in m.hotkeys)
                  _Row(
                      k.name,
                      !m.busyHotkeys.contains(k.id)
                          ? null
                          : k.key == 0x2c && k.mods == 0
                              ? 'Windows opens its Snipping Tool with this key. Choose a different one, or turn that off in the Windows keyboard settings and restart Copyleaf.'
                              : 'Another program uses this shortcut. Choose a different one.',
                      OutlinedButton(
                          onPressed: () async {
                            final n = await showDialog<Hotkey>(context: context, builder: (_) => _HotkeyDialog(k));
                            if (n != null) await m.setHotkey(n);
                          },
                          child: Text(k.label)),
                      noteColor: Theme.of(context).colorScheme.error),
              ]),
            if (Native.isWindows)
              _Section('Windows', [
                _Row(
                    'Start with Windows',
                    'Copyleaf waits in the tray.',
                    Switch(
                        value: _autostart,
                        onChanged: (v) async {
                          await attempt(context, () => Native.setAutostart(v));
                          final now = await Native.autostart();
                          if (mounted) setState(() => _autostart = now);
                        })),
              ]),
            const _UpdateSection(),
            if (Native.isPhone)
              const _Section('Save faster', [
                _Row('Quick tile', 'Add the Copyleaf tile to your quick settings, then save from any app with one tap.', SizedBox(),
                    icon: Icons.touch_app_outlined),
                _Row('Share menu', 'Share text or a picture from any app and choose Copyleaf.', SizedBox(), icon: Icons.share_outlined),
              ]),
            const SizedBox(height: 24),
            Row(spacing: 10, children: [
              const LeafMark(size: 22),
              Expanded(child: Text('Copyleaf $appVersion, open source under the MIT license', style: TextStyle(fontSize: 13, color: c.muted))),
              TextButton(
                  onPressed: () => showLicensePage(context: context, applicationName: 'Copyleaf', applicationVersion: appVersion),
                  child: const Text('Licenses')),
            ]),
          ]),
        ),
      ),
    ]);
  }
}

class _UpdateSection extends StatelessWidget {
  const _UpdateSection();

  @override
  Widget build(BuildContext context) {
    final m = AppScope.of(context), v = m.updateVersion;
    final (note, name, run) = switch (m.updateStep) {
      UpdateStep.idle => (null, 'Check now', m.checkForUpdate),
      UpdateStep.checking => ('Looking for a new version', 'Check now', null),
      UpdateStep.current => ('This is the newest version.', 'Check now', m.checkForUpdate),
      UpdateStep.downloading => ('Downloading version $v, ${(m.updatePart * 100).round()}%', 'Check now', null),
      UpdateStep.ready => ('Version $v is ready.', Native.isPhone ? 'Install' : 'Restart to update', m.installUpdate),
      UpdateStep.ask => ('Allow Copyleaf to install its updates, then come back.', 'Allow', () async {
          await Native.allowUpdates();
          m.updateStep = UpdateStep.ready;
        }),
      UpdateStep.failed => (m.updateProblem, 'Open downloads', () async {
          await launchUrl(Uri.parse(releasesPage), mode: LaunchMode.externalApplication);
          m.updateStep = UpdateStep.idle;
        }),
    };
    return _Section('Updates', [
      _Row(
          'Update automatically',
          'Asks GitHub for a new version once a day${Native.isPhone ? ', on Wi-Fi only,' : ''} and installs it while you aren\'t using Copyleaf.',
          Switch(value: m.autoUpdate, onChanged: (v) => m.autoUpdate = v)),
      _Row('Version $appVersion', note,
          OutlinedButton(onPressed: run == null ? null : () => attempt(context, run), child: Text(name)),
          noteColor: m.updateStep == UpdateStep.failed ? Theme.of(context).colorScheme.error : null),
    ]);
  }
}

class _HotkeyDialog extends StatefulWidget {
  const _HotkeyDialog(this.start);
  final Hotkey start;
  @override
  State<_HotkeyDialog> createState() => _HotkeyDialogState();
}

class _HotkeyDialogState extends State<_HotkeyDialog> {
  late Hotkey _key = widget.start.change(enabled: true);

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context);
    // A plain letter as a system-wide shortcut would make it impossible to type that letter.
    final ok = _key.mods & ~Hotkey.shift != 0 || _key.key == 0x2c || _key.key >= 0x70 && _key.key <= 0x87;
    return AlertDialog(
      title: Text(widget.start.name),
      content: Focus(
        autofocus: true,
        onKeyEvent: (_, e) {
          // Windows reports Print Screen only when the key goes up.
          final code = Hotkey.codeFor(e.logicalKey);
          if (code == null || (e is! KeyDownEvent && code != 0x2c)) return KeyEventResult.ignored;
          final k = HardwareKeyboard.instance;
          setState(() => _key = _key.change(
              key: code,
              mods: (k.isControlPressed ? Hotkey.ctrl : 0) |
                  (k.isAltPressed ? Hotkey.alt : 0) |
                  (k.isShiftPressed ? Hotkey.shift : 0) |
                  (k.isMetaPressed ? Hotkey.win : 0)));
          return KeyEventResult.handled;
        },
        child: SizedBox(
          width: 340,
          child: Column(mainAxisSize: MainAxisSize.min, spacing: 14, children: [
            const Text('Press the new keys.'),
            Container(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                decoration: BoxDecoration(border: Border.all(color: c.accent, width: 2), borderRadius: BorderRadius.circular(10)),
                child: Text(_key.label, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600))),
            if (!ok) const Text('Add Ctrl, Alt or the Windows key.'),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, widget.start.change(enabled: false)), child: const Text('Turn off')),
        TextButton(
            onPressed: () => Navigator.pop(context, Hotkey.defaults.firstWhere((d) => d.id == widget.start.id)), child: const Text('Reset')),
        FilledButton(onPressed: ok ? () => Navigator.pop(context, _key) : null, child: const Text('Save')),
      ],
    );
  }
}

const koofrUrl = 'https://app.koofr.net/dav/Koofr';

String placeName(SyncPlace? p) => switch (p) {
      SyncPlace.oneDrive => 'your OneDrive',
      SyncPlace.dropbox => 'your Dropbox',
      SyncPlace.googleDrive => 'your Google Drive',
      SyncPlace.webDav => 'your WebDAV storage',
      SyncPlace.folder => 'your sync folder',
      null => '',
    };

String lanStatus(LanDevice d) => d.connected
    ? 'Connected, in real time'
    : d.off
        ? 'Disconnected'
    : d.offThere
        ? 'Disconnected on ${d.name}'
    : d.rejected
        ? 'Removed on the PC. Connect it again.'
        : d.lastSeen == null
            ? 'Not connected now'
            : 'Last connected ${ago(d.lastSeen!.millisecondsSinceEpoch)}';

String syncStatus(AppModel m) {
  if (!m.syncOn && m.lan.devices.isNotEmpty) {
    final on = m.lan.devices.where((d) => d.connected).map((d) => d.name).join(', ');
    return on.isEmpty ? 'Waiting for your other devices on this network' : 'Connected to $on';
  }
  if (m.syncError case final e?) return e;
  final t = m.lastSync;
  return t == null ? 'Syncing now' : 'Synced ${ago(t.millisecondsSinceEpoch)}';
}

/// Shown while Android may stop the connection to save battery.
class _BatteryRow extends StatefulWidget {
  const _BatteryRow();
  @override
  State<_BatteryRow> createState() => _BatteryRowState();
}

class _BatteryRowState extends State<_BatteryRow> {
  bool _saved = false;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: _check);
    _check();
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    final v = await Native.batterySaved();
    if (mounted) setState(() => _saved = v);
  }

  @override
  Widget build(BuildContext context) => !_saved
      ? const SizedBox()
      : _Row('Stay connected with the screen off', 'Your phone may end the connection to save battery.',
          TextButton(onPressed: () => attempt(context, Native.askBattery), child: const Text('Allow')),
          icon: Icons.battery_saver_outlined);
}

class SyncPage extends StatelessWidget {
  const SyncPage({super.key});

  @override
  Widget build(BuildContext context) {
    final m = AppScope.of(context), c = Leaf.of(context);
    final devices = <String, (bool, int)>{};
    for (final x in m.store.list(const EverythingView())) {
      final old = devices[x.device];
      if (old == null || x.created > old.$2) devices[x.device] = (x.onPhone, x.created);
    }
    devices.putIfAbsent(m.store.deviceName, () => (m.store.isPhone, 0));
    final bad = m.syncError != null;
    return Scaffold(
      appBar: AppBar(title: const Text('Sync', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 20))),
      body: ListView(padding: const EdgeInsets.fromLTRB(20, 4, 20, 32), children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(spacing: 14, children: [
                const LeafMark(size: 40),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(
                        !m.syncOn
                            ? 'Keep your devices in step'
                            : bad
                                ? "Sync isn't working"
                                : m.syncing || m.lastSync == null
                                    ? 'Syncing'
                                    : 'Everything is up to date',
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                    Text(
                        m.syncOn
                            ? bad
                                ? m.syncError!
                                : '${m.store.list(const EverythingView()).length} clips, in ${placeName(m.syncPlace)}'
                            : 'Connect them over your network, through free storage, or both.',
                        style: TextStyle(color: bad ? Theme.of(context).colorScheme.error : c.muted)),
                  ]),
                ),
                if (m.syncOn) IconButton(tooltip: 'Sync now', onPressed: m.syncing ? null : m.syncNow, icon: const Icon(Icons.sync)),
              ]),
              _Section('Real time, on the same network', [
                for (final d in m.lan.devices)
                  _Row(
                      d.name,
                      lanStatus(d),
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        if (!d.rejected)
                          TextButton(onPressed: () => m.lan.setOff(d, !d.off), child: Text(d.off ? 'Connect' : 'Disconnect')),
                        IconButton(
                            tooltip: 'Remove ${d.name}',
                            onPressed: () async {
                              if (await confirm(context, 'Remove ${d.name}?',
                                  'Both devices keep the clips they have. To connect again, you allow it on both.', 'Remove')) {
                                await m.lan.remove(d);
                              }
                            },
                            icon: const Icon(Icons.delete_outline, size: 20)),
                      ]),
                      icon: d.isPhone ? Icons.smartphone : Icons.desktop_windows_outlined,
                      noteColor: d.connected ? c.accent : null),
                LookAround(
                    builder: (context, found) => Column(children: [
                          for (final p in found)
                            _Row(p.name, 'Found on this network',
                                FilledButton(onPressed: () => askToJoin(context, p), child: const Text('Connect')),
                                icon: Icons.desktop_windows_outlined),
                          if (found.isEmpty && !m.lan.devices.any((d) => d.isHub))
                            _Row(Native.isPhone ? 'Looking for your PC' : 'Looking for other PCs',
                                'Open Copyleaf on it, on the same Wi-Fi or network.', const SizedBox(),
                                icon: Icons.wifi_find),
                          if (Native.isPhone && m.lan.devices.any((d) => d.isHub)) const _BatteryRow(),
                        ])),
                if (Native.isPhone) ...[
                  _Row("PC doesn't appear?", 'On the PC, open Sync and choose Show code.',
                      TextButton(onPressed: () => joinDevice(context), child: const Text('Scan a code')),
                      icon: Icons.qr_code_scanner),
                ] else ...[
                  _Row('Let devices find this PC', 'You still allow each new one. If Windows asks about the firewall, choose Allow.',
                      Switch(value: m.findable, onChanged: (v) => m.findable = v),
                      icon: Icons.wifi_tethering),
                  _Row("Phone doesn't find this PC?", 'Show a code for it to scan, or copy the code for another PC.',
                      TextButton(onPressed: () => showPairingCode(context), child: const Text('Show code')),
                      icon: Icons.qr_code_2),
                  _Row('Join another PC by code', 'Paste the code that the other PC shows.',
                      TextButton(onPressed: () => joinDevice(context), child: const Text('Join')), icon: Icons.add_link),
                ],
                _Row('Copy new clips here', 'Puts a clip from another device on this clipboard, ready to paste.',
                    Switch(value: m.copyArrivals, onChanged: (v) => m.copyArrivals = v),
                    icon: Icons.content_paste_go),
              ]),
              _Section('Through free storage, from anywhere', [
                _place(context, m, SyncPlace.googleDrive, 'Google Drive', 'Up to 15 GB free, with your Google account',
                    service: OAuthService.google),
                _place(context, m, SyncPlace.webDav, 'Koofr', 'Up to 10 GB free, with an app password', url: koofrUrl),
                _place(context, m, SyncPlace.oneDrive, 'OneDrive', 'Up to 5 GB free, with your Microsoft account',
                    service: OAuthService.microsoft),
                _place(context, m, SyncPlace.dropbox, 'Dropbox', 'Up to 2 GB free', service: OAuthService.dropbox),
                _place(context, m, SyncPlace.webDav, 'Other WebDAV', 'Nextcloud, ownCloud and others'),
                if (!Native.isPhone) _place(context, m, SyncPlace.folder, 'Folder', 'A folder that another program syncs'),
              ]),
              if (m.syncOn)
                _Section('Devices with saved clips', [
                  for (final MapEntry(key: name, value: (phone, last)) in devices.entries)
                    _Row(name == m.store.deviceName ? '$name (this one)' : name, last == 0 ? 'No clips yet' : 'Last clip ${ago(last)}', const SizedBox(),
                        icon: phone ? Icons.smartphone : Icons.desktop_windows_outlined),
                ]),
              const _Section('Privacy', [
                _Row('Always encrypted', 'Clips are locked before they leave this device, on your network and in the cloud.', SizedBox(),
                    icon: Icons.lock_outline),
              ]),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _place(BuildContext context, AppModel m, SyncPlace p, String name, String note,
      {OAuthService? service, String? url}) {
    final on = m.syncPlace == p && (p != SyncPlace.webDav || (m.syncUrl == koofrUrl) == (url == koofrUrl));
    final ready = service?.available ?? true;
    return _Row(
        name,
        ready ? note : "This build has no ${service!.name} sign-in yet. See docs/cloud-sync.md.",
        on
            ? TextButton(
                onPressed: () async {
                  if (await confirm(context, 'Stop syncing on this device?',
                      'Your clips stay here and in ${placeName(p)}. New clips stay on this device.', 'Stop')) {
                    await m.disconnectSync();
                  }
                },
                child: const Text('Turn off'))
            : TextButton(
                onPressed: m.syncPlace != null || !ready
                    ? null
                    : () => showDialog<void>(context: context, barrierDismissible: false, builder: (_) => _Connect(p, name, service: service, url: url)),
                child: const Text('Connect')),
        icon: p == SyncPlace.folder ? Icons.folder_outlined : Icons.cloud_outlined);
  }
}

class _Connect extends StatefulWidget {
  const _Connect(this.place, this.name, {this.service, this.url});
  final SyncPlace place;
  final OAuthService? service;

  /// Set when the WebDAV address is known.
  final String? url;
  final String name;
  @override
  State<_Connect> createState() => _ConnectState();
}

class _ConnectState extends State<_Connect> {
  late final _url = TextEditingController(text: widget.url);
  final _user = TextEditingController(), _secret = TextEditingController();
  final _password = TextEditingController(), _pasted = TextEditingController();
  DeviceSignIn? _signingIn;
  final _dropbox = DropboxSignIn();
  DeviceCode? _code;
  String? _token, _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.service?.deviceUrl != null) unawaited(_signIn());
  }

  @override
  void dispose() {
    _signingIn?.cancel();
    for (final t in [_url, _user, _secret, _password, _pasted]) {
      t.dispose();
    }
    super.dispose();
  }

  Future<void> _signIn() async {
    final g = _signingIn = DeviceSignIn(widget.service!);
    try {
      final code = await g.start();
      if (!mounted) return;
      setState(() => _code = code);
      final t = await g.finish(code);
      if (mounted) setState(() => _token = t);
    } on Exception catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _useDropboxCode() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final t = await _dropbox.finish(_pasted.text);
      if (mounted) setState(() => _token = t);
    } on Exception catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _connect() async {
    if (_password.text.length < 8) return setState(() => _error = 'Use at least 8 characters for the sync password.');
    setState(() {
      _busy = true;
      _error = null;
    });
    final nav = Navigator.of(context);
    try {
      await AppScope.read(context).connectSync(
          widget.place,
          switch (widget.place) {
            SyncPlace.googleDrive || SyncPlace.oneDrive || SyncPlace.dropbox => {'token': _token!},
            SyncPlace.webDav => {'url': _url.text.trim(), 'user': _user.text.trim(), 'password': _secret.text},
            SyncPlace.folder => {'path': _url.text.trim()},
          },
          _password.text);
      nav.pop();
    } on Exception catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final code = _code, account = widget.service != null, dropbox = widget.place == SyncPlace.dropbox;
    final ready = !account || _token != null;
    Widget field(TextEditingController t, String label, {bool secret = false, String? hint}) => TextField(
        controller: t,
        obscureText: secret,
        enabled: !_busy,
        autocorrect: false,
        decoration: InputDecoration(labelText: label, hintText: hint),
        onSubmitted: (_) => ready ? _connect() : null);
    return AlertDialog(
      title: Text('Connect ${widget.name}'),
      scrollable: true,
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 14, children: [
          if (dropbox && _token == null) ...[
            const Text('Open Dropbox, choose Allow, and copy the code that it shows.'),
            FilledButton.icon(
                onPressed: () => launchUrl(_dropbox.url, mode: LaunchMode.externalApplication),
                icon: const Icon(Icons.open_in_new, size: 18),
                label: const Text('Open Dropbox')),
            TextField(
                controller: _pasted,
                enabled: !_busy,
                autocorrect: false,
                decoration: const InputDecoration(labelText: 'Code from Dropbox'),
                onSubmitted: (_) => _useDropboxCode()),
            OutlinedButton(onPressed: _busy ? null : _useDropboxCode, child: const Text('Use this code')),
            const Text('Copyleaf only gets its own folder, Apps/Copyleaf.'),
          ] else if (account && _token == null) ...[
            if (code == null)
              if (_error == null) const Center(child: CircularProgressIndicator()) else const SizedBox()
            else ...[
              const Text('Open the sign-in page and type this code:'),
              Center(child: SelectableText(code.userCode, style: mono.copyWith(fontSize: 26, fontWeight: FontWeight.w600))),
              FilledButton.icon(
                  onPressed: () async {
                    await Native.writeClipboard(textClip(code.userCode));
                    await launchUrl(code.url, mode: LaunchMode.externalApplication);
                  },
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: const Text('Copy the code and open the page')),
              const Text('Copyleaf only gets its own folder. It never sees your other files.'),
            ],
          ] else ...[
            if (account) Text('${widget.name} is connected. Now choose a sync password.'),
            if (widget.place == SyncPlace.webDav) ...[
              if (widget.url == null)
                field(_url, 'WebDAV address', hint: 'https://')
              else ...[
                const Text('In Koofr, open Preferences from your picture, then Password. Under App passwords, generate one for Copyleaf.'),
                TextButton.icon(
                    onPressed: () =>
                        launchUrl(Uri.parse('https://app.koofr.net/app'), mode: LaunchMode.externalApplication),
                    icon: const Icon(Icons.open_in_new, size: 18),
                    label: const Text('Open Koofr')),
              ],
              field(_user, widget.url == null ? 'User name' : 'Koofr email'),
              field(_secret, 'App password', secret: true),
            ],
            if (widget.place == SyncPlace.folder) field(_url, 'Folder path', hint: r'C:\Users\you\Dropbox\Copyleaf'),
            field(_password, 'Sync password', secret: true),
            const Text('Use the same sync password on your other device. If you forget it, the synced copies can\'t be opened.'),
          ],
          if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        if (ready) FilledButton(onPressed: _busy ? null : _connect, child: Text(_busy ? 'Connecting…' : 'Connect')),
      ],
    );
  }
}
