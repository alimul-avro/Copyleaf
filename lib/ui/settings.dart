import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Clip, View;
import 'package:url_launcher/url_launcher.dart';

import '../app_model.dart';
import '../core/features.dart';
import '../core/store.dart';
import '../core/updates.dart';
import '../core/version.dart';
import '../files/budget.dart';
import '../lang/translator.dart';
import '../platform/native.dart';
import '../sync/lan_sync.dart';
import '../sync/oauth.dart';
import 'captures.dart';
import 'cleanup.dart';
import 'common.dart';
import 'files/tools.dart' show askToShare;
import 'pairing.dart';
import 'theme.dart';
import 'translate.dart';
import 'workspace.dart';
import '../core/device_names.dart';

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
  const _Row(this.title, this.note, this.control, {this.icon, this.noteColor, this.tip});
  final String title;
  final String? note;
  final Widget control;
  final IconData? icon;
  final Color? noteColor;

  /// A short explanation. Without it, the one in [settingTips] for this title.
  final String? tip;

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 11),
      child: Row(spacing: 14, children: [
        if (icon != null) Icon(icon, size: 21, color: c.accent),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600))),
              if (tip ?? settingTips[title] case final t?) Tip(t, about: title),
            ]),
            if (note != null) Text(note!, style: TextStyle(fontSize: 13, color: noteColor ?? c.muted)),
          ]),
        ),
        control,
      ]),
    );
  }
}

/// A small icon that explains a setting: point at it, or tap it.
class Tip extends StatelessWidget {
  const Tip(this.text, {super.key, required this.about});
  final String text, about;

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context);
    return Tooltip(
      message: text,
      triggerMode: TooltipTriggerMode.tap,
      showDuration: const Duration(seconds: 12),
      preferBelow: true,
      constraints: const BoxConstraints(maxWidth: 300),
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: c.text, borderRadius: BorderRadius.circular(8)),
      textStyle: TextStyle(fontFamily: 'Instrument Sans', fontSize: 13, height: 1.4, color: c.bg),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 8, vertical: Native.isPhone ? 6 : 1),
        child: Icon(Icons.info_outline, size: 17, color: c.muted, semanticLabel: 'About $about'),
      ),
    );
  }
}

/// What each setting does, in plain words. By the title of its row.
const settingTips = {
  'Speed and battery': 'Choose how hard Copyleaf may work. Auto fits itself: it does more on a strong PC, and waits when the battery is low or the device is busy. It never turns a feature on or off.',
  'Files at once': 'How many files travel at the same time. More is faster on a good network, and keeps the device busier.',
  'Folder sizes by themselves': 'Adds up each folder that you look at. Off: open the menu of a folder and choose Calculate the size.',
  'Previews by themselves': 'Shows small pictures in lists of files. Off: you see only a sign for each kind of file.',
  'Refresh the search list': 'How often Copyleaf reads the names in your shared folders again. Searches stay correct, because it checks what it finds.',
  'Look for changes in synced folders': 'How often folders in step are compared. Only by hand uses nothing until you choose Sync now.',
  'Open things in': 'Tabs keep several folders, pictures and tools open side by side, as in a browser. One page shows one thing at a time, and Back returns.',
  'Check every copy': 'Reads each copied file again and compares it with the original, so that nothing is damaged on the way. Off is a little faster.',
  'Keep deleted files': 'Files that you delete in Copyleaf wait in a bin for this long, in case you want them back. Then they are deleted for good.',
  'Shortcuts inside Copyleaf': 'The keys that work while you use Copyleaf, such as the ones to copy files, change tabs and finish a screenshot. Change or turn off each of them.',
  'Group clips by device': 'Shows the newest clips of each device under its name. Choose a name to open or close its group. Off: all clips are in one list, newest first.',
  'Clean up': 'Shows what takes space: cache, screenshots, recordings and the bin. Delete all of it or only what you choose.',
  'Saved screenshots and recordings': 'All your screenshots and screen recordings in one place. Look, edit, cut, or delete some or all of them.',
  'Connect my devices': 'Lets Copyleaf find and talk to your phone and PCs on your own network. Off: it uses no network at all, except for updates and free storage that you set up.',
  'Share clips between devices': 'Copy on one device, paste on another. Off: your devices stay connected for files, but clips stay where they are.',
  'File manager': 'A place to browse, copy, move, rename, delete and search files, on this device and on your others. Off: nothing about files runs.',
  'Share this PC': 'Lets your own connected devices open the files here. You share all drives, or pick drives and folders yourself. Off: nobody can open any file here.',
  'Share this phone': 'Lets your own connected devices open the files here. You share all storage, or pick folders yourself. Off: nobody can open any file here.',
  'Keep folders in step': 'Keeps the same files in a folder here and a folder on another device. Off: nothing is compared or copied by itself.',
  'Fast search': 'Remembers the names in your shared folders, so that searches answer at once. Off: a search looks through the folder each time, which is slower but uses nothing in between.',
  'Folder sizes': 'Shows how large each folder is. Off: folders show no size until you ask for one.',
  'Picture previews': 'Shows what is in a picture or video before you open it. Off: lists are lighter and use less memory.',
  'Screenshots': 'Takes pictures of the screen with a shortcut. Off: its shortcuts are free for other programs.',
  'Screen recording': 'Records the screen as a video. Off: its shortcuts are free for other programs.',
  'Text from pictures': 'Reads words in a picture or on the screen, so that you can copy them. It happens on this device.',
  'Translation': 'Translates on this PC, without sending your text anywhere. Off: its memory is free, and its shortcuts work in other programs.',
  'Sync is on': 'Sync keeps the same clips on your PCs and phones. Copy on one, paste on the other.',
  'Sync is off': 'Sync keeps the same clips on your PCs and phones. Copy on one, paste on the other. Choose Set up to connect them.',
  'Theme': 'Light or dark colors. "Same as the device" follows what you chose for Windows or Android.',
  'Save what I copy': 'On: everything you copy is kept in Copyleaf, so you can use it again later. Off: copying works as usual, but nothing is kept.',
  'Keep in history': 'How many clips Copyleaf remembers. When it is full, the oldest one goes. Pin a clip or move it to a folder to keep it for good.',
  'Formatting': 'Formatting is bold, colors, links and fonts. Keep saves text as it looks. Simplify keeps only basics such as bold and links. Remove saves plain text.',
  'Copy sound': 'A short sound tells you that something was copied. Choose Off for silence, or your own sound file.',
  'Clear history': 'Empties the list of clips to start fresh. Pinned clips and clips in folders are not touched.',
  'After a screenshot': '"Copy and keep" lets you paste it and find it later. "Only copy" lets you paste it once and keeps nothing. The last choice also puts a picture file in your folder.',
  'Show notifications': 'A small bubble near the clock shows what was just copied, captured or received. It goes away by itself. Choose it to open Copyleaf or the file.',
  'Folder for screenshots': 'Where picture files go when you save a screenshot. Choose any folder, also on another drive.',
  'Folder for recordings': 'Where your screen videos go. Videos can be large, so choose a drive with enough space.',
  'Open the paste menu': 'Opens a small list of your clips where you type. Choose one to paste it there.',
  'Actions for the latest clip': 'Opens what you can do with the clip you copied last, such as change case, translate or save it.',
  'Screenshot of an area': 'Drag over a part of the screen to take a picture of it.',
  'Screenshot of the active window': 'Takes a picture of only the window you are using now.',
  'Screenshot of the full screen': 'Takes a picture of everything on your screens.',
  'Extract text from the screen': 'Drag over text that you can\'t select, such as in a picture or video. Copyleaf reads it and copies it as normal text.',
  'Translate the screen': 'Drag over text in any language, such as in a video, game or picture. The translation appears in its place and follows when the text changes. Press the same keys again to close it.',
  'Translate selected text or the latest clip': 'Select text in any app and press these keys. The translation opens beside it. With nothing selected, it translates what you copied last, also a screenshot. The selected text is copied on the way.',
  'Translate to': 'The language you want to read. Copyleaf finds out by itself which language a text is in.',
  'Translate that language to': 'For text that is already in the language above. With English above and Bangla here, English becomes Bangla, and everything else becomes English.',
  'Languages in pictures': 'Copyleaf looks for these languages when it reads a screenshot, a picture or your screen. Bangla and English come with the app. Others are downloaded once.',
  'Show live translations': '"Over the original" puts the translation where the text was. "In a box" keeps the original visible and shows the translation below it.',
  'Downloaded languages': 'The first time you use a language, Copyleaf downloads it for free and keeps it. After that it works without the internet, and your text never leaves this device.',
  'Record an area, or stop': 'Drag over a part of the screen to record it as a video. Press the same keys again to stop.',
  'Record the active window, or stop': 'Records only the window you are using now. Press the same keys again to stop.',
  'Record the full screen, or stop': 'Records the whole screen that your mouse is on. Press the same keys again to stop.',
  'Edit the latest clip': 'Opens the clip you copied last, so you can change its text or draw on its picture.',
  'Start with Windows': 'Copyleaf opens by itself when you turn on the PC and waits near the clock, so nothing you copy is missed.',
  'Update automatically': 'New versions add features and fix problems. Copyleaf installs them by itself while you aren\'t using it. Your clips and settings stay.',
  'Save my screenshots': 'Take a screenshot as usual. It appears in Copyleaf and on your connected PCs, ready to paste. Open it and choose Extract text to copy its words. Copyleaf uses only pictures from your screenshots folder.',
  'Save what I copy in other apps': 'Android hides the clipboard from apps in the background. With this on, Copyleaf notices that you chose Copy and saves it at once, as on a PC. Turn it off at any time.',
  'Quick tile': 'Swipe down from the top of the screen, choose the pencil to edit the tiles, and drag Copyleaf in. Then one tap saves what you copied.',
  'Share menu': 'In another app, choose Share and then Copyleaf. The text or picture is saved here.',
  'Let devices find this PC': 'Your phone and other PCs on the same network can see this PC by its name. Nobody connects until you choose Allow here.',
  'Copy new clips here': 'What you copy on another device is ready to paste here at once. Off: it only appears in the list.',
  "Phone doesn't find this PC?": 'Some networks hide devices from each other. Show a code here and scan it with Copyleaf on your phone.',
  "PC doesn't appear?": 'Some networks hide devices from each other. Scan the code that Copyleaf shows on your PC.',
  'Join another PC by code': 'On the other PC, choose Show code and copy its text. Paste it here to connect the two PCs.',
  'Looking for your PC': 'Your PC appears here by itself when Copyleaf is open on both and they use the same Wi-Fi.',
  'Looking for other PCs': 'Other PCs appear here by themselves when Copyleaf is open on both and they use the same network.',
  'Stay connected with the screen off': 'Phones stop apps to save battery. Allow this, so clips from your PC arrive while the phone is in your pocket.',
  'Google Drive': 'Uses your Google account to sync when your devices are on different networks.',
  'Koofr': 'A free online storage. Good for syncing when your devices are on different networks.',
  'OneDrive': 'Uses your Microsoft account to sync when your devices are on different networks.',
  'Dropbox': 'Uses your Dropbox account to sync when your devices are on different networks.',
  'Other WebDAV': 'For people who already have an online storage that supports WebDAV, such as Nextcloud.',
  'Folder': 'For people who already sync a folder with another program. Copyleaf puts its encrypted files there.',
  'Always encrypted': 'Your clips are scrambled with a key that only your devices have. Nobody else can read them on the way.',
};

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

  List<Widget> _custom(AppModel m) {
    final b = m.files.custom;
    return [
      _Row('Files at once', null, _choice(b.lanes, {for (final n in {1, 2, 3, 4, 6, 8, b.lanes}.toList()..sort()) n: '$n'}, (v) => m.files.change({'lanes': v}))),
      _Row('Folder sizes by themselves', null, Switch(value: b.sizes, onChanged: (v) => m.files.change({'sizes': v}))),
      _Row('Previews by themselves', null, Switch(value: b.thumbs, onChanged: (v) => m.files.change({'thumbs': v}))),
      _Row('Refresh the search list', null,
          _choice(b.index ? b.indexHours : 0, {0: 'Never', for (final n in {1, 6, 24, 48, b.indexHours}.toList()..sort()) n: n == 1 ? 'Every hour' : 'Every $n hours'},
              (v) => m.files.change({'index': v > 0, if (v > 0) 'indexHours': v}))),
      _Row('Look for changes in synced folders', null,
          _choice(b.syncMinutes, {for (final n in {0, 5, 15, 60, b.syncMinutes}.toList()..sort()) n: n == 0 ? 'Only by hand' : 'Every $n minutes'}, (v) => m.files.change({'syncMinutes': v}))),
    ];
  }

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
            _Section('Features', [
              for (final f in Feature.values)
                if (f.here)
                  _Row(
                      f.label,
                      m.chosen(f) && !m.on(f) ? 'Needs "${f.needs.firstWhere((n) => !m.on(n)).label}".' : f.note,
                      Switch(value: m.on(f), onChanged: f.needs.every(m.on) ? (v) => f == Feature.sharing && v ? askToShare(context, m.files) : m.turn(f, v) : null),
                      icon: f.icon),
            ]),
            _Section('Speed and storage', [
              _Row(
                  'Speed and battery',
                  m.files.budget.why.isEmpty || !m.files.running ? m.files.preset.note : 'Background work waits now, because ${m.files.budget.why}.',
                  _choice(m.files.preset, {for (final x in Preset.values) x: x.label}, (v) => m.files.preset = v)),
              if (m.files.preset == Preset.custom) ..._custom(m),
              _Row('Clean up', 'Cache, screenshots, recordings and the bin.', OutlinedButton(onPressed: () => openCleanUp(context), child: const Text('Open'))),
              _Row('Saved screenshots and recordings', 'Look, edit and delete.', OutlinedButton(onPressed: () => openCaptures(context), child: const Text('Open'))),
            ]),
            if (m.on(Feature.files))
              _Section('Files', [
                _Row('Check every copy', 'Compares each copy with the original.', Switch(value: m.files.check, onChanged: (v) => m.files.check = v)),
                _Row('Keep deleted files', 'In the bin, before they are deleted for good.',
                    _choice(m.files.binDays, {for (final n in {7, 30, 90, m.files.binDays}.toList()..sort()) n: '$n days'}, (v) => m.files.binDays = v)),
              ]),
            _Section('Look', [
              _Row('Open things in', null, _choice(m.tabs, const {true: 'Tabs', false: 'One page'}, (v) => m.tabs = v)),
              _Row('Theme', null,
                  _choice(m.themeMode, const {ThemeMode.system: 'Same as the device', ThemeMode.light: 'Light', ThemeMode.dark: 'Dark'},
                      (v) => m.themeMode = v)),
            ]),
            _Section('Clips', [
              _Row('Group clips by device', 'When your clips come from more than one device.', Switch(value: m.groupDevices, onChanged: (v) => m.groupDevices = v)),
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
              if (!Native.isPhone)
                _Row('Show notifications', 'A bubble near the clock when something is copied.',
                    Switch(value: m.bubbles, onChanged: (v) => m.bubbles = v)),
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
            if (m.on(Feature.screenshots) || m.on(Feature.recording))
              _Section('Screenshots and recordings', [
                if (m.on(Feature.screenshots)) _Row('After a screenshot', 'Applies to all three kinds.',
                    _choice(m.afterShot, {for (final a in AfterShot.values) a: a.label}, (v) => m.afterShot = v)),
                if (m.on(Feature.screenshots)) _Row('Folder for screenshots', m.shotFolder,
                    OutlinedButton(onPressed: () => attempt(context, m.chooseShotFolder), child: const Text('Change'))),
                if (m.on(Feature.recording)) _Row('Folder for recordings', m.recordingFolder,
                    OutlinedButton(onPressed: () => attempt(context, m.chooseRecordingFolder), child: const Text('Change'))),
              ]),
            if (!Native.isPhone && (m.on(Feature.translation) || m.on(Feature.extract))) const _LanguageSection(),
            if (!Native.isPhone)
              _Section('Shortcuts', [
                _Row('Shortcuts inside Copyleaf', 'For tabs, files and while you mark a part of the screen.',
                    OutlinedButton(onPressed: () => openPage(context, id: 'keys', title: 'Shortcuts', icon: Icons.keyboard_outlined, page: (_) => const KeysPage()), child: const Text('Change'))),
                for (final k in m.activeHotkeys)
                  _Row(
                      k.name,
                      !m.busyHotkeys.contains(k.id)
                          ? null
                          : k.key == 0x2c && k.mods == 0
                              ? 'Windows opens its Snipping Tool with this key. Choose a different one, or turn that off in the Windows keyboard settings and restart Copyleaf.'
                              : 'Another program uses this shortcut. Choose a different one.',
                      _keyButton(context, m, k),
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
              _Section('Save by itself', [
                _Row('Save my screenshots', 'New screenshots go into Copyleaf and onto the clipboard.',
                    Switch(value: m.autoShots, onChanged: (v) => attempt(context, () => m.setAutoShots(v)))),
                _Row(
                    'Save what I copy in other apps',
                    m.autoCopy ? 'On. Some apps may not tell Copyleaf about a copy.' : 'Without a tap on Save.',
                    Switch(
                        value: m.autoCopy,
                        onChanged: (v) async {
                          if (v &&
                              !await confirm(
                                  context,
                                  'Save what you copy by itself?',
                                  "Android opens its accessibility settings. Choose Copyleaf there and turn it on.\n\nAndroid warns that this gives full control. Copyleaf only notices that you chose Copy, and then reads the clipboard. It can't read your screen. Passwords that you copy are left out only when the app marks them as private.\n\nIf the switch is grey, open Copyleaf's App info, choose the three dots, and then Allow restricted settings.",
                                  'Open settings')) {
                            return;
                          }
                          if (context.mounted) await attempt(context, () => m.setAutoCopy(v));
                        })),
              ]),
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

class _LanguageSection extends StatefulWidget {
  const _LanguageSection();
  @override
  State<_LanguageSection> createState() => _LanguageSectionState();
}

class _LanguageSectionState extends State<_LanguageSection> {
  Translator? _translator;

  @override
  void initState() {
    super.initState();
    AppScope.read(context).translator.then((t) => mounted ? setState(() => _translator = t) : null);
  }

  @override
  Widget build(BuildContext context) {
    final m = AppScope.of(context), t = _translator;
    if (t == null) return const SizedBox();
    final all = t.languages, saved = t.saved;
    Widget choice(String code, void Function(String) set) => DropdownButton<String>(
          value: code,
          menuMaxHeight: 420,
          underline: const SizedBox(),
          borderRadius: BorderRadius.circular(10),
          style: DefaultTextStyle.of(context).style,
          items: [for (final l in {all.english, all.bangla, ...all.all}) DropdownMenuItem(value: l.code, child: Text(l.name))],
          onChanged: (v) => v == null ? null : set(v),
        );
    return _Section('Translation and text in pictures', [
      _Row('Translate to', 'From any language.', choice(m.translateTo, (v) => m.translateTo = v)),
      _Row('Translate that language to', 'For text that is in ${all.of(m.translateTo)} already.', choice(m.translateOther, (v) => m.translateOther = v)),
      _Row(
          'Languages in pictures',
          m.readLanguages.map((c) => '${all.of(c) ?? c}').join(', '),
          OutlinedButton(
              onPressed: () async {
                final v = await showDialog<List<String>>(context: context, builder: (_) => ReadLanguagesDialog(all, m.readLanguages));
                if (v != null) m.readLanguages = v;
              },
              child: const Text('Change'))),
      _Row(
            'Show live translations',
            'When you translate a part of the screen.',
            DropdownButton<bool>(
              value: m.liveOver,
              underline: const SizedBox(),
              borderRadius: BorderRadius.circular(10),
              style: DefaultTextStyle.of(context).style,
              items: const [DropdownMenuItem(value: true, child: Text('Over the original')), DropdownMenuItem(value: false, child: Text('In a box'))],
              onChanged: (v) => v == null ? null : m.liveOver = v,
            )),
      _Row(
          'Downloaded languages',
          saved.isEmpty ? 'None yet. They come when you need them.' : '${saved.length}, ${bytes(saved.values.fold(0, (a, b) => a + b))}',
          OutlinedButton(
              onPressed: () async {
                await showDialog<void>(context: context, builder: (_) => SavedLanguagesDialog(t));
                if (mounted) setState(() {});
              },
              child: const Text('Manage'))),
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
          tip: 'The version of Copyleaf you use now. Check now looks for a newer one.',
          noteColor: m.updateStep == UpdateStep.failed ? Theme.of(context).colorScheme.error : null),
    ]);
  }
}

Widget _keyButton(BuildContext context, AppModel m, Hotkey k) => OutlinedButton(
    onPressed: () async {
      final n = await showDialog<Hotkey>(context: context, builder: (_) => _HotkeyDialog(k));
      if (n != null) await m.setHotkey(n);
    },
    child: Text(k.label));

/// The shortcuts that work only inside Copyleaf.
class KeysPage extends StatelessWidget {
  const KeysPage({super.key});

  @override
  Widget build(BuildContext context) {
    final m = AppScope.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Shortcuts inside Copyleaf', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 20)), actions: [
        TextButton(
            onPressed: () async {
              if (await confirm(context, 'Reset these shortcuts?', 'All shortcuts on this page go back to how they were.', 'Reset')) await m.resetInsideKeys();
            },
            child: const Text('Reset all')),
        const SizedBox(width: 8),
      ]),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(padding: const EdgeInsets.fromLTRB(20, 4, 20, 32), children: [
            for (final MapEntry(key: part, value: keys) in Hotkey.inside.entries)
              if (part != 'Files' || m.on(Feature.files))
                _Section(part, [
                  for (final k in keys)
                    _Row(k.name, null, _keyButton(context, m, m.chosenKeys(k)), tip: 'Works only while you use Copyleaf. Choose the keys on the right, then press new ones. You can also turn it off.'),
                ]),
            const Padding(
                padding: EdgeInsets.only(top: 14),
                child: Text('The arrow keys move, and Esc closes or cancels. These two stay the same everywhere.')),
          ]),
        ),
      ),
    );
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
    final usable = _key.usable, other = AppScope.read(context).usedBy(_key), ok = usable && other == null;
    return AlertDialog(
      title: Text(widget.start.name),
      content: Focus(
        autofocus: true,
        onKeyEvent: (_, e) {
          // Windows reports Print Screen only when the key goes up.
          final code = Hotkey.codeFor(e.logicalKey);
          if (code == null || (e is! KeyDownEvent && code != 0x2c)) return KeyEventResult.ignored;
          setState(() => _key = _key.change(
              key: code,
              mods: Hotkey.modsNow(HardwareKeyboard.instance)));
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
            if (!usable) const Text('Add Ctrl, Alt or the Windows key.') else if (other != null) Text('"${other.name}" uses these keys. Choose different ones, or change that one first.', textAlign: TextAlign.center),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, widget.start.change(enabled: false)), child: const Text('Turn off')),
        TextButton(
            onPressed: () => Navigator.pop(context, [...Hotkey.defaults, ...Hotkey.inside.values.expand((g) => g)].firstWhere((d) => d.id == widget.start.id)), child: const Text('Reset')),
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
        ? 'Disconnected on ${d.label}'
    : d.rejected
        ? 'Removed on the PC. Connect it again.'
        : d.lastSeen == null
            ? 'Not connected now'
            : 'Last connected ${ago(d.lastSeen!.millisecondsSinceEpoch)}';

String syncStatus(AppModel m) {
  if (!m.syncOn && m.lan.devices.isNotEmpty) {
    final on = m.lan.devices.where((d) => d.connected).map((d) => d.label).join(', ');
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
      final old = devices[x.from];
      if (old == null || x.created > old.$2) devices[x.from] = (x.onPhone, x.created);
    }
    final own = DeviceNames.of(m.store.deviceName);
    devices.putIfAbsent(own, () => (m.store.isPhone, 0));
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
              if (!m.on(Feature.connect))
                _Section('Real time, on the same network', [
                  _Row('Connect my devices', 'This is off now.', Switch(value: false, onChanged: (v) => m.turn(Feature.connect, v)), icon: Icons.devices_outlined),
                ])
              else _Section('Real time, on the same network', [
                for (final d in m.lan.devices)
                  _Row(
                      d.label,
                      lanStatus(d),
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        if (!d.rejected)
                          TextButton(onPressed: () => m.lan.setOff(d, !d.off), child: Text(d.off ? 'Connect' : 'Disconnect')),
                        IconButton(tooltip: 'Rename', onPressed: () => askDeviceName(context, d.label), icon: const Icon(Icons.edit_outlined, size: 20)),
                        IconButton(
                            tooltip: 'Remove ${d.label}',
                            onPressed: () async {
                              if (await confirm(context, 'Remove ${d.label}?',
                                  'Both devices keep the clips they have. To connect again, you allow it on both.', 'Remove')) {
                                await m.lan.remove(d);
                              }
                            },
                            icon: const Icon(Icons.delete_outline, size: 20)),
                      ]),
                      tip: 'This device shares its clips with yours. Disconnect stops that until you choose Connect again. The bin forgets the device.',
                      icon: d.isPhone ? Icons.smartphone : Icons.desktop_windows_outlined,
                      noteColor: d.connected ? c.accent : null),
                LookAround(
                    builder: (context, found) => Column(children: [
                          for (final p in found)
                            _Row(p.name, 'Found on this network',
                                FilledButton(onPressed: () => askToJoin(context, p), child: const Text('Connect')),
                                tip: 'Copyleaf is open on this PC. Choose Connect, check that both show the same number, and allow it on both.',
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
              _Section('Device names', [
                  for (final MapEntry(key: name, value: (phone, last)) in devices.entries)
                    _Row(name == own ? '$name (this one)' : name, last == 0 ? 'No clips yet' : 'Last clip ${ago(last)}',
                        OutlinedButton(onPressed: () => askDeviceName(context, name), child: const Text('Rename')),
                        tip: 'The name that you see beside its clips and files. Rename it here, such as Work PC or My phone.',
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
