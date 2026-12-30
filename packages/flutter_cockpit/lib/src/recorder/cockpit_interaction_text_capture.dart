import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter/widgets.dart';

import 'cockpit_interaction_recorder.dart';
import 'cockpit_interaction_target_matcher.dart';

/// Tracks focus entering and leaving `EditableText` fields and records one
/// `text` step per field with the field's final committed value.
///
/// The capture owns the focus subscription and the tracked field; the
/// recorder, registry, and route name are read through provider callbacks so
/// a capture created once always flushes through the widget tree's current
/// wiring. Unchanged fields and empty-to-empty interactions are skipped, while
/// clearing a previously non-empty field to `""` is recorded. Obscured inputs
/// (`obscureText: true`) are always redacted before leaving the capture layer.
/// Target candidates and route metadata are cached on focus entry so submitting
/// a field that immediately unmounts/navigates away still flushes the captured
/// step cleanly. A field inside a recorder-excluded subtree records nothing.
final class CockpitInteractionTextCapture {
  /// Creates a detached capture; call [attach] to start observing focus.
  CockpitInteractionTextCapture({
    required CockpitInteractionRecorder Function() recorder,
    required CockpitTargetRegistry Function() registry,
    required String? Function() routeName,
  }) : _recorder = recorder,
       _registry = registry,
       _routeName = routeName;

  final CockpitInteractionRecorder Function() _recorder;
  final CockpitTargetRegistry Function() _registry;
  final String? Function() _routeName;

  Element? _element;
  TextEditingController? _controller;
  String _initialText = '';
  String _latestText = '';
  bool _obscureText = false;
  List<CockpitLocatorCandidate> _cachedCandidates =
      const <CockpitLocatorCandidate>[];
  String? _trackedRouteName;

  /// Subscribes to global focus updates and registers the before-stop
  /// flush hook on the recorder.
  void attach() {
    FocusManager.instance.addListener(_handleFocusUpdate);
    _recorder().beforeStopHook = _flushTrackedField;
  }

  /// Unsubscribes, clears the flush hook, and drops any tracked field
  /// without recording it.
  void detach() {
    FocusManager.instance.removeListener(_handleFocusUpdate);
    final recorder = _recorder();
    // Tear-offs are equal for the same receiver and method but not
    // necessarily the same object, so compare with == or the hook is never
    // recognized as ours.
    if (recorder.beforeStopHook == _flushTrackedField) {
      recorder.beforeStopHook = null;
    }
    _clearTrackedField();
  }

  void _handleFocusUpdate() {
    final focused = _focusedEditable();
    if (identical(_element, focused?.element)) {
      if (focused != null) {
        if (!identical(_controller, focused.controller)) {
          _controller?.removeListener(_handleControllerChanged);
          _controller = focused.controller;
          _controller!.addListener(_handleControllerChanged);
          _latestText = _controller!.text;
        }
        if (focused.obscureText) {
          _obscureText = true;
        }
      }
      return;
    }
    _flushTrackedField();
    if (focused != null) {
      _beginTracking(focused);
    }
  }

  void _beginTracking(_FocusedEditable focused) {
    if (_isExcludedElement(focused.element)) {
      return;
    }
    _element = focused.element;
    _controller = focused.controller;
    _initialText = focused.controller.text;
    _latestText = _initialText;
    _obscureText = focused.obscureText;
    _trackedRouteName = _routeName();
    final match = CockpitInteractionTargetMatcher.matchElementAncestry(
      _registry(),
      focused.element,
    );
    _cachedCandidates = match == null
        ? const <CockpitLocatorCandidate>[]
        : CockpitInteractionTargetMatcher.locatorCandidates(match);
    focused.controller.addListener(_handleControllerChanged);
  }

  void _handleControllerChanged() {
    final controller = _controller;
    if (controller == null) {
      return;
    }
    _latestText = controller.text;
    final element = _element;
    if (element != null && element.mounted && _isObscuredElement(element)) {
      _obscureText = true;
    }
  }

  void _clearTrackedField() {
    _controller?.removeListener(_handleControllerChanged);
    _element = null;
    _controller = null;
    _initialText = '';
    _latestText = '';
    _obscureText = false;
    _cachedCandidates = const <CockpitLocatorCandidate>[];
    _trackedRouteName = null;
  }

  /// Records the tracked field's value, if any. Effective only while the
  /// engine accepts steps — pause suppression lives in the recorder.
  void _flushTrackedField() {
    final element = _element;
    final controller = _controller;
    final initialText = _initialText;
    var latestText = _latestText;
    var obscured = _obscureText;
    final cachedCandidates = _cachedCandidates;
    final trackedRouteName = _trackedRouteName;
    _clearTrackedField();
    if (element == null || controller == null) {
      return;
    }

    final isMounted = element.mounted;
    if (isMounted) {
      if (_isExcludedElement(element)) {
        return;
      }
      latestText = controller.text;
      obscured = obscured || _isObscuredElement(element);
    }

    if (latestText == initialText) {
      return;
    }
    if (latestText.trim().isEmpty && initialText.trim().isEmpty) {
      return;
    }

    var candidates = cachedCandidates;
    if (isMounted) {
      final match = CockpitInteractionTargetMatcher.matchElementAncestry(
        _registry(),
        element,
      );
      if (match != null) {
        candidates = CockpitInteractionTargetMatcher.locatorCandidates(match);
      }
    }

    final recordedValue = obscured && latestText.isNotEmpty
        ? CockpitNetworkRedactor.masked
        : latestText;
    if (obscured) {
      candidates = _redactSecretCandidates(
        candidates,
        secrets: <String>[latestText, initialText],
      );
    }

    _recorder().recordInteractionStep(
      CockpitInteractionStep(
        stepId: 'pending',
        kind: CockpitInteractionStepKind.text,
        locatorCandidates: candidates,
        resolvedValue: recordedValue,
        routeName: isMounted
            ? _routeName()
            : (trackedRouteName ?? _routeName()),
        unresolved: candidates.isEmpty,
        phase: CockpitRecorderPhase.recording,
        recordedAt: DateTime.now(),
      ),
    );
  }

  bool _isExcludedElement(Element element) {
    final renderObject = element.findRenderObject();
    return renderObject != null &&
        _recorder().exclusions.coversPath(<RenderObject>[renderObject]);
  }

  bool _isObscuredElement(Element element) {
    final widget = element.widget;
    return widget is EditableText && widget.obscureText;
  }

  List<CockpitLocatorCandidate> _redactSecretCandidates(
    List<CockpitLocatorCandidate> candidates, {
    required List<String> secrets,
  }) {
    final nonEmptySecrets = secrets
        .map((secret) => secret.trim())
        .where((secret) => secret.isNotEmpty)
        .toList(growable: false);
    if (nonEmptySecrets.isEmpty) {
      return candidates;
    }
    return candidates
        .where((candidate) {
          if (candidate.kind != 'text') {
            return true;
          }
          return !nonEmptySecrets.any(
            (secret) => candidate.selector.contains(secret),
          );
        })
        .toList(growable: false);
  }

  /// Resolves the `EditableText` element and controller behind the focused
  /// node. The node's context usually sits inside the `EditableText`
  /// subtree (the framework attaches the node there), so the ancestor walk
  /// covers both that shape and a context on the element itself.
  _FocusedEditable? _focusedEditable() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context is! Element) {
      return null;
    }
    final widget = context.widget;
    if (widget is EditableText) {
      return _FocusedEditable(
        element: context,
        controller: widget.controller,
        obscureText: widget.obscureText,
      );
    }
    final state = context.findAncestorStateOfType<EditableTextState>();
    if (state == null || !state.mounted) {
      return null;
    }
    // State.context is its own Element by construction.
    return _FocusedEditable(
      element: state.context as Element,
      controller: state.widget.controller,
      obscureText: state.widget.obscureText,
    );
  }
}

final class _FocusedEditable {
  const _FocusedEditable({
    required this.element,
    required this.controller,
    required this.obscureText,
  });

  final Element element;
  final TextEditingController controller;
  final bool obscureText;
}
