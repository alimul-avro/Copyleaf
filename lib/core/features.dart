import 'package:material_ui/material_ui.dart' show IconData, Icons;

import '../platform/native.dart';

/// The large parts of Copyleaf that the person can turn off. What is off doesn't run, doesn't
/// wait for anything, and has no place on the screen.
enum Feature {
  connect('Connect my devices', 'Finds and talks to your other devices on this network.', Icons.devices_outlined),
  clips('Share clips between devices', 'What you copy on one device appears on the others.', Icons.content_paste_go, needs: [connect]),
  files('File manager', 'Browse, copy, move and search files.', Icons.folder_copy_outlined),
  sharing('Share this device', 'Your other devices can open its drives, or only what you choose.', Icons.folder_shared_outlined, needs: [connect, files]),
  folderSync('Keep folders in step', 'Updates a folder here and its copy on another device.', Icons.sync_outlined, needs: [connect, files]),
  quickSearch('Fast search', 'Keeps a list of the names in your shared folders.', Icons.manage_search, needs: [files]),
  sizes('Folder sizes', 'Adds up what is in each folder that you look at.', Icons.data_usage, needs: [files]),
  previews('Picture previews', 'Shows small pictures in lists of files.', Icons.photo_outlined, needs: [files]),
  screenshots('Screenshots', 'Takes pictures of your screen.', Icons.crop_free, only: false, hotkeys: [Hotkey.screenshot, Hotkey.window, Hotkey.screen]),
  recording('Screen recording', 'Records your screen as a video.', Icons.videocam_outlined, only: false, hotkeys: [Hotkey.recordArea, Hotkey.recordWindow, Hotkey.recordScreen]),
  extract('Text from pictures', 'Reads the words in pictures and on your screen.', Icons.document_scanner_outlined, hotkeys: [Hotkey.extract]),
  translation('Translation', 'Translates text, pictures and your screen on this PC.', Icons.translate, only: false, hotkeys: [Hotkey.translate, Hotkey.translateText]);

  const Feature(this._label, this.note, this.icon, {this.needs = const [], this.hotkeys = const [], this.only});
  final String _label, note;
  String get label => this == sharing ? (Native.isPhone ? 'Share this phone' : 'Share this PC') : _label;
  final IconData icon;

  /// Without these, this one can't work either.
  final List<Feature> needs;

  /// The shortcuts that go away with it.
  final List<int> hotkeys;

  /// True for phones only, false for PCs only, null for both.
  final bool? only;
  bool get here => only == null || only == Native.isPhone;
}
