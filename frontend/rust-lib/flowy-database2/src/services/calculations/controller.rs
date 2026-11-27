use async_trait::async_trait;
use std::collections::HashMap;
use std::str::FromStr;
use std::sync::Arc;

use collab_database::fields::Field;
use collab_database::rows::{Cell, Row};
use flowy_error::FlowyResult;
use lib_infra::priority_task::{QualityOfService, Task, TaskContent, TaskDispatcher};
use serde::{Deserialize, Serialize};
use tokio::sync::RwLock as TokioRwLock;
use tracing::{error, instrument, trace};

use crate::entities::{
  CalculationChangesetNotificationPB, CalculationPB, CalculationType, FieldType,
};
use crate::services::calculations::CalculationsByFieldIdCache;
use crate::services::database_view::{DatabaseViewChanged, DatabaseViewChangedNotifier};
use crate::services::formula::{Formula, FormulaError, FormulaMode, FormulaResult, numeric_cell};
use crate::utils::cache::AnyTypeCache;

use super::{Calculation, CalculationChangeset, CalculationsService};

#[async_trait]
pub trait CalculationsDelegate: Send + Sync + 'static {
  async fn get_cells_for_field(&self, view_id: &str, field_id: &str) -> Vec<Arc<Cell>>;
  async fn get_field(&self, field_id: &str) -> Option<Field>;
  async fn get_fields(&self, view_id: &str) -> Vec<Field>;
  async fn get_calculation(&self, view_id: &str, field_id: &str) -> Option<Arc<Calculation>>;
  async fn get_all_calculations(&self, view_id: &str) -> Vec<Arc<Calculation>>;
  async fn update_calculation(&self, view_id: &str, calculation: Calculation);
  async fn remove_calculation(&self, view_id: &str, calculation_id: &str);
}

pub struct CalculationsController {
  view_id: String,
  handler_id: String,
  delegate: Box<dyn CalculationsDelegate>,
  calculations_by_field_cache: CalculationsByFieldIdCache,
  task_scheduler: Arc<TokioRwLock<TaskDispatcher>>,
  calculations_service: CalculationsService,
  notifier: DatabaseViewChangedNotifier,
}

impl Drop for CalculationsController {
  fn drop(&mut self) {
    tracing::trace!("Drop {}", std::any::type_name::<Self>());
  }
}

impl CalculationsController {
  pub fn new<T>(
    view_id: &str,
    handler_id: &str,
    delegate: T,
    calculations: Vec<Arc<Calculation>>,
    task_scheduler: Arc<TokioRwLock<TaskDispatcher>>,
    notifier: DatabaseViewChangedNotifier,
  ) -> Self
  where
    T: CalculationsDelegate + 'static,
  {
    let this = Self {
      view_id: view_id.to_string(),
      handler_id: handler_id.to_string(),
      delegate: Box::new(delegate),
      calculations_by_field_cache: AnyTypeCache::<String>::new(),
      task_scheduler,
      calculations_service: CalculationsService::new(),
      notifier,
    };
    this.update_cache(calculations);
    this
  }

  pub async fn close(&self) {
    self
      .task_scheduler
      .write()
      .await
      .unregister_handler(&self.handler_id)
      .await;
  }

  #[tracing::instrument(name = "schedule_calculation_task", level = "trace", skip(self))]
  pub(crate) async fn gen_task(&self, task_type: CalculationEvent, qos: QualityOfService) {
    let task_id = self.task_scheduler.read().await.next_task_id();
    let task = Task::new(
      &self.handler_id,
      task_id,
      TaskContent::Text(task_type.to_json_string()),
      qos,
    );
    self.task_scheduler.write().await.add_task(task);
  }

  #[tracing::instrument(
    name = "process_calculation_task",
    level = "trace",
    skip_all,
    fields(calculation_result),
    err
  )]
  pub async fn process(&self, predicate: &str) -> FlowyResult<()> {
    let event_type = CalculationEvent::from_str(predicate).unwrap();
    trace!(
      "[Database Calculate] Processing calculation event: {:?}",
      event_type
    );
    match event_type {
      CalculationEvent::RowChanged(row) => self.handle_row_changed(&row).await,
      CalculationEvent::CellUpdated(field_id) => self.handle_cell_changed(field_id).await,
      CalculationEvent::FieldDeleted(field_id) => self.handle_field_deleted(field_id).await,
      CalculationEvent::FieldTypeChanged(field_id, new_field_type) => {
        self
          .handle_field_type_changed(field_id, new_field_type)
          .await
      },
    }

    Ok(())
  }

  pub async fn did_receive_field_deleted(&self, field_id: String) {
    self
      .gen_task(
        CalculationEvent::FieldDeleted(field_id),
        QualityOfService::Background,
      )
      .await
  }

  async fn handle_field_deleted(&self, field_id: String) {
    let calculation = self
      .delegate
      .get_calculation(&self.view_id, &field_id)
      .await;

    if let Some(calculation) = calculation {
      self
        .delegate
        .remove_calculation(&self.view_id, &calculation.id)
        .await;

      let notification = CalculationChangesetNotificationPB::from_delete(
        &self.view_id,
        vec![CalculationPB::from(&calculation)],
      );

      let _ = self
        .notifier
        .send(DatabaseViewChanged::CalculationValueNotification(
          notification,
        ));
    }
    self.handle_cell_changed(field_id).await;
  }

  pub async fn did_receive_field_type_changed(&self, field_id: String, new_field_type: FieldType) {
    self
      .gen_task(
        CalculationEvent::FieldTypeChanged(field_id, new_field_type),
        QualityOfService::Background,
      )
      .await
  }

  async fn handle_field_type_changed(&self, field_id: String, new_field_type: FieldType) {
    let calculation = self
      .delegate
      .get_calculation(&self.view_id, &field_id)
      .await;

    if let Some(calculation) = calculation {
      let calc_type: CalculationType = calculation.calculation_type.into();
      if !calc_type.is_allowed(new_field_type) {
        self
          .delegate
          .remove_calculation(&self.view_id, &calculation.id)
          .await;

        let notification = CalculationChangesetNotificationPB::from_delete(
          &self.view_id,
          vec![CalculationPB::from(&calculation)],
        );

        let _ = self
          .notifier
          .send(DatabaseViewChanged::CalculationValueNotification(
            notification,
          ));
      }
      self.handle_cell_changed(field_id).await;
    }
  }

  pub async fn did_receive_cell_changed(&self, field_id: String) {
    self
      .gen_task(
        CalculationEvent::CellUpdated(field_id),
        QualityOfService::Background,
      )
      .await
  }

  pub(crate) async fn handle_cell_changed(&self, field_id: String) {
    let calculations = self.delegate.get_all_calculations(&self.view_id).await;
    for calculation in calculations {
      if calculation.field_id != field_id
        && calculation.calculation_type != CalculationType::Custom.value()
      {
        continue;
      }
      if let Some(field) = self.delegate.get_field(&calculation.field_id).await {
        let cells = self
          .delegate
          .get_cells_for_field(&self.view_id, &calculation.field_id)
          .await;

        // Update the calculation
        if let Some(update) = self
          .update_calculation(calculation.as_ref(), &field, cells)
          .await
        {
          self
            .delegate
            .update_calculation(&self.view_id, update.clone())
            .await;

          // Send notification
          let notification = CalculationChangesetNotificationPB::from_update(
            &self.view_id,
            vec![self.calculation_pb(&update).await],
          );

          if let Err(err) = self
            .notifier
            .send(DatabaseViewChanged::CalculationValueNotification(
              notification,
            ))
          {
            error!("Failed to send calculation notification: {:?}", err);
          }
        }
      }
    }
  }

  pub async fn did_receive_row_changed(&self, row: Row) {
    self
      .gen_task(
        CalculationEvent::RowChanged(row),
        QualityOfService::Background,
      )
      .await
  }

  async fn handle_row_changed(&self, row: &Row) {
    let mut updates = vec![];
    let calculations = self.delegate.get_all_calculations(&self.view_id).await;
    for calculation in calculations {
      if !row.cells.is_empty()
        && !row.cells.contains_key(&calculation.field_id)
        && calculation.calculation_type != CalculationType::Custom.value()
      {
        continue;
      }
      if let Some(field) = self.delegate.get_field(&calculation.field_id).await {
        let cells = self
          .delegate
          .get_cells_for_field(&self.view_id, &field.id)
          .await;
        updates.extend(self.handle_cells_changed(&field, &calculation, cells).await);
      }
    }

    if !updates.is_empty() {
      let notification = CalculationChangesetNotificationPB::from_update(&self.view_id, updates);
      if let Err(err) = self
        .notifier
        .send(DatabaseViewChanged::CalculationValueNotification(
          notification,
        ))
      {
        error!("Failed to send calculation notification: {:?}", err);
      }
    }
  }

  /// field_cells will be the cells that belong to the field with field_id
  pub async fn handle_cells_changed(
    &self,
    field: &Field,
    calculation: &Calculation,
    field_cells: Vec<Arc<Cell>>,
  ) -> Vec<CalculationPB> {
    let mut updates = vec![];
    let update = self
      .update_calculation(calculation, field, field_cells)
      .await;
    if let Some(update) = update {
      updates.push(self.calculation_pb(&update).await);
      self
        .delegate
        .update_calculation(&self.view_id, update)
        .await;
    }

    updates
  }

  #[instrument(level = "trace", skip_all)]
  async fn update_calculation(
    &self,
    calculation: &Calculation,
    field: &Field,
    cells: Vec<Arc<Cell>>,
  ) -> Option<Calculation> {
    let value = self.calculate_value(calculation, field, cells).await;

    if value != calculation.value {
      return Some(calculation.with_value(value));
    }

    None
  }

  pub async fn bind_custom_formula(&self, source: &str) -> FlowyResult<Formula> {
    let fields = self.delegate.get_fields(&self.view_id).await;
    Ok(Formula::new(source, FormulaMode::Calculation)?.bind(&fields, FormulaMode::Calculation)?)
  }

  async fn calculation_pb(&self, calculation: &Calculation) -> CalculationPB {
    let fields = if calculation.formula.is_some() {
      self.delegate.get_fields(&self.view_id).await
    } else {
      Vec::new()
    };
    CalculationPB::from_calculation(calculation, &fields)
  }

  async fn calculate_value(
    &self,
    calculation: &Calculation,
    field: &Field,
    cells: Vec<Arc<Cell>>,
  ) -> String {
    if calculation.calculation_type != CalculationType::Custom.value() {
      return self
        .calculations_service
        .calculate(field, calculation.calculation_type, cells);
    }
    match self.calculate_custom(calculation).await {
      Ok(value) => value,
      Err(error) => {
        error!(calculation_id = %calculation.id, %error, "Custom calculation failed");
        error.to_string()
      },
    }
  }

  async fn calculate_custom(&self, calculation: &Calculation) -> FormulaResult<String> {
    let formula = calculation
      .formula
      .as_ref()
      .ok_or_else(|| FormulaError::value("A custom calculation needs a formula"))?;
    let fields = self.delegate.get_fields(&self.view_id).await;
    let formula = formula.bind(&fields, FormulaMode::Calculation)?;
    let mut columns = HashMap::new();
    for field_id in formula.columns.values() {
      if columns.contains_key(field_id) {
        continue;
      }
      let field = fields
        .iter()
        .find(|field| &field.id == field_id)
        .ok_or_else(|| FormulaError::reference("The referenced column was deleted"))?;
      let cells = self
        .delegate
        .get_cells_for_field(&self.view_id, field_id)
        .await;
      let mut values = Vec::new();
      for cell in cells {
        if let Some(value) = numeric_cell(field, &cell)? {
          values.push(value);
        }
      }
      columns.insert(field_id.clone(), values);
    }
    let value = formula.evaluate(FormulaMode::Calculation, |name, aggregate| {
      let values = formula
        .columns
        .get(name)
        .and_then(|id| columns.get(id))
        .ok_or_else(|| FormulaError::reference(format!("Column \"{name}\" was not found")))?;
      aggregate
        .ok_or_else(|| FormulaError::value("An aggregate function is required"))?
        .calculate(values)
    })?;
    Ok(value.normalize().to_string())
  }

  pub async fn did_receive_changes(
    &self,
    changeset: CalculationChangeset,
  ) -> Option<CalculationChangesetNotificationPB> {
    let mut notification: Option<CalculationChangesetNotificationPB> = None;

    if let Some(insert) = &changeset.insert_calculation {
      let cells = self
        .delegate
        .get_cells_for_field(&self.view_id, &insert.field_id)
        .await;

      let field = self.delegate.get_field(&insert.field_id).await?;

      let value = self.calculate_value(insert, &field, cells).await;

      notification = Some(CalculationChangesetNotificationPB::from_insert(
        &self.view_id,
        vec![CalculationPB::from(&insert.with_value(value))],
      ))
    }

    if let Some(delete) = &changeset.delete_calculation {
      notification = Some(CalculationChangesetNotificationPB::from_delete(
        &self.view_id,
        vec![CalculationPB::from(delete)],
      ))
    }

    notification
  }

  fn update_cache(&self, calculations: Vec<Arc<Calculation>>) {
    for calculation in calculations {
      let field_id = &calculation.field_id;
      self
        .calculations_by_field_cache
        .insert(field_id, calculation.clone());
    }
  }
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub(crate) enum CalculationEvent {
  RowChanged(Row),
  CellUpdated(String),
  FieldTypeChanged(String, FieldType),
  FieldDeleted(String),
}

impl CalculationEvent {
  fn to_json_string(&self) -> String {
    serde_json::to_string(self).unwrap()
  }
}

impl FromStr for CalculationEvent {
  type Err = serde_json::Error;
  fn from_str(s: &str) -> Result<Self, Self::Err> {
    serde_json::from_str(s)
  }
}
