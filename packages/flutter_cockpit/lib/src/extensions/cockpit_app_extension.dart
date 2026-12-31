import 'dart:async';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter/widgets.dart';

import '../executor/cockpit_execution_cancellation_token.dart';
import '../world/cockpit_world_transport.dart';

/// Receives structured namespaced events emitted by extensions during attach
/// or command execution.
abstract interface class CockpitEventSink {
  void emit(
    String name, [
    Map<String, Object?> payload = const <String, Object?>{},
  ]);
}

/// Lifecycle context handed to [CockpitAppExtension.onAttach].
final class CockpitExtensionContext {
  const CockpitExtensionContext({required this.events});

  final CockpitEventSink events;
}

/// Execution context handed to state contributors, control actions, and
/// navigation adapters.
final class CockpitControlContext {
  const CockpitControlContext({
    required this.events,
    this.context,
    this.cancellationToken,
  });

  final BuildContext? context;
  final CockpitExecutionCancellationToken? cancellationToken;
  final CockpitEventSink events;
}

/// Exposes one namespaced slice of application state for on-demand inspection.
abstract class CockpitStateContributor {
  const CockpitStateContributor();

  /// Unique namespace identifier (for example `auth`, `cart`, `sync`).
  String get namespace;

  /// Short human/AI-readable description of the exposed state.
  String get description => '';

  FutureOr<Map<String, Object?>> read(CockpitControlContext context);
}

/// Self-describing application action callable through `appAction`.
abstract class CockpitControlAction {
  const CockpitControlAction();

  /// Action name, optionally dotted (for example `auth.loginAs`).
  String get name;

  /// One-line description surfaced to AI agents and CLI discovery.
  String get description => '';

  /// Lightweight JSON Schema object validated before [invoke] runs.
  Map<String, Object?> get inputSchema => const <String, Object?>{};

  /// Safety effects enforced by Supervisor and Case Runner policies.
  Set<CockpitTestSafetyEffect> get safetyEffects =>
      const <CockpitTestSafetyEffect>{};

  FutureOr<Map<String, Object?>?> invoke(
    CockpitControlContext context,
    Map<String, Object?> arguments,
  );
}

/// Context handed to [CockpitWidgetAdapter] callbacks.
final class CockpitWidgetAdapterContext {
  const CockpitWidgetAdapterContext({
    required this.events,
    this.cancellationToken,
    this.routeName,
  });

  final CockpitEventSink events;
  final CockpitExecutionCancellationToken? cancellationToken;
  final String? routeName;
}

/// Virtual interactive target inside a custom-painted or composite widget.
final class CockpitWidgetVirtualTarget {
  CockpitWidgetVirtualTarget({
    required this.id,
    required this.bounds,
    this.label,
    this.role,
    this.value,
    this.enabled,
    this.selected,
    this.control,
    Set<CockpitCommandType> supportedCommands = const <CockpitCommandType>{},
    Map<String, Object?> properties = const <String, Object?>{},
  }) : supportedCommands = Set<CockpitCommandType>.unmodifiable(
         supportedCommands,
       ),
       properties = Map<String, Object?>.unmodifiable(properties);

  final String id;
  final Rect bounds;
  final String? label;
  final String? role;
  final String? value;
  final bool? enabled;
  final bool? selected;
  final CockpitControlState? control;
  final Set<CockpitCommandType> supportedCommands;
  final Map<String, Object?> properties;
}

/// Semantic and business metadata supplied by a [CockpitWidgetAdapter].
final class CockpitWidgetInspection {
  CockpitWidgetInspection({
    this.role,
    this.label,
    this.value,
    this.hint,
    this.enabled,
    this.selected,
    this.checked,
    this.control,
    Set<CockpitCommandType> supportedCommands = const <CockpitCommandType>{},
    Map<String, Object?> properties = const <String, Object?>{},
    List<CockpitWidgetVirtualTarget> virtualTargets =
        const <CockpitWidgetVirtualTarget>[],
  }) : supportedCommands = Set<CockpitCommandType>.unmodifiable(
         supportedCommands,
       ),
       properties = Map<String, Object?>.unmodifiable(properties),
       virtualTargets = List<CockpitWidgetVirtualTarget>.unmodifiable(
         virtualTargets,
       );

  final String? role;
  final String? label;
  final String? value;
  final String? hint;
  final bool? enabled;
  final bool? selected;
  final bool? checked;
  final CockpitControlState? control;
  final Set<CockpitCommandType> supportedCommands;
  final Map<String, Object?> properties;
  final List<CockpitWidgetVirtualTarget> virtualTargets;
}

/// Outcome returned when a [CockpitWidgetAdapter] handles a command or input.
final class CockpitWidgetActionResult {
  const CockpitWidgetActionResult({
    required this.handled,
    this.success = true,
    this.changed,
    this.data,
    this.errorCode,
    this.errorMessage,
  });

  final bool handled;
  final bool success;
  final bool? changed;
  final Map<String, Object?>? data;
  final String? errorCode;
  final String? errorMessage;
}

/// Scroll outcome returned by [CockpitWidgetAdapter.scrollBy].
final class CockpitWidgetScrollResult {
  const CockpitWidgetScrollResult({
    required this.didScroll,
    this.pixelsBefore,
    this.pixelsAfter,
    this.minScrollExtent,
    this.maxScrollExtent,
    this.viewportDimension,
    this.strategy = 'widgetAdapter',
  });

  final bool didScroll;
  final double? pixelsBefore;
  final double? pixelsAfter;
  final double? minScrollExtent;
  final double? maxScrollExtent;
  final double? viewportDimension;
  final String strategy;
}

/// Adapts custom-painted widgets, rich editors, virtual tables, or wrapped
/// platform views so Cockpit can inspect and drive them.
abstract class CockpitWidgetAdapter {
  const CockpitWidgetAdapter();

  String get id;

  int get priority => 0;

  bool matches(Element element);

  /// Supplies semantic role, business value, and optional virtual sub-targets.
  CockpitWidgetInspection? inspect(
    Element element,
    CockpitWidgetAdapterContext context,
  );

  /// Optionally intercepts a command for [element]; return null to fall back.
  Future<CockpitWidgetActionResult?> perform(
    Element element,
    CockpitCommand command,
    CockpitWidgetAdapterContext context,
  ) async => null;

  /// Optionally participates in `scrollUntilVisible`.
  Future<CockpitWidgetScrollResult?> scrollBy(
    Element element,
    Offset delta,
    CockpitWidgetAdapterContext context,
  ) async => null;

  /// Optionally handles custom text input clients not backed by `EditableText`.
  Future<CockpitWidgetActionResult?> handleTextInput(
    Element element,
    CockpitTextInputRequest request,
    CockpitWidgetAdapterContext context,
  ) async => null;
}

/// Navigation stack mutation mode for [CockpitNavigationRequest].
enum CockpitNavigationMode { push, replace, reset }

/// Presentation container used by [CockpitRouteEntry.mount].
enum CockpitRoutePresentation { page, dialog, bottomSheet }

/// Unified navigation request routed through a [CockpitNavigationAdapter].
final class CockpitNavigationRequest {
  CockpitNavigationRequest({
    required this.path,
    Map<String, String> query = const <String, String>{},
    Map<String, Object?> params = const <String, Object?>{},
    this.mode,
  }) : query = Map<String, String>.unmodifiable(query),
       params = Map<String, Object?>.unmodifiable(params);

  final String path;
  final Map<String, String> query;
  final Map<String, Object?> params;
  final CockpitNavigationMode? mode;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    if (query.isNotEmpty) 'query': query,
    if (params.isNotEmpty) 'params': params,
    if (mode != null) 'mode': mode!.name,
  };

  factory CockpitNavigationRequest.fromJson(Map<String, Object?> json) {
    final rawPath = json['path'];
    if (rawPath is! String || rawPath.trim().isEmpty) {
      throw const FormatException(
        'Navigation request requires a non-empty string "path".',
      );
    }
    final rawQuery = json['query'];
    final query = <String, String>{};
    if (rawQuery != null) {
      if (rawQuery is! Map) {
        throw const FormatException(
          'Navigation request "query" must be a JSON object.',
        );
      }
      for (final entry in rawQuery.entries) {
        query['${entry.key}'] = '${entry.value}';
      }
    }
    final rawParams = json['params'];
    final params = <String, Object?>{};
    if (rawParams != null) {
      if (rawParams is! Map) {
        throw const FormatException(
          'Navigation request "params" must be a JSON object.',
        );
      }
      for (final entry in rawParams.entries) {
        params['${entry.key}'] = entry.value;
      }
    }
    final rawMode = json['mode'];
    CockpitNavigationMode? mode;
    if (rawMode != null) {
      mode = CockpitNavigationMode.values.firstWhere(
        (value) => value.name == rawMode,
        orElse: () => throw FormatException(
          'Unsupported navigation mode "$rawMode". '
          'Expected push, replace, or reset.',
        ),
      );
    }
    return CockpitNavigationRequest(
      path: rawPath,
      query: query,
      params: params,
      mode: mode,
    );
  }
}

/// Self-description of one routable path or direct preview entry.
final class CockpitRouteDescriptor {
  CockpitRouteDescriptor({
    required this.path,
    this.description = '',
    Map<String, Object?> inputSchema = const <String, Object?>{},
    Map<String, Object?>? example,
  }) : inputSchema = Map<String, Object?>.unmodifiable(inputSchema),
       example = example == null
           ? null
           : Map<String, Object?>.unmodifiable(example);

  final String path;
  final String description;
  final Map<String, Object?> inputSchema;
  final Map<String, Object?>? example;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    if (description.isNotEmpty) 'description': description,
    if (inputSchema.isNotEmpty) 'inputSchema': inputSchema,
    if (example != null) 'example': example,
  };
}

/// Result returned by [CockpitNavigationAdapter.navigate].
final class CockpitNavigationResult {
  CockpitNavigationResult.ok({
    required this.path,
    this.mode,
    Map<String, Object?> details = const <String, Object?>{},
  }) : navigated = true,
       errorCode = null,
       errorMessage = null,
       details = Map<String, Object?>.unmodifiable(details);

  CockpitNavigationResult.error({
    required String code,
    required String message,
    this.path,
    this.mode,
    Map<String, Object?> details = const <String, Object?>{},
  }) : navigated = false,
       errorCode = code,
       errorMessage = message,
       details = Map<String, Object?>.unmodifiable(details);

  final bool navigated;
  final String? path;
  final CockpitNavigationMode? mode;
  final String? errorCode;
  final String? errorMessage;
  final Map<String, Object?> details;

  Map<String, Object?> toJson() => <String, Object?>{
    'navigated': navigated,
    if (path != null) 'path': path,
    if (mode != null) 'mode': mode!.name,
    if (errorCode != null) 'errorCode': errorCode,
    if (errorMessage != null) 'errorMessage': errorMessage,
    if (details.isNotEmpty) 'details': details,
  };
}

/// Bridges Cockpit navigation requests to any router or direct page table.
abstract class CockpitNavigationAdapter {
  const CockpitNavigationAdapter();

  List<CockpitRouteDescriptor> describeRoutes() =>
      const <CockpitRouteDescriptor>[];

  Future<CockpitNavigationResult> navigate(
    CockpitNavigationRequest request,
    CockpitControlContext context,
  );
}

/// Lightweight direct page, dialog, or bottom-sheet mounting entry.
final class CockpitRouteEntry {
  const CockpitRouteEntry({
    required this.path,
    required this.builder,
    this.description = '',
    this.inputSchema = const <String, Object?>{},
    this.example,
    this.presentation = CockpitRoutePresentation.page,
  });

  final String path;
  final String description;
  final Map<String, Object?> inputSchema;
  final Map<String, Object?>? example;
  final CockpitRoutePresentation presentation;
  final Widget Function(BuildContext context, Map<String, Object?> params)
  builder;

  CockpitRouteDescriptor toDescriptor() => CockpitRouteDescriptor(
    path: path,
    description: description,
    inputSchema: inputSchema,
    example: example,
  );

  /// Mounts this entry directly onto the enclosing [Navigator].
  ///
  /// Dialog and bottom-sheet presentations return immediately after queuing
  /// the overlay instead of awaiting dismissal.
  Future<CockpitNavigationResult> mount(
    BuildContext context,
    CockpitNavigationRequest request,
  ) async {
    final mode = request.mode ?? CockpitNavigationMode.push;
    final params = request.params;
    final navigator = Navigator.maybeOf(context);
    if (navigator == null) {
      return CockpitNavigationResult.error(
        code: 'navigationUnavailable',
        message: 'No Navigator is mounted for route "$path".',
        path: request.path,
        mode: mode,
      );
    }

    switch (presentation) {
      case CockpitRoutePresentation.page:
        final route = PageRouteBuilder<void>(
          settings: RouteSettings(name: request.path, arguments: params),
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (routeContext, _, _) => builder(routeContext, params),
        );
        switch (mode) {
          case CockpitNavigationMode.push:
            unawaited(navigator.push(route));
          case CockpitNavigationMode.replace:
            unawaited(navigator.pushReplacement(route));
          case CockpitNavigationMode.reset:
            unawaited(navigator.pushAndRemoveUntil(route, (_) => false));
        }
      case CockpitRoutePresentation.dialog:
        unawaited(
          showGeneralDialog<void>(
            context: context,
            barrierDismissible: true,
            barrierLabel: path,
            transitionDuration: Duration.zero,
            routeSettings: RouteSettings(name: request.path, arguments: params),
            pageBuilder: (dialogContext, _, _) =>
                Center(child: builder(dialogContext, params)),
          ),
        );
      case CockpitRoutePresentation.bottomSheet:
        unawaited(
          showGeneralDialog<void>(
            context: context,
            barrierDismissible: true,
            barrierLabel: path,
            transitionDuration: Duration.zero,
            routeSettings: RouteSettings(name: request.path, arguments: params),
            pageBuilder: (sheetContext, _, _) => Align(
              alignment: Alignment.bottomCenter,
              child: builder(sheetContext, params),
            ),
          ),
        );
    }

    return CockpitNavigationResult.ok(
      path: request.path,
      mode: mode,
      details: <String, Object?>{'presentation': presentation.name},
    );
  }
}

/// Reports business-level asynchronous work that should block `waitForUiIdle`.
abstract class CockpitIdleContributor {
  const CockpitIdleContributor();

  String get id;

  bool get isBusy;

  String? get busyReason => null;
}

/// Lightweight hook invoked before and after command execution.
abstract class CockpitCommandInterceptor {
  const CockpitCommandInterceptor();

  String get id;

  FutureOr<void> beforeCommand(CockpitCommand command) {}

  FutureOr<void> afterCommand(
    CockpitCommand command,
    CockpitCommandResult result,
  ) {}
}

/// Composable package or app-module extension registering up to six orthogonal
/// Cockpit control surfaces without adding third-party dependencies to core.
abstract class CockpitAppExtension {
  const CockpitAppExtension();

  /// Unique extension identifier (for example `app.router` or `pkg.riverpod`).
  String get id;

  List<CockpitStateContributor> get stateContributors =>
      const <CockpitStateContributor>[];

  List<CockpitControlAction> get controlActions =>
      const <CockpitControlAction>[];

  List<CockpitWorldTransport> get worldTransports =>
      const <CockpitWorldTransport>[];

  List<CockpitWidgetAdapter> get widgetAdapters =>
      const <CockpitWidgetAdapter>[];

  CockpitNavigationAdapter? get navigationAdapter => null;

  List<CockpitIdleContributor> get idleContributors =>
      const <CockpitIdleContributor>[];

  List<CockpitCommandInterceptor> get commandInterceptors =>
      const <CockpitCommandInterceptor>[];

  FutureOr<void> onAttach(CockpitExtensionContext context) {}

  FutureOr<void> onDetach() {}
}
