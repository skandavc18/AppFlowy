import 'dart:async';

import 'package:appflowy/plugins/database/application/calculations/calculation_type_ext.dart';
import 'package:appflowy/plugins/database/application/field/field_info.dart';
import 'package:appflowy/plugins/database/grid/application/calculations/calculations_bloc.dart';
import 'package:appflowy/plugins/database/grid/presentation/widgets/calculations/calculate_cell.dart';
import 'package:appflowy/plugins/database/grid/presentation/widgets/calculations/custom_calculation_dialog.dart';
import 'package:appflowy/shared/paper_theme.dart';
import 'package:appflowy/workspace/application/settings/appearance/base_appearance.dart';
import 'package:appflowy/workspace/application/settings/appearance/desktop_appearance.dart';
import 'package:appflowy_backend/protobuf/flowy-database2/protobuf.dart';
import 'package:appflowy_backend/protobuf/flowy-error/errors.pb.dart';
import 'package:flowy_infra/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final mode in ['light', 'dark', 'paper']) {
    testWidgets('$mode: mobile Calculate is visible and opens touch options',
        (tester) async {
      final bloc = _Calculations();
      addTearDown(bloc.updates.close);
      await _mountMobileCalculation(tester, mode, bloc);
      final opacity = tester.widget<AnimatedOpacity>(
        find.descendant(
          of: find.byType(CalculateCell),
          matching: find.byType(AnimatedOpacity),
        ),
      );
      expect(opacity.opacity, 1);
      expect(tester.getSize(find.byType(CalculateCell)).height, 48);
      await tester.tap(find.byType(CalculateCell));
      await tester.pumpAndSettle();
      final option = find.widgetWithText(ListTile, CalculationType.Sum.label);
      expect(tester.getSize(option).height, greaterThanOrEqualTo(48));
      await tester.tap(option);
      await tester.pumpAndSettle();
      expect(
        bloc.events,
        [
          const CalculationsEvent.updateCalculationType(
            'amount',
            CalculationType.Sum,
          ),
        ],
      );
      expect(tester.takeException(), isNull);
    });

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

  testWidgets('mobile custom calculation opens the saved formula',
      (tester) async {
    final bloc = _Calculations();
    addTearDown(bloc.updates.close);
    const formula = '=sum(column("Amount"))/2';
    await _mountMobileCalculation(
      tester,
      'paper',
      bloc,
      calculation: CalculationPB(
        id: 'custom',
        fieldId: 'amount',
        calculationType: CalculationType.Custom,
        value: '120',
        formula: formula,
      ),
    );
    await tester.tap(find.byType(CalculateCell));
    await tester.pumpAndSettle();
    await tester
        .tap(find.widgetWithText(ListTile, CalculationType.Custom.label));
    await tester.pumpAndSettle();
    expect(find.byType(CustomCalculationDialog), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      formula,
    );
  });

  testWidgets('read-only mobile calculations display values but cannot edit',
      (tester) async {
    final bloc = _Calculations();
    addTearDown(bloc.updates.close);
    await _mountMobileCalculation(
      tester,
      'light',
      bloc,
      editable: false,
      calculation: CalculationPB(
        id: 'sum',
        fieldId: 'amount',
        calculationType: CalculationType.Sum,
        value: '480.00',
      ),
    );
    expect(find.textContaining('480'), findsOneWidget);
    await tester.tap(find.byType(CalculateCell));
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsNothing);
    expect(bloc.events, isEmpty);
  });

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

Future<void> _mountMobileCalculation(
  WidgetTester tester,
  String mode,
  _Calculations bloc, {
  CalculationPB? calculation,
  bool editable = true,
}) =>
    tester.pumpWidget(
      MaterialApp(
        theme: DesktopAppearance().getThemeData(
          mode == 'paper'
              ? AppTheme.builtins
                  .firstWhere((theme) => theme.themeName == BuiltInTheme.paper)
              : AppTheme.fallback,
          mode == 'dark' ? Brightness.dark : Brightness.light,
          preferredFontFamily,
          builtInCodeFontFamily,
        ),
        home: Scaffold(
          body: BlocProvider<CalculationsBloc>.value(
            value: bloc,
            child: CalculateCell(
              width: 200,
              isMobile: true,
              isEditable: editable,
              fieldInfo: FieldInfo.initial(
                FieldPB(
                  id: 'amount',
                  name: 'Amount',
                  fieldType: FieldType.Number,
                  typeOptionData: NumberTypeOptionPB().writeToBuffer(),
                ),
              ),
              calculation: calculation,
            ),
          ),
        ),
      ),
    );

class _Calculations extends Fake implements CalculationsBloc {
  final events = <CalculationsEvent>[];
  final updates = StreamController<CalculationsState>.broadcast();

  @override
  String get viewId => 'mobile-grid';

  @override
  CalculationsState get state => CalculationsState.initial();

  @override
  Stream<CalculationsState> get stream => updates.stream;

  @override
  void add(CalculationsEvent event) => events.add(event);
}
