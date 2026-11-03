import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('cockpitLayerTreeHasPlatformView', () {
    test('returns false for a null tree', () {
      expect(cockpitLayerTreeHasPlatformView(null), isFalse);
    });

    test('returns false for an empty container tree', () {
      expect(cockpitLayerTreeHasPlatformView(ContainerLayer()), isFalse);
    });

    test('returns false for a plain picture tree', () {
      final root = ContainerLayer()
        ..append(PictureLayer(const Rect.fromLTWH(0, 0, 10, 10)));
      expect(cockpitLayerTreeHasPlatformView(root), isFalse);
    });

    test('detects a directly nested platform view layer', () {
      final root = ContainerLayer()..append(_platformViewLayer());
      expect(cockpitLayerTreeHasPlatformView(root), isTrue);
    });

    test('detects a platform view layer deep in the tree', () {
      final root = ContainerLayer();
      var branch = root;
      for (var i = 0; i < 8; i += 1) {
        final next = ContainerLayer();
        branch.append(next);
        branch = next;
      }
      branch.append(_platformViewLayer());
      expect(cockpitLayerTreeHasPlatformView(root), isTrue);
    });

    test('stops at the traversal depth cap', () {
      // A chain longer than the depth cap with a platform view only at the
      // bottom must not reach it, while one within the cap still detects.
      final root = ContainerLayer();
      var deep = root;
      for (var i = 0; i < _layerTraversalMaxDepth + 10; i += 1) {
        final next = ContainerLayer();
        deep.append(next);
        deep = next;
      }
      deep.append(_platformViewLayer());
      expect(cockpitLayerTreeHasPlatformView(root), isFalse);

      final shallow = ContainerLayer()..append(_platformViewLayer());
      expect(cockpitLayerTreeHasPlatformView(shallow), isTrue);
    });
  });

  group('CockpitSurfaceState.hasPlatformViewLayers', () {
    testWidgets('reports platform views painted under the boundary', (
      tester,
    ) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: CockpitSurface(
            routeName: '/',
            child: Align(
              alignment: Alignment.center,
              child: _PlatformViewLeaf(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final state = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      expect(state.hasPlatformViewLayers(), isTrue);
    });

    testWidgets('reports no platform views for a plain Flutter tree', (
      tester,
    ) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: CockpitSurface(
            routeName: '/',
            child: Align(
              alignment: Alignment.center,
              child: SizedBox(width: 24, height: 24),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final state = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      expect(state.hasPlatformViewLayers(), isFalse);
    });
  });
}

PlatformViewLayer _platformViewLayer() {
  return PlatformViewLayer(rect: const Rect.fromLTWH(0, 0, 20, 20), viewId: 7);
}

/// The traversal depth cap mirrored from cockpit_surface.dart. The test only
/// needs the numeric bound, not the symbol.
const int _layerTraversalMaxDepth = 64;

/// Paints a real [PlatformViewLayer] inside the surface repaint boundary, the
/// same layer shape hybrid composition produces for a native view.
class _PlatformViewLeaf extends LeafRenderObjectWidget {
  const _PlatformViewLeaf();

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderPlatformViewLeaf();
  }
}

class _RenderPlatformViewLeaf extends RenderBox {
  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void performLayout() {
    size = constraints.constrain(const Size(20, 20));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    context.addLayer(PlatformViewLayer(rect: offset & size, viewId: 7));
  }
}
