///| Structured JSX diagnostics (syntax and policy layers) with standard `ToJson`.

///|
#derive(Eq, Debug)
pub(all) enum DiagnosticSeverity {
  Error
  Warning
}

///|
pub impl Show for DiagnosticSeverity with fn output(self, logger) {
  let label = match self {
    Error => "error"
    Warning => "warning"
  }
  logger.write_string(label)
}

///|
pub extend DiagnosticSeverity with Show::{to_string, output}

///|
#derive(Eq, Debug)
pub struct JsxDiagnostic {
  code : String
  severity : DiagnosticSeverity
  line : Int32
  column : Int32
  span_start : Int32
  span_end : Int32
  message : String
  path : String
  hint : String?
}

///|
pub impl ToJson for JsxDiagnostic with fn to_json(self) {
  match self.hint {
    Some(h) =>
      {
        "code": self.code,
        "severity": self.severity.to_string(),
        "line": self.line,
        "column": self.column,
        "spanStart": self.span_start,
        "spanEnd": self.span_end,
        "message": self.message,
        "path": self.path,
        "hint": h,
      }
    None =>
      {
        "code": self.code,
        "severity": self.severity.to_string(),
        "line": self.line,
        "column": self.column,
        "spanStart": self.span_start,
        "spanEnd": self.span_end,
        "message": self.message,
        "path": self.path,
      }
  }
}

///|
pub extend JsxDiagnostic with ToJson::{to_json}

///|
pub fn diagnostics_to_json(
  diagnostics : ReadOnlyArray[JsxDiagnostic],
) -> String {
  Json::array(diagnostics.iter().map(d => ToJson::to_json(d)).collect()).stringify()
}

///|
/// Convert `@loom.DiagnosticSet` into 1-based structured `JsxDiagnostic` items
/// using `@diagnostic.LineIndex` (which returns 0-based line/column).
fn syntax_diagnostics_to_jsx(
  diagnostics : @loom.DiagnosticSet,
  line_index : @diagnostic.LineIndex,
) -> Array[JsxDiagnostic] {
  let out : Array[JsxDiagnostic] = []
  for diag in diagnostics.iter() {
    let (span_start, span_end) = match diag.labels.get(0) {
      Some(label) => (label.span.range.start.value, label.span.range.end.value)
      None => (0, 0)
    }
    let pos = line_index.line_col(span_start)
    let code = match diag.code {
      Some(c) => c.0
      None => "JSX_SYNTAX_ERROR"
    }
    let hint : String? = match diag.notes.get(0) {
      Some(note) => Some(note)
      None => None
    }
    out.push({
      code,
      severity: Error,
      line: pos.line + 1,
      column: pos.column + 1,
      span_start,
      span_end,
      message: diag.message,
      path: "syntax",
      hint,
    })
  }
  out
}
