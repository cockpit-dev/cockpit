import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../foundation/cockpit_world_document.dart';
import '../foundation/cockpit_workspace_file_sandbox.dart';
import '../test/cockpit_test_execution_plan.dart';
import '../test/cockpit_test_world_file.dart';

/// Reads the world files of case `world` steps in the workspace rooted at
/// [workspaceRoot], confined by [CockpitWorkspaceFileSandbox].
CockpitTestWorldFileReader cockpitWorkspaceWorldFileReader(
  String workspaceRoot, {
  int maxBytes = defaultCockpitWorkspaceFileMaxBytes,
}) => cockpitCaseWorldFileReader(workspaceRoot, maxBytes: maxBytes);

/// Reads the world files of case `world` steps from [workspaceRoot], falling
/// back to the directory containing [caseFilePath] only when the file does not
/// exist in [workspaceRoot]. Both roots enforce [CockpitWorkspaceFileSandbox].
CockpitTestWorldFileReader cockpitCaseWorldFileReader(
  String workspaceRoot, {
  String? caseFilePath,
  int maxBytes = defaultCockpitWorkspaceFileMaxBytes,
}) {
  final primarySandbox = CockpitWorkspaceFileSandbox(
    workspaceRoot,
    defaultMaxBytes: maxBytes,
  );
  final fallbackSandbox = caseFilePath == null
      ? null
      : CockpitWorkspaceFileSandbox(
          p.dirname(caseFilePath),
          defaultMaxBytes: maxBytes,
        );
  String readFrom(CockpitWorkspaceFileSandbox sandbox, String file) =>
      sandbox.readString(file);
  return (file) {
    try {
      return readFrom(primarySandbox, file);
    } on FileSystemException {
      if (fallbackSandbox == null) {
        throw CockpitTestWorldFileException(
          'World file $file is not readable.',
        );
      }
      try {
        return readFrom(fallbackSandbox, file);
      } on FileSystemException {
        throw CockpitTestWorldFileException(
          'World file $file is not readable.',
        );
      } on FormatException catch (error) {
        throw CockpitTestWorldFileException(
          'World file $file is rejected: ${error.message}',
        );
      }
    } on FormatException catch (error) {
      throw CockpitTestWorldFileException(
        'World file $file is rejected: ${error.message}',
      );
    }
  };
}

/// Resolves the fallback sandbox for a world file's `http[*].bodyFile` assets
/// by locating [sourceFile] in [sandbox] first, then [fallbackSandbox] (only on
/// [FileSystemException]), and returning that file's parent directory.
CockpitWorkspaceFileSandbox? cockpitWorldAssetFallbackSandbox(
  String sourceFile, {
  required CockpitWorkspaceFileSandbox sandbox,
  CockpitWorkspaceFileSandbox? fallbackSandbox,
}) {
  try {
    final resolved = sandbox.resolveFile(sourceFile);
    final worldDir = p.dirname(resolved.path);
    final canonicalPrimary = p.normalize(
      Directory(sandbox.workspaceRoot).resolveSymbolicLinksSync(),
    );
    return p.equals(worldDir, canonicalPrimary)
        ? null
        : CockpitWorkspaceFileSandbox(worldDir);
  } on FileSystemException {
    if (fallbackSandbox == null) {
      return null;
    }
    try {
      final resolved = fallbackSandbox.resolveFile(sourceFile);
      return CockpitWorkspaceFileSandbox(p.dirname(resolved.path));
    } on FileSystemException {
      return fallbackSandbox;
    }
  }
}

/// Resolves `http[*].bodyFile` assets on every `world` step inside [plan]
/// through [sandbox] (falling back to the world file's parent directory when
/// `sourceFile` is known, or [fallbackSandbox] for inline worlds), returning a
/// plan whose world operations carry normalized `assetSha256` digests and
/// deduplicated upload handles.
Future<CockpitTestExecutionPlan> cockpitResolvePlanWorldAssets(
  CockpitTestExecutionPlan plan, {
  required CockpitWorkspaceFileSandbox sandbox,
  CockpitWorkspaceFileSandbox? fallbackSandbox,
}) async {
  Future<List<CockpitTestExecutionNode>> resolveNodes(
    List<CockpitTestExecutionNode> nodes,
  ) async {
    var changed = false;
    final next = <CockpitTestExecutionNode>[];
    for (final node in nodes) {
      final operation = node.operation;
      if (operation is CockpitTestWorldPlanOperation &&
          operation.world.http.any((rule) => rule.bodyFile != null)) {
        final assetFallback = operation.sourceFile == null
            ? fallbackSandbox
            : cockpitWorldAssetFallbackSandbox(
                operation.sourceFile!,
                sandbox: sandbox,
                fallbackSandbox: fallbackSandbox,
              );
        final resolved = await cockpitResolveWorldAssets(
          operation.world,
          sandbox: sandbox,
          fallbackSandbox: assetFallback,
          path: operation.sourceFile ?? r'$',
        );
        changed = true;
        next.add(
          CockpitTestExecutionNode(
            stepId: node.stepId,
            executionId: node.executionId,
            section: node.section,
            plane: node.plane,
            timeoutMs: node.timeoutMs,
            evidence: node.evidence,
            safety: node.safety,
            sourcePath: node.sourcePath,
            description: node.description,
            callPath: node.callPath,
            operation: CockpitTestWorldPlanOperation(
              resolved.world,
              assets: resolved.assets,
              sourceFile: operation.sourceFile,
            ),
          ),
        );
      } else if (operation is CockpitTestIfPlanOperation) {
        final thenSteps = await resolveNodes(operation.thenSteps);
        final elseSteps = await resolveNodes(operation.elseSteps);
        if (!identical(thenSteps, operation.thenSteps) ||
            !identical(elseSteps, operation.elseSteps)) {
          changed = true;
          next.add(
            CockpitTestExecutionNode(
              stepId: node.stepId,
              executionId: node.executionId,
              section: node.section,
              plane: node.plane,
              timeoutMs: node.timeoutMs,
              evidence: node.evidence,
              safety: node.safety,
              sourcePath: node.sourcePath,
              description: node.description,
              callPath: node.callPath,
              operation: CockpitTestIfPlanOperation(
                condition: operation.condition,
                thenSteps: thenSteps,
                elseSteps: elseSteps,
              ),
            ),
          );
        } else {
          next.add(node);
        }
      } else if (operation is CockpitTestRetryPlanOperation) {
        final steps = await resolveNodes(operation.steps);
        if (!identical(steps, operation.steps)) {
          changed = true;
          next.add(
            CockpitTestExecutionNode(
              stepId: node.stepId,
              executionId: node.executionId,
              section: node.section,
              plane: node.plane,
              timeoutMs: node.timeoutMs,
              evidence: node.evidence,
              safety: node.safety,
              sourcePath: node.sourcePath,
              description: node.description,
              callPath: node.callPath,
              operation: CockpitTestRetryPlanOperation(
                maxAttempts: operation.maxAttempts,
                delayMs: operation.delayMs,
                steps: steps,
              ),
            ),
          );
        } else {
          next.add(node);
        }
      } else if (operation is CockpitTestLoopPlanOperation) {
        final steps = await resolveNodes(operation.steps);
        if (!identical(steps, operation.steps)) {
          changed = true;
          next.add(
            CockpitTestExecutionNode(
              stepId: node.stepId,
              executionId: node.executionId,
              section: node.section,
              plane: node.plane,
              timeoutMs: node.timeoutMs,
              evidence: node.evidence,
              safety: node.safety,
              sourcePath: node.sourcePath,
              description: node.description,
              callPath: node.callPath,
              operation: CockpitTestLoopPlanOperation(
                maxIterations: operation.maxIterations,
                condition: operation.condition,
                steps: steps,
              ),
            ),
          );
        } else {
          next.add(node);
        }
      } else {
        next.add(node);
      }
    }
    return changed ? next : nodes;
  }

  final setup = await resolveNodes(plan.setup);
  final steps = await resolveNodes(plan.steps);
  final finallySteps = await resolveNodes(plan.finallySteps);
  if (identical(setup, plan.setup) &&
      identical(steps, plan.steps) &&
      identical(finallySteps, plan.finallySteps)) {
    return plan;
  }
  return CockpitTestExecutionPlan(
    caseId: plan.caseId,
    sourceSha256: plan.sourceSha256,
    target: plan.target,
    defaults: plan.defaults,
    setup: setup,
    steps: steps,
    finallySteps: finallySteps,
    resolvedInputs: plan.resolvedInputs,
    secretBindings: plan.secretBindings,
  );
}

/// Deterministic summary of every world document and binary asset referenced
/// by [plan], used for both `_requestFingerprint` and `preparation.json`.
Map<String, Object?>? cockpitWorldSummaryOfPlan(CockpitTestExecutionPlan plan) {
  final worlds = <Map<String, Object?>>[];
  final assets = <String, String>{};
  for (final node in plan.allNodes) {
    final operation = node.operation;
    if (operation is! CockpitTestWorldPlanOperation) continue;
    final worldJson = operation.world.toJson();
    final worldSha256 = sha256.convert(utf8.encode(jsonEncode(worldJson)));
    worlds.add(<String, Object?>{
      'stepId': node.stepId,
      'world': operation.world.world,
      if (operation.sourceFile != null) 'file': operation.sourceFile,
      'sha256': worldSha256.toString(),
    });
    for (final asset in operation.assets) {
      assets[asset.relativePath] = asset.sha256;
    }
    for (final rule in operation.world.http) {
      final bodyFile = rule.bodyFile;
      final digest = rule.assetSha256;
      if (bodyFile != null && digest != null) {
        assets.putIfAbsent(bodyFile, () => digest);
      }
    }
  }
  if (worlds.isEmpty && assets.isEmpty) {
    return null;
  }
  final sortedAssets = Map<String, String>.fromEntries(
    assets.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
  );
  return <String, Object?>{
    'worlds': worlds,
    if (sortedAssets.isNotEmpty) 'assets': sortedAssets,
  };
}
