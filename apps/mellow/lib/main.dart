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
import 'dart:convert';
import 'dart:developer';

import 'package:background_fetch/background_fetch.dart';
import 'package:country_codes/country_codes.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter_mozilla_components/flutter_mozilla_components.dart'
    show
        GeckoBrowserService,
        GeckoEngineSettingsService,
        GeckoLoggingService,
        LogLevel,
        ProfileLockFlutterApi,
        WebExtensionActionType;
import 'package:home_widget/home_widget.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
// `ProviderListenable` — the type `listenManual` accepts — lives here rather
// than in the main barrel; see [_activateService].
import 'package:hooks_riverpod/misc.dart' show ProviderListenable;
import 'package:logger/logger.dart';
import 'package:mellow/core/design/app_theme.dart';
import 'package:mellow/core/error_observer.dart';
import 'package:mellow/core/filesystem.dart';
import 'package:mellow/core/logger.dart';
import 'package:mellow/core/providers/app_state.dart';
import 'package:mellow/core/providers/defaults.dart';
import 'package:mellow/core/providers/router.dart';
import 'package:mellow/core/secure_storage/secure_storage_migration.dart';
import 'package:mellow/core/startup/background_fetch_entrypoint.dart';
import 'package:mellow/domain/services/app_initialization.dart';
import 'package:mellow/features/app_widget/domain/services/home_widget.dart';
import 'package:mellow/features/geckoview/domain/providers/web_extensions_state.dart';
import 'package:mellow/features/geckoview/domain/services/live_tab_budget.dart';
import 'package:mellow/features/geckoview/features/browser/domain/providers/intent.dart';
import 'package:mellow/features/geckoview/features/browser/domain/services/engine_settings_replication.dart';
import 'package:mellow/features/geckoview/features/browser/features/contextual_toolbar/data/providers/toolbar_button_configs.dart';
import 'package:mellow/features/geckoview/features/history/domain/services/history_exclusion_replication.dart';
import 'package:mellow/features/geckoview/features/history/domain/services/visit_container_recorder.dart';
import 'package:mellow/features/geckoview/features/preferences/data/repositories/preference_observer.dart';
import 'package:mellow/features/geckoview/features/tabs/data/providers.dart';
import 'package:mellow/features/geckoview/features/tabs/domain/providers/selected_container.dart';
import 'package:mellow/features/geckoview/features/tabs/domain/services/local_index_pruner.dart';
import 'package:mellow/features/geckoview/features/tabs/domain/services/local_index_settings_sync.dart';
import 'package:mellow/features/intent_gatekeeper/domain/services/native_gatekeeper_replicator.dart';
import 'package:mellow/features/share_intent/domain/services/shared_content_opener.dart';
import 'package:mellow/features/share_intent/domain/services/sharing_intent.dart';
import 'package:mellow/features/spaces_sync/domain/spaces_sync_service.dart';
import 'package:mellow/features/sync/domain/repositories/sync.dart';
import 'package:mellow/features/user/data/database/riverpod_storage.dart';
import 'package:mellow/features/user/data/providers.dart';
import 'package:mellow/features/user/domain/providers/profile_auth.dart';
import 'package:mellow/features/user/domain/repositories/cache.dart';
import 'package:mellow/features/user/domain/repositories/engine_settings.dart';
import 'package:mellow/features/user/domain/repositories/general_settings.dart';
import 'package:mellow/features/user/domain/repositories/zen_settings.dart';
import 'package:mellow/features/user/domain/services/external_window_password_check.dart';
import 'package:mellow/features/user/domain/services/profile_defaults.dart';
import 'package:mellow/features/user/domain/services/profile_restart_request.dart';
import 'package:mellow/presentation/hooks/on_initialization.dart';
import 'package:mellow/presentation/main_app.dart';
import 'package:mellow/presentation/startup_phase_host.dart';
import 'package:nullability/nullability.dart';
import 'package:simple_intent_receiver/simple_intent_receiver.dart' as sir;

/// Starts a long-lived service provider **and keeps it reacting**.
///
/// [WidgetRef.read] is not enough, and the difference is invisible until it
/// isn't. Riverpod only recomputes elements that are *active*
/// (`ProviderScheduler._performRefresh` calls `flush()` only
/// `if (element.isActive)`, and `isActive` counts non-paused listeners), and a
/// `read` adds no listener at all. Worse, the inactivity is transitive: an
/// inactive service's own `watch`/`listen` subscriptions are deactivated in
/// turn, so everything upstream of it stops being flushed as well. Such a
/// service builds once and then silently stops seeing changes — no error, no
/// log, a stream that emits into nothing.
///
/// In the full browser that hides, because widgets watch the same upstream
/// providers and reactivate the chain. On the headless Custom Tab / PWA launch
/// path nothing does, which is how a cold start could sit forever with the
/// container routing gate reporting all five inputs unresolved while the
/// identical queries answered in single-digit milliseconds.
///
/// The listener is deliberately empty: the subscription exists to keep the
/// chain active, not to observe it.
void _activateService(WidgetRef ref, ProviderListenable<Object?> provider) {
  ref.listenManual(provider, (previous, next) {});
}

class _MainWidget extends HookConsumerWidget {
  const _MainWidget();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Apply the configured display refresh rate from app start and keep it in
    // sync with the setting (Flutter defaults to 60Hz otherwise).

    final rootKey = ref.watch(appStateKeyProvider);

    final pauseTime = useRef<DateTime?>(null);
    useOnAppLifecycleStateChange((previous, current) async {
      switch (current) {
        case AppLifecycleState.resumed:
          if (pauseTime.value != null &&
              DateTime.now().difference(pauseTime.value!) >
                  const Duration(minutes: 30)) {
            final routerConfig = ref
                .read(routerProvider)
                .value
                ?.routerDelegate
                .currentConfiguration;

            //Rebuild widget tree after long time of inactivity
            ref.read(appStateKeyProvider.notifier).reset();

            //Wait for the new router to start
            await Future.delayed(
              const Duration(milliseconds: 250),
            ).whenComplete(() {
              routerConfig.mapNotNull(
                (routerConfig) =>
                    ref.read(routerProvider).value?.restore(routerConfig),
              );
            });

            logger.i('UI reset');
          }
          pauseTime.value = null;
        case AppLifecycleState.detached:
        case AppLifecycleState.inactive:
        case AppLifecycleState.hidden:
        case AppLifecycleState.paused:
          pauseTime.value ??= DateTime.now();
      }
    });

    final themeMode = ref.watch(
      generalSettingsWithDefaultsProvider.select((value) => value.themeMode),
    );
    final pureBlack = ref.watch(
      generalSettingsWithDefaultsProvider.select((value) => value.pureBlack),
    );
    final accentColorSetting = ref.watch(
      zenSettingsWithDefaultsProvider.select((value) => value.accentColor),
    );

    useOnInitialization(() async {
      // Starts the profile-local initialization work — intl symbols, package
      // info — so it runs alongside the engine bring-up
      // below instead of after it. `initialize()` further down awaits these same
      // futures, so the UI still mounts only once all of it is done; what changes
      // is that the two long stretches of a cold start overlap.
      ref.read(appInitializationServiceProvider.notifier).prewarm();

      // Claims this profile's pre-qualification secure records. Started here and
      // awaited before `initialize()` below, which is what gates the UI. Overlapping
      // the engine keeps that guarantee without putting the secure-storage
      // enumeration — which decrypts every record — back on the critical path.
      //
      // `ignore()` because nothing listens until the await below, and the engine
      // bring-up sits in between; the migration swallows its own failures anyway.
      final secureStorageClaim = migrateSecureStorageForActiveProfile()
        ..ignore();

      // Independent of each other, and all three are needed before the engine
      // starts, so they run together rather than queueing: two database reads
      // and a platform round-trip.
      //
      // Started then awaited one by one, rather than through `.wait`: that
      // collects failures into a `ParallelWaitError`, so a settings read that
      // throws would be logged with a stack pointing at the join instead of at
      // the read. `ignore()` covers the gap between starting and awaiting, where
      // a rejection would otherwise be reported as unhandled.
      final countryCodes = CountryCodes.init()..ignore();
      final engineSettingsFuture =
          ref.read(engineSettingsRepositoryProvider.notifier).fetchSettings()
            ..ignore();
      final generalSettingsFuture =
          ref.read(generalSettingsRepositoryProvider.notifier).fetchSettings()
            ..ignore();

      // Every `persist()` provider built after this reads its saved state
      // synchronously, inside its first build, so its first frame is already
      // the saved one rather than the default it would snap away from (#665).
      // Joined here because it is one more small query beside two the engine
      // waits for anyway, and so that the providers built during the engine
      // bring-up below are already on the synchronous path.
      final riverpodStorage = ref.read(riverpodDatabaseStorageProvider);
      final persistedStatePreload = riverpodStorage is RiverpodStorage
          ? (riverpodStorage.preload()..ignore())
          : null;

      await countryCodes;
      final engineSettings = await engineSettingsFuture;
      final generalSettings = await generalSettingsFuture;

      try {
        await persistedStatePreload;
      } catch (e, s) {
        // Not fatal: reads keep going to the database, and the only cost is the
        // flash this is here to prevent.
        logger.w('Failed preloading persisted state', error: e, stackTrace: s);
      }

      final startupUBlockFilterListsPref =
          engineSettings.ublockFilterListSettings.enabled
          ? jsonEncode(
              engineSettings.ublockFilterListSettings.resolveFinalList(),
            )
          : null;
      final clearStartupUBlockFilterListsPref =
          !engineSettings.ublockFilterListSettings.enabled;

      // Push the hard exclude-from-history snapshot to native BEFORE the engine
      // starts — it records visits as soon as restored tabs load, so an excluded
      // ("incognito") container could otherwise leak to Places during the
      // startup window. Best-effort: on failure the keepAlive provider still
      // pushes once the databases are readable.
      try {
        final snapshot = await readHistoryExclusionSnapshot(
          ref.read(tabDatabaseProvider),
        );

        await GeckoEngineSettingsService().setHistoryExclusions(
          excludedTabIds: snapshot.excludedTabIds,
          knownTabIds: snapshot.knownTabIds,
          excludedContextIds: snapshot.excludedContextIds,
        );
      } catch (e, s) {
        logger.w(
          'Failed initial history-exclusion push at startup',
          error: e,
          stackTrace: s,
        );
      }

      // Keep that snapshot current for the rest of the session. Activated here,
      // at app scope, and never from a screen: the setting is edited from the
      // container editor and the tab set changes from everywhere, so a
      // replication tied to the browser view would stop pushing whenever that
      // view is gone — leaking visits after the toggle is enabled, or suppressing
      // them after it is disabled. keepAlive, so this single activation holds for
      // the whole session.
      ref.listenManual(
        fireImmediately: true,
        historyExclusionReplicationProvider,
        (previous, next) {},
        onError: (error, stackTrace) {
          logger.e(
            'Error listening to historyExclusionReplicationProvider',
            error: error,
            stackTrace: stackTrace,
          );
        },
      );

      // Register the visit→container recorder BEFORE the engine starts. It only
      // installs a Dart-side GeckoHistoryEvents handler (no native dependency),
      // while native visit events can already fire as restored tabs load during
      // initialize — Pigeon FlutterApi messages aren't buffered, so a recorder
      // registered afterwards would silently drop those early visits' container
      // relations.
      _activateService(ref, visitContainerRecorderProvider);

      // Same reason, for sync: registering the GeckoSyncStateEvents handler is what
      // makes the account state pushed during `accountManager.start()` reachable.
      // That push is the only thing that corrects the sync UI when the first read
      // of the account happens before the manager has finished restoring it, and it
      // used to be registered lazily — the first time a widget watched
      // syncRepositoryProvider — by which point the event was long gone and a
      // signed-in profile kept rendering as signed out until the next real auth
      // change. The repository picks the state up from the BehaviorSubject whenever
      // it does build.
      _activateService(ref, geckoSyncStateServiceProvider);

      // What the browser's first frame draws from, loaded before it mounts:
      // otherwise each one paints its default and then the saved state (#665) —
      // the stock toolbar buttons.
      // Activated, not just read: a read takes no listener. Started here, just
      // before the engine bring-up, because none of it needs the engine and
      // that is the longest wait left to hide it behind; not with the settings
      // reads above, so the engine does not wait on it for the database.
      _activateService(ref, toolbarButtonConfigsProvider);
      final engineFreeFirstFrameState = ref.read(
        toolbarButtonConfigsProvider.future,
      )..ignore();

      // Logged because it is the last long step of a cold start, and the one a
      // headless bootstrap waits on: a launch that never reaches full components
      // needs this line to say whether the app half got here and stalled, or
      // never got here at all.
      logger.i('Initializing the Gecko browser service');

      try {
        await GeckoBrowserService().initialize(
          filesystem.relativeProfilePath,
          kDebugMode ? LogLevel.debug : LogLevel.warn,
          engineSettings.contentBlocking,
          engineSettings.addonCollection,
          generalSettings.syncServerOverride,
          generalSettings.syncTokenServerOverride,
          engineSettings,
          startupUBlockFilterListsPref,
          clearStartupUBlockFilterListsPref,
        );
      } on PlatformException catch (e, s) {
        logger.e(
          'Platform exception during Gecko initialization',
          error: e,
          stackTrace: s,
        );
        rethrow;
      } catch (e, s) {
        logger.e(
          'Failed to initialize Gecko browser service',
          error: e,
          stackTrace: s,
        );
        rethrow;
      }

      // Takes the launch backlog from the host, and claims what the broker held
      // while the profile picker was up, now rather than when the intent
      // consumers are built after `initialize()`: whether the app was started
      // for a link has to be known before the router mounts, or the home surface
      // paints first (#612). Nothing is delivered early — the bus holds every
      // intent until `brokeredIntentDelivery` starts delivery and delivers the
      // broker's claim, as it always has.
      //
      // Not before the engine, though both would be answered sooner. The host
      // keeps a copy of what it hands over until delivery confirms it, and puts
      // it back if this isolate goes first; but the broker's claim keeps its
      // launches from any other engine until the `finally` below gives them
      // back, or for the claim's full minute if nothing gets to run that. Past
      // the engine bring-up, the stretch in which that can happen is short.
      _activateService(ref, intentBusProvider);
      final startupBacklog = ref.read(intentReceiverProvider).pendingIntents
        ..ignore();
      final brokeredLaunches =
          ref
              .read(brokeredLaunchClaimProvider.notifier)
              .claim()
              .then(
                (launches) => [for (final launch in launches) launch.intent],
              )
            ..ignore();

      // Mirror the startup uBO pref into the fixator so later pref changes are
      // still observed and enforced after native startup initialization.
      try {
        await syncUBlockFilterLists(
          ref.read(preferenceFixatorProvider.notifier),
          engineSettings,
        );
      } catch (e, s) {
        logger.w(
          'Failed to sync uBlock filter list pref at startup',
          error: e,
          stackTrace: s,
        );
      }

      // Everything that talks to the engine or to native belongs here, not to
      // the browser view. That widget is only mounted on the browser route, and
      // the default start lands on the home surface with no tab — so services
      // activated from there did not run at all until the user opened a tab.
      // Prefs stayed unenforced, the settings.json baseline unapplied, and the
      // extension action state unread.
      //
      // Order matters: the fixator has to exist before engine settings
      // replication registers pref overrides with it, and the uBO sync above
      // has to keep running first for the same reason.
      _activateService(ref, preferenceFixatorProvider);
      _activateService(ref, engineSettingsReplicationServiceProvider);
      _activateService(
        ref,
        webExtensionsStateProvider(WebExtensionActionType.browser),
      );
      _activateService(
        ref,
        webExtensionsStateProvider(WebExtensionActionType.page),
      );

      // Replicates the intent policy the native `IntentReceiverActivity` reads
      // to reject intents without launching Flutter. Left to the browser view
      // it stayed stale for any run that never showed it.
      _activateService(ref, nativeIntentGatekeeperReplicatorProvider);

      _activateService(ref, cacheRepositoryProvider);
      // Unloads least recently used tabs back to cold rows once more than
      // `maxLiveTabs` hold an engine session (PLAN §7.4).
      _activateService(ref, liveTabBudgetProvider);
      // Arms the "search history limit was reduced" listener; a reduction made
      // while the browser view was gone used to be missed entirely.
      // The Zen Spaces sync client: schedules itself off restore completion,
      // app resume, a periodic timer and local tab-model changes.
      _activateService(ref, spacesSyncServiceProvider);

      // Both answered long ago in practice: they were asked for right after the
      // engine came up. Bounded anyway, since a source that does not answer
      // only goes uncovered — which is how every start looked before. Waited
      // on alongside the first-frame preload below rather than after it, so a
      // slow start pays one bound, not both.
      final startupLaunchesRead = Future.wait([
        for (final launches in [startupBacklog, brokeredLaunches])
          launches.timeout(const Duration(seconds: 1)).catchError((
            Object e,
            StackTrace s,
          ) {
            logger.w(
              'Failed reading startup launches',
              error: e,
              stackTrace: s,
            );
            return const <sir.Intent>[];
          }),
      ]);

      // The rest of the first frame's state: the brand header and profile
      // wallpaper over a container's own (#665). After the engine, unlike the
      // part started before it, because the selected container follows the
      // selected tab, and that comes from the engine. Activated for the same
      // reason, and also because the auto-disposed container data would be
      // gone again before the first frame.
      _activateService(ref, selectedContainerDataProvider);

      try {
        await Future.wait([
          engineFreeFirstFrameState,
          ref.read(selectedContainerDataProvider.future),
        ])
        // Cosmetic, so it never holds the UI back for long: past this the
        // first frame shows defaults, as it always did.
        .timeout(const Duration(seconds: 2));
      } catch (e, s) {
        logger.w(
          'Failed preloading first-frame state',
          error: e,
          stackTrace: s,
        );
      }

      // Raised before the router mounts, so the spinner stays up until the
      // launch's tab is selected instead of handing over to the home surface.
      _activateService(ref, startupLaunchCoverProvider);
      final startupLaunches = await startupLaunchesRead;
      // The launches are another app's data, read synchronously from here:
      // nothing in deciding the cover may stop the app from starting.
      try {
        ref
            .read(startupLaunchCoverProvider.notifier)
            .raiseFor(startupLaunches.expand((l) => l).where(isOpenableLaunch));
      } catch (e, s) {
        logger.w('Failed raising the startup cover', error: e, stackTrace: s);
      }

      try {
        // Before `initialize()`, because that is what flips `initialized: true`
        // and lets the router mount.
        await secureStorageClaim;

        await ref.read(appInitializationServiceProvider.notifier).initialize();

        // Wire settings → local_index_setting (tab.db) so the trigger gate
        // is in sync from the moment tabs start writing.
        _activateService(ref, localIndexSettingsSyncProvider);

        // Cold-start prune of the local search index — drops rows the engine
        // has forgotten (Places retention, user-initiated clears). Cheap and
        // background; failures are logged and ignored.
        unawaited(ref.read(localIndexPrunerProvider.notifier).prune());

        // One-shot: seeds this fork's own defaults (formerly applied by the
        // now-removed onboarding wizard) into the profile, exactly once.
        unawaited(
          ref.read(profileDefaultsServiceProvider.notifier).applyIfOwed(),
        );

        // Listen for "restart into the shortcut's profile" from the native
        // mismatch dialog. Only this isolate can shut the profile down cleanly.
        _activateService(ref, profileRestartRequestHandlerProvider);

        // Every consumer of `allIntents` has to exist before the intent bus starts
        // delivery and the broker is drained. The restart-request consumer is
        // alive from the read above; these two are otherwise built by the browser
        // widget, far too late.
        _activateService(ref, sharingIntentStreamProvider);
        _activateService(ref, appWidgetLaunchStreamProvider);
        // Opens shared links and text; must exist before brokered delivery starts.
        _activateService(ref, sharedContentOpenerProvider);
        await ref.read(brokeredIntentDeliveryProvider.future);
      } finally {
        // What startup claimed from the broker and never got to deliver goes
        // back: left claimed, it would be kept from every other engine for the
        // claim's full minute. Nothing to do once delivery has taken it.
        unawaited(ref.read(brokeredLaunchClaimProvider.notifier).abandon());
      }

      if (!kDebugMode) {
        await BackgroundFetch.configure(
          BackgroundFetchConfig(
            minimumFetchInterval: 15,
            enableHeadless: true,
            stopOnTerminate: false,
            requiredNetworkType: NetworkType.ANY,
            startOnBoot: true,
          ),
          (String taskId) async {
            try {
              await ref
                  .read(spacesSyncServiceProvider.notifier)
                  .sync(reason: 'background');
            } catch (e, s) {
              logger.e('Failed syncing spaces', error: e, stackTrace: s);
            } finally {
              await BackgroundFetch.finish(taskId);
            }
          },
        );
      }
    });

    // Surfaces always come from `buildAppColorScheme`: neutral greys built
    // explicitly, never `ColorScheme.fromSeed` or a device's raw dynamic
    // scheme (both of which tint every surface toward the accent's hue).
    // `DynamicColorBuilder` survives only as the *source of the accent* when
    // the user has not chosen one — `lightDynamic`/`darkDynamic`'s `primary`
    // is Android's wallpaper color, harmonized as before so it lands on a
    // color Material's harmonization already considers legible.
    return DynamicColorBuilder(
      builder: (lightDynamic, darkDynamic) {
        final fallbackAccent = ref.read(lightSeedColorFallbackProvider);

        Color accentFor(ColorScheme? dynamicScheme) {
          if (accentColorSetting != null) {
            return Color(accentColorSetting);
          }
          return dynamicScheme?.harmonized().primary ?? fallbackAccent;
        }

        final lightAccent = accentFor(lightDynamic);
        final darkAccent = accentColorSetting != null
            ? lightAccent
            : accentFor(darkDynamic);

        return MainApp(
          key: rootKey,
          theme: buildAppTheme(
            brightness: Brightness.light,
            accent: lightAccent,
          ),
          darkTheme: buildAppTheme(
            brightness: Brightness.dark,
            accent: darkAccent,
            pureBlack: pureBlack,
          ),
          themeMode: themeMode,
        );
      },
    );
  }
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  FlutterError.onError = (e) {
    logger.e(e.toString(), error: e.exception, stackTrace: e.stack);
  };

  PlatformDispatcher.instance.onError = (error, stack) {
    logger.e('Unhandled Error', error: error, stackTrace: stack);
    return true;
  };

  if (kDebugMode) {
    final serviceProtocolInfo = await Service.getInfo();
    logger.d('VM: ${serviceProtocolInfo.serverUri}');
  }

  //Ensure everything is ready
  await Future.delayed(Duration.zero);

  GeckoLoggingService.setUp((level, message) {
    logger.log(switch (level) {
      LogLevel.debug => Level.debug,
      LogLevel.info => Level.info,
      LogLevel.warn => Level.warning,
      LogLevel.error => Level.error,
    }, message);
  });

  // Before the profile is resolved: a Custom Tab or PWA window that started
  // this engine to check a password asks as soon as Dart runs, and is told to
  // ask again until a profile is active.
  ProfileLockFlutterApi.setUp(ExternalWindowPasswordCheck());

  // Before anything is drawn: a cover an earlier engine left on the window
  // would hide this engine's startup screens.
  unawaited(resetBrowserLockCoverForNewEngine());

  await HomeWidget.setAppGroupId('weblibre');

  // The host is the root, not the app. Nothing below it may exist before the
  // native arbiter has committed a profile and `filesystem.activate()` has bound
  // it: a `ProviderScope` opens databases, and the background-fetch headless task
  // would let a second isolate open the same ones from outside the decision.
  // ignore: riverpod_lint/missing_provider_scope
  runApp(
    StartupPhaseHost(
      onActivated: () async {
        if (!kDebugMode) {
          await BackgroundFetch.registerHeadlessTask(backgroundFetch);
        }
      },
      appBuilder: (context) => const ProviderScope(
        observers: [ErrorObserver()],
        child: _MainWidget(),
      ),
    ),
  );
}
