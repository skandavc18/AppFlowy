use std::collections::{HashMap, HashSet};
use std::fmt::{Display, Formatter};
use std::ops::Range;
use std::str::FromStr;
use std::sync::Arc;

use collab::preclude::Any;
use collab::preclude::encoding::serde::from_any;
use collab_database::fields::Field;
use collab_database::fields::number_type_option::NumberTypeOption;
use collab_database::rows::{Cell, Cells};
use collab_database::template::number_parse::NumberCellData;
use flowy_error::FlowyError;
use rust_decimal::Decimal;
use serde::{Deserialize, Serialize};

use crate::entities::FieldType;
use crate::services::cell::CellDataChangeset;

pub const NUMBER_FORMULA: &str = "number_formula";
pub const NUMBER_FORMULA_ERROR: &str = "number_formula_error";
const MAX_DEPTH: usize = 64;

pub type FormulaResult<T> = Result<T, FormulaError>;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FormulaError(String);

impl FormulaError {
  pub fn value(message: impl Display) -> Self {
    Self(format!("#VALUE! {message}"))
  }

  pub fn reference(message: impl Display) -> Self {
    Self(format!("#REF! {message}"))
  }

  fn overflow() -> Self {
    Self("#NUM! The result is outside the supported numeric range".into())
  }
}

impl Display for FormulaError {
  fn fmt(&self, f: &mut Formatter<'_>) -> std::fmt::Result {
    f.write_str(&self.0)
  }
}

impl std::error::Error for FormulaError {}

impl From<FormulaError> for FlowyError {
  fn from(error: FormulaError) -> Self {
    FlowyError::invalid_data().with_context(error.to_string())
  }
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum FormulaMode {
  Row,
  Calculation,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Formula {
  pub source: String,
  #[serde(default)]
  pub columns: HashMap<String, String>,
}

impl Formula {
  pub fn new(source: &str, mode: FormulaMode) -> FormulaResult<Self> {
    let source = source.trim();
    let source = if source.starts_with('=') {
      source.to_owned()
    } else {
      format!("={source}")
    };
    let formula = Self {
      source,
      columns: HashMap::new(),
    };
    formula.expression(mode)?;
    Ok(formula)
  }

  pub fn bind(&self, fields: &[Field], mode: FormulaMode) -> FormulaResult<Self> {
    let expression = self.expression(mode)?;
    let mut bound = self.clone();
    for column in expression.columns() {
      let field = if let Some(id) = self.columns.get(&column.name) {
        fields.iter().find(|field| &field.id == id)
      } else {
        let mut matches = fields.iter().filter(|field| field.name == column.name);
        let field = matches.next();
        if matches.next().is_some() {
          return Err(FormulaError::reference(format!(
            "More than one column is named \"{}\"",
            column.name
          )));
        }
        field
      }
      .ok_or_else(|| {
        FormulaError::reference(format!("Column \"{}\" was not found", column.name))
      })?;
      if FieldType::from(field.field_type) != FieldType::Number {
        return Err(FormulaError::value(format!(
          "Column \"{}\" must be a number column",
          field.name
        )));
      }
      bound.columns.insert(column.name.clone(), field.id.clone());
    }
    Ok(bound)
  }

  pub fn has_columns(&self, mode: FormulaMode) -> FormulaResult<bool> {
    Ok(!self.expression(mode)?.columns().is_empty())
  }

  pub fn evaluate(
    &self,
    mode: FormulaMode,
    mut column: impl FnMut(&str, Option<Aggregate>) -> FormulaResult<Decimal>,
  ) -> FormulaResult<Decimal> {
    self.expression(mode)?.evaluate(&mut column)
  }

  pub fn display_source(&self, fields: &[Field], mode: FormulaMode) -> FormulaResult<String> {
    let expression = self.expression(mode)?;
    let mut source = self.source.clone();
    for column in expression.columns().into_iter().rev() {
      if let Some(field) = self
        .columns
        .get(&column.name)
        .and_then(|id| fields.iter().find(|field| &field.id == id))
      {
        let name = serde_json::to_string(&field.name)
          .map_err(|error| FormulaError::value(error.to_string()))?;
        source.replace_range(column.range.clone(), &name);
      }
    }
    Ok(source)
  }

  fn expression(&self, mode: FormulaMode) -> FormulaResult<Expression> {
    let expression = Parser::parse(&self.source)?;
    for column in expression.columns() {
      match (mode, column.aggregate) {
        (FormulaMode::Row, Some(_)) => {
          return Err(FormulaError::value(
            "Aggregate functions are only available in Calculate",
          ));
        },
        (FormulaMode::Calculation, None) => {
          return Err(FormulaError::value(
            "Use an aggregate such as sum(column(\"Name\")) in Calculate",
          ));
        },
        _ => {},
      }
    }
    Ok(expression)
  }
}

impl From<Formula> for Any {
  fn from(formula: Formula) -> Self {
    Any::Map(Arc::new(HashMap::from([
      ("source".into(), formula.source.into()),
      (
        "columns".into(),
        Any::Map(Arc::new(
          formula
            .columns
            .into_iter()
            .map(|(name, id)| (name, id.into()))
            .collect(),
        )),
      ),
    ])))
  }
}

pub fn cell_formula(cell: &Cell) -> FormulaResult<Option<Formula>> {
  match cell.get(NUMBER_FORMULA) {
    None | Some(Any::Null) => Ok(None),
    Some(value) => from_any(value)
      .map(Some)
      .map_err(|error| FormulaError::value(format!("Invalid saved formula: {error}"))),
  }
}

pub fn cell_formula_error(cell: &Cell) -> &str {
  match cell.get(NUMBER_FORMULA_ERROR) {
    Some(Any::String(error)) => error,
    _ => "",
  }
}

pub fn numeric_cell(field: &Field, cell: &Cell) -> FormulaResult<Option<Decimal>> {
  if FieldType::from(field.field_type) != FieldType::Number {
    return Err(FormulaError::value(format!(
      "Column \"{}\" must be a number column",
      field.name
    )));
  }
  if !cell_formula_error(cell).is_empty() {
    return Err(FormulaError(cell_formula_error(cell).to_owned()));
  }
  let data = NumberCellData::from(cell);
  if data.0.is_empty() {
    return Ok(None);
  }
  let option = field
    .get_type_option::<NumberTypeOption>(FieldType::Number)
    .unwrap_or_default();
  let value = option
    .format_cell_data(&data)
    .map_err(|error| FormulaError::value(error.to_string()))?;
  value.decimal().map(Some).ok_or_else(|| {
    FormulaError::value(format!(
      "Column \"{}\" does not contain a valid number",
      field.name
    ))
  })
}

pub fn recalculate_row(
  fields: &[Field],
  cells: &Cells,
  strict_field: Option<&str>,
) -> FormulaResult<Vec<(String, Cell)>> {
  let mut evaluator = RowEvaluator {
    fields,
    cells,
    visiting: HashSet::new(),
    values: HashMap::new(),
    formulas: HashMap::new(),
  };
  let mut updates = Vec::new();
  for field in fields {
    if FieldType::from(field.field_type) != FieldType::Number {
      continue;
    }
    let Some(cell) = cells.get(&field.id) else {
      continue;
    };
    if matches!(cell.get(NUMBER_FORMULA), None | Some(Any::Null)) {
      continue;
    }
    let result = evaluator.evaluate(&field.id);
    if strict_field == Some(field.id.as_str()) {
      result.as_ref().map_err(Clone::clone)?;
    }
    let option = field
      .get_type_option::<NumberTypeOption>(FieldType::Number)
      .unwrap_or_default();
    let result = result.and_then(|value| {
      option
        .apply_changeset(value.normalize().to_string(), None)
        .map(|(cell, _)| cell)
        .map_err(|error| FormulaError::value(error.to_string()))
    });
    let mut updated = cell.clone();
    match result {
      Ok(value) => {
        updated.extend(value);
        updated.insert(NUMBER_FORMULA_ERROR.into(), "".into());
      },
      Err(error) => {
        updated.extend(Cell::from(NumberCellData::default()));
        updated.insert(NUMBER_FORMULA_ERROR.into(), error.to_string().into());
      },
    }
    if let Some(formula) = evaluator.formulas.get(&field.id) {
      updated.insert(NUMBER_FORMULA.into(), formula.clone().into());
    } else if let Some(formula) = cell.get(NUMBER_FORMULA) {
      updated.insert(NUMBER_FORMULA.into(), formula.clone());
    }
    if &updated != cell {
      if !cell_formula_error(&updated).is_empty() {
        tracing::warn!(field_id = %field.id, error = %cell_formula_error(&updated), "Number formula failed");
      }
      updates.push((field.id.clone(), updated));
    }
  }
  Ok(updates)
}

struct RowEvaluator<'a> {
  fields: &'a [Field],
  cells: &'a Cells,
  visiting: HashSet<String>,
  values: HashMap<String, FormulaResult<Decimal>>,
  formulas: HashMap<String, Formula>,
}

impl RowEvaluator<'_> {
  fn evaluate(&mut self, field_id: &str) -> FormulaResult<Decimal> {
    if let Some(value) = self.values.get(field_id) {
      return value.clone();
    }
    if self.visiting.len() >= MAX_DEPTH || !self.visiting.insert(field_id.to_owned()) {
      return Err(FormulaError(
        "#CYCLE! Circular or excessively deep column references".into(),
      ));
    }
    let result = self.evaluate_inner(field_id);
    self.visiting.remove(field_id);
    self.values.insert(field_id.to_owned(), result.clone());
    result
  }

  fn evaluate_inner(&mut self, field_id: &str) -> FormulaResult<Decimal> {
    let field = self
      .fields
      .iter()
      .find(|field| field.id == field_id)
      .ok_or_else(|| FormulaError::reference("The referenced column was deleted"))?;
    if FieldType::from(field.field_type) != FieldType::Number {
      return Err(FormulaError::value(format!(
        "Column \"{}\" must be a number column",
        field.name
      )));
    }
    let Some(cell) = self.cells.get(field_id) else {
      return Ok(Decimal::ZERO);
    };
    let Some(formula) = cell_formula(cell)? else {
      return numeric_cell(field, cell).map(|value| value.unwrap_or(Decimal::ZERO));
    };
    let formula = formula.bind(self.fields, FormulaMode::Row)?;
    self.formulas.insert(field_id.to_owned(), formula.clone());
    let value = formula.evaluate(FormulaMode::Row, |name, _| {
      let id = formula
        .columns
        .get(name)
        .ok_or_else(|| FormulaError::reference(format!("Column \"{name}\" was not found")))?;
      self.evaluate(id)
    })?;
    let option = field
      .get_type_option::<NumberTypeOption>(FieldType::Number)
      .unwrap_or_default();
    let (cell, _) = option
      .apply_changeset(value.normalize().to_string(), None)
      .map_err(|error| FormulaError::value(error.to_string()))?;
    numeric_cell(field, &cell)?
      .ok_or_else(|| FormulaError::value("The formula did not produce a number"))
  }
}

#[derive(Clone, Copy, Debug)]
pub enum Aggregate {
  Sum,
  Average,
  Min,
  Max,
  Median,
  Count,
}

impl Aggregate {
  pub fn calculate(self, values: &[Decimal]) -> FormulaResult<Decimal> {
    if matches!(self, Self::Count) {
      return Ok(Decimal::from(values.len() as u64));
    }
    if matches!(self, Self::Sum | Self::Average) {
      let sum = values.iter().try_fold(Decimal::ZERO, |sum, value| {
        sum.checked_add(*value).ok_or_else(FormulaError::overflow)
      })?;
      return if matches!(self, Self::Sum) {
        Ok(sum)
      } else if values.is_empty() {
        Err(FormulaError::value("There are no numbers to average"))
      } else {
        sum
          .checked_div(Decimal::from(values.len() as u64))
          .ok_or_else(FormulaError::overflow)
      };
    }
    let mut values = values.to_vec();
    values.sort_unstable();
    if values.is_empty() {
      return Err(FormulaError::value("There are no numbers to calculate"));
    }
    match self {
      Self::Min => Ok(values[0]),
      Self::Max => Ok(values[values.len() - 1]),
      Self::Median if values.len() % 2 == 0 => values[values.len() / 2 - 1]
        .checked_div(Decimal::TWO)
        .and_then(|left| {
          values[values.len() / 2]
            .checked_div(Decimal::TWO)
            .and_then(|right| left.checked_add(right))
        })
        .ok_or_else(FormulaError::overflow),
      Self::Median => Ok(values[values.len() / 2]),
      Self::Sum | Self::Average | Self::Count => unreachable!(),
    }
  }
}

#[derive(Debug)]
struct Column {
  name: String,
  range: Range<usize>,
  aggregate: Option<Aggregate>,
}

#[derive(Debug)]
enum Expression {
  Number(Decimal),
  Column(Column),
  Negate(Box<Expression>),
  Binary(Box<Expression>, u8, Box<Expression>),
}

impl Expression {
  fn columns(&self) -> Vec<&Column> {
    match self {
      Self::Number(_) => vec![],
      Self::Column(column) => vec![column],
      Self::Negate(value) => value.columns(),
      Self::Binary(left, _, right) => {
        let mut columns = left.columns();
        columns.extend(right.columns());
        columns
      },
    }
  }

  fn evaluate(
    &self,
    column: &mut impl FnMut(&str, Option<Aggregate>) -> FormulaResult<Decimal>,
  ) -> FormulaResult<Decimal> {
    match self {
      Self::Number(number) => Ok(*number),
      Self::Column(reference) => column(&reference.name, reference.aggregate),
      Self::Negate(value) => Decimal::ZERO
        .checked_sub(value.evaluate(column)?)
        .ok_or_else(FormulaError::overflow),
      Self::Binary(left, operator, right) => {
        let left = left.evaluate(column)?;
        let right = right.evaluate(column)?;
        match operator {
          b'+' => left.checked_add(right),
          b'-' => left.checked_sub(right),
          b'*' => left.checked_mul(right),
          b'/' if right.is_zero() => {
            return Err(FormulaError("#DIV/0! Division by zero".into()));
          },
          b'/' => left.checked_div(right),
          _ => unreachable!(),
        }
        .ok_or_else(FormulaError::overflow)
      },
    }
  }
}

struct Parser<'a> {
  source: &'a str,
  position: usize,
  nodes: usize,
}

impl<'a> Parser<'a> {
  fn parse(source: &'a str) -> FormulaResult<Expression> {
    if source.len() > 8192 {
      return Err(FormulaError::value("The formula is too long"));
    }
    let mut parser = Self {
      source,
      position: usize::from(source.starts_with('=')),
      nodes: 0,
    };
    let expression = parser.expression(0, 0)?;
    if parser.peek().is_some() {
      return Err(parser.error("Unexpected input"));
    }
    Ok(expression)
  }

  fn error(&self, message: &str) -> FormulaError {
    FormulaError::value(format!("{message} at position {}", self.position + 1))
  }

  fn peek(&mut self) -> Option<u8> {
    while self
      .source
      .as_bytes()
      .get(self.position)
      .is_some_and(u8::is_ascii_whitespace)
    {
      self.position += 1;
    }
    self.source.as_bytes().get(self.position).copied()
  }

  fn expect(&mut self, expected: u8) -> FormulaResult<()> {
    if self.peek() != Some(expected) {
      return Err(self.error(&format!("Expected '{}'", expected as char)));
    }
    self.position += 1;
    Ok(())
  }

  fn expression(&mut self, precedence: u8, depth: usize) -> FormulaResult<Expression> {
    if depth >= MAX_DEPTH || self.nodes >= 256 {
      return Err(self.error("The formula is too complex"));
    }
    self.nodes += 1;
    let mut left = match self.peek() {
      Some(b'+') => {
        self.position += 1;
        self.expression(3, depth + 1)?
      },
      Some(b'-') => {
        self.position += 1;
        Expression::Negate(Box::new(self.expression(3, depth + 1)?))
      },
      Some(b'(') => {
        self.position += 1;
        let expression = self.expression(0, depth + 1)?;
        self.expect(b')')?;
        expression
      },
      Some(b'0'..=b'9' | b'.') => self.number()?,
      Some(b'a'..=b'z' | b'A'..=b'Z') => self.function(depth + 1)?,
      _ => return Err(self.error("Expected a number, column, or parenthesized expression")),
    };
    loop {
      let (operator, next_precedence) = match self.peek() {
        Some(operator @ (b'+' | b'-')) => (operator, 1),
        Some(operator @ (b'*' | b'/')) => (operator, 2),
        _ => break,
      };
      if next_precedence < precedence {
        break;
      }
      self.position += 1;
      let right = self.expression(next_precedence + 1, depth + 1)?;
      left = Expression::Binary(Box::new(left), operator, Box::new(right));
    }
    Ok(left)
  }

  fn number(&mut self) -> FormulaResult<Expression> {
    let start = self.position;
    while matches!(
      self.source.as_bytes().get(self.position),
      Some(b'0'..=b'9' | b'.')
    ) {
      self.position += 1;
    }
    if matches!(self.source.as_bytes().get(self.position), Some(b'e' | b'E')) {
      self.position += 1;
      if matches!(self.source.as_bytes().get(self.position), Some(b'+' | b'-')) {
        self.position += 1;
      }
      while matches!(self.source.as_bytes().get(self.position), Some(b'0'..=b'9')) {
        self.position += 1;
      }
    }

    let number = &self.source[start..self.position];
    let value = if number.contains(['e', 'E']) {
      Decimal::from_scientific(number)
    } else {
      Decimal::from_str(number)
    }
    .map_err(|_| self.error("Invalid or out-of-range number"))?;
    Ok(Expression::Number(value))
  }
}

#[cfg(test)]
mod tests {
  use super::*;
  use collab_database::fields::number_type_option::NumberFormat;

  fn number_field(id: &str, name: &str) -> Field {
    Field::new(id.into(), name.into(), FieldType::Number.into(), false)
  }

  fn number_cell(input: &str) -> Cell {
    NumberTypeOption::default()
      .apply_changeset(input.to_owned(), None)
      .unwrap()
      .0
  }

  fn refresh(fields: &[Field], cells: &mut Cells, strict: Option<&str>) -> FormulaResult<()> {
    cells.extend(recalculate_row(fields, cells, strict)?);
    Ok(())
  }

  fn value(cells: &Cells, id: &str) -> String {
    NumberCellData::from(&cells[id]).0
  }

  #[test]
  fn arithmetic_is_evaluated_once_and_stored_as_a_number() {
    for (input, expected) in [
      ("=120*4", "480"),
      ("=(120+4)*2", "248"),
      ("=120/4/2", "15"),
      ("=-.5*8+2", "-2"),
      ("=0.1+0.2", "0.3"),
      ("=1e3/4", "250"),
    ] {
      let cell = number_cell(input);
      assert_eq!(NumberCellData::from(&cell).0, expected);
      assert!(cell_formula(&cell).unwrap().is_none());
    }
    let option = NumberTypeOption::default();
    for input in [
      "=120*", "=2(3)", "=1/0", "=0/0", "=1..2", "=nope(4)", "=1e100",
    ] {
      assert!(
        option.apply_changeset(input.into(), None).is_err(),
        "{input}"
      );
    }
    assert!(Formula::new(&format!("={}1", "-".repeat(100)), FormulaMode::Row).is_err());
    assert!(
      Formula::new(
        &format!("={}column(\"A\"){}", "sum(".repeat(100), ")".repeat(100)),
        FormulaMode::Calculation
      )
      .is_err()
    );
  }

  #[test]
  fn row_formulas_follow_chained_changes_and_empty_cells_are_zero() {
    let fields = vec![
      number_field("a", "Amount"),
      number_field("b", "Total"),
      number_field("c", "With fee"),
    ];
    let mut cells = Cells::from([
      ("a".into(), number_cell("4")),
      ("b".into(), number_cell("=120*column(\"Amount\")")),
      ("c".into(), number_cell("=column(\"Total\")+1")),
    ]);
    refresh(&fields, &mut cells, Some("b")).unwrap();
    assert_eq!(value(&cells, "b"), "480");
    assert_eq!(value(&cells, "c"), "481");
    cells.insert("a".into(), number_cell("10"));
    refresh(&fields, &mut cells, Some("a")).unwrap();
    assert_eq!(value(&cells, "b"), "1200");
    assert_eq!(value(&cells, "c"), "1201");
    cells.remove("a");
    refresh(&fields, &mut cells, Some("a")).unwrap();
    assert_eq!(value(&cells, "b"), "0");
    assert_eq!(value(&cells, "c"), "1");
    assert!(recalculate_row(&fields, &cells, None).unwrap().is_empty());
  }

  #[test]
  fn invalid_references_and_cycles_are_rejected_and_dependency_errors_recover() {
    let fields = vec![number_field("a", "Amount"), number_field("b", "Ratio")];
    let mut cells = Cells::from([
      ("a".into(), number_cell("4")),
      ("b".into(), number_cell("=120/column(\"Amount\")")),
    ]);
    refresh(&fields, &mut cells, Some("b")).unwrap();
    cells.insert("a".into(), number_cell("0"));
    refresh(&fields, &mut cells, Some("a")).unwrap();
    assert_eq!(value(&cells, "b"), "");
    assert!(cell_formula_error(&cells["b"]).starts_with("#DIV/0!"));
    cells.insert("a".into(), number_cell("8"));
    refresh(&fields, &mut cells, Some("a")).unwrap();
    assert_eq!(value(&cells, "b"), "15");
    assert_eq!(cell_formula_error(&cells["b"]), "");
    cells.insert("a".into(), number_cell("=column(\"Ratio\")"));
    assert!(
      recalculate_row(&fields, &cells, Some("a"))
        .unwrap_err()
        .to_string()
        .starts_with("#CYCLE!")
    );
    cells.insert("a".into(), number_cell("=column(\"Missing\")"));
    assert!(recalculate_row(&fields, &cells, Some("a")).is_err());
    cells.insert("a".into(), number_cell("=column(\"Amount\")"));
    assert!(recalculate_row(&fields, &cells, Some("a")).is_err());
  }

  #[test]
  fn saved_references_survive_renames_and_detect_deleted_or_non_numeric_columns() {
    let mut fields = vec![
      number_field("a", "Unit \"price\""),
      number_field("b", "Total"),
    ];
    let mut cells = Cells::from([
      ("a".into(), number_cell("12")),
      ("b".into(), number_cell("=2*column(\"Unit \\\"price\\\"\")")),
    ]);
    refresh(&fields, &mut cells, Some("b")).unwrap();
    let saved = cells.clone();
    fields[0].name = "Price".into();
    cells.insert("a".into(), number_cell("15"));
    refresh(&fields, &mut cells, Some("a")).unwrap();
    assert_eq!(value(&cells, "b"), "30");
    let formula = cell_formula(&cells["b"]).unwrap().unwrap();
    assert_eq!(
      formula.display_source(&fields, FormulaMode::Row).unwrap(),
      "=2*column(\"Price\")"
    );
    let restored: Formula = from_any(&Any::from(formula)).unwrap();
    assert_eq!(restored.columns["Unit \"price\""], "a");
    assert!(cell_formula(&saved["b"]).unwrap().is_some());
    fields[0].field_type = FieldType::RichText.into();
    refresh(&fields, &mut cells, None).unwrap();
    assert!(cell_formula_error(&cells["b"]).starts_with("#VALUE!"));
    fields.remove(0);
    refresh(&fields, &mut cells, None).unwrap();
    assert!(cell_formula_error(&cells["b"]).starts_with("#REF!"));
  }

  #[test]
  fn chained_formulas_use_the_referenced_cells_stored_currency_precision() {
    let option = NumberTypeOption {
      format: NumberFormat::USD,
      ..Default::default()
    };
    let fields = vec![
      number_field("a", "Amount"),
      number_field("b", "Price").with_type_option_data(FieldType::Number, option.into()),
      number_field("c", "Total"),
    ];
    let mut cells = Cells::from([
      ("a".into(), number_cell("1")),
      ("b".into(), number_cell("=column(\"Amount\")/3")),
      ("c".into(), number_cell("=column(\"Price\")*3")),
    ]);
    refresh(&fields, &mut cells, Some("b")).unwrap();
    let stored_price = Decimal::from_str(&value(&cells, "b")).unwrap();
    assert_eq!(stored_price, Decimal::ONE / Decimal::from(3));
    assert_eq!(
      value(&cells, "c"),
      (stored_price * Decimal::from(3)).normalize().to_string()
    );
  }

  #[test]
  fn custom_aggregate_expressions_use_numeric_columns_and_report_errors() {
    let fields = vec![number_field("a", "Revenue"), number_field("b", "Cost")];
    let formula = Formula::new(
      "=sum(column(\"Revenue\"))-average(column(\"Cost\"))*count(column(\"Cost\"))",
      FormulaMode::Calculation,
    )
    .unwrap()
    .bind(&fields, FormulaMode::Calculation)
    .unwrap();
    let revenue = [Decimal::TEN, Decimal::from(20)];
    let evaluate = |cost: &[Decimal]| {
      formula.evaluate(FormulaMode::Calculation, |name, aggregate| {
        aggregate
          .unwrap()
          .calculate(if name == "Revenue" { &revenue } else { cost })
      })
    };
    assert_eq!(
      evaluate(&[Decimal::from(3), Decimal::from(4)]).unwrap(),
      Decimal::from(23)
    );
    assert_eq!(
      evaluate(&[Decimal::from(5), Decimal::from(7)]).unwrap(),
      Decimal::from(18)
    );
    assert!(evaluate(&[]).is_err());
    assert_eq!(Aggregate::Sum.calculate(&[]).unwrap(), Decimal::ZERO);
    assert_eq!(
      Aggregate::Median
        .calculate(&[Decimal::ONE, Decimal::from(4)])
        .unwrap(),
      Decimal::new(25, 1)
    );
    assert!(Formula::new("=column(\"Revenue\")", FormulaMode::Calculation).is_err());
    assert!(Formula::new("=sum(column(\"Revenue\"))", FormulaMode::Row).is_err());
    assert!(
      Formula::new("=sum(column(\"Missing\"))", FormulaMode::Calculation)
        .unwrap()
        .bind(&fields, FormulaMode::Calculation)
        .is_err()
    );
    let duplicate_fields = vec![number_field("a", "Amount"), number_field("b", "Amount")];
    assert!(
      Formula::new("=column(\"Amount\")", FormulaMode::Row)
        .unwrap()
        .bind(&duplicate_fields, FormulaMode::Row)
        .is_err()
    );
  }
}
impl<'a> Parser<'a> {
  fn function(&mut self, depth: usize) -> FormulaResult<Expression> {
    if depth >= MAX_DEPTH {
      return Err(self.error("The formula is too complex"));
    }
    let start = self.position;
    while self
      .source
      .as_bytes()
      .get(self.position)
      .is_some_and(u8::is_ascii_alphabetic)
    {
      self.position += 1;
    }
    let name = self.source[start..self.position].to_ascii_lowercase();
    self.expect(b'(')?;
    if name == "column" {
      self.expect(b'"')?;
      let start = self.position - 1;
      let mut escaped = false;
      loop {
        let byte = *self
          .source
          .as_bytes()
          .get(self.position)
          .ok_or_else(|| self.error("Unterminated column name"))?;
        self.position += 1;
        if byte == b'"' && !escaped {
          break;
        }
        escaped = byte == b'\\' && !escaped;
      }
      let range = start..self.position;
      let name = serde_json::from_str(&self.source[range.clone()])
        .map_err(|_| self.error("Invalid quoted column name"))?;
      self.expect(b')')?;
      return Ok(Expression::Column(Column {
        name,
        range,
        aggregate: None,
      }));
    }
    let aggregate = match name.as_str() {
      "sum" => Aggregate::Sum,
      "average" | "avg" => Aggregate::Average,
      "min" => Aggregate::Min,
      "max" => Aggregate::Max,
      "median" => Aggregate::Median,
      "count" => Aggregate::Count,
      _ => return Err(self.error(&format!("Unknown function \"{name}\""))),
    };
    if self.peek().is_none_or(|byte| !byte.is_ascii_alphabetic()) {
      return Err(self.error("Expected column(\"Name\")"));
    }
    let Expression::Column(mut column) = self.function(depth + 1)? else {
      return Err(self.error("Expected column(\"Name\")"));
    };
    if column.aggregate.is_some() {
      return Err(self.error("Nested aggregate functions are not supported"));
    }
    column.aggregate = Some(aggregate);
    self.expect(b')')?;
    Ok(Expression::Column(column))
  }
}
