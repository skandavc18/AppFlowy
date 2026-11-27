use std::time::Duration;

mod database {
  pub mod database_editor;
  pub mod mock_data;
}

use collab_database::rows::RowId;
use collab_database::template::number_parse::NumberCellData;
use collab_database::views::OrderObjectPosition;
use flowy_database2::entities::{
  CalculationType, CreateFieldParams, FieldChangesetPB, FieldType, UpdateCalculationChangesetPB,
};
use flowy_database2::services::database::DatabaseEditor;
use lib_infra::box_any::BoxAny;
use uuid::Uuid;

use crate::database::database_editor::DatabaseEditorTest;

async fn number_field(test: &DatabaseEditorTest, name: &str) -> String {
  test
    .editor
    .create_field_with_type_option(CreateFieldParams {
      view_id: test.view_id.clone(),
      field_name: Some(name.into()),
      field_type: FieldType::Number,
      type_option_data: None,
      position: OrderObjectPosition::End,
    })
    .await
    .unwrap()
    .id
}

async fn set_number(editor: &DatabaseEditor, view: &str, row: &RowId, field: &str, input: &str) {
  editor
    .update_cell_with_changeset(view, row, field, BoxAny::new(input.to_owned()))
    .await
    .unwrap();
}

async fn number(editor: &DatabaseEditor, row: &RowId, field: &str) -> String {
  NumberCellData::from(&editor.get_cell(field, row).await.unwrap()).0
}

async fn wait_for_calculation(editor: &DatabaseEditor, view: &str, expected: &str) {
  tokio::time::timeout(Duration::from_secs(5), async {
    loop {
      let calculations = editor.get_all_calculations(view).await;
      if calculations
        .items
        .first()
        .is_some_and(|calculation| calculation.value == expected)
      {
        break;
      }
      tokio::time::sleep(Duration::from_millis(25)).await;
    }
  })
  .await
  .unwrap_or_else(|_| panic!("Calculation did not become {expected}"));
}

#[tokio::test]
async fn number_formulas_and_cross_column_calculations_stay_live_and_persist() {
  let test = DatabaseEditorTest::new_grid().await;
  let quantity = number_field(&test, "Quantity").await;
  let total = number_field(&test, "Total").await;
  let cost = number_field(&test, "Cost").await;
  let row = &test.rows[0].id;
  let editor = &test.editor;
  let view = &test.view_id;

  set_number(editor, view, row, &quantity, "=120*4").await;
  assert_eq!(number(editor, row, &quantity).await, "480");
  assert!(
    editor
      .update_cell_with_changeset(view, row, &quantity, BoxAny::new("=120*".to_owned()))
      .await
      .is_err()
  );
  assert_eq!(number(editor, row, &quantity).await, "480");

  set_number(editor, view, row, &quantity, "4").await;
  set_number(editor, view, row, &total, "=120*column(\"Quantity\")").await;
  set_number(editor, view, row, &cost, "5").await;
  assert_eq!(number(editor, row, &total).await, "480");
  let cell = editor.get_cell_pb(&total, row).await.unwrap();
  assert_eq!(cell.formula, "=120*column(\"Quantity\")");
  assert_eq!(String::from_utf8(cell.data).unwrap(), "480");

  let formula = "=sum(column(\"Total\"))-sum(column(\"Cost\"))";
  editor
    .update_calculation(UpdateCalculationChangesetPB {
      view_id: view.clone(),
      field_id: total.clone(),
      calculation_id: Some("custom-total".into()),
      calculation_type: CalculationType::Sum,
      ..Default::default()
    })
    .await
    .unwrap();
  wait_for_calculation(editor, view, "480.00").await;
  editor
    .update_calculation(UpdateCalculationChangesetPB {
      view_id: view.clone(),
      field_id: total.clone(),
      calculation_id: Some("custom-total".into()),
      calculation_type: CalculationType::Custom,
      formula: formula.into(),
    })
    .await
    .unwrap();
  wait_for_calculation(editor, view, "475").await;

  set_number(editor, view, row, &cost, "7").await;
  wait_for_calculation(editor, view, "473").await;
  set_number(editor, view, row, &quantity, "5").await;
  assert_eq!(number(editor, row, &total).await, "600");
  wait_for_calculation(editor, view, "593").await;

  assert!(
    editor
      .update_cell_with_changeset(
        view,
        row,
        &quantity,
        BoxAny::new("=column(\"Total\")".to_owned())
      )
      .await
      .is_err()
  );
  assert_eq!(number(editor, row, &quantity).await, "5");
  assert!(
    editor
      .update_cell_with_changeset(
        view,
        row,
        &total,
        BoxAny::new("=column(\"Missing\")".to_owned())
      )
      .await
      .is_err()
  );
  assert_eq!(number(editor, row, &total).await, "600");
  assert!(
    editor
      .update_calculation(UpdateCalculationChangesetPB {
        view_id: view.clone(),
        field_id: total.clone(),
        calculation_id: Some("custom-total".into()),
        calculation_type: CalculationType::Custom,
        formula: "=sum(column(\"Missing\"))".into(),
      })
      .await
      .is_err()
  );

  editor
    .update_field(FieldChangesetPB {
      view_id: view.clone(),
      field_id: quantity.clone(),
      name: Some("Units".into()),
      ..Default::default()
    })
    .await
    .unwrap();
  editor
    .update_field(FieldChangesetPB {
      view_id: view.clone(),
      field_id: cost.clone(),
      name: Some("Expenses".into()),
      ..Default::default()
    })
    .await
    .unwrap();
  assert_eq!(
    editor.get_cell_pb(&total, row).await.unwrap().formula,
    "=120*column(\"Units\")"
  );
  let calculations = editor.get_all_calculations(view).await;
  assert_eq!(
    calculations.items[0].formula,
    "=sum(column(\"Total\"))-sum(column(\"Expenses\"))"
  );
  editor.close_view(view).await;
  editor.open_database_view(view, None).await.unwrap();
  assert_eq!(
    editor.get_all_calculations(view).await.items[0].calculation_type,
    CalculationType::Custom
  );
  set_number(editor, view, row, &quantity, "3").await;
  assert_eq!(number(editor, row, &total).await, "360");
  wait_for_calculation(editor, view, "353").await;
  editor
    .clear_cell(view, row.clone(), &quantity)
    .await
    .unwrap();
  assert_eq!(number(editor, row, &total).await, "0");
  wait_for_calculation(editor, view, "-7").await;
}

#[tokio::test]
async fn duplicated_tables_have_independent_rows_live_formulas_and_calculations() {
  let test = DatabaseEditorTest::new_grid().await;
  let quantity = number_field(&test, "Quantity").await;
  let total = number_field(&test, "Total").await;
  let original_row = &test.rows[0].id;
  set_number(&test.editor, &test.view_id, original_row, &quantity, "4").await;
  set_number(
    &test.editor,
    &test.view_id,
    original_row,
    &total,
    "=120*column(\"Quantity\")",
  )
  .await;
  test
    .editor
    .update_calculation(UpdateCalculationChangesetPB {
      view_id: test.view_id.clone(),
      field_id: total.clone(),
      calculation_type: CalculationType::Custom,
      formula: "=sum(column(\"Total\"))".into(),
      ..Default::default()
    })
    .await
    .unwrap();
  let copy_view = Uuid::new_v4().to_string();
  test
    .sdk
    .database_manager
    .duplicate_database(&test.view_id, &copy_view)
    .await
    .unwrap();
  let copy = test
    .sdk
    .database_manager
    .get_database_editor_with_view_id(&copy_view)
    .await
    .unwrap();
  copy.open_database_view(&copy_view, None).await.unwrap();
  let rows = copy.get_all_rows(&copy_view).await.unwrap();
  assert_eq!(rows.len(), test.rows.len());
  let copy_row = &rows
    .iter()
    .find(|row| {
      row
        .cells
        .get(&quantity)
        .is_some_and(|cell| NumberCellData::from(cell).0 == "4")
    })
    .unwrap()
    .id;
  assert_ne!(copy_row, original_row);
  assert_eq!(
    copy.get_cell_pb(&total, copy_row).await.unwrap().formula,
    "=120*column(\"Quantity\")"
  );
  let calculations = copy.get_all_calculations(&copy_view).await;
  assert_eq!(calculations.items.len(), 1);
  assert_eq!(calculations.items[0].formula, "=sum(column(\"Total\"))");
  wait_for_calculation(&copy, &copy_view, "480").await;

  set_number(&copy, &copy_view, copy_row, &quantity, "9").await;
  assert_eq!(number(&copy, copy_row, &total).await, "1080");
  assert_eq!(number(&test.editor, original_row, &total).await, "480");
  wait_for_calculation(&copy, &copy_view, "1080").await;
  wait_for_calculation(&test.editor, &test.view_id, "480").await;
  set_number(&test.editor, &test.view_id, original_row, &quantity, "2").await;
  assert_eq!(number(&test.editor, original_row, &total).await, "240");
  assert_eq!(number(&copy, copy_row, &total).await, "1080");
  copy.close_view(&copy_view).await;
  copy.open_database_view(&copy_view, None).await.unwrap();
  assert_eq!(
    copy.get_all_calculations(&copy_view).await.items[0].formula,
    "=sum(column(\"Total\"))"
  );
}
