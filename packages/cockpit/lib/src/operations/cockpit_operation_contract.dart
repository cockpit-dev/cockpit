import 'package:cockpit_protocol/cockpit_protocol.dart'
    hide CockpitOperationContract;

enum CockpitOperationMutationClass {
  read,
  mutate,
  destructive;

  CockpitMutationClass get protocolMutationClass => switch (this) {
    read => CockpitMutationClass.readOnly,
    mutate || destructive => CockpitMutationClass.mutating,
  };

  CockpitIdempotencyBehavior get defaultIdempotency => switch (this) {
    read => CockpitIdempotencyBehavior.optional,
    mutate || destructive => CockpitIdempotencyBehavior.required,
  };
}

enum CockpitOperationResourcePlan {
  none,
  session,
  device,
  capture,
  recording,
  workspaceMutation,
}

enum CockpitSecretCheckScope { all, controlPlaneOnly }

/// Input validation policy declared alongside an operation contract.
final class CockpitOperationInputPolicy {
  const CockpitOperationInputPolicy({
    this.allowedHostPathKeys = const <String>{},
    this.secretCheckScope = CockpitSecretCheckScope.all,
    this.syntheticPayloadKeys = const <String>{},
  });

  static const CockpitOperationInputPolicy strict =
      CockpitOperationInputPolicy();

  /// Policy for deterministic world mutations where top-level control-plane
  /// fields stay strictly checked while synthetic traffic/environment payload
  /// subtrees may legitimately contain keys like `token`, `password`, or
  /// `authorization`.
  static const CockpitOperationInputPolicy syntheticPayload =
      CockpitOperationInputPolicy(
        secretCheckScope: CockpitSecretCheckScope.controlPlaneOnly,
        syntheticPayloadKeys: <String>{
          'world',
          'environment',
          'http',
          'ws',
          'channel',
          'fixtures',
          'extensions',
        },
      );

  final Set<String> allowedHostPathKeys;
  final CockpitSecretCheckScope secretCheckScope;
  final Set<String> syntheticPayloadKeys;
}

/// Pure declarative operation contract with zero runtime I/O dependencies.
///
/// Serves as the single source of truth for operation discovery descriptors,
/// JSON Schema definitions, authorization metadata, and input safety policy.
final class CockpitOperationContract {
  const CockpitOperationContract({
    required this.kind,
    required this.title,
    required this.description,
    required this.scope,
    required this.mutationClass,
    this.resourcePlan = CockpitOperationResourcePlan.none,
    this.executionMode = CockpitOperationExecutionMode.synchronous,
    this.safetyEffects = const <CockpitSafetyEffect>{},
    this.inputPolicy = CockpitOperationInputPolicy.strict,
    this.requestSchema = const <String, Object?>{},
    this.responseSchema = const <String, Object?>{},
    this.defaultTimeout = const Duration(seconds: 30),
    this.maximumTimeout = const Duration(minutes: 5),
    this.requiredFeatures = const <String>[],
  });

  final String kind;
  final String title;
  final String description;
  final CockpitOperationScope scope;
  final CockpitOperationMutationClass mutationClass;
  final CockpitOperationResourcePlan resourcePlan;
  final CockpitOperationExecutionMode executionMode;
  final Set<CockpitSafetyEffect> safetyEffects;
  final CockpitOperationInputPolicy inputPolicy;
  final Map<String, Object?> requestSchema;
  final Map<String, Object?> responseSchema;
  final Duration defaultTimeout;
  final Duration maximumTimeout;
  final List<String> requiredFeatures;

  bool get requiresExplicitAuthorization => safetyEffects.isNotEmpty;

  String get requestSchemaRef =>
      'cockpit://operations/schema#/\$defs/$kind.request';

  String get responseSchemaRef =>
      'cockpit://operations/schema#/\$defs/$kind.response';

  CockpitOperationDescriptor toDescriptor() => CockpitOperationDescriptor(
    kind: kind,
    title: title,
    description: description,
    scope: scope,
    mutationClass: mutationClass.protocolMutationClass,
    idempotency: mutationClass.defaultIdempotency,
    executionMode: executionMode,
    defaultTimeoutMs: defaultTimeout.inMilliseconds,
    maximumTimeoutMs: maximumTimeout.inMilliseconds,
    requestSchemaRef: requestSchemaRef,
    responseSchemaRef: responseSchemaRef,
    safetyEffects: safetyEffects
        .map(CockpitEnumValue<CockpitSafetyEffect>.known)
        .toList(growable: false),
    requiredFeatures: requiredFeatures,
  );
}

typedef CockpitOperationExecutor =
    Future<Map<String, Object?>> Function(Map<String, Object?> input);

/// Pairs a declarative [CockpitOperationContract] with its executable handler.
final class CockpitOperationBinding {
  const CockpitOperationBinding({
    required this.contract,
    required this.execute,
  });

  final CockpitOperationContract contract;
  final CockpitOperationExecutor execute;
}

/// Immutable registry of operation contracts and optional executable bindings.
final class CockpitOperationRegistry {
  CockpitOperationRegistry({
    required Iterable<CockpitOperationContract> contracts,
    Iterable<CockpitOperationBinding> bindings =
        const <CockpitOperationBinding>[],
  }) : _contracts = _indexContracts(contracts),
       _bindings = _indexBindings(contracts, bindings);

  final Map<String, CockpitOperationContract> _contracts;
  final Map<String, CockpitOperationBinding> _bindings;

  static Map<String, CockpitOperationContract> _indexContracts(
    Iterable<CockpitOperationContract> contracts,
  ) {
    final indexed = <String, CockpitOperationContract>{};
    for (final contract in contracts) {
      if (contract.defaultTimeout <= Duration.zero ||
          contract.defaultTimeout > contract.maximumTimeout) {
        throw StateError('Invalid timeout bounds for ${contract.kind}.');
      }
      if (contract.mutationClass == CockpitOperationMutationClass.read &&
          contract.safetyEffects.isNotEmpty) {
        throw StateError(
          'Read-only operation ${contract.kind} cannot declare safety effects.',
        );
      }
      if (indexed.containsKey(contract.kind)) {
        throw StateError('Duplicate operation contract: ${contract.kind}.');
      }
      indexed[contract.kind] = contract;
    }
    return Map<String, CockpitOperationContract>.unmodifiable(indexed);
  }

  static Map<String, CockpitOperationBinding> _indexBindings(
    Iterable<CockpitOperationContract> contracts,
    Iterable<CockpitOperationBinding> bindings,
  ) {
    final contractByKind = <String, CockpitOperationContract>{
      for (final contract in contracts) contract.kind: contract,
    };
    final indexed = <String, CockpitOperationBinding>{};
    for (final binding in bindings) {
      final kind = binding.contract.kind;
      final registered = contractByKind[kind];
      if (registered == null) {
        throw StateError('Orphan operation binding: $kind.');
      }
      if (!identical(registered, binding.contract)) {
        throw StateError(
          'Binding for $kind does not reference the registered contract.',
        );
      }
      if (indexed.containsKey(kind)) {
        throw StateError('Duplicate operation binding: $kind.');
      }
      indexed[kind] = binding;
    }
    return Map<String, CockpitOperationBinding>.unmodifiable(indexed);
  }

  List<CockpitOperationContract> get allContracts => _sorted(_contracts.values);

  List<CockpitOperationContract> get supervisorContracts => _sorted(
    _contracts.values.where(
      (contract) => contract.scope != CockpitOperationScope.workspace,
    ),
  );

  List<CockpitOperationContract> get rootContracts => _sorted(
    _contracts.values.where(
      (contract) => contract.scope == CockpitOperationScope.root,
    ),
  );

  List<CockpitOperationContract> get workspaceContracts => _sorted(
    _contracts.values.where(
      (contract) => contract.scope == CockpitOperationScope.workspace,
    ),
  );

  List<CockpitOperationDescriptor> get allDescriptors => allContracts
      .map((contract) => contract.toDescriptor())
      .toList(growable: false);

  List<CockpitOperationDescriptor> get supervisorDescriptors =>
      supervisorContracts
          .map((contract) => contract.toDescriptor())
          .toList(growable: false);

  List<CockpitOperationDescriptor> get workspaceDescriptors =>
      workspaceContracts
          .map((contract) => contract.toDescriptor())
          .toList(growable: false);

  CockpitOperationContract? lookup(String kind) => _contracts[kind];

  CockpitOperationBinding? bindingFor(String kind) => _bindings[kind];

  CockpitOperationInputPolicy inputPolicyFor(String kind) =>
      _contracts[kind]?.inputPolicy ?? CockpitOperationInputPolicy.strict;

  /// Builds the JSON Schema Draft 2020-12 contract document directly from the
  /// registered contracts.
  Map<String, Object?> schemaDocument() {
    final definitions = <String, Object?>{};
    for (final contract in allContracts) {
      if (contract.requestSchema.isEmpty || contract.responseSchema.isEmpty) {
        throw StateError(
          'Missing public operation contract: ${contract.kind}.',
        );
      }
      definitions['${contract.kind}.request'] = contract.requestSchema;
      definitions['${contract.kind}.response'] = contract.responseSchema;
    }
    return <String, Object?>{
      r'$schema': 'https://json-schema.org/draft/2020-12/schema',
      r'$id': 'cockpit://operations/schema',
      'title': 'Cockpit live operation contracts',
      r'$defs': definitions,
    };
  }

  /// Verifies a strict 1-to-1 bijection between registered contracts and
  /// [boundKinds] (no missing handlers, no orphan handlers, no duplicates).
  void validateBijection(Iterable<String> boundKinds) {
    final seen = <String>{};
    final duplicates = <String>{};
    for (final kind in boundKinds) {
      if (!seen.add(kind)) duplicates.add(kind);
    }
    final expected = _contracts.keys.toSet();
    final missing = expected.difference(seen).toList()..sort();
    final orphans = seen.difference(expected).toList()..sort();
    final duplicateList = duplicates.toList()..sort();
    if (missing.isNotEmpty || orphans.isNotEmpty || duplicateList.isNotEmpty) {
      final parts = <String>[
        if (missing.isNotEmpty) 'missing=[${missing.join(', ')}]',
        if (orphans.isNotEmpty) 'orphans=[${orphans.join(', ')}]',
        if (duplicateList.isNotEmpty)
          'duplicates=[${duplicateList.join(', ')}]',
      ];
      throw StateError(
        'Operation contract bijection violated: ${parts.join(' ')}.',
      );
    }
  }

  /// Verifies a strict 1-to-1 bijection for bindings registered on this object.
  void validateBindings() => validateBijection(_bindings.keys);

  static List<CockpitOperationContract> _sorted(
    Iterable<CockpitOperationContract> contracts,
  ) =>
      contracts.toList()
        ..sort((left, right) => left.kind.compareTo(right.kind));
}
