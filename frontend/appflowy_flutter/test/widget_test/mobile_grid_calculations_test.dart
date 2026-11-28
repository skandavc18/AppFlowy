import 'package:appflowy/plugins/database/application/calculations/calculations_service.dart';
import 'package:appflowy/plugins/database/application/cell/cell_controller.dart';
import 'package:appflowy/plugins/database/domain/cell_service.dart';
import 'package:appflowy/plugins/database/domain/field_service.dart';
import 'package:appflowy/plugins/database/grid/presentation/mobile_grid_page.dart';
import 'package:appflowy/plugins/database/grid/presentation/widgets/calculations/calculate_cell.dart';
import 'package:appflowy/plugins/database/grid/presentation/widgets/header/mobile_field_button.dart';
import 'package:appflowy/workspace/application/settings/appearance/base_appearance.dart';
import 'package:appflowy/workspace/application/settings/appearance/desktop_appearance.dart';
import 'package:appflowy_backend/protobuf/flowy-database2/protobuf.dart';
import 'package:flowy_infra/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../bloc_test/grid_test/util.dart';

void main() {
  late AppFlowyGridTest backend;
  setUpAll(() async => backend = await AppFlowyGridTest.ensureInitialized());

  testWidgets(
      'mobile table footer shows live aggregates aligned with its columns',
      (tester) async {
    final grid = (await tester.runAsync(backend.makeDefaultTestGrid))!;
    addTearDown(grid.databaseController.dispose);
    final amount = (await tester.runAsync(() async {
      final result = await FieldBackendService.createField(
        viewId: grid.viewId,
        fieldName: 'Amount',
        fieldType: FieldType.Number,
      );
      return result.fold(
        (field) => field,
        (error) => throw StateError(error.msg),
      );
    }))!;
    final cell =
        CellContext(fieldId: amount.id, rowId: grid.rowInfos.first.rowId);
    await tester.runAsync(() async {
      final result = await CellBackendService.updateCell(
        viewId: grid.viewId,
        cellContext: cell,
        data: '=120*4',
      );
      result.onFailure((error) => throw StateError(error.msg));
      expect(
        await CalculationsBackendService(viewId: grid.viewId).updateCalculation(
          amount.id,
          CalculationType.Sum,
        ),
        isNull,
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: DesktopAppearance().getThemeData(
          AppTheme.fallback,
          Brightness.light,
          preferredFontFamily,
          builtInCodeFontFamily,
        ),
        home: Scaffold(
          body: MobileGridPage(
            view: grid.view,
            databaseController: grid.databaseController,
          ),
        ),
      ),
    );
    final footer = find.byWidgetPredicate(
      (widget) => widget is CalculateCell && widget.fieldInfo.id == amount.id,
    );
    Future<void> waitForValue(String value) async {
      for (var attempt = 0; attempt < 60; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 25));
        if (footer.evaluate().isNotEmpty &&
            tester.widget<CalculateCell>(footer).calculation?.value == value) {
          return;
        }
      }
      expect(tester.takeException(), isNull);
      final cells = find.byType(CalculateCell).evaluate().map((element) {
        final cell = element.widget as CalculateCell;
        return '${cell.fieldInfo.id}: ${cell.calculation?.value}';
      }).join(', ');
      fail(
        'Mobile calculation did not show $value. Footer cells: $cells; '
        'fields: ${grid.fieldController.fieldInfos.map((field) => '${field.id}/${field.visibility}').join(', ')}',
      );
    }

    await waitForValue('480.00');
    final header = find.byWidgetPredicate(
      (widget) =>
          widget is MobileFieldButton && widget.fieldInfo.id == amount.id,
    );
    expect(tester.getSize(footer).width, tester.getSize(header).width);
    expect(
      tester.getTopLeft(footer).dx,
      closeTo(tester.getTopLeft(header).dx, 0.1),
    );
    final horizontal = find
        .ancestor(
          of: footer,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is SingleChildScrollView &&
                widget.scrollDirection == Axis.horizontal,
          ),
        )
        .last;
    await tester.drag(horizontal, const Offset(-250, 0));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(footer).dx,
      closeTo(tester.getTopLeft(header).dx, 0.1),
    );
    await tester.runAsync(() async {
      final result = await CellBackendService.updateCell(
        viewId: grid.viewId,
        cellContext: cell,
        data: '5',
      );
      result.onFailure((error) => throw StateError(error.msg));
    });
    await waitForValue('5.00');
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });
}
