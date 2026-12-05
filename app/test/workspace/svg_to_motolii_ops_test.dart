// Verifies `import_svg` PanelOp JSON parsing (native SVG rendering is delegated to SkSVGDOM + Stylo in the engine).
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show parsePanelOpsJson;

void main() {
  test('parsePanelOpsJson parses import_svg op cleanly', () {
    final parsed = parsePanelOpsJson(
      '{"ops":[{"op":"import_svg","name":"Title Frame","svg":"<svg viewBox=\\"0 0 1920 1080\\"><rect width=\\"100\\" height=\\"100\\"/></svg>"}]}',
    );
    expect(parsed.error, isNull);
    expect(parsed.ops, hasLength(1));
    expect(parsed.ops.first.op, 'import_svg');
    expect(parsed.ops.first.name, 'Title Frame');
    expect(parsed.ops.first.svg, contains('<rect'));
  });
}
