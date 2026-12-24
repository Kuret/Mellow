/*
 * Copyright (c) 2024-2026 Fabian Freund.
 *
 * This file is part of WebLibre
 * (see https://weblibre.eu).
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU Affero General Public License as
 * published by the Free Software Foundation, either version 3 of the
 * License, or (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Affero General Public License for more details.
 *
 * You should have received a copy of the GNU Affero General Public License
 * along with this program. If not, see <http://www.gnu.org/licenses/>.
 */
import 'dart:async';
import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter_material_design_icons/flutter_material_design_icons.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mellow/features/geckoview/domain/entities/states/tab.dart';
import 'package:mellow/features/geckoview/domain/providers/selected_tab.dart';
import 'package:mellow/features/geckoview/domain/repositories/tab.dart';
import 'package:mellow/features/geckoview/features/browser/domain/entities/tab_list_scope.dart';
import 'package:mellow/features/geckoview/features/browser/domain/entities/tab_presence.dart';
import 'package:mellow/features/geckoview/features/browser/domain/providers.dart';
import 'package:mellow/features/geckoview/features/browser/presentation/utils/close_tab_helper.dart';
import 'package:mellow/features/geckoview/features/browser/presentation/widgets/browser_modules/quick_tab_switcher_chip.dart';
import 'package:mellow/features/geckoview/features/browser/presentation/widgets/tab_icon.dart';
import 'package:mellow/features/geckoview/features/tabs/data/entities/tab_entity.dart';
import 'package:mellow/features/geckoview/features/tabs/data/entities/tab_shelf.dart';
import 'package:mellow/features/geckoview/features/tabs/data/models/space_data.dart';
import 'package:mellow/features/geckoview/features/tabs/domain/providers.dart';
import 'package:mellow/features/geckoview/features/tabs/domain/providers/selected_space.dart';
import 'package:mellow/features/geckoview/features/tabs/domain/repositories/folder.dart';
import 'package:mellow/features/geckoview/features/tabs/presentation/widgets/browser_quick_menu.dart';
import 'package:mellow/features/geckoview/features/tabs/presentation/widgets/essentials_grid.dart';
import 'package:mellow/features/geckoview/features/tabs/presentation/widgets/space_icon.dart';
import 'package:mellow/features/user/data/models/general_settings.dart';
import 'package:mellow/presentation/hooks/scroll_to_active_chip.dart';

/// The selected space's three shelves (PLAN §6.4) as full-width rows on the
/// wide vertical rail: the Essentials icon grid, pinned above the scrolling
/// list, and then — scrolling — the pinned section (pinned tabs as compact
/// rows and folder headers with their members indented by depth) followed by
/// the main list of normal tabs. The rail mirrors the desktop
/// sidebar, so it always renders storage order (`order_key` ascending)
/// regardless of the tab direction setting. Scrolls along the rail and keeps
/// the active tab in view.
///
/// Reordering is left to the tab tray, which already has the drag targets;
/// the rail opens, switches and closes tabs and offers the long-press menu.
class WideRailTabList extends HookConsumerWidget {
  const WideRailTabList({super.key, this.spaceUuid});

  /// The space to list; the selected space when null. The rail passes the
  /// space explicitly so the outgoing list keeps showing its own space while
  /// it slides away.
  final String? spaceUuid;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selectedSpaceUuid = spaceUuid ?? ref.watch(selectedSpaceProvider);
    final selectedTabId = ref.watch(selectedTabProvider);
    const closeButtonMode = TabChipCloseButtonMode.activeTabOnly;
    final items = ref
        .watch(
          visibleTabListItemsProvider(
            spaceUuid: selectedSpaceUuid,
            scope: TabListScope.presentation,
          ),
        )
        .value;

    // The shared order leads with the pinned section — root pinned tabs and
    // folders with their contents — and its first root normal tab opens the
    // main list.
    // Every row of the space is in the shared order already — cold and
    // pre-restore rows included — so nothing is appended behind it: a member
    // of a collapsed folder is deliberately absent, not missing.
    final pinned = <_RailEntry>[];
    final normal = <_RailEntry>[];
    var inPinnedSection = true;
    for (final item in items) {
      if (inPinnedSection &&
          item is TabListTabItem &&
          item.depth == 0 &&
          item.shelf != TabShelf.pinned) {
        inPinnedSection = false;
      }
      final section = inPinnedSection ? pinned : normal;
      switch (item) {
        case TabListFolderItem():
          section.add(_RailFolderEntry(item));
        case TabListTabItem():
          section.add(_RailTabEntry(item));
      }
    }
    // During a space swipe the outgoing list still belongs to its own space.
    final space = ref
        .watch(watchSpacesProvider)
        .value
        ?.firstWhereOrNull((space) => space.uuid == selectedSpaceUuid);
    final entries = <_RailEntry>[
      if (space != null) _RailSpaceEntry(space),
      ...pinned,
      const _RailNewTabEntry(),
      ...normal,
    ];

    final scrollController = useScrollController();
    final activeRowKey = useRef(GlobalKey());
    final isUserScrolling = useRef(false);
    final userScrollTimer = useRef<Timer?>(null);
    // Collapsing or expanding a folder shifts the active row's index, which
    // `useScrollToActiveChip` reads as "the active row moved, re-centre it" —
    // scrolling the rail away from the folder the user just tapped. A toggle
    // is the user driving the list, so it counts as a manual scroll until the
    // rows it adds or removes have settled.
    final folderToggleGuard = useRef(false);
    final folderToggleTimer = useRef<Timer?>(null);

    useEffect(() {
      return () {
        userScrollTimer.value?.cancel();
        folderToggleTimer.value?.cancel();
      };
    }, []);

    void guardFolderToggle() {
      folderToggleGuard.value = true;
      folderToggleTimer.value?.cancel();
      // Long enough to cover the write and the rebuild it triggers; all it
      // suppresses in the meantime is auto-centring, which is exactly what
      // the tap asked not to happen.
      folderToggleTimer.value = Timer(const Duration(milliseconds: 1200), () {
        folderToggleGuard.value = false;
      });
    }

    final activeEntryId = 'tab-$selectedTabId';
    final hasActiveEntry = entries.any((entry) => entry.id == activeEntryId);

    useScrollToActiveChip<String>(
      controller: scrollController,
      activeChipKey: activeRowKey.value,
      activeId: hasActiveEntry ? activeEntryId : null,
      orderedIds: [for (final entry in entries) entry.id],
      isUserScrolling: () => isUserScrolling.value || folderToggleGuard.value,
    );

    final list = NotificationListener<UserScrollNotification>(
      onNotification: (notification) {
        userScrollTimer.value?.cancel();
        isUserScrolling.value = notification.direction != ScrollDirection.idle;
        userScrollTimer.value = Timer(const Duration(milliseconds: 1500), () {
          isUserScrolling.value = false;
        });
        return false;
      },
      child: ListView.builder(
        // Per space: while the list slides between spaces two are on
        // screen, and each keeps its own scroll offset.
        key: PageStorageKey('wide_rail_tab_list_$selectedSpaceUuid'),
        controller: scrollController,
        padding: const EdgeInsets.symmetric(vertical: 4.0),
        itemCount: entries.length,
        itemBuilder: (context, index) {
          final entry = entries[index];
          final child = switch (entry) {
            _RailSpaceEntry(:final space) => WideRailSpaceHeading(
              name: space.name,
              icon: space.icon,
            ),
            _RailNewTabEntry() => WideRailNewTabRow(
              onTap: () => openNewTabFromQuickMenu(context, ref),
            ),
            _RailFolderEntry(:final folder) => WideRailFolderRow(
              folder: folder,
              onToggle: guardFolderToggle,
            ),
            _RailTabEntry(:final item) => _RailTabRow(
              item: item,
              spaceUuid: selectedSpaceUuid,
              isActive: item.tabId == selectedTabId,
              closeButtonMode: closeButtonMode,
            ),
          };
          return KeyedSubtree(
            key: entry.id == activeEntryId
                ? activeRowKey.value
                : ValueKey(entry.id),
            child: child,
          );
        },
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Leave room for the list when the phone turns sideways.
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: constraints.maxHeight * 0.4),
            child: const EssentialsGrid.rail(),
          ),
          Expanded(child: list),
        ],
      ),
    );
  }
}

sealed class _RailEntry {
  const _RailEntry();

  String get id;
}

class _RailSpaceEntry extends _RailEntry {
  const _RailSpaceEntry(this.space);
  final SpaceData space;

  @override
  String get id => 'space-${space.uuid}';
}

class _RailNewTabEntry extends _RailEntry {
  const _RailNewTabEntry();

  @override
  String get id => 'new-tab';
}

class _RailFolderEntry extends _RailEntry {
  final TabListFolderItem folder;

  const _RailFolderEntry(this.folder);

  @override
  String get id => 'folder-${folder.folderId}';
}

class _RailTabEntry extends _RailEntry {
  final TabListTabItem item;

  const _RailTabEntry(this.item);

  @override
  String get id => 'tab-${item.tabId}';
}

class _RailTabRow extends ConsumerWidget {
  final TabListTabItem item;
  final String? spaceUuid;
  final bool isActive;
  final TabChipCloseButtonMode closeButtonMode;

  const _RailTabRow({
    required this.item,
    required this.spaceUuid,
    required this.isActive,
    required this.closeButtonMode,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tabId = item.tabId;
    final presence = ref.watch(tabPresenceProvider(tabId));
    final canClose =
        presence != TabPresence.restoring &&
        closeButtonMode.showsFor(isActive: isActive);

    Future<void> select() async {
      if (isActive) return;
      await ref.read(tabRepositoryProvider.notifier).selectTab(tabId);
    }

    void close() {
      unawaited(closeTabWithConfirmationAndUndo(context, ref, tabId));
    }

    return wrapQuickTabSwitcherChipWithMenu(
      itemId: tabId,
      enabled: presence != TabPresence.restoring,
      enablePinTab: true,
      child: WideRailTabRow(
        tabId: tabId,
        spaceUuid: spaceUuid,
        isActive: isActive,
        depth: item.depth,
        onTap: () => unawaited(select()),
        onClose: canClose ? close : null,
      ),
    );
  }
}

/// A main-list row on the wide rail, resolved from the tab's state.
class WideRailTabRow extends ConsumerWidget {
  final String tabId;

  /// The space the row's list shows; see [WideRailTabList.spaceUuid].
  final String? spaceUuid;
  final bool isActive;

  /// Folder nesting depth, drawn as a left inset.
  final int depth;
  final VoidCallback? onTap;
  final VoidCallback? onClose;

  const WideRailTabRow({
    super.key,
    required this.tabId,
    required this.spaceUuid,
    required this.isActive,
    this.depth = 0,
    this.onTap,
    this.onClose,
  });

  // Lift near-black favicons off the dark sidebar. Keep white and alpha
  // unchanged and boost saturation to retain the colors of branded icons.
  // dart format off
  static const _darkIconFilter = ColorFilter.matrix([
     1.2, -0.32, -0.32, 0, 112,
    -0.32, 1.2,  -0.32, 0, 112,
    -0.32,-0.32,  1.2,  0, 112,
     0,    0,     0,    1,   0,
  ]);
  // dart format on

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The same source the quick tab switcher draws from: live states for
    // native tabs, placeholders (title from the database row) for cold and
    // restoring ones.
    final tabState =
        ref.watch(
          spaceTabStatesWithContainerProvider(spaceUuid).select(
            (value) => value.value
                .firstWhereOrNull((state) => state.$1.id == tabId)
                ?.$1,
          ),
        ) ??
        TabState.$default(tabId);
    final isCold = ref.watch(tabPresenceProvider(tabId)) == TabPresence.cold;

    final icon = TabIcon(
      tabState: tabState,
      iconSize: WideRailTabRowView.iconSize,
    );
    return WideRailTabRowView(
      icon: Theme.of(context).brightness == Brightness.dark
          ? ColorFiltered(colorFilter: _darkIconFilter, child: icon)
          : icon,
      title: tabState.titleOrAuthority,
      isActive: isActive,
      isCold: isCold,
      depth: depth,
      onTap: onTap,
      onClose: onClose,
    );
  }
}

/// The pinned and ordinary rows share the same alignment and selection.
class WideRailTabRowView extends StatelessWidget {
  final Widget icon;
  final String title;
  final bool isActive;
  final bool isCold;
  final int depth;
  final VoidCallback? onTap;
  final VoidCallback? onClose;

  const WideRailTabRowView({
    super.key,
    required this.icon,
    required this.title,
    required this.isActive,
    this.isCold = false,
    this.depth = 0,
    this.onTap,
    this.onClose,
  });

  static const height = 44.0;
  static const iconSize = 18.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      selected: isActive,
      value: isCold ? 'Cold tab' : null,
      child: _RailRow(
        leading: icon,
        title: title,
        depth: depth,
        active: isActive,
        foreground: isActive
            ? scheme.onSurface
            : scheme.onSurface.withValues(alpha: isCold ? 0.67 : 0.8),
        onTap: onTap,
        trailing: onClose == null
            ? null
            : IconButton(
                onPressed: onClose,
                visualDensity: VisualDensity.compact,
                tooltip: 'Close tab',
                icon: Icon(
                  Icons.close,
                  size: 17,
                  color: scheme.onSurfaceVariant,
                ),
              ),
      ),
    );
  }
}

class WideRailSpaceHeading extends StatelessWidget {
  const WideRailSpaceHeading({super.key, required this.name, this.icon});

  final String name;
  final String? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      header: true,
      child: _RailRow(
        leading: SpaceIcon(
          icon: icon,
          size: 16,
          color: scheme.onSurfaceVariant,
        ),
        title: name.isEmpty ? 'Space' : name,
        foreground: scheme.onSurfaceVariant,
        style: Theme.of(context).textTheme.labelLarge,
      ),
    );
  }
}

class WideRailNewTabRow extends StatelessWidget {
  const WideRailNewTabRow({super.key, this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        Divider(
          height: 13,
          thickness: 1,
          indent: 10,
          endIndent: 10,
          color: scheme.outlineVariant,
        ),
        _RailRow(
          leading: const Icon(Icons.add, size: 18),
          title: 'New Tab',
          foreground: scheme.onSurfaceVariant,
          onTap: onTap,
        ),
      ],
    );
  }
}

class WideRailFolderRow extends ConsumerWidget {
  final TabListFolderItem folder;

  /// Called as the toggle is tapped, before the write. The rail uses it to
  /// stop its auto-centring from scrolling away from the folder.
  final VoidCallback? onToggle;

  const WideRailFolderRow({super.key, required this.folder, this.onToggle});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;

    void toggleCollapsed() {
      onToggle?.call();
      unawaited(
        ref
            .read(folderRepositoryProvider.notifier)
            .setCollapsed(folder.folderId, !folder.isCollapsed),
      );
    }

    return Semantics(
      expanded: !folder.isCollapsed,
      value: folder.childCount.toString(),
      child: _RailRow(
        leading: Icon(
          folder.isCollapsed
              ? MdiIcons.folderOutline
              : MdiIcons.folderOpenOutline,
          size: 21,
        ),
        title: folder.name.isEmpty ? 'Folder' : folder.name,
        depth: folder.depth,
        foreground: scheme.onSurface.withValues(alpha: 0.8),
        style: Theme.of(
          context,
        ).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
        onTap: toggleCollapsed,
      ),
    );
  }
}

/// Keep the icon and text columns aligned across the whole space. Deep folders
/// still need room for the favicon, title and close target on a narrow phone.
class _RailRow extends StatelessWidget {
  const _RailRow({
    required this.leading,
    required this.title,
    required this.foreground,
    this.style,
    this.depth = 0,
    this.active = false,
    this.onTap,
    this.trailing,
  });

  final Widget leading;
  final String title;
  final Color foreground;
  final TextStyle? style;
  final int depth;
  final bool active;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const radius = BorderRadius.all(Radius.circular(8));
    final row = Material(
      color: active
          ? theme.colorScheme.onSurface.withValues(alpha: 0.14)
          : Colors.transparent,
      borderRadius: radius,
      child: InkWell(
        borderRadius: radius,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 8),
          child: Row(
            children: [
              IconTheme.merge(
                data: IconThemeData(color: foreground),
                child: SizedBox.square(
                  dimension: 22,
                  child: Center(child: leading),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.fade,
                  style: (style ?? theme.textTheme.bodyMedium)?.copyWith(
                    color: foreground,
                    letterSpacing: 0,
                  ),
                ),
              ),
              trailing ?? const SizedBox(width: 8),
            ],
          ),
        ),
      ),
    );

    return SizedBox(
      height: WideRailTabRowView.height,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: depth == 0
            ? row
            : LayoutBuilder(
                builder: (context, constraints) {
                  final inset = math.min(
                    depth * 16.0,
                    math.max(0.0, constraints.maxWidth - 112),
                  );
                  return Padding(
                    padding: EdgeInsetsDirectional.only(start: inset),
                    child: row,
                  );
                },
              ),
      ),
    );
  }
}
