import 'package:flutter/gestures.dart' show kMiddleMouseButton;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_model.dart';
import 'theme.dart';

/// Something that is open beside the main page: a folder, a picture in the editor, a tool.
class WorkTab {
  WorkTab(this.id, this.title, this.icon, this.page);

  /// The same thing opens only once.
  final Object id;
  final ValueNotifier<String> title;
  final IconData icon;
  final WidgetBuilder page;
  final nav = GlobalKey<NavigatorState>();
}

/// The open tabs. The main page is always there, before all of them.
class Workspace extends ChangeNotifier {
  final tabs = <WorkTab>[];

  /// Null is the main page.
  WorkTab? current;

  void open(Object id, String title, IconData icon, WidgetBuilder page) {
    var t = tabs.where((t) => t.id == id).firstOrNull;
    if (t == null) tabs.add(t = WorkTab(id, ValueNotifier(title), icon, page));
    show(t);
  }

  void show(WorkTab? t) {
    current = t;
    notifyListeners();
  }

  void step(int by) {
    final all = [null, ...tabs];
    show(all[(all.indexOf(current) + by) % all.length]);
  }

  /// Asks the page first, because it may have changes that aren't saved.
  void close(WorkTab t) {
    if (current != t) show(t);
    t.nav.currentState == null ? remove(t) : t.nav.currentState!.maybePop();
  }

  void remove(WorkTab t) {
    final i = tabs.indexOf(t);
    if (i < 0) return;
    tabs.removeAt(i);
    if (current == t) current = tabs.isEmpty ? null : tabs[i.clamp(0, tabs.length - 1)];
    notifyListeners();
  }
}

/// Opens a page in a tab, or over this one when the person prefers a single page.
Future<void> openPage(BuildContext context, {required Object id, required String title, required IconData icon, required WidgetBuilder page}) async {
  final m = AppScope.read(context);
  if (!m.tabs) {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: page));
    return;
  }
  Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
  m.work.open(id, title, icon, page);
}

/// Whether the page of [context] is the main one, and a tab covers it now. Then Back isn't for it.
bool behindTab(BuildContext context) =>
    AppScope.read(context).work.current != null && Navigator.of(context) == Navigator.of(context, rootNavigator: true);

/// Shows the tabs above the page that is open.
class WorkspaceView extends StatelessWidget {
  const WorkspaceView({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final work = AppScope.read(context).work;
    return ListenableBuilder(
      listenable: work,
      builder: (context, _) {
        Widget layer(Widget child, bool on, Key key) =>
            Offstage(key: key, offstage: !on, child: TickerMode(enabled: on, child: ExcludeFocus(excluding: !on, child: child)));
        return PopScope(
          // Back closes the tab on a phone.
          canPop: work.current == null,
          onPopInvokedWithResult: (popped, _) {
            if (!popped && work.current != null) work.close(work.current!);
          },
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.keyW, control: true): () => work.current == null ? null : work.close(work.current!),
              const SingleActivator(LogicalKeyboardKey.tab, control: true): () => work.step(1),
              const SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true): () => work.step(-1),
            },
            child: Column(children: [
              if (work.tabs.isNotEmpty) SafeArea(bottom: false, child: _Strip(work)),
              Expanded(
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: work.tabs.isNotEmpty,
                  child: Stack(fit: StackFit.expand, children: [
                    layer(child, work.current == null, const ValueKey('main')),
                    for (final t in work.tabs)
                      layer(
                          HeroControllerScope.none(
                            child: Navigator(
                              key: t.nav,
                              observers: [_Closer(() => work.remove(t))],
                              // Closing the page shows the empty one below it, and that ends the tab.
                              onGenerateInitialRoutes: (_, _) => [
                                PageRouteBuilder<void>(pageBuilder: (_, _, _) => const SizedBox()),
                                PageRouteBuilder<void>(pageBuilder: (c, _, _) => t.page(c)),
                              ],
                            ),
                          ),
                          work.current == t,
                          ObjectKey(t)),
                  ]),
                ),
              ),
            ]),
          ),
        );
      },
    );
  }
}

class _Closer extends NavigatorObserver {
  _Closer(this.end);
  final VoidCallback end;
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute?.isFirst ?? true) WidgetsBinding.instance.addPostFrameCallback((_) => end());
  }
}

class _Strip extends StatelessWidget {
  const _Strip(this.work);
  final Workspace work;

  @override
  Widget build(BuildContext context) {
    final c = Leaf.of(context);
    Widget tab(WorkTab? t) {
      final on = work.current == t;
      return Semantics(
        selected: on,
        button: true,
        child: Listener(
          onPointerDown: (e) => t != null && e.buttons == kMiddleMouseButton ? work.close(t) : null,
          child: Material(
            color: on ? c.bg : Colors.transparent,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
            child: InkWell(
              borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
              onTap: () => work.show(t),
              child: Padding(
                padding: EdgeInsets.only(left: 12, right: t == null ? 14 : 4),
                child: Row(mainAxisSize: MainAxisSize.min, spacing: 8, children: [
                  t == null ? const LeafMark(size: 16) : Icon(t.icon, size: 16, color: on ? c.accent : c.muted),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 150),
                    child: t == null
                        ? const Text('Copyleaf', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600))
                        : ValueListenableBuilder(
                            valueListenable: t.title,
                            builder: (_, s, _) =>
                                Text(s, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: on ? FontWeight.w600 : null))),
                  ),
                  if (t != null)
                    IconButton(
                        tooltip: 'Close this tab',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                        padding: EdgeInsets.zero,
                        onPressed: () => work.close(t),
                        icon: const Icon(Icons.close, size: 15)),
                ]),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      height: 40,
      color: c.panel,
      padding: const EdgeInsets.only(left: 6, right: 6, top: 4),
      child: ListView(scrollDirection: Axis.horizontal, children: [tab(null), for (final t in work.tabs) tab(t)]),
    );
  }
}
