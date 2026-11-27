import 'package:appflowy/plugins/database/grid/presentation/widgets/calculations/custom_calculation_dialog.dart';
import 'package:appflowy/shared/paper_theme.dart';
import 'package:appflowy_backend/protobuf/flowy-error/errors.pb.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final mode in ['light', 'dark', 'paper']) {
    testWidgets('custom formula saves and uses the $mode surface', (
      tester,
    ) async {
      String? saved;
      final theme = ThemeData(
        brightness: mode == 'dark' ? Brightness.dark : Brightness.light,
        extensions: [
          PaperThemeExtension(enabled: mode == 'paper'),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => CustomCalculationDialog(
                  initialFormula: '=sum(column("Amount"))',
                  onSave: (formula) async {
                    saved = formula;
                    return null;
                  },
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final dialog = tester.widget<AlertDialog>(find.byType(AlertDialog));
      expect(
        dialog.backgroundColor,
        mode == 'paper'
            ? PaperTheme.editorBackground
            : theme.colorScheme.surface,
      );
      await tester.enterText(
        find.byType(TextField),
        '=sum(column("Revenue"))-sum(column("Cost"))',
      );
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(saved, '=sum(column("Revenue"))-sum(column("Cost"))');
      expect(find.byType(CustomCalculationDialog), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('invalid formulas retain the draft and show the backend error', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: CustomCalculationDialog(
          initialFormula: '=1/0',
          onSave: (_) async => FlowyError(msg: 'Division by zero'),
        ),
      ),
    );
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    expect(find.text('Division by zero'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '=1/0',
    );
    expect(find.byType(CustomCalculationDialog), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
  });
}
