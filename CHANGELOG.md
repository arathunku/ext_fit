# Changelog

<!-- ### Bug fixes -->
<!-- ### Enhancements -->
<!-- ### Backwards incompatible changes -->

## Unreleased

### Enhancements

- FIT profile updated from 21.126 to 21.222 (new messages such as `training_settings`, `battery`, the
  `hsa_*` Health SDK logging messages and `skin_temp_overnight`, plus new enum values)

### Bug fixes

- Developer fields no longer take part in subfield resolution by field number
- `ExtFit.Processor.DebugProcessor` logs each definition and data record at debug level; before, it logged nothing
- `__chunk__` of a developer-data definition now includes its developer field count byte; before, it was one byte
  short and every later record's `__chunk__.offset` pointed one byte early per developer-data definition before it

### Backwards incompatible changes

- FIT profile 21.222: `segment_leaderboard_type` value 9 now decodes as `"carrot"` (was `"rival"`);
  `"rival"` moved to 11
- FIT profile 21.222: existing fields gain subfields (for example `session.total_cycles` resolves to
  `total_pushes` or `total_reps` for some sports) and new fields get names (`session` field 211 is
  `avg_grade_adjusted_speed`), so `FieldData.field` and names change for such files
- `ExtFit.Processor.record/0` type renamed to `fit_record/0` (`record/0` shadowed the built-in type)

## 0.1.0 (2024-03-29)

Init release
