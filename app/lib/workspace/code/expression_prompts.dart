// Expression completion names sourced from expression_reference.dart for code_field.dart.
import 'package:motolii/workspace/state/document/expression_reference.dart';

/// A completion name in the expression editor (`calls` adds `()` with cursor inside).
class CodePrompt {
  const CodePrompt({required this.word, this.calls = false});
  final String word;
  final bool calls;
}

/// Top-level completion names available in the running expression.
class ExpressionPrompts {
  const ExpressionPrompts(this.direct);
  final List<CodePrompt> direct;

  /// The prompts for the names [runs] says the running expression has (`Layer.wiggle` to `bare` or `member`).
  factory ExpressionPrompts.of(Map<String, String> runs) {
    final direct = <CodePrompt>[];
    for (final e in expressionReference) {
      if (runs['${e.owner}.${e.name}'] == 'bare') {
        direct.add(CodePrompt(word: e.name, calls: e.calls));
      }
    }
    return ExpressionPrompts(direct);
  }
}
