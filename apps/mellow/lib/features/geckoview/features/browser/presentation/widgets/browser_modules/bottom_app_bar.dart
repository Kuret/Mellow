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

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:mellow/core/routing/routes.dart';
import 'package:mellow/features/addons/presentation/widgets/pinned_addon_bar.dart';
import 'package:mellow/features/geckoview/domain/controllers/bottom_sheet.dart';
import 'package:mellow/features/geckoview/domain/providers/selected_tab.dart';
import 'package:mellow/features/geckoview/domain/providers/tab_detail_state.dart';
import 'package:mellow/features/geckoview/domain/providers/tab_state.dart';
import 'package:mellow/features/geckoview/features/browser/domain/entities/sheet.dart';
import 'package:mellow/features/geckoview/features/browser/features/contextual_toolbar/data/providers/toolbar_button_configs.dart';
import 'package:mellow/features/geckoview/features/browser/features/contextual_toolbar/domain/entities/toolbar_button_spec.dart';
import 'package:mellow/features/geckoview/features/browser/features/contextual_toolbar/domain/services/toolbar_button_resolution.dart';
import 'package:mellow/features/geckoview/features/browser/features/contextual_toolbar/presentation/models/contextual_toolbar_scope.dart';
import 'package:mellow/features/geckoview/features/browser/features/contextual_toolbar/presentation/toolbar_button_registry.dart';
import 'package:mellow/features/geckoview/features/browser/features/contextual_toolbar/presentation/widgets/toolbar_button_row.dart';
import 'package:mellow/features/geckoview/features/browser/presentation/controllers/toolbar_visibility.dart';
import 'package:mellow/features/geckoview/features/browser/presentation/widgets/browser_modules/app_bar_title.dart';
import 'package:mellow/features/geckoview/features/browser/presentation/widgets/browser_modules/compact_tab_bar.dart';
import 'package:mellow/features/geckoview/features/browser/presentation/widgets/browser_modules/wide_rail_layout.dart';
import 'package:mellow/features/geckoview/features/browser/presentation/widgets/browser_modules/wide_rail_tab_list.dart';
import 'package:mellow/features/geckoview/features/tabs/domain/providers.dart';
import 'package:mellow/features/geckoview/features/tabs/domain/providers/selected_space.dart';
import 'package:mellow/features/geckoview/features/tabs/presentation/widgets/space_icon_rail.dart';
import 'package:mellow/features/geckoview/features/tabs/presentation/widgets/space_swipe.dart';
import 'package:mellow/features/geckoview/features/tabs/utils/container_colors.dart';
import 'package:mellow/features/spaces_sync/presentation/widgets/spaces_sync_paused_notice.dart';
import 'package:mellow/features/user/data/models/general_settings.dart';
import 'package:mellow/features/user/data/models/zen_settings.dart';
import 'package:mellow/features/user/domain/repositories/general_settings.dart';

export 'package:mellow/features/geckoview/features/browser/presentation/widgets/browser_modules/quick_tab_switcher_chip.dart'
    show QuickTabSwitcherItem;

class BrowserTopAppBar extends StatelessWidget {
  final bool showMainToolbar;
  final int quickTabSwitcherRowCount;
  final bool enableGestures;
  final bool suppressMainToolbar;

  /// Whether the toolbar button row is drawn (and its height reserved).
  /// Threaded in from the caller rather than watched here: [getToolbarHeight]
  /// runs from this constructor, which has no `ref`, and every construction
  /// — including the ones built purely to measure [preferredSize] — must
  /// agree on the same value or the measured height and the drawn height
  /// diverge.
  final bool showToolbarButtons;

  late final BrowserTabBar _tabBar;
  late final _size = Size.fromHeight(_tabBar.getToolbarHeight());

  BrowserTopAppBar({
    super.key,
    required this.showMainToolbar,
    required this.quickTabSwitcherRowCount,
    required this.showToolbarButtons,
    this.enableGestures = true,
    this.suppressMainToolbar = false,
  }) {
    _tabBar = BrowserTabBar(
      showMainToolbar: showMainToolbar,
      displayedSheet: null,
      // The quick tab switcher row is always drawn at the bottom: a top bar
      // gets its own BrowserBottomAppBar for it.
      quickTabSwitcherRowCount: 0,
      enableGestures: enableGestures,
      suppressMainToolbar: suppressMainToolbar,
      showToolbarButtons: showToolbarButtons,
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SizedBox(height: preferredSize.height, child: _tabBar),
    );
  }

  Size get preferredSize => _size;
}

class BrowserBottomAppBar extends StatelessWidget {
  final bool showMainToolbar;
  final int quickTabSwitcherRowCount;
  final Sheet? displayedSheet;
  final bool enableGestures;
  final bool suppressMainToolbar;

  /// See [BrowserTopAppBar.showToolbarButtons]: threaded in rather than
  /// watched, so every construction — including the ones built purely to
  /// measure [preferredSize] — agrees with what is actually drawn.
  final bool showToolbarButtons;

  late final BrowserTabBar _tabBar;
  late final _size = Size.fromHeight(_tabBar.getToolbarHeight());

  BrowserBottomAppBar({
    super.key,
    required this.showMainToolbar,
    required this.displayedSheet,
    required this.quickTabSwitcherRowCount,
    required this.showToolbarButtons,
    this.enableGestures = true,
    this.suppressMainToolbar = false,
  }) {
    _tabBar = BrowserTabBar(
      displayedSheet: displayedSheet,
      showMainToolbar: showMainToolbar,
      quickTabSwitcherRowCount: quickTabSwitcherRowCount,
      enableGestures: enableGestures,
      suppressMainToolbar: suppressMainToolbar,
      showToolbarButtons: showToolbarButtons,
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomPadding = MediaQuery.of(context).padding.bottom;

    return Material(
      shadowColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      // Transparent so the navigation-bar inset region behind this padding is
      // filled by the BrowserSystemBars tint strip (matching the active
      // container color), instead of a fixed surfaceContainer fill.
      color: Colors.transparent,
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomPadding),
        child: SizedBox(height: _size.height, child: _tabBar),
      ),
    );
  }

  Size get preferredSize => _size;
}

/// The wide-viewport side rail, docked to [side]. Exposes a fixed content
/// [preferredSize] width; the caller adds the horizontal safe-area inset on
/// the rail's outer edge to compute the browser content offset.
class BrowserSideRail extends ConsumerWidget {
  final int quickTabSwitcherRowCount;

  /// Which edge the rail is docked to.
  final RailSide side;

  final bool suppressMainToolbar;

  /// Content width for the rail; the caller has already applied
  /// [effectiveRailWidth].
  final double railWidth;

  /// See [BrowserTopAppBar.showToolbarButtons]. The rail builds its
  /// [BrowserTabBar] eagerly in this constructor too, so it needs the value
  /// threaded in the same way, even though the rail itself does not use it
  /// for sizing (it sizes by [railWidth], not [BrowserTabBar.getToolbarHeight]).
  final bool showToolbarButtons;

  late final BrowserTabBar _tabBar;
  late final _size = Size.fromWidth(railWidth);

  BrowserSideRail({
    super.key,
    required this.quickTabSwitcherRowCount,
    required this.side,
    required this.railWidth,
    required this.showToolbarButtons,
    this.suppressMainToolbar = false,
  }) {
    _tabBar = BrowserTabBar(
      displayedSheet: null,
      showMainToolbar: true,
      quickTabSwitcherRowCount: quickTabSwitcherRowCount,
      enableGestures: true,
      suppressMainToolbar: suppressMainToolbar,
      railSide: side,
      showToolbarButtons: showToolbarButtons,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isLeft = side == RailSide.left;

    // Tint the outer fill with the active container's surface color (same tint
    // the content and BrowserSystemBars use) so the rail's system safe-area
    // strips (status/nav bar, docked-edge notch) blend with the rail instead
    // of showing a neutral surfaceContainer gap. Falls back to surfaceContainer
    // when no container is active.
    final selectedTabId = ref.watch(selectedTabProvider);
    final showContainerUi = ref.watch(
      generalSettingsWithDefaultsProvider.select((s) => s.showContainerUi),
    );
    final containerColor = ref.watch(
      watchTabContainerDataProvider(
        selectedTabId,
      ).select((data) => data.value?.color.color),
    );
    final effectiveContainerColor = (showContainerUi && containerColor != null)
        ? containerColor
        : null;
    final tintColor = effectiveContainerColor != null
        ? ContainerColors.palette(context, effectiveContainerColor).surfaceColor
        : Theme.of(context).colorScheme.surfaceContainer;

    return ColoredBox(
      color: tintColor,
      child: SafeArea(
        left: isLeft,
        right: !isLeft,
        child: SizedBox(width: _size.width, child: _tabBar),
      ),
    );
  }

  Size get preferredSize => _size;
}

class BrowserTabBar extends HookConsumerWidget {
  final bool showMainToolbar;
  final int quickTabSwitcherRowCount;
  final Sheet? displayedSheet;
  final bool enableGestures;

  /// Drops the main toolbar row entirely — not just its contents.
  ///
  /// Set on the home surface, where this row has nothing left to say: its
  /// address field is replaced by the home surface's own pinned search pill,
  /// and what sits beside it — the pinned add-ons, the configured toolbar
  /// buttons — acts on a page that is not open. Blanking only the title would
  /// strand the add-ons at the right of an empty strip and still reserve
  /// [kToolbarHeight] here.
  ///
  /// The caller resolves this rather than deriving it from
  /// `shouldShowBrowserHomeProvider`, because [getToolbarHeight] runs outside
  /// the widget tree (from the wrappers' constructors, to size the bar before
  /// it is built).
  final bool suppressMainToolbar;

  /// Set when this bar is the wide-viewport side rail, docked to that edge;
  /// null renders the horizontal bar. The browser decides from the viewport
  /// width ([isWideViewport]), not from any setting.
  final RailSide? railSide;

  /// Whether the toolbar button row is drawn: above the address row on the
  /// rail, in its own row under the address row on the compact bar. Threaded
  /// in from the caller (rather than watched here) because [getToolbarHeight]
  /// runs from the wrapping widgets' constructors, which have no `ref`.
  final bool showToolbarButtons;

  const BrowserTabBar({
    super.key,
    required this.showMainToolbar,
    required this.displayedSheet,
    required this.quickTabSwitcherRowCount,
    required this.enableGestures,
    required this.showToolbarButtons,
    this.suppressMainToolbar = false,
    this.railSide,
  });

  static const quickTabSwitcherHeight = CompactTabBar.height;

  /// Height of the compact bar's toolbar button row. Reserved whenever the
  /// address row is drawn, the way the strip this replaced was: a user who
  /// switches every button off keeps an empty row rather than a bar that
  /// changes height under them.
  static const toolbarButtonsRowHeight = 48.0;

  bool get displayAppBar =>
      showMainToolbar &&
      !suppressMainToolbar &&
      displayedSheet is! ViewTabsSheet;

  bool get displayQuickTabSwitcher =>
      quickTabSwitcherRowCount > 0 && displayedSheet is! ViewTabsSheet;

  double getToolbarHeight() {
    var height = 0.0;

    if (displayAppBar) {
      height += kToolbarHeight;
      if (showToolbarButtons) {
        height += toolbarButtonsRowHeight;
      }
    }

    if (displayQuickTabSwitcher) {
      height += quickTabSwitcherHeight * quickTabSwitcherRowCount;
    }

    return height;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selectedTabId = ref.watch(selectedTabProvider);
    final settings = ref.watch(generalSettingsWithDefaultsProvider);

    // The toolbar's configured button set — the same set the Customize
    // Toolbar Buttons screen edits — resolved to concrete widgets for
    // whichever fallback chain applies right now.
    final tabState = ref.watch(tabStateProvider(selectedTabId));
    final historyState = ref.watch(tabHistoryStateProvider(selectedTabId));
    final toolbarConfigs = ref.watch(effectiveToolbarButtonConfigsProvider);

    final toolbarScope = ContextualToolbarScope(
      selectedTabId: selectedTabId,
      displayedSheet: displayedSheet,
      tabState: tabState,
      historyState: historyState,
      isPreview: false,
    );

    final resolvedToolbarButtons = useMemoized(
      () => resolveVisibleContextualToolbarButtons(
        configs: toolbarConfigs.value,
        knownButtonIds: knownToolbarButtonIds,
        isPrimaryAvailable: (buttonId) {
          final def = toolbarButtonRegistryById[buttonId];
          return def?.isPrimaryAvailable?.call(toolbarScope, ref) ?? true;
        },
      ),
      [toolbarConfigs, toolbarScope],
    );

    final configuredToolbarButtons = resolvedToolbarButtons
        .map(
          (button) =>
              _buildConfiguredToolbarButton(toolbarScope, context, ref, button),
        )
        .toList();

    final containerColor = ref.watch(
      watchTabContainerDataProvider(
        selectedTabId,
      ).select((data) => data.value?.color.color),
    );

    final railSide = this.railSide;
    final tabBarPosition = settings.effectiveTabBarPosition;

    final dragStartPosition = useRef(Offset.zero);

    void dismissToolbar() {
      if (ref.read(bottomSheetControllerProvider) == null) {
        unawaited(HapticFeedback.lightImpact());
        ref
            .read(toolbarVisibilityControllerProvider(selectedTabId).notifier)
            .dismiss();
      }
    }

    // Counterpart of dismissToolbar: swiping the bar *inward* (away from the
    // edge it is docked to) opens the tab view, the same surface the tab count
    // button opens — so the dismiss axis reads as one continuous control,
    // pushing the bar off screen in one direction and pulling the tab view out
    // of it in the other.
    void showTabView() {
      if (ref.read(bottomSheetControllerProvider) != null) return;

      unawaited(HapticFeedback.lightImpact());

      unawaited(const TabViewRoute().push(context));
    }

    final showTabTitle = displayedSheet is! ViewTabsSheet;

    final effectiveContainerColor =
        (settings.showContainerUi &&
            containerColor != null &&
            displayedSheet is! ViewTabsSheet)
        ? containerColor
        : null;
    final effectiveContainerPalette = effectiveContainerColor != null
        ? ContainerColors.palette(context, effectiveContainerColor)
        : null;

    void dragStartHandler(DragStartDetails details) {
      dragStartPosition.value = details.globalPosition;
    }

    const dismissThreshold = kToolbarHeight * 0.5;

    // Rail: a horizontal swipe outside the tab list dismisses toward the
    // docked edge, and the opposite (inward) swipe opens the tab view. Over
    // the tab list itself the swipe switches spaces instead (the list's own
    // SpaceSwipeDetector wins the arena there).
    void railHorizontalDragEndHandler(DragEndDetails details) {
      // distance = start - end, so a leftward swipe is positive dx.
      final distance = dragStartPosition.value - details.globalPosition;
      final shouldDismiss = switch (railSide!) {
        RailSide.left => distance.dx > dismissThreshold,
        RailSide.right => distance.dx < -dismissThreshold,
      };
      final shouldShowTabView = switch (railSide) {
        RailSide.left => distance.dx < -dismissThreshold,
        RailSide.right => distance.dx > dismissThreshold,
      };
      if (shouldDismiss) {
        dismissToolbar();
      } else if (shouldShowTabView) {
        showTabView();
      }
    }

    // Horizontal bar: the dismiss direction depends on the edge; the
    // opposite (inward) swipe opens the tab view:
    // - Bottom bar: swipe down to dismiss, swipe up for the tab view
    // - Top bar: swipe up to dismiss, swipe down for the tab view
    void barVerticalDragEndHandler(DragEndDetails details) {
      final distance = dragStartPosition.value - details.globalPosition;
      final shouldDismiss = switch (tabBarPosition) {
        TabBarPosition.bottom =>
          distance.dy.isNegative && distance.dy.abs() > dismissThreshold,
        _ => !distance.dy.isNegative && distance.dy.abs() > dismissThreshold,
      };
      final shouldShowTabView = switch (tabBarPosition) {
        TabBarPosition.bottom =>
          !distance.dy.isNegative && distance.dy.abs() > dismissThreshold,
        _ => distance.dy.isNegative && distance.dy.abs() > dismissThreshold,
      };
      if (shouldDismiss) {
        dismissToolbar();
      } else if (shouldShowTabView) {
        showTabView();
      }
    }

    // The rail spreads every button evenly across its own width (see
    // [WideRailToolbarRow]), so it gets the plain list. The horizontal bar
    // puts the same set in a row of its own beneath the address row, through
    // [ToolbarButtonsRow] — it spreads them when they fit and scrolls when
    // they don't, so a long configured set can neither overflow nor squeeze
    // the address field. Only the pinned add-on bar stays in the address
    // row's actions, where it has always been.
    final actions = <Widget>[
      const PinnedAddonBar(),
      ...configuredToolbarButtons,
    ];
    final compactActions = <Widget>[const PinnedAddonBar()];
    final compactToolbarRow =
        !showToolbarButtons || configuredToolbarButtons.isEmpty
        ? null
        : ToolbarButtonsRow(buttons: configuredToolbarButtons);

    if (railSide != null) {
      // The rail is the Arc/Zen sidebar (PLAN §9 W1): address row on top,
      // the selected space's shelves filling the height, the toolbar buttons
      // above the space switcher at the foot.
      final uprightTitle = CompactAppBarTitle(
        isRail: true,
        containerColor: effectiveContainerColor,
      );
      return WideRailLayout(
        backgroundColor: effectiveContainerPalette?.surfaceColor,
        showUrlRow: displayAppBar && showTabTitle,
        showToolbar: displayAppBar && showToolbarButtons,
        urlRow: WideRailUrlRow(
          title: uprightTitle,
          collapsed: const WideRailCollapsedUrlButton(),
        ),
        // The paused-upload notice sits at the foot of the shelves, just
        // above the toolbar and space row, where the eye lands anyway.
        tabs: const Column(
          children: [
            Expanded(child: RailSpaceTabs()),
            SpacesSyncPausedNotice(),
          ],
        ),
        toolbar: WideRailToolbarRow(
          buttons: [
            // The add-on bar is a rigid row of however many add-ons the tab
            // pinned; in the rail's share of one row it has to scroll rather
            // than overflow.
            for (final action in actions)
              if (action is PinnedAddonBar)
                const SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: PinnedAddonBar(),
                )
              else
                action,
          ],
        ),
        spaces: const SpaceIconRail(),
        onHorizontalDragStart: enableGestures ? dragStartHandler : null,
        onHorizontalDragEnd: enableGestures
            ? railHorizontalDragEndHandler
            : null,
      );
    }

    return BrowserTabBarView(
      showMainToolbar: showMainToolbar,
      showQuickTabSwitcherBar: quickTabSwitcherRowCount > 0,
      displayAppBar: displayAppBar,
      displayQuickTabSwitcher: displayQuickTabSwitcher,
      backgroundColor: effectiveContainerPalette?.surfaceColor,
      title: showTabTitle
          ? CompactAppBarTitle(containerColor: effectiveContainerColor)
          : null,
      actions: compactActions,
      toolbarRow: compactToolbarRow,
      quickTabSwitcher: const CompactTabBar(),
      onVerticalDragStart: enableGestures ? dragStartHandler : null,
      onVerticalDragEnd: enableGestures ? barVerticalDragEndHandler : null,
    );
  }
}

/// Builds a resolved toolbar button, dimming it (rather than dropping it) when
/// it isn't enabled — e.g. reload while nothing is loading — so its slot in
/// the row stays stable instead of the row reflowing around it.
Widget _buildConfiguredToolbarButton(
  ContextualToolbarScope scope,
  BuildContext context,
  WidgetRef ref,
  ContextualToolbarButtonResolution button,
) {
  final def = toolbarButtonRegistryById[button.buttonId];
  if (def == null) return const SizedBox.shrink();

  final child = def.builder(scope, context, ref);

  if (button.isEnabled) {
    return child;
  }

  return Opacity(opacity: 0.38, child: IgnorePointer(child: child));
}

/// The rail's shelves: a horizontal swipe anywhere on the list steps to the
/// neighbouring space, and the list slides over with it.
///
/// Public (rather than the wide rail's private module scope) so the
/// narrow-viewport compact bar's slide-out panel can show the identical
/// shelves and space-swipe behaviour.
class RailSpaceTabs extends ConsumerWidget {
  const RailSpaceTabs({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spaceUuid = ref.watch(selectedSpaceProvider);
    return SpaceSwipeDetector(
      child: SpaceSlide(
        spaceUuid: spaceUuid,
        child: WideRailTabList(spaceUuid: spaceUuid),
      ),
    );
  }
}

/// The horizontal bar's structure: the quick tab switcher row, then the main
/// toolbar row (address field and the configured toolbar buttons), stacked
/// in that order. Purely structural, so the settings preview renders the
/// same skeleton around static stand-ins.
class BrowserTabBarView extends StatelessWidget {
  const BrowserTabBarView({
    super.key,
    required this.showMainToolbar,
    required this.showQuickTabSwitcherBar,
    required this.displayAppBar,
    required this.displayQuickTabSwitcher,
    required this.backgroundColor,
    required this.title,
    required this.actions,
    required this.quickTabSwitcher,
    this.toolbarRow,
    this.onVerticalDragStart,
    this.onVerticalDragEnd,
  });

  final bool showMainToolbar;
  final bool showQuickTabSwitcherBar;
  final bool displayAppBar;
  final bool displayQuickTabSwitcher;
  final Color? backgroundColor;
  final Widget? title;
  final List<Widget> actions;

  /// The configured toolbar buttons, in a row of their own under the address
  /// row.
  ///
  /// Their own row rather than the address row's actions: the set is the
  /// user's, it runs to half a dozen buttons by default, and sharing one row
  /// with the address field squeezes the field down to nothing on a phone.
  final Widget? toolbarRow;

  final Widget quickTabSwitcher;
  final GestureDragStartCallback? onVerticalDragStart;
  final GestureDragEndCallback? onVerticalDragEnd;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final effectiveBackgroundColor =
        backgroundColor ?? colorScheme.surfaceContainer;

    return GestureDetector(
      // Tap handling moved to AppBarTitle for split icon/title behavior. No
      // horizontal handler here: the quick tab switcher row scrolls
      // horizontally, so a drag over it belongs to that row. The address row
      // below it takes the space swipe instead (see its SpaceSwipeDetector).
      onVerticalDragStart: onVerticalDragStart,
      onVerticalDragEnd: onVerticalDragEnd,
      child: ColoredBox(
        color: effectiveBackgroundColor,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showQuickTabSwitcherBar)
              Visibility(
                visible: displayQuickTabSwitcher,
                maintainState: true,
                child: quickTabSwitcher,
              ),
            if (showMainToolbar)
              Visibility(
                visible: displayAppBar,
                maintainState: true,
                // The address row never scrolls sideways itself, so it can
                // carry the space swipe: reaching the end of a long chip
                // strip (the quick tab switcher row above it) to overscroll
                // is not a gesture anyone would find.
                child: SpaceSwipeDetector(
                  child: AppBar(
                    primary: false,
                    automaticallyImplyLeading: false,
                    backgroundColor: Colors.transparent,
                    scrolledUnderElevation: 0,
                    shadowColor: Colors.transparent,
                    surfaceTintColor: Colors.transparent,
                    titleSpacing: 0.0,
                    leadingWidth: 40.0,
                    toolbarHeight: kToolbarHeight,
                    title: title,
                    actions: actions,
                  ),
                ),
              ),
            if (showMainToolbar && toolbarRow != null)
              Visibility(
                visible: displayAppBar,
                maintainState: true,
                child: SizedBox(
                  height: BrowserTabBar.toolbarButtonsRowHeight,
                  child: toolbarRow,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
